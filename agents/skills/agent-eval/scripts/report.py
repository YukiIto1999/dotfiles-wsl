#!/usr/bin/env python3
"""Summarize finished eval runs: usage, tool calls, skill reads, final reply, and the task's own check.

usage: report.py <eval-root> [--force]

<eval-root>/tasks/<task>/check.sh, when present, runs with the run's repo as cwd and the run directory as $1,
and prints one JSON object that is merged into the result as "check".
Writes runs/<run>/result.json and prints one line per run.
"""
import json, re, subprocess, sys, pathlib

from run import drop_git_overrides


def jp_ratio(text):
    body = re.sub(r"```.*?```|`[^`]*`", "", text, flags=re.S)
    letters = re.findall(r"[A-Za-z\u3040-\u30ff\u4e00-\u9fff]", body)
    return round(sum(not c.isascii() for c in letters) / len(letters), 2) if letters else None


def parse(run):
    events = [e for e in map(json.loads, filter(lambda l: l.startswith("{"), open(run / "events.jsonl")))
              if e.get("type") in ("message_end", "eval_turn")]
    msgs = [e["message"] for e in events if e["type"] == "message_end"]
    usage = {"input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0, "cost": 0.0}
    calls, texts, turns, final, models = [], [], 0, "", {}
    for e in events:
        if e["type"] == "eval_turn":
            final = ""  # 最後の発言に応答がない走行では前の発言への応答を最終応答から除外
            continue
        m = e["message"]
        if m.get("role") != "assistant":
            continue
        turns += 1
        models[m.get("model")] = models.get(m.get("model"), 0) + 1
        u = m.get("usage") or {}
        for k in ("input", "output", "cacheRead", "cacheWrite"):
            usage[k] += u.get(k) or 0
        usage["cost"] += (u.get("cost") or {}).get("total") or 0
        text = ""
        for b in m.get("content") or []:
            if b.get("type") == "toolCall":
                calls.append({"name": b.get("name"), "args": b.get("arguments")})
            elif b.get("type") == "text":
                text += b.get("text", "")
        if text.strip():
            texts.append(text.strip())
            final = text.strip()
    usage["cost"] = round(usage["cost"], 3)
    args = [json.dumps(c["args"], ensure_ascii=False) for c in calls]
    return {
        "turns": turns, "models": models, "tool_calls": len(calls), "tools": [c["name"] for c in calls], "usage": usage,
        "skill_reads": [s for a in args for s in re.findall(r"skill://([A-Za-z0-9_.-]+)", a)],
        "subagents": sum(c["name"] == "task" for c in calls), "asks": sum(c["name"] == "ask" for c in calls),
        "ttsr": sum(1 for m in msgs if m.get("customType") == "ttsr-injection"),
        "final": final, "final_jp": jp_ratio(final),
        "long_texts_jp": [jp_ratio(t) for t in texts if len(t) > 300],
    }, calls


def main():
    root = pathlib.Path(sys.argv[1]).resolve()
    force = "--force" in sys.argv
    drop_git_overrides()
    for run in sorted((root / "runs").glob("*__*__*__*")):
        if not (run / "meta.json").exists():
            continue
        out = run / "result.json"
        res = json.loads(out.read_text()) if out.exists() and not force else {}
        # models の無い古い結果の作り直し
        if "models" not in res:
            meta = json.loads((run / "meta.json").read_text())
            summary, calls = parse(run)
            (run / "calls.json").write_text(json.dumps(calls, ensure_ascii=False, indent=1))
            # 判定 script が JSON を出力した後に失敗した場合もその JSON による合格判定は不可
            # 終了 status は別に記録
            check = {"error": "check.sh is missing"}
            script = root / "tasks" / meta["task"] / "check.sh"
            if script.exists():
                p = subprocess.run(["bash", str(script), str(run)], cwd=run / "repo", capture_output=True, text=True, timeout=900)
                try:
                    check = json.loads(p.stdout.strip().splitlines()[-1])
                except (IndexError, json.JSONDecodeError):
                    check = {"error": (p.stdout + p.stderr)[-500:]}
                if p.returncode != 0:
                    check = {"error": f"check.sh exited {p.returncode}", "partial": check, "stderr": p.stderr[-500:]}
            res = {**meta, **summary, "check": check}
            out.write_text(json.dumps(res, ensure_ascii=False, indent=1))
        u = res["usage"]
        print(f'{res["task"]:14} {res["variant"]:5} {res["model"]:5} {res["rep"]} exit={res["exit"]} {res["seconds"]:>6}s '
              f'turns={res["turns"]:>3} calls={res["tool_calls"]:>3} cost={u["cost"]:>6} ttsr={res["ttsr"]} '
              f'models={res["models"]} skills={sorted(set(res["skill_reads"]))} jp={res["final_jp"]} check={json.dumps(res["check"], ensure_ascii=False)[:200]}')


if __name__ == "__main__":
    main()
