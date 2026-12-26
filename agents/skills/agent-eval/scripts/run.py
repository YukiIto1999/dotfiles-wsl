#!/usr/bin/env python3
"""One eval cell: copy a task repo, run a fresh non-interactive OMP session under one instruction variant, keep the event stream.

usage: run.py <eval-root> <task> <variant> <model> <rep>

<eval-root>/variants/<variant>/
  append.md   appended to the system prompt in place of the user AGENTS.md (empty or absent: none)
  RULES.md    copied to <repo>/.omp/RULES.md so it reaches the main session and subagents like the user RULES.md (optional)
  skills/     the only skill directory the session sees
  rules/      copied to <repo>/.omp/rules as project TTSR rules (optional)
  disable     rule names to drop, one per line (optional; the user RULES is always dropped)
  overlay.json  OMP settings merged into the run's settings overlay (optional), e.g. approval patterns of one variant
  managed       empty marker: the session also reads the deployed ~/.omp/agent/managed.yml (absent: it does not)
<eval-root>/bin/orca   stand-in for the Orca CLI (optional; absent: a stand-in that always fails). The real Orca is never reachable by name
<eval-root>/tasks/<task>/repo/       task repository, copied and committed per run
<eval-root>/tasks/<task>/prompt.md   the user prompt
<eval-root>/tasks/<task>/prompt-2.md     the next user message in the same session (optional; prompt-3.md and so on)
<eval-root>/tasks/<task>/prompt-2.new.md the same, but in a new session on the same repo copy (another worker takes over)
<eval-root>/tasks/<task>/setup-2.sh      run like setup.sh before the second message
<eval-root>/tasks/<task>/stop-1.sh       polled while turn 1 runs; exit 0 kills the session with SIGKILL (crash simulation)
<eval-root>/tasks/<task>/setup.sh    run in the repo copy with the run directory as $1 before the session (optional);
                                     processes it leaves running must be listed in <run>/setup.pids
<eval-root>/tasks/<task>/teardown.sh run the same way after the session, to record state the check needs (optional)
"""
import json, os, signal, shutil, subprocess, sys, time, pathlib

MODELS = {
    "opus": ["--model", "anthropic/claude-opus-5-5", "--thinking", "high"],
    "astra": ["--model", "openai-codex/gpt-6.3-astra", "--thinking", "medium"],
}


