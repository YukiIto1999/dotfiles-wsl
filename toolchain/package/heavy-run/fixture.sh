#!/usr/bin/env bash
set -euo pipefail

# 実際の git の作業木での heavy-run accept の動作確認
# 確認項目は取り出す内容・再利用の鍵・一時的な clone の後片付け
# HEAVY_RUN は heavy-run の実行 file
# 作業範囲は呼び出し元の directory 内に限定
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
git -C "$repo" tag v1
git -C "$repo" update-ref refs/remotes/origin/main HEAD
git -C "$repo" remote add origin https://example.invalid/repo.git
printf 'modified\n' >>"$repo/a.txt"
printf 'untracked\n' >"$repo/sub/new.txt"
printf 'v1\n' >"$repo/ignored.txt"

fail() {
  printf '%s\n' "$*" >&2
  exit 1
}

# ACCEPT_STATUS で終了する受入の模型
# 実行回数の集計
# 実行場所とそこで見えた内容の記録
# build の sandbox に /usr/bin/env がないため shebang に頼らず bash で起動
cat >"$root/accept.sh" <<'SCRIPT'
echo run >>"$RUNS"
{ pwd; cat ../a.txt new.txt; [[ -e ../ignored.txt ]] && echo has-ignored; } >"$SEEN"
{ git -C "$REPO" worktree list | wc -l; git rev-parse v1 origin/main main; git remote get-url origin; git status --porcelain; } >"$SEEN.git"
echo "accept output"
exit "${ACCEPT_STATUS:-0}"
SCRIPT
export RUNS=$runs SEEN=$seen REPO=$repo

accept() {
  (cd "$repo/sub" && "$HEAVY_RUN" accept --memory 1 --reuse refs/remotes/origin/main "$@" -- bash "$root/accept.sh") >"$root/out" 2>&1
}
count() { [[ -f "$runs" ]] && wc -l <"$runs" || echo 0; }

status_before=$(git -C "$repo" status --porcelain)

accept || fail "first accept failed: $(cat "$root/out")"
[[ $(count) -eq 1 ]] || fail "first accept did not run once"
grep -qx 'modified' "$seen" || fail "uncommitted change not in the clone"
grep -qx 'untracked' "$seen" || fail "untracked file not in the clone"
! grep -qx 'has-ignored' "$seen" || fail "ignored file leaked into the clone"
ran_in=$(head -1 "$seen")
[[ "$ran_in" == "$root/work/.heavy-run-repo-"*/sub ]] || fail "did not run in a sibling clone: $ran_in"
[[ ! -e "${ran_in%/sub}" ]] || fail "clone was not removed"
# 実行中も元の repository への worktree の登録なし
# 元と同じに見える ref と remote
# 取り出した木の clean な状態
head=$(git -C "$repo" rev-parse HEAD)
printf '%s\n' 1 "$head" "$head" "$head" https://example.invalid/repo.git | cmp - "$seen.git" ||
  fail "unexpected Git state in the clone: $(cat "$seen.git")"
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
! compgen -G "$root/work/.heavy-run-repo-*" >/dev/null || fail "failed run left its clone"

# 名前と存在しない PID だけが一致する無関係な directory は回収対象外
mkdir "$root/work/.heavy-run-repo-999999999"
echo unrelated >"$root/work/.heavy-run-repo-999999999/data"
accept || fail "accept after a failure failed"
[[ $(count) -eq 5 ]] || fail "accept after a failure did not run"
grep -qx unrelated "$root/work/.heavy-run-repo-999999999/data" || fail "unowned directory removed"

# 外側の heavy-run の scope 内では取り出さずにその場で実行
# この実行は記録の対象外
HEAVY_RUN_SCOPE=verify accept || fail "nested accept failed"
[[ $(count) -eq 6 ]] || fail "nested accept did not run"
[[ $(head -1 "$seen") == "$repo/sub" ]] || fail "nested accept did not run in place"

# ファイルが同じでも比較元によって異なる結果
# 無関係な tag を追加しても再利用できるように結果を保持
git -C "$repo" tag unrelated
accept || fail "accept after tag creation failed"
[[ $(count) -eq 6 ]] || fail "unrelated tag invalidated reuse"
compare() {
  (cd "$repo" && "$HEAVY_RUN" accept --memory 1 "$@" -- git cat-file -e origin/main:a.txt) >"$root/out" 2>&1
}
compare --reuse refs/remotes/origin/main || fail "initial comparison failed"
compare || fail "comparison without declared inputs failed"
empty=$(git -C "$repo" commit-tree "$(git -C "$repo" mktree </dev/null)" -m empty)
git -C "$repo" update-ref refs/remotes/origin/main "$empty"
compare --reuse refs/remotes/origin/main && fail "reused a pass for the wrong base"
grep -q 'origin/main' "$root/out" || fail "comparison did not reach git cat-file"
compare && fail "reused a pass with unknown inputs"
git -C "$repo" update-ref refs/remotes/origin/main "$head"
ACCEPT_STATUS=4 accept --rerun && fail "forced failure hidden"
accept || fail "retry after forced failure failed"
[[ $(count) -eq 8 ]] || fail "stale pass survived a failed rerun"

