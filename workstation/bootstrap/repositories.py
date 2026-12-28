"""Clone declared Git checkouts that are missing and verify the ones that exist.

Existing checkouts are only read: no fetch, no checkout, no remote edits.
Messages name the path and the declared URL only, never git output or an origin.
"""

import ctypes
import errno
import os
import re
import shlex
import shutil
import stat
import subprocess
import sys
import tempfile
from urllib.parse import urlsplit

# Variables that would make git inspect another repository than the one at -C.
_REPOSITORY_ENV = {
    "GIT_DIR",
    "GIT_WORK_TREE",
    "GIT_COMMON_DIR",
    "GIT_INDEX_FILE",
    "GIT_OBJECT_DIRECTORY",
    "GIT_ALTERNATE_OBJECT_DIRECTORIES",
    "GIT_NAMESPACE",
    "GIT_PREFIX",
}


class _Failure(Exception):
    pass


def provision(repositories: dict[str, str], *, check: bool) -> int:
    """Map of absolute checkout directory -> declared HTTPS URL.

    Returns 0 when every checkout is in place, 1 on any failure (a missing
    checkout counts in check mode), 3 when some clone succeeded and another
    entry failed. check=True never writes and never touches the network.
    """
    cloned = failed = False
    for path, url in repositories.items():
        try:
            if not os.path.isabs(path):
                raise _Failure(
                    "is not an absolute path; declare the checkout with an absolute path"
                )
            target = os.path.normpath(path)
            if os.path.lexists(target):
                _inspect(target, url)
                print(f"{path}: ok", flush=True)
                continue
            home = os.path.realpath(os.path.expanduser("~"))
            resolved = os.path.realpath(target)
            if resolved != target and os.path.commonpath([resolved, home]) != home:
                raise _Failure(
                    f"is missing and a symbolic link in its parents leads outside {home}; "
                    f"replace the link with a directory, then rerun to clone {url}"
                )
            if check:
                raise _Failure(f"is missing; run the bootstrap to clone {url}")
            _clone(target, url)
            cloned = True
            print(f"{path}: cloned {url}", flush=True)
        except _Failure as failure:
            failed = True
            print(f"{path}: {failure}", file=sys.stderr, flush=True)
        except OSError as error:
            failed = True
            print(
                f"{path}: {error.strerror or error}; fix the filesystem problem, then rerun to check {url}",
                file=sys.stderr,
                flush=True,
            )
    return 3 if cloned and failed else int(failed)


def _inspect(path: str, url: str) -> None:
    move_away = f"move it away so {url} can be cloned here"
    mode = os.lstat(path).st_mode
    if stat.S_ISLNK(mode):
        raise _Failure(f"is a symbolic link, not a checkout; {move_away}")
    if not stat.S_ISDIR(mode):
        raise _Failure(f"exists and is not a directory; {move_away}")
    top = _git(path, "rev-parse", "--show-toplevel")
    if top.returncode:
        raise _Failure(f"is not a Git checkout; {move_away}")
    if os.path.realpath(top.stdout.strip()) != os.path.realpath(path):
        raise _Failure(
            f"is inside another checkout, not a repository of its own; {move_away}"
        )
    if _git(path, "rev-parse", "--verify", "--quiet", "HEAD^{commit}").returncode:
        raise _Failure(f"has no commit at HEAD; repair the checkout or {move_away}")
    origin = _git(path, "config", "--get", "remote.origin.url")
    command = f"git -C {shlex.quote(path)} remote"
    if origin.returncode:
        raise _Failure(f"has no origin remote; run: {command} add origin {url}")
    if _identity(origin.stdout.strip()) != _identity(url):
        raise _Failure(
            f"has an origin other than {url}; if it is the same repository run: "
            f"{command} set-url origin {url}"
        )


def _clone(path: str, url: str) -> None:
    parent, name = os.path.split(path)
    os.makedirs(parent, exist_ok=True)
    # Clone beside the destination and move it in whole, so an interrupted
    # clone never leaves a partial checkout at the declared path.
    staging = tempfile.mkdtemp(prefix=f".{name}.", suffix=".clone", dir=parent)
    try:
        checkout = os.path.join(staging, name)
        if _git(
            None, "clone", "--quiet", "--origin", "origin", "--", url, checkout
        ).returncode:
            raise _Failure(
                f"clone of {url} failed; check network access and Git credentials, then rerun"
            )
        if _git(
            checkout, "rev-parse", "--verify", "--quiet", "HEAD^{commit}"
        ).returncode:
            raise _Failure(
                f"clone of {url} has no commit to check out; push to its default branch, then rerun"
            )
        _rename_noreplace(checkout, path)
    finally:
        shutil.rmtree(staging, ignore_errors=True)


def _rename_noreplace(source: str, target: str) -> None:
    # Linux renameat2(RENAME_NOREPLACE): unlike os.rename it never replaces an empty directory.
    at_fdcwd, rename_noreplace = -100, 1
    if (
        ctypes.CDLL(None, use_errno=True).renameat2(
            at_fdcwd,
            os.fsencode(source),
            at_fdcwd,
            os.fsencode(target),
            rename_noreplace,
        )
        == 0
    ):
        return
    code = ctypes.get_errno()
    if code in (errno.EEXIST, errno.ENOTEMPTY):
        raise _Failure(
            "appeared while cloning and was left untouched; rerun to inspect it"
        )
    raise OSError(code, os.strerror(code), target)


def _identity(url: str) -> tuple[str, str] | str:
    """Treat HTTPS, ssh:// and scp-like spellings of one repository as equal."""
    scp = re.fullmatch(r"[\w.-]+@([\w.-]+):(?!/)(.+)", url)
    if scp:
        host, path = scp.groups()
    else:
        try:
            parts = urlsplit(url)
            host = parts.hostname or ""
        except ValueError:
            return url
        if parts.scheme not in ("https", "ssh"):
            return url
        path = parts.path
    return host.lower(), path.strip("/").removesuffix(".git")


def _git(directory: str | None, *args: str) -> subprocess.CompletedProcess[str]:
    env = {
        key: value for key, value in os.environ.items() if key not in _REPOSITORY_ENV
    }
    env["GIT_TERMINAL_PROMPT"] = "0"
    if directory is not None:
        # rev-parse must not fetch missing objects from a partial checkout.
        env["GIT_NO_LAZY_FETCH"] = "1"
    command = ["git"] if directory is None else ["git", "-C", directory]
    return subprocess.run(
        [*command, *args],
        env=env,
        stdin=subprocess.DEVNULL,
        capture_output=True,
        encoding="utf-8",
        errors="replace",
    )
