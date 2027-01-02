"""初回起動前の CLI と機体ごとに配備するリポジトリの取得先を一時 Git で照合するテスト"""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


PLANS = json.loads(Path(sys.argv.pop(1)).read_text())


class BootstrapTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name)
        self.home = root / "home"
        self.home.mkdir()
        self.env = dict(
            os.environ,
            HOME=str(self.home),
            GIT_CONFIG_NOSYSTEM="1",
            GIT_CONFIG_GLOBAL=str(self.home / ".gitconfig"),
            GIT_ALLOW_PROTOCOL="file",
        )
        # 配備先だけを一時ホームに変更
        # ネットワークを使わずに二つの公開リポジトリだけを用意
        self.plans = root / "hosts.json"
        self.plans.write_text(
            json.dumps(PLANS).replace(PLANS["public"]["homeDir"], str(self.home))
        )

        def git(*args):
            subprocess.run(
                ["git", *args], cwd=root, env=self.env, check=True, capture_output=True
            )

        git(
            "config",
            "--global",
            f"url.{root.as_uri()}/.insteadOf",
            "https://github.com/YukiIto1999/",
        )
        for name in ("dotfiles-wsl", "architecture-standard"):
            repo = root / (name + ".git")
            git("init", "-b", "main", repo)
            (repo / "name").write_text(name)
            git("-C", repo, "add", "name")
            git(
                "-C",
                repo,
                "-c",
                "user.name=test",
                "-c",
                "user.email=test@example.org",
                "commit",
                "-m",
                "seed",
            )

    def cli(self, *args, status=0):
        result = subprocess.run(
            [
                sys.executable,
                "-EsB",
                Path(__file__).with_name("bootstrap.py"),
                self.plans,
                *args,
            ],
            env=self.env,
            capture_output=True,
            text=True,
        )
        self.assertEqual(result.returncode, status, result.stdout + result.stderr)
        return result

    def test_first_boot_never_requests_private_data(self):
        self.cli("personal", "--check", status=1)
        checkouts = self.home / "environment"
        self.assertFalse(checkouts.exists())
        personal = self.cli("personal")
        self.assertIn("sops-enrollment", personal.stdout)
        self.assertEqual(personal.stderr, "")
        for name in ("dotfiles-wsl", "architecture-standard"):
            self.assertEqual((checkouts / name / "name").read_text(), name)
        public = self.cli("public")
        self.assertNotIn("sops-enrollment", public.stdout)
        self.assertIn(".#public", public.stdout)
        self.cli("public", "--check")
        self.cli("tcs-a295", "--check")
        missing = self.cli("personal", "--check", status=1)
        self.assertIn("agent-journal", missing.stderr)
        self.assertIn("obsidian-scripts", missing.stderr)
        self.assertNotIn("contract-generator", missing.stderr)
        self.assertIn(
            "contract-generator", self.cli("nixos", "--check", status=1).stderr
        )

    def test_rejected_requests_leave_no_checkout(self):
        self.cli("unknown-host", status=2)
        self.cli("public", "--check", "--finish", status=2)
        other = next(name for name in PLANS if name != os.uname().nodename)
        result = self.cli(other, "--finish", status=1)
        self.assertIn(other, result.stderr)
        self.assertEqual(result.stdout, "")
        self.assertFalse((self.home / "environment").exists())


if __name__ == "__main__":
    unittest.main()
