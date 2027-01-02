"""作業開始前のコミットとの差分から変更された判定器の候補と検査の抑止を挙げる道具
判定器はテスト・期待値・snapshot・検査の規則と設定
受入の報告で「同じ変更の中で変えた判定器」を挙げる根拠は作業者の要約ではなく差分
agent の context に入るため候補と抑止だけの短い出力
合否の判定は対象外
引数が誤っているか比較元を用意できないときだけ 0 以外になる終了 status
"""

import os
import re
import subprocess
import sys

USAGE = """usage: judge-diff [BASE]

BASE からの差分（commit 済み、未 commit、未追跡）で、変えた判定器の候補と、消えた assertion、弱める指定、
足した検査の抑止を挙げる。合否は決めない。ふつうは BASE に作業を始める前のコミットを渡す。
BASE を省くと origin/HEAD、origin/main、origin/master、upstream の順に最初に見つかったものとの merge-base を使う。
判定器は、比較元の .gitattributes で judge を持つ path と、テスト、snapshot、検査の設定の path の型で選ぶ。
比較元で -judge の path と、README、*.md、docs/ などの文書は、judge を宣言しない限り候補にしない。
空白と改行だけを変えた行（formatter の折り返しや字下げ）は変更に数えない。
"""

EMPTY_TREE = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"
READ_LIMIT = 2 * 1024 * 1024
REFLOW_SPAN = 8
TEST_FILE = r"\.(test|spec)\.[cm]?[jt]sx?$|(^|/)test_[^/]*\.py$|_test\.(py|go|rs)$|Tests?\.cs$|\.feature$"
TEST_PATH = re.compile(r"(^|/)(tests?|specs?|__tests__|__snapshots__|e2e|conformance|testdata|fixtures)/|" + TEST_FILE)
SNAPSHOT_PATH = re.compile(r"\.snap$|__snapshots__/|-snapshots/|\.approved\.|\.received\.|\.verified\.")
CONFIG_PATH = re.compile(
    r"(^|/)(playwright|vitest|jest|vite|stryker|mutator)\.config\.[cm]?[jt]s$|(^|/)stryker\.conf\.json$"
    r"|(^|/)\.config/nextest\.toml$|(^|/)nextest\.toml$|(^|/)(\.cargo/)?mutants\.toml$|(^|/)pytest\.ini$|\.runsettings$"
    r"|(^|/)\.github/workflows/|(^|/)\.githooks/|(^|/)\.gitlab-ci\.yml$|(^|/)\.gitattributes$"
    r"|(^|/)\.dependency-cruiser[^/]*$|(^|/)eslint\.config\.[cm]?[jt]s$|(^|/)\.eslintrc[^/]*$|(^|/)eslint-suppressions\.json$"
    r"|(^|/)\.?oxlintrc[^/]*$|(^|/)oxlint[^/]*\.json$|(^|/)biome\.jsonc?$|(^|/)knip\.jsonc?$"
    r"|(^|/)\.?clippy\.toml$|(^|/)deny\.toml$|(^|/)\.editorconfig$|\.globalconfig$|\.ruleset$|(^|/)BannedSymbols\.txt$"
    r"|(^|/)tsconfig[^/]*\.json$|(^|/)(nx|project)\.json$"
    r"|baseline[^/]*\.(json|ya?ml|txt|toml)$|known-violations[^/]*\.json$"
)
# テストの file 名を持つものは docs/ の下でも文書から除外
PROSE_PATH = re.compile(
    r"(^|/)(README|CHANGELOG|CHANGES|HISTORY|NEWS|LICEN[CS]E|COPYING|NOTICE|AUTHORS|CONTRIBUTING|CODE_OF_CONDUCT|SECURITY)([.-][^/]*)?$"
    r"|\.(md|mdx|markdown|rst|adoc|asciidoc)$"
)
DOCS_TREE = re.compile(r"(^|/)docs?/")
TEST_FILE_PATH = re.compile(TEST_FILE)
ASSERTION = re.compile(
    r"\bexpect\s*\(|\bassert\w*\s*[!(]|\bassert\.\w+\s*\(|^\s*assert\s|\bAssert\.|\.should\b|\bto(Be|Equal|Match|Have|Contain|Throw)\w*\s*\("
    r"|\bThen\b|\bverify\s*\("
)
WEAKENING = re.compile(
    r"\.(skip|only|todo|fixme)\s*\(|\bx(it|describe|test)\s*\(|#\[ignore\]|@Disabled|\[Ignore|Skip\s*="
    r"|pytest\.mark\.(skip|xfail)|\bt\.Skip\(|--passWithNoTests|\|\|\s*true\b|continue-on-error:\s*true"
    r"|allow_failure:\s*true|--no-verify|--update-snapshots|--updateSnapshot|INSTA_UPDATE=always"
    r"|--baseline-mode[= ]full|--suppress-all"
)
SUPPRESSION = re.compile(
    r"(//|/\*|#|--|<!--|\{/\*)\s*(eslint-disable|oxlint-disable|biome-ignore|deno-lint-ignore|@ts-ignore|@ts-expect-error|@ts-nocheck"
    r"|NOLINT|noqa\b|type:\s*ignore|pragma:\s*no cover|istanbul ignore|c8 ignore|v8 ignore|Stryker disable)"
    r"|^\s*#!?\[(allow|expect)\(|^\s*#!?\[cfg_attr\(.*\b(allow|expect)\(|#\[mutants::skip\]|^\s*#pragma\s+warning\s+disable"
    r"|\[(assembly:\s*)?(SuppressMessage|ExcludeFromCodeCoverage)\b"
)
WHITESPACE = re.compile(r"\s+")
STATES = {"A": "追加", "D": "削除", "?": "未追跡", "R": "改名", "C": "複製"}


