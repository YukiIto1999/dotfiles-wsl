# 重い走行を自分の systemd の scope に置いて走らせる（docs/tools.md の「重い走行」）。
# project の受入の入口が自分でこれを呼べば、置き場が呼んだ agent の選択に依らない。
#   heavy-run verify --memory <GB> -- <command>...   検証。agents.slice、メモリの上限つき
#   heavy-run accept --memory <GB> [--rerun] -- <command>...
#       受入。verify と同じ置き場で、作業木の今の内容（未コミットと追跡外を含み、ignore を除く）を一時の clone に取り出して走らせ、
#       走行の後に clone を消す。worktree は Orca が一元管理するので登録しない。合格は内容と command を鍵に $XDG_CACHE_HOME/heavy-run/accept へ記録し、同じ鍵なら走らせずに再利用する
#   heavy-run analysis [--runtime <秒>] -- <command>...
#       分析。agents-analysis.slice。全体の時間の上限は既定で置かない。止まった走行は command が出力か進みの途切れで止める。
#       --runtime は負荷の下で測った所要から決めた秒数があるときだけ渡し、渡せば RuntimeMaxSec になる
# user の systemd が無い環境（CI、container）では scope を作らずに実行する。heavy-run の scope の中から呼んだ走行は、そのまま実行する。
set -euo pipefail

usage() {
  cat >&2 <<'USAGE'
usage: heavy-run verify --memory <GB> -- <command>...
       heavy-run accept --memory <GB> [--rerun] -- <command>...
       heavy-run analysis [--runtime <seconds>] -- <command>...
USAGE
  exit 2
}

[[ $# -ge 1 ]] || usage
kind="$1"
shift
memory=""
runtime=""
rerun=false
while [[ $# -gt 0 && "$1" != "--" ]]; do
  case "$1" in
    --memory) memory="${2:?--memory needs GB}"; shift 2 ;;
    --runtime) runtime="${2:?--runtime needs seconds}"; shift 2 ;;
    --rerun) rerun=true; shift ;;
    *) usage ;;
  esac
done
[[ "${1:-}" == "--" ]] || usage
shift
[[ $# -ge 1 ]] || usage

case "$kind" in
  verify | accept)
    [[ "$memory" =~ ^[0-9]+$ ]] || { echo "heavy-run: $kind needs --memory <GB>" >&2; exit 2; }
    # 検証は同じ slice のセッションの scope（既定の重み 100）より重くし、セッションの scope で回る build や学習のループに譲らせる。
    # 4 コアで受入の模型を、同じ slice で CPU を使い切る重み 100 の scope と並べた試作（2026-12-16、各 8 回）で、所要の中央値は
    # 単独 4.7 秒に対し重み 100 で 10.8 秒、400 で 6.6 秒、時間に依存するテストの最悪は 1.00 秒（上限 1 秒）と 0.68 秒だった。
    # 検証どうしは対等で、待たせずに始める
    properties=(--slice=agents.slice -p "MemoryMax=${memory}G" -p MemorySwapMax=0 -p CPUWeight=400)
    ;;
  analysis)
    properties=(--slice=agents-analysis.slice -p TimeoutStopSec=30)
    if [[ -n "$runtime" ]]; then
      [[ "$runtime" =~ ^[0-9]+$ ]] || { echo "heavy-run: --runtime must be seconds" >&2; exit 2; }
      properties+=(-p "RuntimeMaxSec=${runtime}")
    fi
    ;;
  *) usage ;;
esac

nested=false
[[ -n "${HEAVY_RUN_SCOPE:-}" ]] && nested=true
if $nested || ! systemctl --user show --property=Version >/dev/null 2>&1; then
  # 外側の scope の上限をそのまま使う。入れ子の scope は作らない
  run=("$@")
else
  # 呼び手の cgroup。dotfiles-doctor は、呼び手の残る走行を置き去りの process と区別する
  owner=$(sed -n 's/^0:://p' /proc/self/cgroup 2>/dev/null || true)
  run=(systemd-run --user --scope --quiet --collect "${properties[@]}" -- env HEAVY_RUN_SCOPE="$kind" HEAVY_RUN_OWNER="$owner" choom -n 500 -- "$@")
fi

# 入れ子の受入は外側が取り出した clone の中で走っているので、そのまま実行する
if [[ "$kind" != accept ]] || $nested; then
  exec "${run[@]}"
fi

