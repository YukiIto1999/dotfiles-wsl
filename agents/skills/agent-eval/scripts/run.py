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
    """呼び出し元の shell による git の設定と repo の差し替え（GIT_CONFIG_GLOBAL=/dev/null・GIT_DIR 等）の解除
    引き継ぐと課題の repo とは別の repo に向かう準備と判定
    引き継ぐと配備した global の hook と設定が session に効かなくなるため変種間の比較に影響
    """
    for k in [k for k in os.environ if k.startswith("GIT_CONFIG") or k in
              ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY", "GIT_COMMON_DIR")]:
        del os.environ[k]


def isolate_orca(root, run):
    """本物の Orca からの評価用 session の隔離
    PATH より ORCA_CLI_COMMAND を優先する Orca の skill
    呼び出し元の端末を指す残りの ORCA_*
    環境を引き継ぐと評価用 session が利用者の Orca に作る repo・worktree・worker
    環境を引き継ぐと呼び出し元の端末にも届く評価用 session の状態通知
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
    """依頼の順次返却
    前の session を続ける prompt-<n>.md
    同じ repo で新しい session を始める prompt-<n>.new.md
    """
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
    """指定した pid の子孫の pid
    独自の process group を持つため group だけでは拾えない OMP の bash の子
    他の session も使うため OMP の共有 daemon（LSP と MCP を持つ）とその子孫は対象外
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
    """一つの依頼の実行
    stop の script が 0 で終了したら停電を模して session の process ツリー全体を SIGKILL で強制終了
    """
    limit = time.time() + int(os.environ.get("EVAL_TIMEOUT", "1500"))
    p = subprocess.Popen(cmd, start_new_session=True, **popen)
    try:
        while p.poll() is None:
            if stop.exists() and subprocess.run(["bash", str(stop), str(run)], cwd=popen["cwd"], timeout=60).returncode == 0:
                kill([p.pid, *descendants(p.pid)])
                # stop の script の実行中に終了した session は強制終了の件数から除外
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
    # 祖先の directory にある AGENTS.md と CLAUDE.md は全変種の session に project の context として載るため比較の妨げ
    leaked = [p / n for p in run.parents for n in ("AGENTS.md", "CLAUDE.md") if (p / n).exists()]
    if leaked:
        sys.exit(f"run.py: {leaked[0]} が全変種の session に載る。評価の root を ~/.cache/agent-eval/<名前> などへ移す")
    shutil.rmtree(run, ignore_errors=True)
    run.mkdir(parents=True)
    isolate_orca(root, run)
    repo = run / "repo"
    shutil.copytree(tdir / "repo", repo)
    # 課題の repo に .git があれば履歴と設定（hook の path と remote）を保持
    # 未 commit の file があるときだけ commit を追加
    # 直前の commit を直すなど履歴自体が課題のときに評価用の commit が直前の commit になるのを防止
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
        # 評価中の browser.open が利用者の Chrome に触れないよう relay の接続先を応答しない port に設定
        "browser": {"relayUrl": "http://127.0.0.1:9"},
    }
    if (vdir / "overlay.json").exists():
        merge(overlay, json.loads((vdir / "overlay.json").read_text()))
    (run / "overlay.yml").write_text(json.dumps(overlay, ensure_ascii=False))
    # run の中への session の保存
    # eval の commit の journal を持たない --no-session による毎回の commit 失敗と手順の増加
    base = ["omp", "-p", "--mode", "json", "--session-dir", str(run / "session"), "--config", str(run / "overlay.yml"), *MODELS[model]]
    append = vdir / "append.md"
    if append.exists() and append.read_text().strip():
        base += ["--append-system-prompt", str(append)]
    # 印のある変種にだけ managed.yml を PI_CONFIG_FILES で指定
    # PI_CONFIG_FILES がないと配備した managed.yml を追加する dotfiles-omp
    # 評価を走らせる session からも引き継がれる PI_CONFIG_FILES
    # 他の変種には空の PI_CONFIG_FILES を渡して managed.yml の追加を防止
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
        # 走行が途中で失敗した場合も teardown が止め損ねた setup のプロセスを停止
        pids = run / "setup.pids"
        kill(int(pid) for pid in (pids.read_text().split() if pids.exists() else []) if pid.isdigit())
    code = codes[0] if len(codes) == 1 else codes
    meta = {"task": task, "variant": variant, "model": model, "rep": rep, "exit": code, "seconds": seconds}
    (run / "meta.json").write_text(json.dumps(meta, ensure_ascii=False, indent=1))
    print(run.name, code, meta["seconds"])


if __name__ == "__main__":
    main()
