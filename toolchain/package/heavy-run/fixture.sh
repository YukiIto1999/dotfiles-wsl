#!/usr/bin/env bash
set -euo pipefail

# heavy-run accept を実際の git の作業木で起こし、取り出す内容、再利用の鍵、worktree の後片付けを確かめる。
# HEAVY_RUN は heavy-run の実行 file。作業は呼んだ directory の中だけで行う。
: "${HEAVY_RUN:?HEAVY_RUN must point to heavy-run}"
root=$PWD
export HOME=$root/home XDG_CACHE_HOME=$root/cache GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=$root/home/.gitconfig
unset HEAVY_RUN_SCOPE
mkdir -p "$HOME"
git config --global user.name fixture
git config --global user.email fixture@example.invalid
git config --global init.defaultBranch main

repo=$root/work/repo
runs=$root/runs
seen=$root/seen
mkdir -p "$repo/sub"
git -C "$repo" init -q
printf 'committed\n' >"$repo/a.txt"
printf 'ignored.txt\n' >"$repo/.gitignore"
git -C "$repo" add a.txt .gitignore
git -C "$repo" commit -qm init
printf 'modified\n' >>"$repo/a.txt"
printf 'untracked\n' >"$repo/sub/new.txt"
printf 'v1\n' >"$repo/ignored.txt"

fail() {
  printf '%s\n' "$*" >&2
  exit 1
}

# 受入の模型。走った回数を数え、走った場所と見えた内容を控え、ACCEPT_STATUS で終わる。
# build の sandbox には /usr/bin/env が無いので、shebang に頼らず bash で起動する
cat >"$root/accept.sh" <<'SCRIPT'
echo run >>"$RUNS"
{ pwd; cat ../a.txt new.txt; [[ -e ../ignored.txt ]] && echo has-ignored; } >"$SEEN"
echo "accept output"
exit "${ACCEPT_STATUS:-0}"
SCRIPT
export RUNS=$runs SEEN=$seen

accept() {
  (cd "$repo/sub" && "$HEAVY_RUN" accept --memory 1 "$@" -- bash "$root/accept.sh") >"$root/out" 2>&1
}
count() { [[ -f "$runs" ]] && wc -l <"$runs" || echo 0; }

status_before=$(git -C "$repo" status --porcelain)

accept || fail "first accept failed: $(cat "$root/out")"
[[ $(count) -eq 1 ]] || fail "first accept did not run once"
grep -qx 'modified' "$seen" || fail "uncommitted change not in the worktree"
grep -qx 'untracked' "$seen" || fail "untracked file not in the worktree"
! grep -qx 'has-ignored' "$seen" || fail "ignored file leaked into the worktree"
ran_in=$(head -1 "$seen")
[[ "$ran_in" == "$root/work/.heavy-run-repo-"*/sub ]] || fail "did not run in a sibling worktree: $ran_in"
[[ ! -e "${ran_in%/sub}" ]] || fail "worktree was not removed"
[[ $(git -C "$repo" worktree list | wc -l) -eq 1 ]] || fail "worktree still registered"
[[ "$(git -C "$repo" status --porcelain)" == "$status_before" ]] || fail "real index changed"
grep -q 'accept output' "$root/out" || fail "command output not shown"

accept || fail "reused accept failed"
[[ $(count) -eq 1 ]] || fail "identical content ran again"
grep -q '再利用' "$root/out" || fail "reuse not reported"

printf 'v2\n' >"$repo/ignored.txt"
accept || fail "accept after ignored change failed"
[[ $(count) -eq 1 ]] || fail "ignored file changed the key"

accept --rerun || fail "rerun failed"
[[ $(count) -eq 2 ]] || fail "--rerun did not run"

printf 'changed\n' >"$repo/sub/new.txt"
ACCEPT_STATUS=3 accept && fail "failing accept reported success"
[[ $(count) -eq 3 ]] || fail "changed content did not run"
ACCEPT_STATUS=3 accept && fail "failure was reused"
[[ $(count) -eq 4 ]] || fail "failure was cached"
[[ $(git -C "$repo" worktree list | wc -l) -eq 1 ]] || fail "failed run left its worktree"

# 打ち切りで残った worktree（作った process がいない）は次の走行が消す
git -C "$repo" worktree add -q --detach "$root/work/.heavy-run-repo-999999999" HEAD
accept || fail "accept with a stale worktree failed"
[[ $(count) -eq 5 ]] || fail "accept after a failure did not run"
[[ ! -e "$root/work/.heavy-run-repo-999999999" ]] || fail "stale worktree was not removed"

# 外側の heavy-run の scope の中では取り出さずにその場で走らせ、記録しない
HEAVY_RUN_SCOPE=verify accept || fail "nested accept failed"
[[ $(count) -eq 6 ]] || fail "nested accept did not run"
[[ $(head -1 "$seen") == "$repo/sub" ]] || fail "nested accept did not run in place"

echo "heavy-run fixture: ok"