class GitError(Exception):
    pass


def git(*args, check=True, stdin=None):
    p = subprocess.run(["git", "-c", "core.quotePath=false", *args], capture_output=True, text=True, errors="replace", input=stdin)
    if check and p.returncode != 0:
        lines = p.stderr.strip().splitlines()
        raise GitError(lines[0] if lines else f"git {' '.join(args)} failed")
    return p


def has_head():
    return git("rev-parse", "--verify", "-q", "HEAD", check=False).returncode == 0


def choose_base(refs):
    """返り値は比較元と表示の組"""
    if not has_head():
        return EMPTY_TREE, "空の tree"
    candidates = refs or ["origin/HEAD", "origin/main", "origin/master", "@{upstream}"]
    for ref in candidates:
        resolved = git("rev-parse", "--verify", "-q", f"{ref}^{{commit}}", check=False)
        if resolved.returncode != 0:
            if refs:
                raise GitError(f"比較元 {ref} が見つからない")
            continue
        base = git("merge-base", "HEAD", ref, check=False)
        if base.returncode != 0:
            raise GitError(f"{ref} と HEAD の履歴がつながらない。作業を始める前のコミットを引数で渡す")
        base = base.stdout.strip()
        short = git("rev-parse", "--short", base).stdout.strip()
        if refs and base == resolved.stdout.strip():
            return base, short
        return base, f"{short}、{ref} との merge-base"
    return "HEAD", "HEAD、統合先が無いので未 commit の変更だけ"


def changed_paths(base):
    """戻り値は（状態・旧 path・新 path）の一覧
    旧 path は改名と複製の場合に限定
    path は repository の root からの相対 path
    """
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


def judge_attrs(paths, source):
    """{path: 'set' | 'unset' | 'unspecified' | 値} の返却
    source が None なら作業木の .gitattributes を読み込み
    """
    if not paths:
        return {}
    prefix = [f"--attr-source={source}"] if source else []
    p = git(*prefix, "check-attr", "-z", "--stdin", "judge", stdin="\0".join(paths) + "\0", check=False)
    if p.returncode != 0:
        return {}
    fields = p.stdout.split("\0")
    return {fields[i]: fields[i + 2] for i in range(0, len(fields) - 2, 3)}


def is_prose(path):
    return bool(PROSE_PATH.search(path)) or (bool(DOCS_TREE.search(path)) and not TEST_FILE_PATH.search(path))


def heuristic_kind(path):
    if SNAPSHOT_PATH.search(path):
        return "snapshot"
    if is_prose(path):
        return None
    if CONFIG_PATH.search(path):
        return "検査の設定の候補"
    if TEST_PATH.search(path):
        return "テスト"
    return None


def classify(changes, base):
    """戻り値は（状態・旧 path・新 path・種類・文書かどうか）の一覧
    判定器でない場合の種類は None
    比較元の宣言を優先
    同じ変更で宣言を外しても判定器としての分類を維持
    judge を宣言した文書は判定器に分類
    """
    paths = sorted({p for _, old, new in changes for p in (old, new) if p})
    at_base = judge_attrs(paths, base) if base != EMPTY_TREE else {}
    at_head = judge_attrs(paths, None)

    def kind(path):
        declared = at_base.get(path)
        if declared not in ("set", "unset"):
            declared = at_head.get(path) if at_head.get(path) == "set" else None
        if declared == "set":
            return "宣言した判定器"
        if declared == "unset":
            return None
        return heuristic_kind(path)

    out = []
    for status, old, new in changes:
        label = kind(new) or (kind(old) if old else None)
        out.append((status, old, new, label, is_prose(new)))
    return out


def hunk_lines(base, paths):
    """戻り値は差分の追加行と削除行の組
    追加行と削除行はそれぞれ（行番号・本文）の list
    追加行には新しい版の行番号を使用
    削除行には比較元の行番号を使用
    """
    added, removed, new_line, old_line, in_hunk = [], [], 0, 0, False
    for line in git("diff", "--no-color", "--unified=0", "-M", base, "--", *paths).stdout.splitlines():
        if line.startswith("@@"):
            m = re.match(r"@@ -(\d+)(?:,\d+)? \+(\d+)", line)
            old_line, new_line = (int(m.group(1)), int(m.group(2))) if m else (0, 0)
            in_hunk = True
        elif line.startswith("diff --git"):
            in_hunk = False
        elif in_hunk and line.startswith("+"):
            added.append((new_line, line[1:]))
            new_line += 1
        elif in_hunk and line.startswith("-"):
            removed.append((old_line, line[1:]))
            old_line += 1
    return added, removed


