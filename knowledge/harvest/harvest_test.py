import io
import json
import os
import resource
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from contextlib import contextmanager, redirect_stderr, redirect_stdout
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest import mock

PACKAGE = Path(sys.argv.pop(1)).resolve()
JOURNAL = Path(sys.argv.pop(1)).resolve()
MEMORY_BINARY = Path(sys.argv.pop(1)).resolve()
sys.path[:0] = [str(PACKAGE), str(JOURNAL)]
import harvest
import journal

NOW = datetime(2026, 9, 30, 7, 0, tzinfo=timezone.utc)
SESSION = "01a0caa2-0000-7000-8000-000000000001"
SECOND_SESSION = "02b0cbb3-0000-7000-8000-000000000002"
CORRECTION = "検証は focused check を先に通してから全体の check を回す。"
CHATTER = "いまどこまで進みましたか"
EXISTING = "作業報告は日本語で書く。"
PENDING_CORRECTION = "保留中の確認が済むまで変更を公開しない。"
CANCEL_CORRECTION = "取消の確認を挟んでから次の変更へ進む。"
SECOND_CORRECTION = "別の project でも focused check を先に通す。"
# 将来の別 session で同じ判断を迫られる場面を書けない発言
# その場での禁止と許可・状況によって変わる優先度と締切
# 個人名・正本に入れるよう求めた規律・製品仕様
NEGATIVES = [
    "モデルの切り替えは許可しない。現行のモデルのまま続けてください。",
    "git 履歴は全面的に直してよい",
    "山田さんから指摘された内容とその周辺を優先して対応する",
    "金曜までにこれを終わらせることを優先してください",
    "体言止めが望ましいので、標準に入れてください",
    "注文一覧は締め日の降順で表示する",
]
SITUATION = "別の変更を検証する順番を決めるとき"
SECRET = "apikey_" + "SYNTHETIC0123456789abcdef"
CLIP_LEAK_MARKER = "clip-leak-marker"
CLIP_LEAK = f"{CLIP_LEAK_MARKER} " + "前置きの文。" * journal.MESSAGE_CHARS + SECRET
KNOWN_LEAK_MARKER = "known-leak-marker"
KNOWN_LEAK = f"{KNOWN_LEAK_MARKER} password: synthetic-value"
ADJACENT_LEAK_MARKER = "adjacent-leak-marker"
ADJACENT_LEAK = f"{ADJACENT_LEAK_MARKER} 値は{SECRET}です"


def stamp(value: str) -> str:
    return value + "Z"


def user(entry_id: str, at: str, text: str, attribution: str = "user") -> dict:
    return {
        "type": "message",
        "id": entry_id,
        "timestamp": stamp(at),
        "message": {"role": "user", "content": [{"type": "text", "text": text}], "attribution": attribution},
    }


def assistant(entry_id: str, at: str, text: str) -> dict:
    return {
        "type": "message",
        "id": entry_id,
        "timestamp": stamp(at),
        "message": {"role": "assistant", "content": [{"type": "text", "text": text}], "stopReason": "stop"},
    }


LEAKS = [
    user("l0000001", "2026-09-29T10:20:00", CLIP_LEAK),
    user("l0000002", "2026-09-29T10:21:00", KNOWN_LEAK),
]


# 一つの session に並べた発言と記憶
# 利用者の訂正・進捗の問い合わせ・注入された記憶
# 既存の記憶と同じ発言・将来の場面を書けない発言
ENTRIES = [
    user("u0000001", "2026-09-29T10:00:00", CORRECTION),
    assistant("a0000001", "2026-09-29T10:01:00", "応答の本文"),
    {
        "type": "message",
        "id": "t0000001",
        "timestamp": stamp("2026-09-29T10:02:00"),
        "message": {"role": "toolResult", "toolName": "read", "content": [{"type": "text", "text": "ツール結果の本文"}]},
    },
    user("u0000002", "2026-09-29T10:03:00", CHATTER),
    {
        "type": "custom_message",
        "id": "c0000001",
        "timestamp": stamp("2026-09-29T10:04:00"),
        "customType": "project-memory-context",
        "content": "<project_memory>\ncontext-memory-marker\n</project_memory>",
        "attribution": "agent",
    },
    user("u0000003", "2026-09-29T10:05:00", "<project_memory>\n{\"claim\": \"injected-memory-marker\"}\n</project_memory>"),
    user("u0000004", "2026-09-29T10:06:00", EXISTING),
    *(user(f"n{index:07d}", f"2026-09-29T10:{10 + index:02d}:00", text) for index, text in enumerate(NEGATIVES)),
    *LEAKS,
]

