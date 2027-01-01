import type { ExtensionAPI, ExtensionContext } from "@oh-my-pi/pi-coding-agent";

const MEMORY_BINARY = "@memoryBinary@";
const MEMORY_HARNESS = "omp";
// 想起と Git は最初の依頼の応答を待たせる。Hindsight の rerank は CPU の負荷で遅れ、load 27 では 15〜26 秒かかったため、
// 8 秒で諦めて警告だけを出し、依頼の処理を先に進める（2026-11-26 の実測）
const RUN_TIMEOUT_MS = 8_000;
// session の project の本体の場所を残す entry。読み手は knowledge/journal/package/journal.py の read_session
const REPOSITORY_ENTRY = "project-memory-repository";
// git の fatal の終了コード。Git の管理下でない directory もこれで終わる
const GIT_FATAL = 128;

type Recalled = { context: string } | { warning: string };
type Finished = { stdout: string; stderr: string; code: number };

function warn(pi: ExtensionAPI, ctx: ExtensionContext, message: string): void {
  pi.logger.warn(message);
  ctx.ui.notify(message, "warning");
}

async function textOf(reader: ReadableStreamDefaultReader<Uint8Array>): Promise<string> {
  const decoder = new TextDecoder();
  let text = "";
  for (;;) {
    const { done, value } = await reader.read();
    if (done) return text + decoder.decode();
    text += decoder.decode(value, { stream: true });
  }
}

/**
 * 期限付きの子 process の一回の実行
 *
 * 期限が来たら process group ごと kill し、終了も pipe が閉じるのも待たずに戻る。group を抜けた子孫は pipe を開いたまま残り、
 * disk を待つ process は SIGKILL でもすぐには終わらない
 * @returns 期限までに終わらなければ undefined
 */
async function run(
  command: string[],
  options: { cwd?: string; env?: Record<string, string | undefined>; stdin?: Uint8Array },
): Promise<Finished | undefined> {
  const child = Bun.spawn(command, { ...options, stdout: "pipe", stderr: "pipe", detached: true });
  const readers = [child.stdout.getReader(), child.stderr.getReader()] as const;
  const { promise: expired, resolve: expire } = Promise.withResolvers<undefined>();
  const timer = setTimeout(expire, RUN_TIMEOUT_MS);
  let outcome: [string, string, number] | undefined;
  try {
    outcome = await Promise.race([Promise.all([textOf(readers[0]), textOf(readers[1]), child.exited]), expired]);
  } finally {
    clearTimeout(timer);
    if (!outcome) abandon(child.pid, readers);
  }
  return outcome && { stdout: outcome[0], stderr: outcome[1], code: outcome[2] };
}

function abandon(pid: number, readers: readonly ReadableStreamDefaultReader<Uint8Array>[]): void {
  for (const reader of readers) void reader.cancel();
  try {
    process.kill(-pid, "SIGKILL");
  } catch (error) {
    const missing = error && typeof error === "object" && "code" in error && error.code === "ESRCH";
    if (!missing) throw error;
  }
}

/**
 * memory runtime の prompt-submit hook の一回の実行
 * @param payload - stdin に渡す session と project と prompt
 * @returns 注入する context か、利用者へ示す警告
 */
async function runRecall(payload: { session_id: string; cwd: string; prompt: string }): Promise<Recalled> {
  try {
    const finished = await run([MEMORY_BINARY, "hook", "--harness", MEMORY_HARNESS, "prompt-submit"], {
      cwd: payload.cwd,
      stdin: Buffer.from(JSON.stringify(payload)),
    });
    if (!finished) return { warning: `Project memory recall timed out after ${RUN_TIMEOUT_MS / 1000}s` };
    const { stdout, stderr, code } = finished;
    if (code !== 0) return { warning: `Project memory recall failed: ${stderr.trim() || `exit ${code}`}` };
    return { context: stdout.trim() };
  } catch (error) {
    return { warning: `Project memory recall could not run: ${String(error)}` };
  }
}

/**
 * cwd の project の本体（main worktree）の場所
 *
 * linked worktree は取り込んだ後に消えるが、日誌と収穫が session を読むのは翌朝になる。消えない本体の場所を session の記録へ
 * 残し、読む側はそれで記憶の project を決める。想起と同じく、継承した GIT_DIR などでなく cwd から決める
 * （knowledge/memory/package/memory.py の project_bank）
 * @returns Git の管理下でなければ undefined
 */
async function repositoryOf(cwd: string): Promise<string | undefined> {
  const finished = await run(["git", "-C", cwd, "worktree", "list", "--porcelain", "-z"], {
    env: Object.fromEntries(Object.entries(process.env).filter(([name]) => !name.startsWith("GIT_"))),
  });
  if (!finished) throw new Error(`git timed out after ${RUN_TIMEOUT_MS / 1000}s`);
  const { stdout, stderr, code } = finished;
  if (code === GIT_FATAL) return undefined;
  if (code !== 0) throw new Error(stderr.trim() || `git exit ${code}`);
  return stdout.slice("worktree ".length, stdout.indexOf("\0"));
}

export default function projectMemory(pi: ExtensionAPI): void {
  // 想起は session ごとに、run を始めた最初の依頼の一回だけ。後の依頼、継続、停止 hook の再投入は注入済みの文脈を会話に持つ。
  // 失敗した想起も繰り返さない。依頼のたびの数秒の待ちが利益を上回るため
  const recalled = new Set<string>();
  pi.on("session_shutdown", () => recalled.clear());

  // 記録できなければ、読む側は session の cwd で project を決める
  async function recordRepository(sessionId: string, ctx: ExtensionContext): Promise<void> {
    try {
      const repository = await repositoryOf(ctx.cwd);
      // 待つ間に session が替わっていれば、別の session の記録になる
      if (repository && ctx.sessionManager.getSessionId() === sessionId) pi.appendEntry(REPOSITORY_ENTRY, { repository });
    } catch (error) {
      warn(pi, ctx, `Project repository was not recorded: ${error instanceof Error ? error.message : String(error)}`);
    }
  }

  pi.on("before_agent_start", async (event, ctx) => {
    if (event.reason !== "prompt" || event.prompt.trim() === "") return;
    const sessionId = ctx.sessionManager.getSessionId();
    if (recalled.has(sessionId)) return;
    recalled.add(sessionId);
    const [outcome] = await Promise.all([
      runRecall({ session_id: sessionId, cwd: ctx.cwd, prompt: event.prompt }),
      recordRepository(sessionId, ctx),
    ]);
    if ("warning" in outcome) {
      warn(pi, ctx, outcome.warning);
      return;
    }
    if (!outcome.context) return;
    return {
      message: {
        customType: "project-memory-context",
        content: outcome.context,
        display: false,
        attribution: "agent",
      },
    };
  });
}
