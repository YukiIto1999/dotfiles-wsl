"""統合先からの差分で、変わった判定器（テスト、期待値、snapshot、検査の設定）の候補を挙げる。

受入の報告で「同じ変更の中で変えた判定器」を作業者の要約でなく差分から挙げるための道具。
path の型で選んだ候補であり、合否は決めない。終了 status は、比較元を決められないときだけ 0 以外になる。
"""

import re
import subprocess
import sys

USAGE = """usage: judge-diff [BASE]

BASE（統合先の branch か作業の起点）からの差分（未 commit と未追跡を含む）で、変わった判定器の候補を挙げる。
BASE を省くと、origin/HEAD、origin/main、origin/master、upstream の順に、最初に見つかったものとの merge-base を使う。
どれも無ければ HEAD を比較元にし、未 commit の変更だけを見たと表示する。
合否は決めない。挙がった変更ごとに、出所（要求の変更、合意した例、検査の誤り）を報告に書く。
"""

EMPTY_TREE = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"
READ_LIMIT = 2 * 1024 * 1024
TEST_PATH = re.compile(
    r"(^|/)(tests?|specs?|__tests__|__snapshots__|e2e|conformance|testdata|fixtures)/"
    r"|\.(test|spec)\.[cm]?[jt]sx?$"
    r"|(^|/)test_[^/]*\.py$|_test\.(py|go|rs)$"
    r"|Tests?\.cs$|\.feature$"
)
SNAPSHOT_PATH = re.compile(r"\.snap$|__snapshots__/|-snapshots/|\.approved\.|\.received\.|\.verified\.")
CONFIG_PATH = re.compile(
    r"(^|/)(playwright|vitest|jest|vite|stryker|mutator)\.config\.[cm]?[jt]s$"
    r"|(^|/)\.config/nextest\.toml$|(^|/)nextest\.toml$|(^|/)pytest\.ini$|\.runsettings$"
    r"|(^|/)\.github/workflows/|(^|/)\.githooks/|(^|/)\.gitlab-ci\.yml$"
)
ASSERTION = re.compile(
    r"\bexpect\s*\(|\bassert\w*\s*[!(]|^\s*assert\s|\bAssert\.|\.should\b|\bto(Be|Equal|Match|Have|Contain|Throw)\w*\s*\("
    r"|\bThen\b|\bverify\s*\("
)
WEAKENING = re.compile(
    r"\.(skip|only|todo|fixme)\s*\(|\bx(it|describe|test)\s*\(|#\[ignore\]|@Disabled|\[Ignore|Skip\s*="
    r"|pytest\.mark\.(skip|xfail)|\bt\.Skip\(|--passWithNoTests|\|\|\s*true\b|continue-on-error:\s*true"
    r"|allow_failure:\s*true|--no-verify|--update-snapshots"
)
STATES = {"A": "追加", "D": "削除", "?": "未追跡", "R": "改名", "C": "複製"}


class BaseError(Exception):
    pass


def git(*args, check=True):
    p = subprocess.run(["git", "-c", "core.quotePath=false", *args], capture_output=True, text=True)
    if check and p.returncode != 0:
        lines = p.stderr.strip().splitlines()
        raise BaseError(lines[0] if lines else f"git {' '.join(args)} failed")
    return p


def choose_base(argv):
    """(比較元, 説明) を返す。"""
    has_head = git("rev-parse", "--verify", "-q", "HEAD", check=False).returncode == 0
    if not has_head:
        return EMPTY_TREE, "まだ commit が無いので、空の tree から"
    candidates = argv[:1] or ["origin/HEAD", "origin/main", "origin/master", "@{upstream}"]
    for ref in candidates:
        if git("rev-parse", "--verify", "-q", ref, check=False).returncode != 0:
            if argv:
                raise BaseError(f"比較元 {ref} が見つからない")
            continue
        base = git("merge-base", "HEAD", ref, check=False)
        if base.returncode != 0:
            raise BaseError(f"{ref} と HEAD の履歴がつながらない。統合先か作業の起点を引数で渡す")
        return base.stdout.strip(), f"{ref} との merge-base"
    return "HEAD", "統合先の branch が見つからないので HEAD（未 commit の変更だけ）。commit 済みの変更も見るなら統合先か作業の起点を引数で渡す"


