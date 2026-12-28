import io
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest import mock

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import repositories

URL = "https://github.com/owner/repo.git"


def git(*args: str, cwd: Path | None = None) -> str:
    return subprocess.run(
        ["git", *args],
        cwd=cwd,
        check=True,
        capture_output=True,
        text=True,
        stdin=subprocess.DEVNULL,
    ).stdout.strip()


def snapshot(path: Path) -> list[tuple[str, str]]:
    if path.is_symlink():
        return [("link", os.readlink(path))]
    if path.is_file():
        return [("file", path.read_text())]
    return sorted(
        (
            str(item.relative_to(path)),
            item.read_bytes().hex() if item.is_file() else "dir",
        )
        for item in path.rglob("*")
    )


class ProvisionTest(unittest.TestCase):
    def setUp(self) -> None:
        self.root = Path(tempfile.mkdtemp()).resolve()
        self.addCleanup(shutil.rmtree, self.root)
        self.home = self.root / "home"
        self.home.mkdir()
        config = self.root / "gitconfig"
        # Every https://github.com/ URL resolves to a local directory: no network, no real home.
        config.write_text(
            f'[url "file://{self.root}/remotes/"]\n\tinsteadOf = https://github.com/\n'
            "[user]\n\tname = Test\n\temail = test@example.invalid\n[init]\n\tdefaultBranch = main\n"
        )
        environment = {
            "HOME": str(self.home),
            "GIT_CONFIG_GLOBAL": str(config),
            "GIT_CONFIG_NOSYSTEM": "1",
        }
        patcher = mock.patch.dict(os.environ, environment)
        patcher.start()
        self.addCleanup(
            patcher.stop
        )  # restores the whole environment, deletions included
        for key in [
            key
            for key in os.environ
            if key.startswith("GIT_") and key not in environment
        ]:
            del os.environ[key]
        self.remote = self.upstream("owner/repo")
        self.base = self.home / "src"

    def upstream(self, name: str, commit: bool = True) -> Path:
        work = self.root / "work" / name
        work.mkdir(parents=True)
        git("init", "-q", cwd=work)
        if commit:
            (work / "README").write_text(f"{name}\n")
            git("add", "README", cwd=work)
            git("commit", "-q", "-m", "initial", cwd=work)
        remote = self.root / "remotes" / f"{name}.git"
        git("clone", "-q", "--bare", str(work), str(remote))
        return remote

    def provision(
        self, mapping: dict[str, str], *, check: bool
    ) -> tuple[int, str, str]:
        out, err = io.StringIO(), io.StringIO()
        with redirect_stdout(out), redirect_stderr(err):
            code = repositories.provision(mapping, check=check)
        return code, out.getvalue(), err.getvalue()

    def assert_fails_untouched(self, target: Path, url: str = URL) -> str:
        before = snapshot(target) if os.path.lexists(target) else None
        for check in (True, False):
            code, out, err = self.provision({str(target): url}, check=check)
            self.assertEqual((code, out), (1, ""))
            self.assertTrue(err.startswith(f"{target}: ") and url in err, err)
            self.assertEqual(
                snapshot(target) if os.path.lexists(target) else None, before
            )
        return err

    def clone(self, path: Path) -> None:
        self.assertEqual(
            self.provision({str(path): URL}, check=False),
            (0, f"{path}: cloned {URL}\n", ""),
        )

    def test_clones_missing_checkout_with_absent_parents(self) -> None:
        target = self.base / "deep" / "repo"
        self.clone(target)
        self.assertEqual(git("config", "--get", "remote.origin.url", cwd=target), URL)
        self.assertEqual(
            git("rev-parse", "HEAD", cwd=target),
            git("rev-parse", "HEAD", cwd=self.remote),
        )
        self.assertEqual(git("branch", "--show-current", cwd=target), "main")
        self.assertEqual(os.listdir(target.parent), ["repo"])
        self.assertEqual(
            self.provision({str(target): URL}, check=True), (0, f"{target}: ok\n", "")
        )

    def test_existing_checkout_keeps_local_work_and_is_not_fetched(self) -> None:
        target = self.base / "repo"
        self.clone(target)
        git("switch", "-q", "-c", "topic", cwd=target)
        (target / "local").write_text("committed\n")
        git("add", "local", cwd=target)
        git("commit", "-q", "-m", "unpushed", cwd=target)
        (target / "README").write_text("dirty\n")
        (target / "untracked").write_text("untracked\n")
        work = self.root / "work" / "owner/repo"
        (work / "README").write_text("upstream moved\n")
        git("commit", "-q", "-am", "upstream", cwd=work)
        git("push", "-q", str(self.remote), "main", cwd=work)
        state = lambda: [
            git(*args, cwd=target)
            for args in (
                ("rev-parse", "HEAD", "origin/main"),
                ("status", "--porcelain"),
                ("branch", "--show-current"),
            )
        ]
        before = state()
        self.assertEqual(self.provision({str(target): URL}, check=False)[0], 0)
        shutil.rmtree(self.remote)  # check mode stays offline
        self.assertEqual(self.provision({str(target): URL}, check=True)[0], 0)
        self.assertEqual(state(), before)
        self.assertEqual((target / "README").read_text(), "dirty\n")

    def test_check_reports_missing_checkout_without_creating_anything(self) -> None:
        target = self.base / "repo"
        self.assertEqual(
            self.provision({str(target): URL}, check=True),
            (1, "", f"{target}: is missing; run the bootstrap to clone {URL}\n"),
        )
        self.assertFalse(self.base.exists())

    def test_accepts_equivalent_origin_spellings(self) -> None:
        target = self.base / "repo"
        self.clone(target)
        for origin in (
            "https://github.com/owner/repo",
            "https://github.com/owner/repo/",
            "https://user:s3cret@github.com/owner/repo.git",
            "git@github.com:owner/repo.git",
            "git@github.com:owner/repo",
            "ssh://git@github.com/owner/repo.git",
        ):
            with self.subTest(origin=origin):
                git("remote", "set-url", "origin", origin, cwd=target)
                for check in (True, False):
                    self.assertEqual(
                        self.provision({str(target): URL}, check=check),
                        (0, f"{target}: ok\n", ""),
                    )
                self.assertEqual(
                    git("config", "--get", "remote.origin.url", cwd=target), origin
                )

    def test_reports_wrong_origin_without_showing_or_changing_it(self) -> None:
        target = self.base / "repo"
        self.clone(target)
        for origin in (
            "https://user:s3cret@github.com/owner/other.git?token=s3cret",
            "git@gitlab.com:owner/repo.git",
        ):
            with self.subTest(origin=origin):
                git("remote", "set-url", "origin", origin, cwd=target)
                err = self.assert_fails_untouched(target)
                self.assertIn("set-url", err)
                self.assertNotIn("s3cret", err)
                self.assertNotIn("gitlab", err)

    def test_reports_collisions_and_broken_checkouts_without_touching_them(
        self,
    ) -> None:
        checkout = self.base / "checkout"
        self.clone(checkout)
        cases = {
            "file": lambda path: path.write_text("keep\n"),
            "empty directory": lambda path: path.mkdir(),
            "plain directory": lambda path: (
                path.mkdir(),
                (path / "notes").write_text("keep\n"),
            ),
            "link to checkout": lambda path: path.symlink_to(checkout),
            "dangling link": lambda path: path.symlink_to(self.root / "nowhere"),
            "no commits": lambda path: git("init", "-q", str(path)),
            "no origin": lambda path: git(
                "clone", "-q", "--origin", "upstream", str(self.remote), str(path)
            ),
            "broken gitfile": lambda path: (
                path.mkdir(),
                (path / ".git").write_text(f"gitdir: {self.root}/gone\n"),
            ),
            "bare repository": lambda path: git("init", "-q", "--bare", str(path)),
            "inside another checkout": lambda path: path.mkdir(),
        }
        for name, make in cases.items():
            with self.subTest(case=name):
                target = (
                    checkout if name == "inside another checkout" else self.base
                ) / name
                make(target)
                self.assert_fails_untouched(target)

    def test_parent_link_leading_outside_home_is_not_followed(self) -> None:
        outside = self.root / "outside"
        outside.mkdir()
        self.base.mkdir()
        (self.base / "link").symlink_to(outside)
        self.assert_fails_untouched(self.base / "link" / "repo")
        self.assertEqual(os.listdir(outside), [])

    def test_partial_failure_keeps_successful_clone_and_leaves_no_debris(self) -> None:
        good, bad, absent = (
            self.base / "good",
            self.base / "bad",
            "https://github.com/owner/absent.git",
        )
        code, out, err = self.provision({str(good): URL, str(bad): absent}, check=False)
        self.assertEqual((code, out), (3, f"{good}: cloned {URL}\n"))
        self.assertEqual(
            err,
            f"{bad}: clone of {absent} failed; check network access and Git credentials, then rerun\n",
        )
        self.assertEqual(os.listdir(self.base), ["good"])

    def test_upstream_without_commits_is_a_failure(self) -> None:
        self.upstream("owner/empty", commit=False)
        code, _, err = self.provision(
            {str(self.base / "empty"): "https://github.com/owner/empty.git"},
            check=False,
        )
        self.assertEqual(code, 1)
        self.assertIn("no commit", err)
        self.assertEqual(os.listdir(self.base), [])

    def interrupt_clone(self, after_clone) -> mock._patch:
        real = repositories._git

        def git_then(directory, *args):
            result = real(directory, *args)
            if args[0] == "clone":
                after_clone()
            return result

        return mock.patch.object(repositories, "_git", git_then)

    def test_path_created_during_clone_is_not_replaced(self) -> None:
        target = self.base / "repo"
        with self.interrupt_clone(target.mkdir):
            code, _, err = self.provision({str(target): URL}, check=False)
        self.assertEqual(code, 1)
        self.assertIn("appeared while cloning", err)
        self.assertEqual((os.listdir(self.base), os.listdir(target)), (["repo"], []))

    def test_interrupted_clone_propagates_and_leaves_no_destination(self) -> None:
        def interrupt():
            raise KeyboardInterrupt

        with self.interrupt_clone(interrupt), self.assertRaises(KeyboardInterrupt):
            self.provision({str(self.base / "repo"): URL}, check=False)
        self.assertEqual(os.listdir(self.base), [])

    def test_relative_path_is_rejected(self) -> None:
        code, _, err = self.provision({"relative/repo": URL}, check=False)
        self.assertEqual(code, 1)
        self.assertIn("absolute", err)
        self.assertFalse(Path("relative").exists())


if __name__ == "__main__":
    unittest.main()
