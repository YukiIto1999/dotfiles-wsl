import type { ExtensionAPI, ExtensionContext } from "@oh-my-pi/pi-coding-agent";

const MEMORY_BINARY = "@memoryBinary@";
const MEMORY_HARNESS = "omp";
// 最初の依頼への応答を待たせるため想起と Git は 8 秒で打ち切り
// 打ち切り時は警告だけを出して依頼の処理を続行
// この期限に収めるために Hindsight が切り上げる rerank（knowledge/module.nix）
const RUN_TIMEOUT_MS = 8_000;
// session で使う project 本体の場所を残す entry
// 読み手は knowledge/journal/package/journal.py の read_session
const REPOSITORY_ENTRY = "project-memory-repository";
// git が fatal で返す終了コード
// Git の管理下にない directory でも同じ終了コード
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
 * 期限を設けて子 process を一回だけ実行
 * 期限が来たら process group ごと kill
 * 終了も pipe が閉じるのも待たずに復帰
 * group を抜けて pipe を開いたまま残る子孫
 * SIGKILL でもすぐには終わらない disk 待ちの process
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
 * @returns 注入する context か利用者に示す警告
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
 * linked worktree は取り込み後に消えるのに対し日誌と収穫が session を読むのは翌朝
 * 消えない本体の場所を session の記録に残し読む側はその場所から記憶の project を特定
 * 想起と同じく継承した GIT_DIR などではなく cwd から特定（knowledge/memory/package/memory.py の project_bank）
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
  // 各 session での想起は run を始めた最初の依頼で一回限り
  // 後の依頼・継続・停止 hook の再投入でも会話に残る注入済みの文脈
  // 依頼のたびに数秒待つ負担が想起の利点を上回るため失敗時も再試行なし
  const recalled = new Set<string>();
  pi.on("session_shutdown", () => recalled.clear());

  // 記録できなければ読み手が project の判定に使う session の cwd
  async function recordRepository(sessionId: string, ctx: ExtensionContext): Promise<void> {
    try {
      const repository = await repositoryOf(ctx.cwd);
      // 待つ間に session が替わると記録先は別の session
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
