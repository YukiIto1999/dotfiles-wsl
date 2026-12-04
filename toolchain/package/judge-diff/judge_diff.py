"""統合先からの差分で、変わった判定器（テスト、期待値、snapshot、検査の規則と設定）の候補と、検査の抑止を挙げる。

受入の報告で「同じ変更の中で変えた判定器」を作業者の要約でなく差分から挙げるための道具。
合否は決めない。終了 status は、比較元や worktree を用意できないときだけ 0 以外になる。
"""

import os
import re
import shutil
import subprocess
import sys

USAGE = """usage: judge-diff [--rejudge DIR] [BASE]

BASE（統合先の branch か作業の起点）からの差分（未 commit と未追跡を含む）で、変わった判定器の候補と、
足した検査の抑止（eslint-disable、#[allow]、#pragma warning disable など）を挙げる。合否は決めない。
BASE を省くと、origin/HEAD、origin/main、origin/master、upstream の順に、最初に見つかったものとの merge-base を使う。
どれも無ければ HEAD を比較元にし、未 commit の変更だけを見たと表示する。

判定器は、比較元の版の .gitattributes で `judge` の属性を持つ path と、テスト、snapshot、検査の規則や設定の path の型で決める。
比較元で `-judge` と宣言した path は型に当たっても判定器にしない。同じ変更で宣言を外しても、比較元の宣言で判定する。
製品の file の中で消えた assertion（Rust の #[cfg(test)] など）も別に挙げる。

--rejudge DIR: repository の外の新しい DIR に git worktree を作り、候補（HEAD と未 commit の変更と未追跡の file）を置いたうえで、
比較元に既にあったテスト、snapshot、宣言した判定器のうち変えたものと消したものを比較元の内容に戻す（改名は新しい path に旧い内容を書く）。
そこで project の検査を走らせると、落ちた項目が「期待値を変えた箇所」になる。旧い判定器の合格は求めない。
検査の設定の候補と製品の file の中のテストは戻さないので、差分で確かめる。終わったら `git worktree remove --force DIR` で消す。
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
    r"(^|/)(playwright|vitest|jest|vite|stryker|mutator)\.config\.[cm]?[jt]s$|(^|/)stryker\.conf\.json$"
    r"|(^|/)\.config/nextest\.toml$|(^|/)nextest\.toml$|(^|/)(\.cargo/)?mutants\.toml$|(^|/)pytest\.ini$|\.runsettings$"
    r"|(^|/)\.github/workflows/|(^|/)\.githooks/|(^|/)\.gitlab-ci\.yml$|(^|/)\.gitattributes$"
    r"|(^|/)\.dependency-cruiser[^/]*$|(^|/)eslint\.config\.[cm]?[jt]s$|(^|/)\.eslintrc[^/]*$|(^|/)eslint-suppressions\.json$"
    r"|(^|/)\.?oxlintrc[^/]*$|(^|/)oxlint[^/]*\.json$|(^|/)biome\.jsonc?$|(^|/)knip\.jsonc?$"
    r"|(^|/)\.?clippy\.toml$|(^|/)deny\.toml$|(^|/)\.editorconfig$|\.globalconfig$|\.ruleset$|(^|/)BannedSymbols\.txt$"
    r"|(^|/)tsconfig[^/]*\.json$|(^|/)(nx|project)\.json$"
    r"|baseline[^/]*\.(json|ya?ml|txt|toml)$|known-violations[^/]*\.json$"
)
ASSERTION = re.compile(
    r"\bexpect\s*\(|\bassert\w*\s*[!(]|^\s*assert\s|\bAssert\.|\.should\b|\bto(Be|Equal|Match|Have|Contain|Throw)\w*\s*\("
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
RESTORABLE = {"テスト", "snapshot", "宣言した判定器"}
STATES = {"A": "追加", "D": "削除", "?": "未追跡", "R": "改名", "C": "複製"}


class GitError(Exception):
    pass


def git(*args, check=True, stdin=None):
    p = subprocess.run(["git", "-c", "core.quotePath=false", *args], capture_output=True, text=True, input=stdin)
    if check and p.returncode != 0:
        lines = p.stderr.strip().splitlines()
        raise GitError(lines[0] if lines else f"git {' '.join(args)} failed")
    return p


def has_head():
    return git("rev-parse", "--verify", "-q", "HEAD", check=False).returncode == 0


def choose_base(refs):
    """(比較元, 説明) を返す。"""
    if not has_head():
        return EMPTY_TREE, "まだ commit が無いので、空の tree から"
    candidates = refs or ["origin/HEAD", "origin/main", "origin/master", "@{upstream}"]
    for ref in candidates:
        if git("rev-parse", "--verify", "-q", ref, check=False).returncode != 0:
            if refs:
                raise GitError(f"比較元 {ref} が見つからない")
            continue
        base = git("merge-base", "HEAD", ref, check=False)
        if base.returncode != 0:
            raise GitError(f"{ref} と HEAD の履歴がつながらない。統合先か作業の起点を引数で渡す")
        return base.stdout.strip(), f"{ref} との merge-base"
    return "HEAD", "統合先の branch が見つからないので HEAD（未 commit の変更だけ）。commit 済みの変更も見るなら統合先か作業の起点を引数で渡す"


def changed_paths(base):
    """[(状態, 旧 path, 新 path)] を返す。旧 path は改名と複製だけ。path は repository の root からの相対。"""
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
    """{path: 'set' | 'unset' | 'unspecified' | 値} を返す。source が None なら作業木の .gitattributes を読む。"""
    if not paths:
        return {}
    prefix = [f"--attr-source={source}"] if source else []
    p = git(*prefix, "check-attr", "-z", "--stdin", "judge", stdin="\0".join(paths) + "\0", check=False)
    if p.returncode != 0:
        return {}
    fields = p.stdout.split("\0")
    return {fields[i]: fields[i + 2] for i in range(0, len(fields) - 2, 3)}


def heuristic_kind(path):
    if SNAPSHOT_PATH.search(path):
        return "snapshot"
    if CONFIG_PATH.search(path):
        return "検査の設定の候補"
    if TEST_PATH.search(path):
        return "テスト"
    return None


def classify(changes, base):
    """判定器と判定した変更に種類を付けて返す。比較元の宣言を優先し、同じ変更で外した宣言では外さない。"""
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
        out.append((status, old, new, label))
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


def file_lines(path):
    """未追跡の file の全行を追加行として返す。読めなければ None。"""
    try:
        with open(path, "rb") as f:
            data = f.read(READ_LIMIT + 1)
    except OSError:
        return None
    if len(data) > READ_LIMIT or b"\0" in data:
        return None
    return [(n, text) for n, text in enumerate(data.decode("utf-8", "replace").splitlines(), 1)]


def local_override():
    """$GIT_DIR/info/attributes は版管理の宣言より強いので、judge を書いていれば警告に使う。"""
    path = git("rev-parse", "--git-path", "info/attributes").stdout.strip()
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            return path if re.search(r"\bjudge\b", f.read()) else None
    except OSError:
        return None


def rejudge(directory, base, judged):
    """候補を置いた worktree を作り、比較元に既にあった判定器の変更と削除を比較元の内容に戻す。

    戻すのはテスト、snapshot、宣言した判定器だけ。改名は新しい path に比較元の内容を書く。(戻した path, 戻さなかった path) を返す。
    """
    targets = [(status, old, new) for status, old, new, label in judged if label in RESTORABLE and status in "MDRT"]
    skipped = sorted(new for status, old, new, label in judged if label and label not in RESTORABLE and status in "MDRT")
    if not targets:
        return [], skipped
    top = os.getcwd()
    if os.path.commonpath([top, directory]) == top:
        raise GitError(f"{directory} は repository の中にある。repository の外の新しい path を渡す")
    if os.path.exists(directory):
        raise GitError(f"{directory} が既にある。新しい path を渡す")
    untracked = [p for p in git("ls-files", "-z", "--others", "--exclude-standard").stdout.split("\0") if p]
    patch = subprocess.run(["git", "diff", "--binary", "HEAD"], capture_output=True, check=True).stdout
    git("worktree", "add", "--detach", directory, "HEAD")
    try:
        if patch:
            subprocess.run(["git", "-C", directory, "apply", "--whitespace=nowarn"], input=patch, check=True)
        for path in untracked:
            target = os.path.join(directory, path)
            os.makedirs(os.path.dirname(target) or ".", exist_ok=True)
            shutil.copy2(path, target, follow_symlinks=False)
        restored = []
        for status, old, new in targets:
            if status == "R":
                content = subprocess.run(["git", "show", f"{base}:{old}"], capture_output=True, check=True).stdout
                with open(os.path.join(directory, new), "wb") as f:
                    f.write(content)
                restored.append(f"{new}（比較元の {old} の内容）")
            else:
                git("-C", directory, "checkout", base, "--", new)
                restored.append(new)
    except (GitError, subprocess.CalledProcessError, OSError):
        git("worktree", "remove", "--force", directory, check=False)
        raise
    return restored, skipped


def main(argv):
    if argv and argv[0] in ("-h", "--help"):
        print(USAGE, end="")
        return 0
    directory = None
    if argv and argv[0] == "--rejudge":
        if len(argv) < 2:
            print(USAGE, end="", file=sys.stderr)
            return 2
        directory, argv = os.path.abspath(argv[1]), argv[2:]
    try:
        os.chdir(git("rev-parse", "--show-toplevel").stdout.strip())
        base, how = choose_base(argv[:1])
        changes = changed_paths(base)
        judged = classify(changes, base)
    except GitError as error:
        print(f"judge-diff: {error}", file=sys.stderr)
        return 2

    judges = [j for j in judged if j[3]]
    print(f"比較元: {base}（{how}）  差分: {len(changes)} ファイル  変えた判定器の候補: {len(judges)} ファイル")
    unread, suppressions, mixed, existing = [], [], [], 0
    for status, old, new, label in sorted(judged, key=lambda j: j[2]):
        name = f"{old} → {new}" if old else new
        if status == "?":
            lines = file_lines(new)
            if lines is None:
                if label:
                    unread.append(new)
                    print(f"- [{label}] {name}（未追跡、内容は読んでいない）")
                continue
            added, removed = lines, []
        elif status == "D":
            added, removed = [], hunk_lines(base, [new])[1]
        else:
            added, removed = hunk_lines(base, [p for p in (old, new) if p])
        suppressions += [(new, number, text) for number, text in added if SUPPRESSION.search(text)]
        lost = [text for _, text in removed if ASSERTION.search(text)]
        gained = [text for _, text in added if ASSERTION.search(text)]
        if not label:
            if lost:
                mixed.append((new, len(gained), lost))
            continue
        existing += label in RESTORABLE and status in "MDRT"
        print(f"- [{label}] {name}（{STATES.get(status, '変更')}、+{len(added)} -{len(removed)}、assertion +{len(gained)} -{len(lost)}）")
        for number, text in added:
            if WEAKENING.search(text):
                print(f"    弱める指定 {new}:{number}: {text.strip()[:160]}")
        for text in lost[:5]:
            print(f"    消えた assertion: {text.strip()[:160]}")
    for path, gained, lost in mixed:
        print(f"- [製品の file の中の判定] {path}（assertion +{gained} -{len(lost)}。同じ file のテストは --rejudge で戻さない）")
        for text in lost[:5]:
            print(f"    消えた assertion: {text.strip()[:160]}")
    for path, number, text in suppressions:
        print(f"- [検査の抑止] {path}:{number}: {text.strip()[:160]}")
    print("判定器は比較元の .gitattributes の judge 属性と path の型で選んだ候補。package.json の script や flake の checks のような検査の入口は、宣言しない限りここに出ない。")
    override = local_override()
    if override:
        print(f"注意: {override} が judge を書いている。この file は版管理の宣言より強く、宣言した判定器を外せる。")
    if unread:
        print(f"内容を読んでいないファイル（バイナリか {READ_LIMIT // 1024 // 1024} MB 超）: {len(unread)} 件")
    if existing and base != EMPTY_TREE and directory is None:
        print(f"比較元に既にあった判定器を {existing} ファイル変えた。比較元の判定器で候補を判定するには: judge-diff --rejudge <repository の外の新しい dir> {argv[0] if argv else ''}".rstrip())
    if directory:
        try:
            restored, skipped = rejudge(directory, base, judged)
        except (GitError, subprocess.CalledProcessError, OSError) as error:
            print(f"judge-diff: worktree を用意できない: {error}", file=sys.stderr)
            return 2
        if not restored:
            print("比較元に既にあった判定器（テスト、snapshot、宣言した判定器）の変更が無いので、worktree は作っていない。")
        else:
            print(f"{directory} に候補を置き、次を比較元の内容に戻した: {', '.join(restored)}")
            print("そこで project の検査を走らせ、落ちた項目ごとに出所を書く。旧い判定器の合格は求めない。依存の install と build は worktree ごとに要る。")
            print(f"終わったら: git worktree remove --force {directory}")
        if skipped:
            print(f"検査の設定の候補は戻していない（差分で確かめる）: {', '.join(skipped)}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