# 発言をすべて候補にする model の代わり
# 将来の場面を記すのは訂正と既存の記憶と同じ発言
# それ以外の発言では将来の場面は空欄
# FAKE_OMP_BROKEN は最初の応答から順に差し替える結果の一覧
# null が表すのは結果を返さずに終了した model
FAKE_OMP = f"""\
import json, os, re, sys
material = sys.stdin.read()
with open(os.environ["FAKE_OMP_LOG"], "a", encoding="utf-8") as log:
    log.write(material + "\\n---\\n")
if os.environ.get("FAKE_OMP_FAIL"):
    sys.exit("model unavailable")
with open(os.environ["FAKE_OMP_LOG"], encoding="utf-8") as log:
    asked = log.read().count("\\n---\\n")
broken = json.loads(os.environ.get("FAKE_OMP_BROKEN", "[]"))
situations = {{
    {CORRECTION!r}: {SITUATION!r},
    {EXISTING!r}: "作業報告を書くとき",
    {PENDING_CORRECTION!r}: "変更の公開を判断するとき",
    {CANCEL_CORRECTION!r}: "次の変更へ進む前に確認するとき",
    {SECOND_CORRECTION!r}: "別の project で検証の順番を決めるとき",
}}
candidates = [
    {{"ref": ref, "kind": "correction", "situation": situations.get(text, ""), "content": text}}
    for ref, text in re.findall(r"^\\[(m\\d+)\\] (.*)$", material, re.MULTILINE)
]
result = broken[asked - 1] if asked <= len(broken) else {{"candidates": candidates}}
if result is None:
    print("the run ended without a yield", file=sys.stderr)
    sys.exit(4)
print(json.dumps(result, ensure_ascii=False))
"""

FAKE_MEMORY = """\
import hashlib, json, os, signal, subprocess, sys, time
from pathlib import Path
command = sys.argv[1]
raw = sys.stdin.read()
request = json.loads(raw or "null")
with open(os.environ["FAKE_MEMORY_LOG"], "a", encoding="utf-8") as log:
    log.write(json.dumps({"command": command, "argv": sys.argv[2:], "request": request}, ensure_ascii=False) + "\\n")
def fail(code):
    print(f"project-memory: {code}: fixture failure", file=sys.stderr)
    sys.exit(1)
store_path = Path(os.environ["FAKE_MEMORY_STORE"])
def load():
    if store_path.exists():
        return json.loads(store_path.read_text(encoding="utf-8"))
    return {"operations": {}, "documents": {}}
if command == "project":
    if not Path(sys.argv[2]).is_dir():
        fail("invalid_input")
    print(json.dumps({"bank_id": "project-" + hashlib.sha1(sys.argv[2].encode()).hexdigest()[:8]}))
elif command == "curated":
    memories = json.loads(Path(os.environ["FAKE_MEMORY_CURATED"]).read_text(encoding="utf-8"))
    print(json.dumps({"scope": "project", "bank_id": "project-fixture", "memories": memories}, ensure_ascii=False))
elif command == "validate":
    count = len(request["texts"])
    broken = {
        "short": {"allowed": [True] * (count - 1)},
        "long": {"allowed": [True] * (count + 1)},
        "numbers": {"allowed": [1] * count},
        "missing": {},
    }
    mode = os.environ.get("FAKE_VALIDATE", "")
    if mode == "fail":
        fail("unavailable")
    elif mode == "not-json":
        print("allowed")
    elif mode in broken:
        print(json.dumps(broken[mode]))
    else:
        environment = {key: value for key, value in os.environ.items() if key != "PROJECT_MEMORY_URL"}
        result = subprocess.run([os.environ["MEMORY_BINARY"], "validate"], input=raw, capture_output=True, text=True, env=environment)
        sys.stdout.write(result.stdout)
        sys.stderr.write(result.stderr)
        sys.exit(result.returncode)
elif command == "save":
    if os.environ.get("FAKE_SAVE_FAIL"):
        fail(os.environ["FAKE_SAVE_FAIL"])
    if os.environ.get("FAKE_CANCEL") and "取消" in request["content"]:
        os.kill(os.getppid(), signal.SIGTERM)
        time.sleep(30)
    digest = hashlib.sha256((request["source"] + "\\n" + request["content"]).encode()).hexdigest()[:16]
    receipt = {"scope": "project", "operation_id": "operation-" + digest, "document_id": request["kind"] + "/" + digest}
    done = not os.environ.get("FAKE_SAVE_PENDING") and "保留" not in request["content"]
    store = load()
    document = {"content": request["content"], "source": request["source"]}
    store["operations"][receipt["operation_id"]] = {"state": "completed" if done else "pending", "document_id": receipt["document_id"], "document": document}
    if done:
        store["documents"][receipt["document_id"]] = document
    store_path.write_text(json.dumps(store, ensure_ascii=False), encoding="utf-8")
    print(json.dumps({"state": "saved" if done else "pending", **receipt}))
elif command == "status":
    if os.environ.get("FAKE_STATUS_FAIL"):
        fail(os.environ["FAKE_STATUS_FAIL"])
    store = load()
    operation = store["operations"].get(request["operation_id"])
    if operation is None:
        fail("not_found")
    saved = operation["state"] == "completed" and request["document_id"] in store["documents"]
    print(json.dumps({"state": "saved" if saved else "pending", **request}))
else:
    fail("invalid_input")
"""