top=$(git rev-parse --show-toplevel 2>/dev/null) || { echo "heavy-run: accept は git の作業木の中で呼ぶ" >&2; exit 2; }
prefix=$(git rev-parse --show-prefix)

cache="${XDG_CACHE_HOME:-$HOME/.cache}/heavy-run/accept"
mkdir -p "$cache"
find "$cache" -mindepth 1 -maxdepth 1 -mtime +30 -exec rm -rf {} +
scratch=$(mktemp -d "$cache/.run-XXXXXX")
copy=""
discard() {
  rm -rf "$1" 2>/dev/null || { chmod -R u+w "$1" 2>/dev/null || true; rm -rf "$1"; }
}
cleanup() {
  cd "$top"
  [[ -z "$copy" ]] || discard "$copy"
  rm -rf "$scratch"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# 鍵は作業木の内容の tree。本物の index を変えないよう、写しの index に追跡外も加えて tree を書く
index=$(git rev-parse --path-format=absolute --git-path index)
[[ -f "$index" ]] && cp "$index" "$scratch/index"
GIT_INDEX_FILE="$scratch/index" git -C "$top" add -A
tree=$(GIT_INDEX_FILE="$scratch/index" git -C "$top" write-tree)
command_text=$(printf '%q ' "$@")
system=$(readlink -f /run/current-system 2>/dev/null || true)
key=$(printf 'tree %s\nprefix %s\nsystem %s\ncommand %s\n' "$tree" "$prefix" "$system" "$command_text" | sha256sum | cut -d' ' -f1)

record="$cache/$key"
if ! $rerun && [[ -f "$record/meta" ]]; then
  finished=$(sed -n 's/^finished=//p' "$record/meta")
  echo "heavy-run: 再利用。同じ内容（tree ${tree:0:12}）と command の受入は $finished に合格した。出力は $record/log。流し直すなら --rerun" >&2
  exit 0
fi

# 打ち切りで残った自分の clone（作った process がもういないもの）を消す
parent=$(dirname "$top")
name=".heavy-run-$(basename "$top")"
for stale in "$parent/$name"-*; do
  pid=${stale#"$parent/$name"-}
  [[ -d "$stale" && "$pid" =~ ^[0-9]+$ ]] || continue
  kill -0 "$pid" 2>/dev/null && continue
  discard "$stale"
done

# 兄弟の位置に置き、`../<別の repo>` を参照する入口もそのまま動かす。object は元の repository を参照し、branch、tag、remote の
# ref と設定も元と同じに見せて、比較元を取る検査を動かす。checkout の hook は走らせない
export GIT_AUTHOR_NAME=heavy-run GIT_AUTHOR_EMAIL=heavy-run@localhost GIT_COMMITTER_NAME=heavy-run GIT_COMMITTER_EMAIL=heavy-run@localhost
parents=()
head=$(git -C "$top" rev-parse --verify --quiet HEAD) && parents=(-p "$head")
snapshot=$(git -C "$top" commit-tree "$tree" "${parents[@]}" -m "heavy-run accept")
common=$(git -C "$top" rev-parse --path-format=absolute --git-common-dir)
copy="$parent/$name-$$"
git -c core.hooksPath=/dev/null clone --quiet --shared --no-checkout "$top" "$copy"
git -C "$copy" update-ref --no-deref HEAD "$snapshot"
git -C "$copy" fetch --quiet --prune --update-shallow --no-write-fetch-head "$top" '+refs/*:refs/*'
git -C "$copy" config --remove-section remote.origin
git -C "$copy" config include.path "$common/config"
git -C "$copy" -c core.hooksPath=/dev/null checkout --quiet --force --detach "$snapshot"
cd "$copy/$prefix"

started=$(date +%s)
set +e
"${run[@]}" 2>&1 | tee "$scratch/log"
status=${PIPESTATUS[0]}
set -e
[[ "$status" -eq 0 ]] || exit "$status"

mkdir "$scratch/record"
mv "$scratch/log" "$scratch/record/log"
{
  printf 'tree=%s\nhead=%s\nsource=%s\nprefix=%s\ncommand=%s\n' "$tree" "${head:-}" "$top" "$prefix" "$command_text"
  printf 'finished=%s\nseconds=%s\n' "$(date -Iseconds)" "$(($(date +%s) - started))"
} >"$scratch/record/meta"
rm -rf "$record"
mv -T "$scratch/record" "$record" 2>/dev/null || true
echo "heavy-run: 合格を記録した。同じ内容と command の受入は再利用する（$record）" >&2