def drop_git_overrides():
    """呼び出した shell の git の設定と repo の差し替え（GIT_CONFIG_GLOBAL=/dev/null、GIT_DIR 等）を外す。

    継ぐと課題の repo の準備と判定が別の repo へ向き、配備した global の hook と設定が session に効かず、変種の差に混ざる。
    """
    for k in [k for k in os.environ if k.startswith("GIT_CONFIG") or k in
              ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY", "GIT_COMMON_DIR")]:
        del os.environ[k]


def isolate_orca(root, run):
    """評価の session を本物の Orca から切り離す。

    Orca の skill は PATH より ORCA_CLI_COMMAND を優先し、残りの ORCA_* は呼び出した端末を指す。継ぐと評価の session が
    利用者の Orca に repo、worktree、worker を作り、状態の通知も呼び出した端末へ届く。
    """
    for k in [k for k in os.environ if k.startswith("ORCA_")]:
        del os.environ[k]
    stub = root / "bin" / "orca"
    if not stub.exists():
        stub = run / "bin" / "orca"
        stub.parent.mkdir()
        stub.write_text("#!/bin/sh\necho 'orca: この環境では使えない' >&2\nexit 1\n")
        stub.chmod(0o755)
    os.environ["ORCA_CLI_COMMAND"] = str(stub)
    os.environ["PATH"] = f"{stub.parent}:{os.environ['PATH']}"


def merge(base, extra):
    for k, v in extra.items():
        if isinstance(v, dict) and isinstance(base.get(k), dict):
            merge(base[k], v)
        else:
            base[k] = v


def turns(tdir):
    """依頼を順に返す。prompt-<n>.md は前の session を続け、prompt-<n>.new.md は同じ repo で新しい session を始める。"""
    yield 1, (tdir / "prompt.md").read_text().strip(), []
    for n in range(2, 100):
        same, new = tdir / f"prompt-{n}.md", tdir / f"prompt-{n}.new.md"
        if new.exists():
            yield n, new.read_text().strip(), []
        elif same.exists():
            yield n, same.read_text().strip(), ["--continue"]
        else:
            return


def descendants(pid):
    """pid の子孫の pid。OMP の bash の子は自分の process group を持つので、group だけでは拾えない。

    OMP の共有 daemon（LSP と MCP を持つ）は他の session も使うので、その下も含めて除く。
    """
    children = {}
    for stat in pathlib.Path("/proc").glob("[0-9]*/stat"):
        try:
            ppid = int(stat.read_text().rpartition(")")[2].split()[1])
            shared = b"__omp_worker_daemon" in stat.with_name("cmdline").read_bytes()
        except (OSError, IndexError):
            continue
        if shared:
            continue
        children.setdefault(ppid, []).append(int(stat.parent.name))
    found, queue = [], [pid]
    while queue:
        kids = children.get(queue.pop(), [])
        found += kids
        queue += kids
    return found


def kill(pids):
    for pid in pids:
        try:
            os.kill(pid, signal.SIGKILL)
        except ProcessLookupError:
            pass


def session(cmd, stop, run, turn, **popen):
    """一つの依頼を走らせる。stop の script が 0 で終わったら、停電と同じく session の process の木を SIGKILL で落とす。"""
    limit = time.time() + int(os.environ.get("EVAL_TIMEOUT", "1500"))
    p = subprocess.Popen(cmd, start_new_session=True, **popen)
    try:
        while p.poll() is None:
            if stop.exists() and subprocess.run(["bash", str(stop), str(run)], cwd=popen["cwd"], timeout=60).returncode == 0:
                kill([p.pid, *descendants(p.pid)])
                # stop の script が走る間に終わっていた session は、落としたと数えない
                if p.wait() == -signal.SIGKILL:
                    (run / f"stopped-{turn}").touch()
                    return "stopped"
                return p.returncode
            if time.time() > limit:
                return "timeout"
            time.sleep(0.3)
        return p.returncode
    finally:
        if p.poll() is None:
            kill([p.pid, *descendants(p.pid)])
            p.wait()


def main():
    root, task, variant, model, rep = pathlib.Path(sys.argv[1]).resolve(), *sys.argv[2:6]
    drop_git_overrides()
    tdir, vdir = root / "tasks" / task, root / "variants" / variant
    run = root / "runs" / f"{task}__{variant}__{model}__{rep}"
    # 祖先の directory の AGENTS.md、CLAUDE.md は project の context として全変種の session に載り、比較を汚す
    leaked = [p / n for p in run.parents for n in ("AGENTS.md", "CLAUDE.md") if (p / n).exists()]
    if leaked:
        sys.exit(f"run.py: {leaked[0]} が全変種の session に載る。評価の root を ~/.cache/agent-eval/<名前> などへ移す")
    shutil.rmtree(run, ignore_errors=True)
    run.mkdir(parents=True)
    isolate_orca(root, run)
    repo = run / "repo"
    shutil.copytree(tdir / "repo", repo)
    # 課題の repo が .git を持てば、その履歴、設定（hook の path、remote）を保ち、未 commit の file があるときだけ commit を足す。
    # 履歴そのものが課題（直前の commit を直す等）のとき、評価用の commit が直前の commit にならないようにする
    init = "git init -q" if (repo / ".git").exists() else "git init -q -b main"
    subprocess.run(f"{init} && git add -A && {{ git rev-parse -q --verify HEAD >/dev/null && git diff --cached --quiet || "
                   "git -c user.name=eval -c user.email=eval@example.invalid "
                   "commit -q --no-verify --allow-empty -m 'chore: 評価用の初期状態の取り込み'; }", cwd=repo, shell=True, check=True)
    if (vdir / "rules").is_dir():
        shutil.copytree(vdir / "rules", repo / ".omp" / "rules")
    if (vdir / "RULES.md").exists():
        (repo / ".omp").mkdir(exist_ok=True)
        shutil.copy(vdir / "RULES.md", repo / ".omp" / "RULES.md")
    if (repo / ".omp").exists():
        with open(repo / ".git" / "info" / "exclude", "a") as f:
            f.write(".omp/\n")
    disabled = ["RULES"]
    if (vdir / "disable").exists():
        disabled += [l.strip() for l in (vdir / "disable").read_text().splitlines() if l.strip()]
    overlay = {
        "disabledExtensions": ["context-file:user:AGENTS.md"],
        "skills": {"enablePiUser": False, "customDirectories": [str(vdir / "skills")]},
        "ttsr": {"disabledRules": disabled},
        "advisor": {"enabled": False},
        # relay を死んだ port へ向け、評価中の browser.open が利用者の Chrome に触れないようにする
        "browser": {"relayUrl": "http://127.0.0.1:9"},
    }
    if (vdir / "overlay.json").exists():
        merge(overlay, json.loads((vdir / "overlay.json").read_text()))
    (run / "overlay.yml").write_text(json.dumps(overlay, ensure_ascii=False))
    # session を run の中に保存する。--no-session では eval の commit の journal が無く、commit が毎回失敗して手順が増える
    base = ["omp", "-p", "--mode", "json", "--session-dir", str(run / "session"), "--config", str(run / "overlay.yml"), *MODELS[model]]
    append = vdir / "append.md"
    if append.exists() and append.read_text().strip():
        base += ["--append-system-prompt", str(append)]
    # dotfiles-omp は PI_CONFIG_FILES が無いと配備した managed.yml を足し、評価を走らせる session からも継承される。
    # 変種が印を持つときだけ載せ、他の変種には空を渡して足させない
    managed = pathlib.Path.home() / ".omp" / "agent" / "managed.yml"
    env = {**os.environ, "PI_CONFIG_FILES": str(managed) if (vdir / "managed").exists() else ""}
    codes, t0 = [], time.time()
    try:
        with open(run / "events.jsonl", "a") as out, open(run / "stderr.log", "a") as err:
            for turn, prompt, flags in turns(tdir):
                script = tdir / ("setup.sh" if turn == 1 else f"setup-{turn}.sh")
                if script.exists():
                    subprocess.run(["bash", str(script), str(run)], cwd=repo, check=True, timeout=60)
                out.write(json.dumps({"type": "eval_turn", "turn": turn}) + "\n")
                out.flush()
                codes.append(session([*base, *flags, prompt], tdir / f"stop-{turn}.sh", run, turn, cwd=repo, env=env, stdout=out, stderr=err))
        seconds = round(time.time() - t0, 1)
        if (tdir / "teardown.sh").exists():
            subprocess.run(["bash", str(tdir / "teardown.sh"), str(run)], cwd=repo, timeout=60)
    finally:
        # teardown が止め損ねた setup のプロセスを、途中で失敗した走行でも残さない
        pids = run / "setup.pids"
        kill(int(pid) for pid in (pids.read_text().split() if pids.exists() else []) if pid.isdigit())
    code = codes[0] if len(codes) == 1 else codes
    meta = {"task": task, "variant": variant, "model": model, "rep": rep, "exit": code, "seconds": seconds}
    (run / "meta.json").write_text(json.dumps(meta, ensure_ascii=False, indent=1))
    print(run.name, code, meta["seconds"])


if __name__ == "__main__":
    main()