SIZE_LIMIT = 16


@contextmanager
def file_size_limit(limit: int):
    soft, hard = resource.getrlimit(resource.RLIMIT_FSIZE)
    resource.setrlimit(resource.RLIMIT_FSIZE, (limit, hard))
    try:
        yield
    finally:
        resource.setrlimit(resource.RLIMIT_FSIZE, (soft, hard))


PUBLISHER = """\
import os, sys, time
from pathlib import Path
sys.path[:0] = sys.argv[1:3]
target, ready, release = (Path(argument) for argument in sys.argv[3:6])
import harvest
replace = os.replace
def held(source, destination):
    ready.write_text(source, encoding="utf-8")
    while not release.exists():
        time.sleep(0.01)
    replace(source, destination)
os.replace = held
harvest.store_state(target, {"since": "2026-09-30T00:00:00+00:00", "pending": []})
"""


class HarvestTest(unittest.TestCase):
    def setUp(self):
        workspace = tempfile.TemporaryDirectory(prefix="memory-harvest-test-")
        self.addCleanup(workspace.cleanup)
        self.workspace = Path(workspace.name)
        self.project = self.workspace / "projects" / "sample"
        self.project.mkdir(parents=True)
        self.other_project = self.workspace / "projects" / "other"
        self.other_project.mkdir(parents=True)
        self.sessions = self.workspace / "sessions"
        directory = self.sessions / "-projects-sample"
        directory.mkdir(parents=True)
        self.session_file = directory / f"2026-09-29T10-00-00-000Z_{SESSION}.jsonl"
        self.write_session(ENTRIES)
        # 親 session の隣の directory に置かれるのは利用者の発言ではなく subagent の記録
        nested = directory / self.session_file.stem
        nested.mkdir()
        (nested / "Scout.jsonl").write_text(
            json.dumps({"type": "session", "version": 3, "id": "Scout", "timestamp": ENTRIES[0]["timestamp"], "cwd": str(self.project)}) + "\n"
            + json.dumps(user("s0000001", "2026-09-29T10:07:00", "subagent-instruction-marker", attribution="agent"), ensure_ascii=False) + "\n",
            encoding="utf-8",
        )

        self.curated = self.workspace / "curated.json"
        self.curated.write_text(json.dumps([
            {"document_id": "preference/existing", "kind": "preference", "source": "user-confirmed:fixture", "content": EXISTING},
        ], ensure_ascii=False), encoding="utf-8")
        self.omp_log = self.workspace / "omp.log"
        self.memory_log = self.workspace / "memory.log"
        self.backend_store = self.workspace / "backend.json"
        self.omp = self.script("omp", FAKE_OMP)
        self.memory = self.script("dotfiles-memory", FAKE_MEMORY)
        self.state = self.workspace / "state" / "memory-harvest.json"
        self.environment({
            "FAKE_OMP_LOG": str(self.omp_log),
            "FAKE_MEMORY_LOG": str(self.memory_log),
            "FAKE_MEMORY_CURATED": str(self.curated),
            "FAKE_MEMORY_STORE": str(self.backend_store),
            "MEMORY_BINARY": str(MEMORY_BINARY),
        })
        wait = mock.patch.object(journal, "MEMORY_RETRY_SECONDS", 0)
        wait.start()
        self.addCleanup(wait.stop)

    def environment(self, values: dict) -> None:
        for key, value in values.items():
            previous = os.environ.get(key)
            os.environ[key] = value
            self.addCleanup(self.restore, key, previous)

    @staticmethod
    def restore(key: str, previous: str | None) -> None:
        if previous is None:
            os.environ.pop(key, None)
        else:
            os.environ[key] = previous

    def script(self, name: str, body: str) -> Path:
        path = self.workspace / name
        path.write_text(f"#!{sys.executable}\n{body}", encoding="utf-8")
        path.chmod(0o755)
        return path

    def write_session(self, entries: list[dict], cwd: Path | None = None) -> None:
        lines = [
            {"type": "title", "v": 1, "title": "訂正を受けた作業", "source": "auto"},
            {"type": "session", "version": 3, "id": SESSION, "timestamp": entries[0]["timestamp"], "cwd": str(cwd or self.project)},
            *entries,
        ]
        self.session_file.write_text("".join(json.dumps(line, ensure_ascii=False) + "\n" for line in lines), encoding="utf-8")
        # 実時刻に依らず最後の entry に合わせた file の更新時刻
        last = datetime.fromisoformat(entries[-1]["timestamp"].replace("Z", "+00:00")).timestamp()
        os.utime(self.session_file, (last, last))

    def write_second_session(self, entries: list[dict]) -> None:
        directory = self.sessions / "-projects-other"
        directory.mkdir(exist_ok=True)
        self.second_file = directory / f"2026-09-29T11-00-00-000Z_{SECOND_SESSION}.jsonl"
        lines = [
            {"type": "title", "v": 1, "title": "別 project の作業", "source": "auto"},
            {"type": "session", "version": 3, "id": SECOND_SESSION, "timestamp": entries[0]["timestamp"], "cwd": str(self.other_project)},
            *entries,
        ]
        self.second_file.write_text("".join(json.dumps(line, ensure_ascii=False) + "\n" for line in lines), encoding="utf-8")
        last = datetime.fromisoformat(entries[-1]["timestamp"].replace("Z", "+00:00")).timestamp()
        os.utime(self.second_file, (last, last))

    def run_harvest(self, now: datetime = NOW, status: int = 0) -> str:
        output = io.StringIO()
        self.errors = io.StringIO()
        with redirect_stdout(output), redirect_stderr(self.errors):
            result = harvest.main([
                "--sessions-root", str(self.sessions),
                "--state-file", str(self.state),
                "--lookback-days", "7",
                "--memory", str(self.memory),
                "--omp", str(self.omp),
                "--model", "fake/model",
                "--thinking", "low",
            ], now=now)
        self.assertEqual(result, status, output.getvalue() + self.errors.getvalue())
        return output.getvalue()

    def memory_argv(self) -> str:
        rows = [json.loads(line) for line in self.memory_log.read_text(encoding="utf-8").splitlines()]
        return "\n".join(argument for row in rows for argument in row["argv"])

    def calls(self, command: str) -> list[dict]:
        if not self.memory_log.exists():
            return []
        rows = [json.loads(line) for line in self.memory_log.read_text(encoding="utf-8").splitlines()]
        return [row["request"] for row in rows if row["command"] == command]

    def cursor(self) -> str | None:
        return json.loads(self.state.read_text(encoding="utf-8"))["since"] if self.state.exists() else None

    def receipts(self) -> list[dict]:
        return json.loads(self.state.read_text(encoding="utf-8"))["pending"] if self.state.exists() else []

    def locator(self, entry_id: str) -> str:
        return f"{self.session_file}#{entry_id}"

    def second_locator(self, entry_id: str) -> str:
        return f"{self.second_file}#{entry_id}"

    def backend(self) -> dict:
        if not self.backend_store.exists():
            return {"operations": {}, "documents": {}}
        return json.loads(self.backend_store.read_text(encoding="utf-8"))

    def backend_sources(self) -> set[str]:
        return {document["source"] for document in self.backend()["documents"].values()}

    def backend_complete(self, persist_documents: bool = True) -> None:
        """backend による保留中の保存の確定
        document を書く前に operation だけが完了した状態も作成可能
        """
        store = self.backend()
        for operation in store["operations"].values():
            if operation["state"] == "pending":
                operation["state"] = "completed"
        self.backend_store.write_text(json.dumps(store, ensure_ascii=False), encoding="utf-8")
        if persist_documents:
            self.backend_persist_documents()

    def backend_persist_documents(self) -> None:
        store = self.backend()
        for operation in store["operations"].values():
            if operation["state"] == "completed":
                store["documents"][operation["document_id"]] = operation["document"]
        self.backend_store.write_text(json.dumps(store, ensure_ascii=False), encoding="utf-8")

    def test_only_a_new_user_correction_is_saved_with_its_locator(self):
        output = self.run_harvest()

        # 将来の場面は判定にだけ使用
        # 保存する本文からは除外
        self.assertEqual(self.calls("save"), [{
            "cwd": str(self.project),
            "content": CORRECTION,
            "source": self.locator("u0000001"),
            "scope": "project",
            "kind": "correction",
        }])
        self.assertIn(f"saved: {self.locator('u0000001')}", output)
        dropped = [self.locator("u0000002"), *(self.locator(f"n{index:07d}") for index in range(len(NEGATIVES)))]
        for source in dropped:
            self.assertIn(f"no-situation: {source}", output)
        material = self.omp_log.read_text(encoding="utf-8")
        for included in (CORRECTION, CHATTER, EXISTING, f"project: {self.project}"):
            self.assertIn(included, material)
        for excluded in ("応答の本文", "ツール結果の本文", "context-memory-marker", "injected-memory-marker", "subagent-instruction-marker"):
            self.assertNotIn(excluded, material)
        self.assertEqual(self.cursor(), NOW.isoformat())

    def test_a_session_of_a_removed_worktree_is_harvested_into_the_repository_it_recorded(self):
        entry = {
            "type": "custom",
            "id": "r0000001",
            "timestamp": stamp("2026-09-29T09:59:59"),
            "customType": "project-memory-repository",
            "data": {"repository": str(self.project)},
        }
        self.write_session([entry, *ENTRIES], cwd=self.workspace / "removed-worktree")

        self.run_harvest()

        self.assertEqual(
            [(save["cwd"], save["source"]) for save in self.calls("save")], [(str(self.project), self.locator("u0000001"))]
        )
        self.assertIn(f"project: {self.project}\n", self.omp_log.read_text(encoding="utf-8"))

    def test_a_message_with_a_credential_never_reaches_the_model_even_beyond_the_clip_limit(self):
        output = self.run_harvest()

        for source in (self.locator("l0000001"), self.locator("l0000002")):
            self.assertIn(f"excluded: {source}: privacy", output)
        material = self.omp_log.read_text(encoding="utf-8")
        self.assertIn(CORRECTION, material)
        everything = "\n".join([material, output, self.errors.getvalue(), self.memory_argv()])
        for leaked in (CLIP_LEAK_MARKER, KNOWN_LEAK_MARKER, SECRET, "synthetic-value"):
            self.assertNotIn(leaked, everything)
        self.assertEqual([save["source"] for save in self.calls("save")], [self.locator("u0000001")])

    def test_a_key_beside_japanese_text_is_excluded_while_a_safe_message_is_kept(self):
        self.write_session([ENTRIES[0], user("l0000003", "2026-09-29T10:22:00", ADJACENT_LEAK)])

        output = self.run_harvest()

        self.assertIn(f"excluded: {self.locator('l0000003')}: privacy", output)
        material = self.omp_log.read_text(encoding="utf-8")
        self.assertIn(CORRECTION, material)
        everything = "\n".join([material, output, self.errors.getvalue(), self.memory_argv()])
        for leaked in (ADJACENT_LEAK_MARKER, SECRET):
            self.assertNotIn(leaked, everything)
        self.assertEqual([save["source"] for save in self.calls("save")], [self.locator("u0000001")])

    def test_nothing_reaches_the_model_or_memory_when_every_message_is_unsafe(self):
        self.write_session(LEAKS)

        output = self.run_harvest()

        self.assertFalse(self.omp_log.exists())
        self.assertEqual(self.calls("save"), [])
        self.assertEqual(len(self.calls("validate")), 1)
        self.assertEqual(self.cursor(), NOW.isoformat())
        self.assertNotIn(SECRET, output + self.errors.getvalue() + self.memory_argv())

    def test_a_validator_answer_that_cannot_be_trusted_stops_the_project_before_the_model(self):
        for mode in ("short", "long", "numbers", "missing", "not-json", "fail"):
            with self.subTest(mode=mode):
                self.environment({"FAKE_VALIDATE": mode})
                self.run_harvest(status=1)
                self.assertIn("validate", self.errors.getvalue())
                self.assertNotIn(SECRET, self.errors.getvalue())
                self.assertFalse(self.omp_log.exists())
                self.assertEqual(self.calls("save"), [])
                self.assertNotEqual(self.cursor(), NOW.isoformat())

    def test_saved_memories_that_look_sensitive_are_not_given_to_the_model(self):
        memories = json.loads(self.curated.read_text(encoding="utf-8"))
        memories += [
            {"document_id": "preference/leaky", "kind": "preference", "source": "user-confirmed:leaky", "content": f"leaky-content-marker {SECRET}"},
            {"document_id": "preference/odd", "kind": f"odd-kind-marker {SECRET}", "source": "user-confirmed:odd", "content": "odd-content-marker"},
        ]
        self.curated.write_text(json.dumps(memories, ensure_ascii=False), encoding="utf-8")

        output = self.run_harvest()

        material = self.omp_log.read_text(encoding="utf-8")
        self.assertIn(EXISTING, material)
        for withheld in ("leaky-content-marker", "odd-kind-marker", "odd-content-marker", SECRET):
            self.assertNotIn(withheld, material)
        self.assertIn("excluded: 2 saved memories: privacy", output)
        self.assertNotIn(SECRET, output + self.errors.getvalue())

    def test_a_project_path_that_looks_sensitive_is_not_given_to_the_model(self):
        leaky = self.workspace / "projects" / SECRET
        leaky.mkdir()
        self.write_session(ENTRIES, cwd=leaky)

        self.run_harvest()

        material = self.omp_log.read_text(encoding="utf-8")
        self.assertIn(CORRECTION, material)
        self.assertNotIn(SECRET, material)
        self.assertNotIn("project:", material)

    def test_the_cursor_advances_only_after_a_successful_run(self):
        self.environment({"FAKE_OMP_FAIL": "1"})
        self.run_harvest(status=1)
        self.assertNotEqual(self.cursor(), NOW.isoformat())
        self.assertEqual(self.calls("save"), [])

        del os.environ["FAKE_OMP_FAIL"]
        self.environment({"FAKE_SAVE_FAIL": "backend_error"})
        self.run_harvest(status=1)
        self.assertNotEqual(self.cursor(), NOW.isoformat())

        del os.environ["FAKE_SAVE_FAIL"]
        self.run_harvest()
        self.assertEqual(self.cursor(), NOW.isoformat())
        self.assertEqual([save["source"] for save in self.calls("save")], [self.locator("u0000001")] * 2)

    def test_an_unreadable_answer_is_asked_again_with_the_same_material(self):
        candidate = {"ref": "m1", "kind": "correction", "situation": SITUATION, "content": CORRECTION}
        unreadable = {
            "結果のない応答": (None, "ended without a yield"),
            "candidates を持たない結果": ([candidate], "exactly the array candidates"),
            "object でない候補": ({"candidates": ["m1"]}, "a candidate that is not an object"),
            "渡していない参照": ({"candidates": [{**candidate, "ref": "m99"}]}, "ref='m99'"),
            "参照の配列": ({"candidates": [{**candidate, "ref": ["m1"]}]}, "ref=['m1']"),
            "無い種類": ({"candidates": [{**candidate, "kind": "rule"}]}, "kind='rule'"),
        }
        for name, (result, reason) in unreadable.items():
            with self.subTest(name):
                for path in (self.omp_log, self.memory_log, self.state, self.backend_store):
                    path.unlink(missing_ok=True)
                self.environment({"FAKE_OMP_BROKEN": json.dumps([result, result])})
                self.run_harvest()

                self.assertEqual([save["source"] for save in self.calls("save")], [self.locator("u0000001")])
                self.assertEqual(self.cursor(), NOW.isoformat())
                asked = self.omp_log.read_text(encoding="utf-8").split("\n---\n")[:-1]
                self.assertEqual(asked, asked[:1] * 3)
                first, second = self.errors.getvalue().splitlines()
                for reported in (str(self.project), "prompt.md (part 1/1)", "attempt 1 of 3", reason):
                    self.assertIn(reported, first)
                self.assertIn("attempt 2 of 3", second)

    def test_a_project_whose_answers_stay_unreadable_fails_and_is_read_again_by_the_next_run(self):
        self.environment({"FAKE_OMP_BROKEN": json.dumps([None, None, None])})
        self.run_harvest(status=1)
        self.assertIn(
            f"{self.project}: prompt.md (part 1/1): no readable model output in 3 attempts", self.errors.getvalue()
        )
        self.assertNotEqual(self.cursor(), NOW.isoformat())
        self.assertEqual(self.calls("save"), [])

        self.run_harvest()
        self.assertEqual([save["source"] for save in self.calls("save")], [self.locator("u0000001")])
        self.assertEqual(self.cursor(), NOW.isoformat())

    def test_pending_is_not_reported_saved_until_status_confirms_it(self):
        self.environment({"FAKE_SAVE_PENDING": "1"})
        first = self.run_harvest()
        self.assertIn(f"pending: {self.locator('u0000001')}", first)
        self.assertNotIn("saved:", first)
        self.assertEqual(self.cursor(), NOW.isoformat())

        still = self.run_harvest(now=NOW + timedelta(hours=1))
        self.assertNotIn("saved:", still)

        self.backend_complete()
        confirmed = self.run_harvest(now=NOW + timedelta(days=1))
        self.assertIn(f"saved: {self.locator('u0000001')}", confirmed)
        self.assertEqual(len(self.calls("save")), 1)
        self.assertEqual(self.receipts(), [])

    def test_exit_zero_and_the_cursor_do_not_mean_saved_only_the_backend_does(self):
        self.write_session([
            user("p0000001", "2026-09-29T10:00:00", PENDING_CORRECTION),
            user("u0000001", "2026-09-29T10:01:00", CORRECTION),
        ])
        self.write_second_session([user("o0000001", "2026-09-29T11:00:00", SECOND_CORRECTION)])

        output = self.run_harvest()

        self.assertEqual(self.cursor(), NOW.isoformat())
        self.assertIn("summary: extraction=succeeded backend-saved=2 backend-unconfirmed=1", output)
        self.assertEqual(self.backend_sources(), {self.locator("u0000001"), self.second_locator("o0000001")})
        self.assertEqual([receipt["source"] for receipt in self.receipts()], [self.locator("p0000001")])
        self.assertIn(f"pending: {self.locator('p0000001')}", output)
        self.assertNotIn(f"saved: {self.locator('p0000001')}", output)

        self.backend_complete()
        later = self.run_harvest(now=NOW + timedelta(days=1))

        self.assertIn(f"saved: {self.locator('p0000001')}", later)
        self.assertIn("summary: extraction=succeeded backend-saved=1 backend-unconfirmed=0", later)
        self.assertEqual(
            self.backend_sources(),
            {self.locator("p0000001"), self.locator("u0000001"), self.second_locator("o0000001")},
        )
        self.assertEqual(self.receipts(), [])
        self.assertEqual(len(self.calls("save")), 3)

    def test_a_completed_operation_without_its_document_is_not_saved(self):
        self.write_session([user("p0000001", "2026-09-29T10:00:00", PENDING_CORRECTION)])
        self.run_harvest()

        self.backend_complete(persist_documents=False)
        waiting = self.run_harvest(now=NOW + timedelta(hours=1))

        self.assertIn(f"pending: {self.locator('p0000001')}", waiting)
        self.assertNotIn("saved:", waiting)
        self.assertEqual(len(self.receipts()), 1)

        self.backend_persist_documents()
        confirmed = self.run_harvest(now=NOW + timedelta(hours=2))

        self.assertIn(f"saved: {self.locator('p0000001')}", confirmed)
        self.assertEqual(self.receipts(), [])

    def test_a_status_check_that_cannot_answer_keeps_the_receipt_and_fails_the_run(self):
        self.write_session([user("p0000001", "2026-09-29T10:00:00", PENDING_CORRECTION)])
        self.run_harvest()

        self.environment({"FAKE_STATUS_FAIL": "unavailable"})
        unanswered = self.run_harvest(now=NOW + timedelta(hours=1), status=1)

        self.assertNotIn("saved:", unanswered)
        self.assertEqual([receipt["source"] for receipt in self.receipts()], [self.locator("p0000001")])

        del os.environ["FAKE_STATUS_FAIL"]
        self.backend_complete()
        confirmed = self.run_harvest(now=NOW + timedelta(hours=2))

        self.assertIn(f"saved: {self.locator('p0000001')}", confirmed)
        self.assertEqual(len(self.calls("save")), 1)

    def test_a_cancelled_run_keeps_the_receipt_it_holds_and_the_next_run_does_not_resend_it(self):
        self.write_session([
            user("p0000001", "2026-09-29T10:00:00", PENDING_CORRECTION),
            user("c0000001", "2026-09-29T10:01:00", CANCEL_CORRECTION),
        ])
        previous = signal.signal(signal.SIGTERM, lambda *_: sys.exit(128 + signal.SIGTERM))
        self.addCleanup(signal.signal, signal.SIGTERM, previous)
        self.environment({"FAKE_CANCEL": "1"})

        with self.assertRaises(SystemExit):
            self.run_harvest()

        self.assertNotEqual(self.cursor(), NOW.isoformat())
        self.assertEqual([receipt["source"] for receipt in self.receipts()], [self.locator("p0000001")])
        self.assertEqual(self.backend_sources(), set())

        del os.environ["FAKE_CANCEL"]
        self.run_harvest()

        sources = [save["source"] for save in self.calls("save")]
        self.assertEqual(sources.count(self.locator("p0000001")), 1)
        self.assertEqual(sources.count(self.locator("c0000001")), 2)
        self.assertEqual(self.backend_sources(), {self.locator("c0000001")})
        self.assertEqual([receipt["source"] for receipt in self.receipts()], [self.locator("p0000001")])
        self.assertEqual(self.cursor(), NOW.isoformat())

    def test_entries_whose_memory_is_already_saved_are_not_sent_again(self):
        memories = json.loads(self.curated.read_text(encoding="utf-8"))
        memories.append({"document_id": "correction/saved", "kind": "correction", "source": self.locator("u0000001"), "content": "言い換えた訂正"})
        self.curated.write_text(json.dumps(memories, ensure_ascii=False), encoding="utf-8")

        self.run_harvest()
        self.assertNotIn(CORRECTION, self.omp_log.read_text(encoding="utf-8"))
        self.assertEqual(self.calls("save"), [])

    def test_a_privacy_rejection_does_not_block_the_cursor(self):
        self.environment({"FAKE_SAVE_FAIL": "privacy"})
        output = self.run_harvest()
        self.assertIn(f"rejected: {self.locator('u0000001')}", output)
        self.assertEqual(self.cursor(), NOW.isoformat())

    def previous_state(self) -> bytes:
        """未確認の receipt を持つ state の配置とその bytes の返却"""
        self.environment({"FAKE_SAVE_PENDING": "1"})
        self.run_harvest()
        del os.environ["FAKE_SAVE_PENDING"]
        return self.state.read_bytes()

    def names(self) -> list[str]:
        return sorted(path.name for path in self.state.parent.iterdir())

    @staticmethod
    def reap(process: subprocess.Popen) -> None:
        if process.poll() is None:
            process.kill()
        process.wait()

    @staticmethod
    def wait_for(path: Path, process: subprocess.Popen) -> str:
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline:
            if path.exists() and path.stat().st_size > 0:
                return path.read_text(encoding="utf-8")
            if process.poll() is not None:
                raise AssertionError(f"the publisher exited with {process.returncode} before writing {path}")
            time.sleep(0.01)
        raise AssertionError(f"{path} was not written")

    @staticmethod
    def constrained_publication():
        publish = harvest.atomic_write

        def limited(path, document):
            with file_size_limit(SIZE_LIMIT):
                publish(path, document)

        return mock.patch.object(harvest, "atomic_write", limited)

    def test_a_state_write_that_fails_keeps_the_previous_state_and_leaves_no_temporary(self):
        previous = self.previous_state()
        for name in ("tmpkeep", "other.json"):
            (self.state.parent / name).write_text("neighbor\n", encoding="utf-8")
        listing = self.names()

        with self.constrained_publication():
            self.run_harvest(now=NOW + timedelta(hours=1), status=1)

        self.assertIn("could not be written", self.errors.getvalue())
        self.assertEqual(self.state.read_bytes(), previous)
        self.assertEqual(self.names(), listing)

        self.backend_complete()
        confirmed = self.run_harvest(now=NOW + timedelta(hours=2))

        self.assertIn(f"saved: {self.locator('u0000001')}", confirmed)
        self.assertEqual(self.receipts(), [])
        self.assertEqual(self.names(), listing)
        self.assertEqual((self.state.parent / "tmpkeep").read_text(encoding="utf-8"), "neighbor\n")

    def test_a_first_state_write_that_fails_leaves_no_state_and_no_temporary(self):
        self.state.parent.mkdir()
        (self.state.parent / "tmpkeep").write_text("neighbor\n", encoding="utf-8")

        with self.constrained_publication():
            self.run_harvest(status=1)

        self.assertFalse(self.state.exists())
        self.assertEqual(self.names(), ["tmpkeep"])
        self.assertEqual(self.calls("save"), [])

        self.run_harvest()

        self.assertEqual(self.cursor(), NOW.isoformat())
        self.assertEqual(self.names(), ["memory-harvest.json", "tmpkeep"])

    def test_an_interrupted_state_write_keeps_the_previous_state_and_leaves_no_temporary(self):
        previous = self.previous_state()
        listing = self.names()
        handler = signal.signal(signal.SIGTERM, lambda *_: sys.exit(128 + signal.SIGTERM))
        self.addCleanup(signal.signal, signal.SIGTERM, handler)
        temporary_existed = []

        def interrupt(source, _destination):
            temporary_existed.append(Path(source).exists())
            signal.raise_signal(signal.SIGTERM)

        with mock.patch.object(os, "replace", interrupt), self.assertRaises(SystemExit) as raised:
            self.run_harvest(now=NOW + timedelta(hours=1))

        self.assertEqual(temporary_existed, [True])
        self.assertEqual(raised.exception.code, 128 + signal.SIGTERM)
        self.assertEqual(self.state.read_bytes(), previous)
        self.assertEqual(self.names(), listing)

        self.backend_complete()
        confirmed = self.run_harvest(now=NOW + timedelta(hours=2))

        self.assertIn(f"saved: {self.locator('u0000001')}", confirmed)
        self.assertEqual(self.receipts(), [])
        self.assertEqual(self.names(), listing)

    def test_a_killed_state_publication_leaves_its_temporary_and_the_next_run_removes_only_that(self):
        previous = self.previous_state()
        lookalike = self.state.parent / ".memory-harvest.json.abcdefgh.tmp"
        legacy = self.state.parent / "tmpkeep"
        for path, mode in ((lookalike, 0o644), (legacy, 0o600)):
            path.write_text("neighbor\n", encoding="utf-8")
            path.chmod(mode)
        ready, release = self.workspace / "ready", self.workspace / "release"
        publisher = subprocess.Popen(
            [sys.executable, "-c", PUBLISHER, str(PACKAGE), str(JOURNAL), str(self.state), str(ready), str(release)]
        )
        self.addCleanup(self.reap, publisher)
        temporary = Path(self.wait_for(ready, publisher))

        publisher.kill()
        publisher.wait()

        self.assertTrue(temporary.is_file())
        self.assertEqual(self.state.read_bytes(), previous)
        leftover = self.names()

        self.backend_complete()
        confirmed = self.run_harvest(now=NOW + timedelta(hours=1))

        self.assertIn(f"saved: {self.locator('u0000001')}", confirmed)
        self.assertEqual(self.receipts(), [])
        self.assertEqual(self.names(), sorted(set(leftover) - {temporary.name}))
        self.assertEqual(lookalike.stat().st_mode & 0o777, 0o644)
        self.assertEqual(legacy.read_text(encoding="utf-8"), "neighbor\n")


if __name__ == "__main__":
    unittest.main()
