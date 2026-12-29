import io
import json
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path

import auth


class AuthTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.logs = Path(directory.name)
        self.path = self.logs / "omp.2026-12-26.81.log"

    def record(self, time, message, *, path=None, **fields):
        row = dict(pid=81, timestamp=time, message=message, sessionId="PRIVATE-session", provider="PRIVATE-model")
        row.update(fields)
        with (path or self.path).open("a") as f:
            print(json.dumps(row), file=f)

    def symptom(self, time="2026-12-26T14:35:27.932+09:00"):
        self.record(time, "agent turn ended with provider error", errorMessage="No API key for provider: PRIVATE-model")

    def diagnose(self, *args, status=0):
        with redirect_stdout(io.StringIO()) as out, redirect_stderr(io.StringIO()) as err:
            code = auth.main(args or ["81", "2026-12-26T14:35"], self.logs)
        text = out.getvalue() + err.getvalue()
        self.assertEqual(code, status, text)
        self.assertNotIn("PRIVATE", text)
        self.assertNotIn("\x1b", text)
        return text

    def test_lock_in_same_turn_across_midnight(self):
        self.record("2026-12-26T14:59:58Z", "OAuth token refresh failed", error="database is locked PRIVATE\x1b")
        self.path = self.logs / "omp.2026-12-27.81.log"
        self.symptom("2026-12-27T00:00:01+09:00")
        out = self.diagnose("81", "2026-12-26T15:00Z")
        self.assertIn("3.000 秒前  同じ会話・提供元の候補: 更新中の DB ロック", out)

    def test_other_operations_and_other_calls_do_not_explain_the_error(self):
        at = "2026-12-26T14:35:23+09:00"
        for message in ("codex client version refresh failed", "auth-broker client usage record failed",
                        "OAuth exchanged token save hit a busy store; retrying",
                        "OAuth refresh failed; serving the unexpired access token"):
            self.record(at, message, error="PRIVATE database is locked 429 invalid_grant")
        for other in (dict(pid=2), dict(sessionId="sibling"), dict(provider="elsewhere")):
            self.record(at, "OAuth token refresh failed", error="invalid_grant", **other)
        for time in ("2026-12-26T14:30:27", "2026-12-26T14:35:28"):
            self.record(time, "OAuth token refresh failed", error="invalid_grant")
        self.symptom()
        result = self.diagnose()
        self.assertIn("原因不明", result)
        self.assertNotIn("拒否", result)
        self.assertNotIn("ロック", result)

    def test_cli_preflight_and_refusal_without_session_are_not_proof_of_revocation(self):
        at = "2026-12-26T14:35:26"
        self.record(at, "Auth credential disabled", sessionId=None, disabledCause="PRIVATE invalid_grant")
        self.record(at, "OAuth preflight refresh failed", error="OAuth credential no longer exists for provider: PRIVATE-model")
        self.record(at, "Fatal error", sessionId=None, provider=None, err={"message": "No API key found for PRIVATE-model.\nPRIVATE"})
        result = self.diagnose()
        self.assertIn("照合不能", result)
        self.assertIn("拒否", result)
        self.assertIn("登録なし", result)
        self.assertNotIn("同じ会話", result)

    def test_unknown_refresh_without_symptom_is_not_assigned_to_a_turn(self):
        self.record("2026-12-26T14:35:10", "OAuth preflight refresh failed", error="PRIVATE")
        result = self.diagnose()
        self.assertIn("関連不明: 更新失敗（未分類）", result)
        self.assertNotIn("同じ会話", result)

    def test_missing_key_is_not_required_for_snapshot_failure(self):
        self.record("2026-12-26T14:35:10", "auth-broker initial snapshot failed; retrying", error="503 PRIVATE")
        result = self.diagnose()
        self.assertIn("初回取得に失敗", result)
        self.assertNotIn("拒否", result)

    def test_separate_symptoms_and_network_failure(self):
        self.symptom()
        self.record("2026-12-26T14:35:28", "OAuth preflight refresh failed", error="fetch failed PRIVATE")
        self.symptom("2026-12-26T14:35:30")
        result = self.diagnose()
        self.assertIn("原因不明", result)
        self.assertEqual(result.count("通信エラー"), 1)
        self.assertIn("2.000 秒前", result)

    def test_partial_data_does_not_hide_later_evidence_or_expose_text(self):
        with self.path.open("wb") as f:
            f.seek(auth.FILE_LIMIT * 2)
            f.write(b'PRIVATE\n{bad}\n' + b'x' * auth.LINE_LIMIT + b'PRIVATE\n')
        self.record("2026-12-26T14:35:24", "OAuth token refresh failed", error="database is locked")
        self.symptom()
        with self.path.open("ab") as f:
            f.write(b'{"PRIVATE":')
        out = self.diagnose(status=3)
        self.assertIn("ロック", out)
        self.assertIn("一部のみ", out)

    def test_missing_log_symlink_and_bad_input(self):
        self.diagnose(status=3)
        self.symptom()
        self.path.rename(self.logs / "other")
        self.path.symlink_to("other")
        self.assertNotIn("直前の更新失敗", self.diagnose(status=3))
        self.diagnose("../PRIVATE", status=2)
        self.diagnose("81", "2026-02-29T00:00", status=2)
