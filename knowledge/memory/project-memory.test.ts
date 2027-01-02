import { afterAll, beforeEach, expect, test } from "bun:test";
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

// 呼び出し回数を記録して固定の文脈を返す実 runtime の代役
// fail の印があれば呼び出しは失敗
const workspace = realpathSync(mkdtempSync(join(tmpdir(), "project-memory-hook-")));
afterAll(() => rmSync(workspace, { recursive: true, force: true }));
const calls = join(workspace, "calls");
const failing = join(workspace, "fail");
const hanging = join(workspace, "hang");
const memory = join(workspace, "dotfiles-memory");
writeFileSync(
  memory,
  `#!${Bun.which("bash")}
echo "$*" >> "${calls}"
if [ -e "${failing}" ]; then echo "fixture failure" >&2; exit 1; fi
if [ -e "${hanging}" ]; then sleep 60; fi
echo "<project_memory>recalled</project_memory>"
`,
);
chmodSync(memory, 0o755);
const hook = join(workspace, "project-memory.ts");
writeFileSync(hook, readFileSync(join(import.meta.dir, "project-memory.ts"), "utf8").replace("@memoryBinary@", memory));
// hook は配備時に binary の path を埋める template のため実行時に読み込むのは置換後の写し
const { default: projectMemory } = await import(hook);

function git(...arguments_: string[]): void {
  const author = ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "-c", "core.hooksPath=/dev/null"];
  expect(Bun.spawnSync(["git", ...author, ...arguments_]).exitCode).toBe(0);
}

// 環境変数を変えて送る一件の依頼
// 依頼が終わった後の環境変数の復元
async function within<T>(variables: Record<string, string>, body: () => Promise<T>): Promise<T> {
  const original = { ...process.env };
  Object.assign(process.env, variables);
  try {
    return await body();
  } finally {
    for (const name of Object.keys(variables)) {
      if (original[name] === undefined) delete process.env[name];
      else process.env[name] = original[name];
    }
  }
}

type Handler = (event: unknown, ctx: unknown) => unknown;

function client() {
  const handlers = new Map<string, Handler[]>();
  const warnings: string[] = [];
  const entries: unknown[] = [];
  projectMemory({
    on: (name: string, handler: Handler) => handlers.set(name, [...(handlers.get(name) ?? []), handler]),
    logger: { warn: (message: string) => warnings.push(message) },
    appendEntry: (type: string, data: unknown) => entries.push([type, data]),
  } as never);
  // next は依頼の準備を待つ間に切り替わった先の session
  async function start(session: string, prompt: string, { reason = "prompt", cwd = workspace, next = session } = {}) {
    let current = session;
    const ctx = { cwd, sessionManager: { getSessionId: () => current }, ui: { notify: () => {} } };
    for (const handler of handlers.get("before_agent_start") ?? []) {
      const pending = handler({ reason, prompt }, ctx);
      current = next;
      const result = await pending;
      if (result) return result;
    }
    return undefined;
  }
  return { start, warnings, entries };
}

const recalls = () => (existsSync(calls) ? readFileSync(calls, "utf8").split("\n").filter(Boolean).length : 0);

beforeEach(() => {
  rmSync(calls, { force: true });
  rmSync(failing, { force: true });
  rmSync(hanging, { force: true });
});

test("only the first prompt of a session recalls and injects the context", async () => {
  const { start } = client();
  expect(await start("first", "最初の依頼")).toEqual({
    message: {
      customType: "project-memory-context",
      content: "<project_memory>recalled</project_memory>",
      display: false,
      attribution: "agent",
    },
  });
  expect(recalls()).toBe(1);
  expect(await start("first", "次の依頼")).toBeUndefined();
  expect(await start("first", "停止 hook の再投入")).toBeUndefined();
  expect(await start("first", "継続", { reason: "continue" })).toBeUndefined();
  expect(recalls()).toBe(1);
  expect(await start("second", "別 session の最初の依頼")).toBeDefined();
  expect(recalls()).toBe(2);
});

test("the session keeps the main worktree that outlives the linked one it ran in", async () => {
  const main = join(workspace, "main");
  const linked = join(workspace, "linked");
  git("init", "--quiet", main);
  git("-C", main, "commit", "--quiet", "--allow-empty", "--message", "test: 本体の作成");
  git("-C", main, "worktree", "add", "--quiet", "--detach", linked);
  // 想起の失敗に妨げられない記録
  writeFileSync(failing, "");
  const { start, entries } = client();
  await start("linked", "最初の依頼", { cwd: linked });
  await start("linked", "次の依頼", { cwd: linked });
  await start("outside", "Git の外の依頼");
  expect(entries).toEqual([["project-memory-repository", { repository: main }]]);
});

