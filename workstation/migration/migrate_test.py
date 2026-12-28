"""二つの一時 HOME の間で、配備するコマンドを実行する。"""

import io
import os
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile
import unittest


CLI = sys.argv[1:]
SESSION = b'{"type":"title","title":"sample"}\n{"type":"session","id":"abc"}\n'


class Migration(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name)
        self.old, self.new = root / "old", root / "new"
        self.bundle = root / "transfer.tar"
        self.sessions = self.old / ".omp/agent/sessions"
        self.docs = self.old / "environment/explainers"
        for home in (self.old, self.new):
            (home / ".omp/agent").mkdir(parents=True)
            (home / "environment").mkdir()
        self.docs.mkdir()
        self.destination = self.new / "environment/explainers"

    def invoke(self, operation, kind="explainers", *flags, status=0):
        home = self.old if operation == "export" else self.new
        result = subprocess.run(
            [*CLI, operation, kind, self.bundle, *flags], env={**os.environ, "HOME": str(home)},
            stdin=subprocess.DEVNULL, capture_output=True, text=True,
        )
        self.assertEqual(result.returncode, status, (result.stdout, result.stderr))
        if status:
            self.assertTrue(result.stderr)
            self.assertNotIn("Traceback", result.stderr)
        return result.stdout

    def test_only_transcripts_and_no_overwrite(self):
        project = self.sessions / "-projects-sample"
        (project / "main/local").mkdir(parents=True)
        (project / "main.jsonl").write_bytes(SESSION)
        (project / "main/Scout.jsonl").write_bytes(SESSION)
        for path in (self.sessions.parent / "agent.db", self.sessions.parent / "config.yml",
                     project / "main/local/test.jsonl", project / "main/1.log"):
            path.write_bytes(b"not a transcript")
        self.invoke("export", "sessions")
        self.assertFalse(self.bundle.exists())
        self.invoke("export", "sessions", "--apply")
        self.assertEqual(self.bundle.stat().st_mode & 0o777, 0o600)
        archive = self.bundle.read_bytes()
        self.assertNotIn(b"not a transcript", archive)
        self.invoke("export", "sessions", "--apply", status=1)
        self.assertEqual(self.bundle.read_bytes(), archive)
        self.invoke("import", "explainers", "--apply", status=1)
        self.assertFalse(self.destination.exists())
        self.invoke("import", "sessions")
        target = self.new / ".omp/agent/sessions"
        self.assertFalse(target.exists())
        self.invoke("import", "sessions", "--apply")
        self.assertEqual((target / project.name / "main.jsonl").read_bytes(), SESSION)
        self.assertEqual((target / project.name / "main/Scout.jsonl").read_bytes(), SESSION)
        self.assertFalse((target.parent / "agent.db").exists())

    def test_incomplete_transcript_and_empty_source(self):
        self.invoke("export", "explainers", "--apply", status=1)
        project = self.sessions / "-project"
        project.mkdir(parents=True)
        for bad in (b"", b'{"type":"title"}\n', SESSION + b'{"type":'):
            (project / "main.jsonl").write_bytes(bad)
            self.invoke("export", "sessions", "--apply", status=1)
            self.assertFalse(self.bundle.exists())

    def test_binary_assets_and_existing_destinations(self):
        path = Path("解説/図.png")
        (self.docs / path.parent).mkdir()
        (self.docs / path).write_bytes(b"\x89PNG\0\xff")
        self.invoke("export", "explainers", "--apply")
        self.destination.symlink_to(self.docs)
        self.invoke("import", "explainers", "--apply", status=1)
        self.destination.unlink()
        self.destination.mkdir()
        self.invoke("import", "explainers", "--apply")
        self.assertEqual((self.destination / path).read_bytes(), b"\x89PNG\0\xff")
        (self.destination / path).write_text("newer")
        self.invoke("import", "explainers", "--apply", status=1)
        self.assertEqual((self.destination / path).read_text(), "newer")

    def test_no_links_or_special_files(self):
        (self.docs / "readme.md").write_text("safe")
        external = self.old / "private"
        external.write_text("outside data")
        link = self.docs / "outside"
        link.symlink_to(external)
        self.invoke("export", "explainers", "--apply", status=1)
        self.assertFalse(self.bundle.exists())
        self.invoke("export", "explainers", "--omit-unsafe-links", "--apply")
        self.assertNotIn(external.read_bytes(), self.bundle.read_bytes())
        self.invoke("import", "explainers", "--apply")
        self.assertFalse(os.path.lexists(self.destination / "outside"))
        self.assertTrue(link.is_symlink())
        self.bundle.unlink()
        link.unlink()
        os.link(external, link)
        self.invoke("export", "explainers", "--apply", status=1)
        link.unlink()
        os.mkfifo(link)
        self.invoke("export", "explainers", "--apply", status=1)

    def test_linked_ancestor_and_secret_store(self):
        (self.docs / "sample.md").write_text("sample")
        (self.docs / "key.txt").write_text("must not travel")
        self.invoke("export", "explainers", "--apply", status=1)
        (self.docs / "key.txt").unlink()
        (self.old / "environment").rename(self.old / "redirect")
        (self.old / "environment").symlink_to("redirect")
        self.invoke("export", "explainers", "--apply", status=1)
        self.assertFalse(self.bundle.exists())

    def test_corrupt_partial_or_malformed_transfer_is_not_published(self):
        (self.docs / "lesson.md").write_bytes(b"original")
        self.invoke("export", "explainers", "--apply")
        original = self.bundle.read_bytes()
        for damaged in (original.replace(b"original", b"modified"), original[:1024], original[:-1]):
            self.bundle.write_bytes(damaged)
            self.invoke("import", status=1)
            self.invoke("import", "explainers", "--apply", status=1)
            self.assertEqual(list(self.destination.parent.iterdir()), [])
        for name, kind in (("../outside", tarfile.REGTYPE), ("link", tarfile.SYMTYPE)):
            with tarfile.open(self.bundle, "w") as output:
                member = tarfile.TarInfo(name)
                member.type = kind
                member.linkname = "../outside"
                output.addfile(member, io.BytesIO())
            self.invoke("import", "explainers", "--apply", status=1)
            self.assertEqual(list(self.destination.parent.iterdir()), [])

    def test_abbreviated_apply_is_not_consent(self):
        (self.docs / "sample.md").write_text("sample")
        self.invoke("export", "explainers", "--app", status=2)
        self.assertFalse(self.bundle.exists())


if __name__ == "__main__":
    unittest.main(argv=[sys.argv[0]])