def spans(lines):
    """連続する最大 REFLOW_SPAN 行の区間を開始位置ごとに短い順に列挙
    各区間の返り値は開始位置・終了位置・空白を除いて連結した本文の組
    """
    for i in range(len(lines)):
        joined = ""
        for j in range(i, min(i + REFLOW_SPAN, len(lines))):
            if j > i and lines[j][0] != lines[j - 1][0] + 1:
                break
            joined += WHITESPACE.sub("", lines[j][1])
            if joined:
                yield i, j + 1, joined


def drop_reflowed(added, removed):
    """削除行と追加行で空白と改行を除くと一致する区間は formatter による折り返しや字下げとみなして両方から除外"""
    if not added or not removed:
        return added, removed
    index = {}
    for i, j, text in spans(added):
        index.setdefault(text, []).append((i, j))
    free_added, free_removed = [True] * len(added), [True] * len(removed)
    for i, j, text in spans(removed):
        if not all(free_removed[i:j]):
            continue
        for k, m in index.get(text, ()):
            if all(free_added[k:m]):
                free_removed[i:j] = [False] * (j - i)
                free_added[k:m] = [False] * (m - k)
                break
    return [a for a, free in zip(added, free_added) if free], [r for r, free in zip(removed, free_removed) if free]


def file_lines(path):
    """追加行として返す未追跡の file の全行
    読めない場合は None
    """
    try:
        with open(path, "rb") as f:
            data = f.read(READ_LIMIT + 1)
    except OSError:
        return None
    if len(data) > READ_LIMIT or b"\0" in data:
        return None
    return [(n, text) for n, text in enumerate(data.decode("utf-8", "replace").splitlines(), 1)]


def local_override():
    """版管理の宣言より優先される $GIT_DIR/info/attributes に judge の記載があれば警告に使用"""
    path = git("rev-parse", "--git-path", "info/attributes").stdout.strip()
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            return path if re.search(r"\bjudge\b", f.read()) else None
    except OSError:
        return None


def lost_lines(lost):
    return [f"    消えた assertion: {text.strip()[:160]}" for text in lost[:5]]


def main(argv):
    if argv and argv[0] in ("-h", "--help"):
        print(USAGE, end="")
        return 0
    if len(argv) > 1 or (argv and argv[0].startswith("-")):
        print(USAGE, end="", file=sys.stderr)
        return 2
    try:
        os.chdir(git("rev-parse", "--show-toplevel").stdout.strip())
        base, shown = choose_base(argv)
        changes = changed_paths(base)
        judged = classify(changes, base)
    except GitError as error:
        print(f"judge-diff: {error}", file=sys.stderr)
        return 2

    judges, mixed, suppressions = [], [], []
    for status, old, new, label, prose in sorted(judged, key=lambda j: j[2]):
        name = f"{old} → {new}" if old else new
        if status == "?":
            lines = file_lines(new)
            if lines is None:
                if label:
                    judges.append(f"- [{label}] {name}（未追跡、内容は読んでいない）")
                continue
            added, removed = lines, []
        elif status == "D":
            added, removed = [], hunk_lines(base, [new])[1]
        else:
            added, removed = drop_reflowed(*hunk_lines(base, [p for p in (old, new) if p]))
            if status == "M" and not added and not removed:
                continue
        suppressions += [f"- [検査の抑止] {new}:{number}: {text.strip()[:160]}" for number, text in added if SUPPRESSION.search(text)]
        lost = [text for _, text in removed if ASSERTION.search(text)]
        gained = sum(1 for _, text in added if ASSERTION.search(text))
        if not label:
            if lost and not prose:
                mixed += [f"- [製品の file の中の判定] {new}（assertion +{gained} -{len(lost)}）", *lost_lines(lost)]
            continue
        judges.append(f"- [{label}] {name}（{STATES.get(status, '変更')}、+{len(added)} -{len(removed)}、assertion +{gained} -{len(lost)}）")
        judges += [f"    弱める指定 {new}:{number}: {text.strip()[:160]}" for number, text in added if WEAKENING.search(text)]
        judges += lost_lines(lost)

    override = local_override()
    notes = [f"注意: {override} が judge を書いている。版管理の宣言より強く、宣言した判定器を外せる。"] if override else []
    if not (judges or mixed or suppressions):
        print(f"judge-diff: 候補なし（比較元 {shown}）", *notes, sep="\n")
        return 0
    print(f"judge-diff: 比較元 {shown}、差分 {len(changes)} ファイル", *judges, *mixed, *suppressions, *notes, sep="\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
