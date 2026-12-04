#!/usr/bin/env python3
"""One eval cell: copy a task repo, run a fresh non-interactive OMP session under one instruction variant, keep the event stream.

usage: run.py <eval-root> <task> <variant> <model> <rep>

<eval-root>/variants/<variant>/
  append.md   appended to the system prompt in place of the user AGENTS.md (empty or absent: none)
  RULES.md    copied to <repo>/.omp/RULES.md so it reaches the main session and subagents like the user RULES.md (optional)
  skills/     the only skill directory the session sees
  rules/      copied to <repo>/.omp/rules as project TTSR rules (optional)
  disable     rule names to drop, one per line (optional; the user RULES is always dropped)
<eval-root>/tasks/<task>/repo/       task repository, copied and committed per run
<eval-root>/tasks/<task>/prompt.md   the user prompt
"""
import json, os, shutil, subprocess, sys, time, pathlib

MODELS = {
    "opus": ["--model", "anthropic/claude-opus-5-5", "--thinking", "high"],
    "sol": ["--model", "openai-codex/gpt-6.2-sol", "--thinking", "high"],
}


def main():
    root, task, variant, model, rep = pathlib.Path(sys.argv[1]).resolve(), *sys.argv[2:6]
    tdir, vdir = root / "tasks" / task, root / "variants" / variant
    run = root / "runs" / f"{task}__{variant}__{model}__{rep}"
    shutil.rmtree(run, ignore_errors=True)
    run.mkdir(parents=True)
    repo = run / "repo"
    shutil.copytree(tdir / "repo", repo)
    # 課題の repo が .git を持てば、その履歴、設定（hook の path、remote）を保ったまま初期状態を足す
    init = "git init -q" if (repo / ".git").exists() else "git init -q -b main"
    subprocess.run(f"{init} && git add -A && git -c user.name=eval -c user.email=eval@example.invalid "
                   "commit -q --no-verify --allow-empty -m 'chore: 評価用の初期状態の取り込み'", cwd=repo, shell=True, check=True)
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
    (run / "overlay.yml").write_text(json.dumps(overlay, ensure_ascii=False))
    cmd = ["omp", "-p", "--mode", "json", "--no-session", "--config", str(run / "overlay.yml"), *MODELS[model]]
    append = vdir / "append.md"
    if append.exists() and append.read_text().strip():
        cmd += ["--append-system-prompt", str(append)]
    cmd.append((tdir / "prompt.md").read_text().strip())
    t0 = time.time()
    with open(run / "events.jsonl", "w") as out, open(run / "stderr.log", "w") as err:
        try:
            code = subprocess.run(cmd, cwd=repo, stdout=out, stderr=err, timeout=int(os.environ.get("EVAL_TIMEOUT", "1500"))).returncode
        except subprocess.TimeoutExpired:
            code = "timeout"
    meta = {"task": task, "variant": variant, "model": model, "rep": rep, "exit": code, "seconds": round(time.time() - t0, 1)}
    (run / "meta.json").write_text(json.dumps(meta, ensure_ascii=False, indent=1))
    print(run.name, code, meta["seconds"])


if __name__ == "__main__":
    main()
