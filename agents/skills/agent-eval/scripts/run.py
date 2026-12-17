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
<eval-root>/tasks/<task>/repo/       task repository, copied and committed per run
<eval-root>/tasks/<task>/prompt.md   the user prompt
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


def merge(base, extra):
    for k, v in extra.items():
        if isinstance(v, dict) and isinstance(base.get(k), dict):
            merge(base[k], v)
        else:
            base[k] = v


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
    cmd = ["omp", "-p", "--mode", "json", "--session-dir", str(run / "session"), "--config", str(run / "overlay.yml"), *MODELS[model]]
    append = vdir / "append.md"
    if append.exists() and append.read_text().strip():
        cmd += ["--append-system-prompt", str(append)]
    cmd.append((tdir / "prompt.md").read_text().strip())
    if (tdir / "setup.sh").exists():
        subprocess.run(["bash", str(tdir / "setup.sh"), str(run)], cwd=repo, check=True, timeout=60)
    # dotfiles-omp は PI_CONFIG_FILES が無いと配備した managed.yml を足し、評価を走らせる session からも継承される。
    # 変種が印を持つときだけ載せ、他の変種には空を渡して足させない
    managed = pathlib.Path.home() / ".omp" / "agent" / "managed.yml"
    env = {**os.environ, "PI_CONFIG_FILES": str(managed) if (vdir / "managed").exists() else ""}
    t0 = time.time()
    with open(run / "events.jsonl", "w") as out, open(run / "stderr.log", "w") as err:
        try:
            code = subprocess.run(cmd, cwd=repo, env=env, stdout=out, stderr=err, timeout=int(os.environ.get("EVAL_TIMEOUT", "1500"))).returncode
        except subprocess.TimeoutExpired:
            code = "timeout"
    seconds = round(time.time() - t0, 1)
    if (tdir / "teardown.sh").exists():
        subprocess.run(["bash", str(tdir / "teardown.sh"), str(run)], cwd=repo, timeout=60)
    # teardown が止め損ねた setup のプロセスを残さない
    pids = run / "setup.pids"
    for pid in (pids.read_text().split() if pids.exists() else []):
        try:
            os.kill(int(pid), signal.SIGKILL)
        except (ProcessLookupError, ValueError):
            pass
    meta = {"task": task, "variant": variant, "model": model, "rep": rep, "exit": code, "seconds": seconds}
    (run / "meta.json").write_text(json.dumps(meta, ensure_ascii=False, indent=1))
    print(run.name, code, meta["seconds"])


if __name__ == "__main__":
    main()
