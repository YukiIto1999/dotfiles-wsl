"""実機の鍵は読み取りの対象外
検査ごとの一時ディレクトリで作る鍵と暗号文
"""

from contextlib import redirect_stderr, redirect_stdout
import io
import json
import os
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch


_, EXE, SUITE = sys.argv
CHECK = runpy.run_path(EXE)
OWNER = (os.getuid(), os.getgid())
HOSTS = ("recovery", "host-alpha", "host-beta")
PLAINTEXT = "fixture-plaintext-not-for-logs"


def tool(args, *, cwd, data=None, **env):
    return subprocess.run(args, check=True, cwd=cwd, env=dict(CHECK["ENV"], **env), input=data,
                          text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE).stdout


class Fixture(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        temp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(temp.cleanup)
        cls.root = Path(temp.name)
        cls.public = {}
        for name in (*HOSTS, "host-mobile", "stranger"):
            path = cls.root / name
            tool([CHECK["AGE"] + "-keygen", "-o", path], cwd=cls.root)
            cls.public[name] = tool([CHECK["AGE"] + "-keygen", "-y", path], cwd=cls.root).strip()
        cls.base_policy = cls.declare(HOSTS)
        (cls.root / ".sops.yaml").write_text(cls.base_policy)
        cls.encrypted = tool([CHECK["SOPS"], "encrypt", "--filename-override", "secrets.json",
                              "--input-type", "json", "--output-type", "json"], cwd=cls.root,
                             data=json.dumps({"a": PLAINTEXT, "b": 42}))

    @classmethod
    def declare(cls, names):
        declarations = "".join(f"  - &{name} {cls.public[name]}\n" for name in names)
        aliases = "".join(f"          - *{name}\n" for name in names)
        return (f"keys:\n{declarations}creation_rules:\n  - path_regex: ^secrets\\.json$\n"
                f"    key_groups:\n      - age:\n{aliases}")

    def setUp(self):
        temp = tempfile.TemporaryDirectory(dir=self.root)
        self.addCleanup(temp.cleanup)
        self.assets = Path(temp.name)
        self.policy = self.assets / ".sops.yaml"
        self.policy.write_text(self.base_policy)
        self.store = self.assets / "secrets.json"
        self.store.write_text(self.encrypted)
        self.key_dir = self.assets / "var" / "lib" / "sops-nix"
        self.key = self.key_dir / "key.txt"

    def check(self, *args, status=1, dir_owner=OWNER, key_owner=OWNER):
        out, err = io.StringIO(), io.StringIO()
        with redirect_stdout(out), redirect_stderr(err):
            code = CHECK["main"](list(args), self.assets, self.key_dir, dir_owner, key_owner)
        output = out.getvalue() + err.getvalue()
        self.assertFalse(any(value in output for value in (*self.public.values(), "AGE-SECRET-KEY-", PLAINTEXT)))
        self.assertEqual(code, status, output)
        self.assertEqual(bool(out.getvalue()), status == 0)
        self.assertEqual(bool(err.getvalue()), status != 0)
        return err.getvalue()


class Policy(Fixture):
    def test_packaged_recipients(self):
        result = subprocess.run([EXE, "--policy"], check=True, capture_output=True)
        self.assertTrue(result.stdout)
        self.assertFalse(result.stderr)
        keys = CHECK["check_policy"](CHECK["ASSETS"])
        self.assertTrue({"host-nixos", "host-tcs-a295"} <= keys.keys())

    def test_usage(self):
        for args in ([], ["--key", "--policy"], ["--policy", "alpha"], ["--key", "a", "b"], ["--key", "../a"]):
            with self.subTest(args=args):
                result = subprocess.run([EXE, *args], capture_output=True)
                self.assertEqual(result.returncode, 2)
                self.assertFalse(result.stdout)
                self.assertIn(b"usage:", result.stderr)

    def test_declarations_and_references(self):
        self.check("--policy", status=0)
        policy = self.base_policy
        alpha = self.public["host-alpha"]
        for label, changed in {
            "duplicate key": policy + "keys: []\n",
            "duplicate nested key": policy.replace("      - age:", "      - age: []\n        age:"),
            "duplicate anchor": policy.replace("&host-beta", "&host-alpha"),
            "duplicate recipient": policy.replace(self.public["host-beta"], alpha),
            "literal": policy.replace("*host-alpha", alpha),
            "quoted alias": policy.replace("*host-alpha", "'*host-alpha'"),
            "duplicate reference": policy.replace("*host-beta", "*host-alpha"),
            "unused anchor": policy.replace("          - *host-beta\n", ""),
            "unknown alias": policy.replace("*host-beta", "*host-unknown"),
            "alias in keys": policy.replace(f"&host-alpha {alpha}", "*recovery"),
            "recovery missing": policy.replace("recovery", "host-spare"),
            "extra recovery": policy.replace("host-beta", "recovery2"),
            "no host": self.declare(["recovery"]),
            "wrong path": policy.replace(r"^secrets\.json$", "^secrets.json$"),
            "extra group": policy + "      - age: [*host-alpha]\n",
            "extra rule": policy + "  - path_regex: .*\n",
            "extra tag": policy.replace("keys:", "keys: !!seq"),
            "extra document": policy + "---\n{}\n",
        }.items():
            with self.subTest(label=label):
                self.policy.write_text(changed)
                self.check("--policy")

    def test_metadata(self):
        for case in ("duplicate", "missing", "extra", "different", "key_groups", "pgp", "no mac", "missing enc"):
            with self.subTest(case=case):
                data = json.loads(self.encrypted)
                metadata = data["sops"]
                entries = metadata["age"]
                if case == "duplicate":
                    entries.append(entries[0])
                elif case == "missing":
                    entries.pop()
                elif case == "extra":
                    entries.append(dict(entries[0], recipient=self.public["stranger"]))
                elif case == "different":
                    entries[0]["recipient"] = self.public["stranger"]
                elif case == "no mac":
                    del metadata["mac"]
                elif case == "missing enc":
                    del entries[0]["enc"]
                else:
                    metadata[case] = []
                self.store.write_text(json.dumps(data))
                self.check("--policy")
        self.store.write_text(self.encrypted.replace('"age":', '"age": [], "age":'))
        self.check("--policy")
        self.store.write_text(self.encrypted.replace("{", '{"SOPS": {"pgp": []},', 1))
        self.check("--policy")


class Key(Fixture):
    def setUp(self):
        super().setUp()
        self.key_dir.mkdir(mode=0o700, parents=True)
        self.install("host-alpha")

    def install(self, *names):
        self.key.unlink(missing_ok=True)
        self.key.write_bytes(b"".join((self.root / name).read_bytes() for name in names))
        self.key.chmod(0o400)

    def test_host_selection(self):
        self.assertNotEqual(os.getuid(), 0)
        before = {p: p.stat() for p in [self.key, self.key_dir, self.store, self.policy]}
        self.check("--key", "alpha", status=0)
        self.check("--key", status=0)
        self.check("--key", "beta")
        self.check("--key", "unknown")
        for path, info in before.items():
            self.assertEqual(path.stat().st_ctime_ns, info.st_ctime_ns)
        for names in [("recovery",), ("stranger",), ("host-alpha", "host-beta"), ("host-alpha", "host-alpha")]:
            self.install(*names)
            self.check("--key")
        self.key.unlink()
        self.check("--key")

    def test_permissions(self):
        for path, mode in [(self.key, 0o600), (self.key, 0o440), (self.key_dir, 0o750), (self.key_dir, 0o1700)]:
            with self.subTest(mode=mode):
                original = path.stat().st_mode
                path.chmod(mode)
                self.check("--key")
                path.chmod(original)
        uid, gid = OWNER
        for owner in [(uid + 1, gid), (uid, gid + 1)]:
            self.check("--key", dir_owner=owner)
            self.check("--key", key_owner=owner)

    def test_links_and_fifo(self):
        for path in (self.key, self.key_dir, self.key_dir.parent):
            target = path.with_name("real")
            path.rename(target)
            path.symlink_to(target)
            self.check("--key")
            path.unlink()
            target.rename(path)
        os.link(self.key, self.assets / "other")
        self.check("--key")
        self.key.unlink()
        os.mkfifo(self.key, 0o400)
        self.check("--key")

    def test_mac(self):
        data = json.loads(self.encrypted)
        del data["b"]
        self.store.write_text(json.dumps(data))
        self.check("--policy", status=0)
        self.assertIn("MAC", self.check("--key", "alpha"))

    def test_new_host_and_no_fallback(self):
        self.install("host-mobile")
        self.policy.write_text(self.declare((*HOSTS, "host-mobile")))
        self.check("--policy")
        recovery = self.root / "recovery"
        tool([CHECK["SOPS"], "updatekeys", "--yes", "secrets.json"], cwd=self.assets, SOPS_AGE_KEY_FILE=str(recovery))
        self.check("--key", "mobile", status=0)
        # 宣言上の登録はそのままにこの鍵で開ける包みだけを別の鍵のものにすり替え
        data = json.loads(self.store.read_text())
        entries = {v["recipient"]: v for v in data["sops"]["age"]}
        entries[self.public["host-mobile"]]["enc"] = entries[self.public["recovery"]]["enc"]
        self.store.write_text(json.dumps(data))
        self.check("--policy", status=0)
        fallback = self.assets / "sops/age/keys.txt"
        fallback.parent.mkdir(parents=True)
        fallback.symlink_to(recovery)
        with patch.dict(os.environ, SOPS_AGE_KEY_FILE=str(recovery), SOPS_AGE_KEY=recovery.read_text(),
                        XDG_CONFIG_HOME=str(self.assets), HOME=str(self.assets)):
            self.assertIn("復号", self.check("--key", "mobile"))


suite = unittest.defaultTestLoader.loadTestsFromTestCase({"sops-policy": Policy, "bootstrap-age-key": Key}[SUITE])
sys.exit(not unittest.TextTestRunner().run(suite).wasSuccessful())