status=0
compare --rerun || status=$?
[[ $status == 2 ]] || fail "forced rerun without a cache key ignored"
status=0
compare --reuse refs/remotes/origin/missing || status=$?
[[ $status == 2 ]] || fail "missing reference not reported as an input error"
tree_only() {
  (cd "$repo" && "$HEAVY_RUN" accept --memory 1 --reuse tree -- tee -a "$runs" <<<ran) >"$root/out" 2>&1
}
tree_only || fail "tree-only accept failed"
tree_only || fail "tree-only reuse failed"
[[ $(count) -eq 9 ]] || fail "identical tree-only input not reused"

mkfifo "$root/ready" "$root/release"
exec 7<>"$root/ready" 6<>"$root/release"
# 後発の --rerun が取り消した記録は先発が合格しても復活不可
cat >"$root/overlap.sh" <<'SCRIPT'
set -eu
if [[ -n "${HOLD_PASS:-}" ]]; then
  echo ready >"$1/ready"
  read -rt 60 _ <"$1/release"
fi
exit "${ACCEPT_STATUS:-0}"
SCRIPT
overlap() {
  (cd "$repo" && "$HEAVY_RUN" accept --memory 1 --reuse tree "$@" -- bash "$root/overlap.sh" "$root")
}
HOLD_PASS=1 overlap &
earlier=$!
IFS= read -rt 60 _ <&7 || fail "earlier accept did not start"
status=0
ACCEPT_STATUS=4 overlap --rerun || status=$?
echo 'done' >&6
wait "$earlier" || fail "earlier accept lost its result"
[[ $status == 4 ]] || fail "concurrent rerun hid a failure"
status=0
ACCEPT_STATUS=5 overlap || status=$?
[[ $status == 5 ]] || fail "earlier accept restored a revoked pass"

# 親が強制終了しても子が使っている書き込み不可の生成物は保持
# 子の終了後は再利用の経路でも回収
cat >"$root/build.sh" <<'SCRIPT'
set -eu
mkdir -p build/locked
echo active >build/result
echo generated >build/locked/data
chmod 000 build/locked
chmod a-w build
pwd >"$1/location"
exec 9<&-
echo ready >"$1/ready"
read -rt 60 _ <"$1/release"
grep -qx active build/result
echo finished >"$1/finished"
SCRIPT
(
  cd "$repo"
  exec "$HEAVY_RUN" accept --memory 1 -- bash "$root/build.sh" "$root"
) &
owner=$!
IFS= read -rt 60 _ <&7 || fail "concurrent accept did not start"
clone=$(cat "$root/location")
locks=("$XDG_CACHE_HOME"/heavy-run/accept/.run-*)
[[ ${#locks[@]} == 1 && -d ${locks[0]} ]] || fail "missing run lock"
kill -KILL "$owner"
wait "$owner" 2>/dev/null || :
accept || fail "parallel accept failed"
grep -qx active "$clone/build/result" || fail "active clone removed"
echo 'done' >&6
exec 7>&- 6>&-
flock -w 60 "${locks[0]}" true || fail "concurrent accept did not exit"
grep -qx finished "$root/finished" || fail "the orphaned job did not finish"
mv "$repo" "$root/moved"
repo=$root/moved
mv "$clone" "$clone.saved"
mkdir "$clone"
echo unrelated >"$clone/data"
tree_only || fail "unverified directory blocked a new run"
grep -qx unrelated "$clone/data" || fail "replacement directory removed"
rm "$clone/data"
rmdir "$clone"
mv "$clone.saved" "$clone"
tree_only || fail "accept after interrupted job failed"
[[ ! -e "$clone" ]] || fail "unused clone survived interruption"

# 更新時刻が index と同じで長さも変わらなくても書き換え後の内容を取り出せるかの確認
# 時計の刻みや実行速度に依存しない検証
git -C "$repo" config core.trustctime false
printf 'old\n' >"$repo/racy"
touch -d '@1700000000' "$repo/racy"
git -C "$repo" add racy
touch -r "$repo/racy" "$repo/.git/index"
printf 'new\n' >"$repo/racy"
touch -r "$repo/.git/index" "$repo/racy"
(cd "$repo" && "$HEAVY_RUN" accept --memory 1 -- grep -qx new racy) ||
  fail "accepted the staged content instead of the same-size change"

echo "heavy-run fixture: ok"