def kind(path):
    if SNAPSHOT_PATH.search(path):
        return "snapshot"
    if CONFIG_PATH.search(path):
        return "検査の設定の候補"
    if TEST_PATH.search(path):
        return "テスト"
    return None


def changed_paths(base):
    """[(状態, 旧 path, 新 path)] を返す。旧 path は改名と複製だけ。"""
    fields = git("diff", "-z", "--name-status", "-M", base).stdout.split("\0")
    out, i = [], 0
    while i < len(fields) and fields[i]:
        status = fields[i][0]
        if status in "RC":
            out.append((status, fields[i + 1], fields[i + 2]))
            i += 3
        else:
            out.append((status, None, fields[i + 1]))
            i += 2
    for path in git("ls-files", "-z", "--others", "--exclude-standard").stdout.split("\0"):
        if path:
            out.append(("?", None, path))
    return out


def hunk_lines(base, paths):
    """差分の (追加行, 削除行) を (行番号, 本文) の list で返す。"""
    added, removed, new_line, in_hunk = [], [], 0, False
    for line in git("diff", "--no-color", "--unified=0", "-M", base, "--", *paths).stdout.splitlines():
        if line.startswith("@@"):
            m = re.search(r"\+(\d+)", line)
            new_line, in_hunk = (int(m.group(1)) if m else 0), True
        elif line.startswith("diff --git"):
            in_hunk = False
        elif in_hunk and line.startswith("+"):
            added.append((new_line, line[1:]))
            new_line += 1
        elif in_hunk and line.startswith("-"):
            removed.append((new_line, line[1:]))
    return added, removed


def untracked_lines(path):
    """未追跡のファイルの全行を追加行として返す。読めなければ None。"""
    try:
        with open(path, "rb") as f:
            data = f.read(READ_LIMIT + 1)
    except OSError:
        return None
    if len(data) > READ_LIMIT or b"\0" in data:
        return None
    return [(n, text) for n, text in enumerate(data.decode("utf-8", "replace").splitlines(), 1)]


def main(argv):
    if argv and argv[0] in ("-h", "--help"):
        print(USAGE, end="")
        return 0
    try:
        git("rev-parse", "--show-toplevel")
        base, how = choose_base(argv)
        changes = changed_paths(base)
    except BaseError as error:
        print(f"judge-diff: {error}", file=sys.stderr)
        return 2

    judges = [(s, old, new, kind(new) or kind(old or "")) for s, old, new in changes if kind(new) or (old and kind(old))]
    print(f"比較元: {base}（{how}）  変えた判定器の候補: {len(judges)} ファイル")
    unread = []
    for status, old, new, label in sorted(judges, key=lambda j: j[2]):
        name = f"{old} → {new}" if old else new
        if status == "?":
            lines = untracked_lines(new)
            if lines is None:
                unread.append(new)
                print(f"- [{label}] {name}（未追跡、内容は読んでいない）")
                continue
            added, removed = lines, []
        else:
            added, removed = hunk_lines(base, [p for p in (old, new) if p])
        lost = [text for _, text in removed if ASSERTION.search(text)]
        gained = [text for _, text in added if ASSERTION.search(text)]
        print(f"- [{label}] {name}（{STATES.get(status, '変更')}、+{len(added)} -{len(removed)}、assertion +{len(gained)} -{len(lost)}）")
        for number, text in added:
            if WEAKENING.search(text):
                print(f"    弱める指定 {new}:{number}: {text.strip()[:160]}")
        for text in lost[:5]:
            print(f"    消えた assertion: {text.strip()[:160]}")
    print("path の型で選んだ候補であり、各リポジトリの検査の入口（package.json の script、flake の checks、Makefile など）の変更はここに出ない。")
    if unread:
        print(f"内容を読んでいないファイル（バイナリか {READ_LIMIT // 1024 // 1024} MB 超）: {len(unread)} 件")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