test("an inherited GIT_DIR does not redirect the recorded repository", async () => {
  const one = join(workspace, "one");
  const two = join(workspace, "two");
  git("init", "--quiet", one);
  git("init", "--quiet", two);
  // Bun.spawn が既定で使うのは process 起動時の環境
  // process.env を変えても継承を再現できないため別の process で再現
  const session = `
    const { default: projectMemory } = await import(${JSON.stringify(hook)});
    let start;
    const repositories = [];
    projectMemory({
      on: (name, handler) => { if (name === "before_agent_start") start = handler; },
      logger: { warn: () => {} },
      appendEntry: (_, data) => repositories.push(data.repository),
    });
    for (const cwd of ${JSON.stringify([one, workspace])}) {
      const ctx = { cwd, sessionManager: { getSessionId: () => cwd }, ui: { notify: () => {} } };
      await start({ reason: "prompt", prompt: "最初の依頼" }, ctx);
    }
    console.log(JSON.stringify(repositories));
  `;
  const result = Bun.spawnSync([process.execPath, "-e", session], {
    env: { ...process.env, GIT_DIR: join(two, ".git"), GIT_WORK_TREE: two },
  });
  expect(JSON.parse(result.stdout.toString())).toEqual([one]);
});

test("a missing git warns and still recalls", async () => {
  const { start, entries, warnings } = client();
  await within({ PATH: join(workspace, "absent") }, async () => {
    expect(await start("no-git", "最初の依頼")).toBeDefined();
  });
  expect(entries).toEqual([]);
  expect(warnings).toEqual([expect.stringContaining("Project repository was not recorded: ")]);
});

// group を抜けて出力 pipe を開いたまま残る子孫は待機の対象外
// git と想起の期限は合算せずに共通の期限を使用
// 実 process の kill と pipe を確かめるため期限まで実時間で待機
test("a hanging git and recall release the prompt at one deadline", async () => {
  const bin = join(workspace, "bin");
  const pids = join(workspace, "pids");
  mkdirSync(bin);
  writeFileSync(
    join(bin, "git"),
    `#!${Bun.which("bash")}
echo "$$" >> "${pids}"
setsid bash -c 'echo "$$" >> "${pids}"; exec sleep 60' &
echo "worktree ${workspace}"
wait
`,
  );
  chmodSync(join(bin, "git"), 0o755);
  writeFileSync(hanging, "");
  const { start, entries, warnings } = client();
  const began = performance.now();
  await within({ PATH: `${bin}:${process.env.PATH}` }, async () => {
    expect(await start("hanging", "最初の依頼")).toBeUndefined();
  });
  const elapsed = performance.now() - began;
  const [leader, escaped] = readFileSync(pids, "utf8").trim().split("\n").map(Number);
  process.kill(escaped, "SIGKILL");
  expect(elapsed).toBeLessThan(12_000);
  expect(entries).toEqual([]);
  expect(warnings.sort()).toEqual([
    "Project memory recall timed out after 8s",
    "Project repository was not recorded: git timed out after 8s",
  ]);
  // 期限を過ぎた git の終了確認
  // 残っていれば test の時間切れで失敗
  while (existsSync(`/proc/${leader}`)) await Bun.sleep(20);
}, 30_000);

test("a repository found after the session changed is not recorded", async () => {
  const repository = join(workspace, "switched");
  git("init", "--quiet", repository);
  const { start, entries } = client();
  await start("before", "最初の依頼", { cwd: repository, next: "after" });
  expect(entries).toEqual([]);
});

test("an empty prompt does not use up the recall of its session", async () => {
  const { start } = client();
  expect(await start("empty", "   ")).toBeUndefined();
  expect(recalls()).toBe(0);
  expect(await start("empty", "依頼")).toBeDefined();
  expect(recalls()).toBe(1);
});

test("a failed recall warns without blocking the prompt and is not retried", async () => {
  writeFileSync(failing, "");
  const { start, warnings } = client();
  expect(await start("failing", "最初の依頼")).toBeUndefined();
  expect(warnings).toEqual(["Project memory recall failed: fixture failure"]);
  expect(await start("failing", "次の依頼")).toBeUndefined();
  expect(recalls()).toBe(1);
  expect(warnings).toHaveLength(1);
});
