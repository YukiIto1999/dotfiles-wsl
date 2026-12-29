"""Read one OMP client's structured logs. Never print fields supplied by the logger."""
import json
import os
import re
import stat
import sys
from collections import deque
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import NamedTuple

JST = timezone(timedelta(hours=9))
LOOKBACK = timedelta(minutes=5)
FILE_LIMIT = 8 * 1024 * 1024
LINE_LIMIT = 64 * 1024
SYMPTOM = "No API key"
SNAPSHOT = "ブローカーからの初回取得に失敗（再試行）"


class Event(NamedTuple):
    time: datetime
    session: str
    provider: str
    kind: str


def timestamp(text):
    if not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}[T ][0-9]{2}:[0-9]{2}(?::[0-9]{2}(?:\.[0-9]+)?)?(?:Z|[+-][0-9]{2}:[0-9]{2})?", text):
        raise ValueError
    value = datetime.fromisoformat(text)
    return value.astimezone(JST) if value.tzinfo else value.replace(tzinfo=JST)


def classify(row, when):
    message = row.get("message")
    provider = row.get("provider") or ""
    session = row.get("sessionId") or ""
    if not isinstance(provider, str) or not isinstance(session, str):
        raise ValueError
    if message == "agent turn ended with provider error":
        if not provider or row.get("errorMessage") != f"No API key for provider: {provider}":
            return None
        kind = SYMPTOM
    elif message == "Fatal error":
        error = row.get("err")
        if not isinstance(error, dict) or not isinstance(error.get("message"), str):
            return None
        match = re.match(r"No API key found for ([\w.-]+)\.(?:\n|$)", error["message"])
        if not match:
            return None
        provider, kind = match[1], SYMPTOM
    elif message == "auth-broker initial snapshot failed; retrying":
        kind = SNAPSHOT
    elif message in ("OAuth token refresh failed", "OAuth preflight refresh failed", "Auth credential disabled"):
        disabled = message == "Auth credential disabled"
        error = row.get("disabledCause" if disabled else "error")
        error = error.lower() if isinstance(error, str) else ""
        if "invalid_grant" in error:
            kind = "更新元が拒否（invalid_grant、失効とは限らない）"
        elif disabled:
            kind = "登録の無効化（理由不明）"
        elif "database is locked" in error or "sqlite_busy" in error:
            kind = "更新中の DB ロック"
        elif "credential no longer exists" in error:
            kind = "更新対象の登録なし"
        elif any(code in error for code in ("fetch failed", "econnreset", "econnrefused", "enetunreach", "etimedout", "unable to connect", "network error")):
            kind = "更新中の通信エラー"
        else:
            kind = "更新失敗（未分類）"
    else:
        return None
    return Event(when, session, provider, kind)


def read_log(path, pid, start, end, events):
    def open_log(name, flags):
        return os.open(name, flags | os.O_NOFOLLOW | os.O_NONBLOCK)

    with open(path, "rb", opener=open_log) as log:
        info = os.fstat(log.fileno())
        if not stat.S_ISREG(info.st_mode):
            return False
        complete = info.st_size <= FILE_LIMIT
        if not complete:
            log.seek(-FILE_LIMIT, os.SEEK_END)
        fragment = not complete
        while log.tell() < info.st_size:
            line = log.readline(min(LINE_LIMIT, info.st_size - log.tell()))
            if not line:
                return False
            if fragment or not line.endswith(b"\n"):
                fragment = not line.endswith(b"\n")
                complete = False
                continue
            try:
                row = json.loads(line)
                if (not isinstance(row, dict) or not isinstance(row.get("timestamp"), str)
                        or type(row.get("pid")) is not int or not isinstance(row.get("message"), str)):
                    raise ValueError
                when = timestamp(row["timestamp"])
                if row.get("pid") != pid or not start <= when <= end:
                    continue
                event = classify(row, when)
            except (ValueError, OverflowError, RecursionError):
                complete = False
                continue
            if event:
                if len(events) == events.maxlen:
                    complete = False
                events.append(event)
    return complete


def show(events, start):
    previous = deque()
    found = False
    for event in sorted(events, key=lambda e: e.time):
        if event.kind not in (SYMPTOM, SNAPSHOT):
            previous.append(event)
            continue
        if event.time < start:
            continue
        print(f"{event.time.isoformat(timespec='milliseconds')}  {event.kind}")
        found = True
        if event.kind == SNAPSHOT:
            continue
        while previous and event.time - previous[0].time > LOOKBACK:
            previous.popleft()
        matches = {}
        for prior in previous:
            if prior.provider and prior.provider != event.provider:
                continue
            if prior.session and event.session and prior.session != event.session:
                continue
            scope = "同じ会話・提供元の候補" if prior.session and event.session and prior.provider else "照合不能・別件の可能性"
            matches[scope, prior.kind] = (event.time - prior.time).total_seconds()
        if not matches:
            print("  原因不明：直前の更新失敗を照合できません")
        for (scope, kind), seconds in matches.items():
            print(f"  {seconds:.3f} 秒前  {scope}: {kind}")
    if not found:
        print("対象時間の No API key・ブローカー初回取得失敗を確認できません（原因不明）")
        recent = {e.kind: e.time for e in previous if e.time >= start}
        for kind, when in recent.items():
            print(f"  {when.isoformat(timespec='milliseconds')}  関連不明: {kind}")
    print("別の PID・中継側は未確認。経路と次の操作は docs/operations.md「認証の経路と失敗箇所」を参照")


def main(args, directory):
    try:
        if len(args) not in (1, 2) or not re.fullmatch(r"[1-9][0-9]{0,6}", args[0]):
            raise ValueError
        pid = int(args[0])
        if len(args) == 2:
            at = timestamp(args[1])
            start, end = at - timedelta(minutes=2), at + timedelta(minutes=2)
        else:
            end = datetime.now(JST)
            start = end - timedelta(minutes=15)
        earliest = start - LOOKBACK
    except (ValueError, OverflowError):
        print("usage: dotfiles-doctor auth PID [YYYY-MM-DDTHH:MM[:SS][+09:00]]", file=sys.stderr)
        return 2
    print(f"PID {pid}  {start.isoformat(timespec='seconds')} – {end.isoformat(timespec='seconds')}")
    events = deque(maxlen=512)
    complete = True
    for day in sorted({earliest.date(), end.date()}):
        try:
            if not read_log(directory / f"omp.{day}.{pid}.log", pid, earliest, end, events):
                complete = False
        except OSError:
            complete = False
    show(events, start)
    if not complete:
        print("調査は一部のみ：ログの欠落、読み取り不能、破損、または走査上限", file=sys.stderr)
        return 3
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:], Path.home() / ".omp/logs"))
