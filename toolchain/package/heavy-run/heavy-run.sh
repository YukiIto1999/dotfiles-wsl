# 重い走行を自分の systemd の scope に置いて走らせる（docs/tools.md の「重い走行」）。
# project の受入の入口が自分でこれを呼べば、置き場が呼んだ agent の選択に依らない。
#   heavy-run verify --memory <GB> -- <command>...   検証。agents.slice、メモリの上限つき
#   heavy-run accept --memory <GB> [--reuse tree|refs/... [--reuse refs/...]... [--rerun]] -- <command>...
#       受入。未コミットと追跡外を含み ignore を除く作業木を兄弟の一時 clone で検査する。worktree は登録しない。
#       結果を決める入力を呼び手が指定したときだけ、同じ入力の合格を再利用する
#   heavy-run analysis [--runtime <秒>] -- <command>...
#       分析。agents-analysis.slice。全体の時間の上限は既定で置かない。止まった走行は command が出力か進みの途切れで止める。
#       --runtime は負荷の下で測った所要から決めた秒数があるときだけ渡し、渡せば RuntimeMaxSec になる
# user の systemd が無い環境（CI、container）では scope を作らずに実行する。heavy-run の scope の中から呼んだ走行は、そのまま実行する。
set -euo pipefail

usage() {
  cat >&2 <<'USAGE'
usage: heavy-run verify --memory <GB> -- <command>...
       heavy-run accept --memory <GB> [--reuse tree|refs/... [--reuse refs/...]... [--rerun]] -- <command>...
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
reuse=false
refs=()
while [[ $# -gt 0 && "$1" != "--" ]]; do
  case "$1" in
    --memory) memory="${2:?--memory needs GB}"; shift 2 ;;
    --runtime) runtime="${2:?--runtime needs seconds}"; shift 2 ;;
    --reuse)
      [[ "$kind" == accept && $# -ge 2 ]] || usage
      case "$2" in
        tree) ;;
        refs/*) git check-ref-format "$2" || usage; refs+=("$2") ;;
        *) usage ;;
      esac
      reuse=true
      shift 2 ;;
    --rerun) rerun=true; shift ;;
    *) usage ;;
  esac
done
if $rerun && ! $reuse; then
  echo "heavy-run: --rerun には、合格を取り消す入力を --reuse で指定する" >&2
  exit 2
fi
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
scope=
if $nested || ! systemctl --user show --property=Version >/dev/null 2>&1; then
  # 外側の scope の上限をそのまま使う。入れ子の scope は作らない
  run=("$@")
else
  # 呼び手の cgroup。dotfiles-doctor は、呼び手の残る走行を置き去りの process と区別する
  owner=$(sed -n 's/^0:://p' /proc/self/cgroup 2>/dev/null || true)
  # 一時の unit から呼ばれた走行は、unit を止めたときに scope の中まで止める
  if [[ "$owner" == */user@*.service/*.service ]]; then
    properties+=(-p "PartOf=${owner##*/}")
  fi
  if [[ "$kind" == accept ]]; then
    scope="heavy-run-$(cat /proc/sys/kernel/random/uuid).scope"
    properties+=(--unit="$scope")
  fi
  # systemd-run は既定で command の中の ${名前} を自分の環境で置き換え、渡された shell の変数や ${PIPESTATUS[0]} を空にする
  run=(systemd-run --user --scope --quiet --collect --expand-environment=no "${properties[@]}" -- env HEAVY_RUN_SCOPE="$kind" HEAVY_RUN_OWNER="$owner" choom -n 500 -- "$@")
fi

# 入れ子の受入は外側が取り出した clone の中で走っているので、そのまま実行する
if [[ "$kind" != accept ]] || $nested; then
  exec "${run[@]}"
fi

top=$(git rev-parse --show-toplevel 2>/dev/null) || { echo "heavy-run: accept は git の作業木の中で呼ぶ" >&2; exit 2; }
prefix=$(git rev-parse --show-prefix)

cache="${XDG_CACHE_HOME:-$HOME/.cache}/heavy-run/accept"
mkdir -p "$cache"
# 作業中の場所は期限で消さない。回収するのは合格の記録と、自分が作ったことを確かめられる一時物だけ。
find "$cache" -mindepth 1 -maxdepth 1 -type d -regextype posix-extended -regex '.*/[0-9a-f]{64}' -mtime +30 -exec rm -rf -- {} +
parent=$(dirname "$top")
name=".heavy-run-$(basename "$top")"

# 再起動で変わりうる装置番号ではなく inode と作成時刻を使う。作成時刻が取れない場所では次回の自動回収をしない。
identity() { TZ=UTC0 stat -c '%i:%w' -- "$1"; }

# 最後のプロセスが終了しても systemd が scope を片付けるまでは active と出る。
# 子の cgroup も含めたカーネルの値を見る。照会中に消えた場合は manager に終了を確かめる。
scope_finished() {
  local unit=$1 group populated state
  group=$(systemctl --user show -P ControlGroup -- "$unit" 2>/dev/null) || return 1
  if [[ -n "$group" ]]; then
    if populated=$(sed -n 's/^populated //p' "/sys/fs/cgroup$group/cgroup.events" 2>/dev/null); then
      [[ "$populated" == 0 ]]
      return
    fi
    [[ ! -d "/sys/fs/cgroup$group" ]] || return 1
  fi
  state=$(systemctl --user show -P ActiveState -- "$unit" 2>/dev/null) && [[ "$state" == inactive ]]
}

# 元の作業木がなくても回収する。作り直された同名の場所や、親の終了後も子が使うコピーには触れない。
reclaim() (
  local dir=$1 path stamp
  [[ -d "$dir" && ! -L "$dir" && -f "$dir/owner" ]] || return 0
  exec 8<"$dir" || return 0
  flock -n 8 || return 0
  # ロックを継がず別名でコピーを使う子も、同じ scope に残る。状態が読めないときも消さない。
  if [[ -f "$dir/clone" ]]; then
    { IFS= read -r -d '' path && IFS= read -r stamp; } <"$dir/clone" || return 0
    [[ "$path" == /* && "${path##*/}" == .heavy-run-*-?????? ]] || return 0
    if [[ "$dir" == *.scope ]] && ! scope_finished "${dir##*/.run-}"; then
      echo "heavy-run: 受入の終了を確認できないためコピーを残した: $path" >&2
      return 0
    fi
    if [[ -e "$path" || -L "$path" ]]; then
      if [[ ! -d "$path" || -L "$path" || "$stamp" != "$(identity "$path")" ||
            ( "$stamp" == *:- && "$dir" != "${scratch:-}" ) ]]; then
        echo "heavy-run: 作成元を確かめられないため残した: $path" >&2
        return 0
      fi
      # 読み出しや走査も禁じた生成物がある。子を調べる前にその親に権限を戻す。
      rm -rf -- "$path" 2>/dev/null || {
        find "$path" -type d ! -perm -u=rwx -exec chmod u+rwx -- {} \; 2>/dev/null || :
        rm -rf -- "$path" 2>/dev/null || {
          echo "heavy-run: 回収できないため記録とコピーを残した: $path" >&2
          return 0
        }
      }
    fi
  fi
  rm -rf -- "$dir" || echo "heavy-run: 作業記録を回収できなかった: $dir" >&2
)
# 旧版の回収はロックだけを見る。旧版には scope 付きの作業を回収させず、こちらも旧版の終了を推測しない。
if [[ -n "$scope" ]]; then
  for stale in "$cache"/.run-heavy-run-*.scope; do
    reclaim "$stale"
  done
  scratch="$cache/.run-$scope"
  mkdir -m 700 "$scratch"
else
  for stale in "$cache"/.run-??????; do
    reclaim "$stale"
  done
  scratch=$(mktemp -d "$cache/.run-XXXXXX")
fi
exec 9<"$scratch"
flock -s 9
: >"$scratch/owner"
cleanup() {
  cd /
  exec 9<&-
  reclaim "$scratch"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# 鍵は作業木の内容の tree。本物の index を変えないよう、写しの index に追跡外も加えて tree を書く
index=$(git rev-parse --path-format=absolute --git-path index)
# Git が index と同時刻の変更を内容でも照合できるようにする。
[[ -f "$index" ]] && cp --preserve=timestamps "$index" "$scratch/index"
GIT_INDEX_FILE="$scratch/index" git -C "$top" add -A
tree=$(GIT_INDEX_FILE="$scratch/index" git -C "$top" write-tree)
# 比較元は名前だけでなく実際の object も鍵に入れる。省略したときは外部入力が不明なので再利用しない。
inputs() {
  local ref
  for ref in "${refs[@]}"; do
    git show-ref --verify "$ref" || return 1
  done
}
if $reuse; then
  bases=$(inputs) || exit 2
  system=$(readlink -f /run/current-system 2>/dev/null || true)
  key=$(printf '%s\0' "$top" "$tree" "$prefix" "$system" "$memory" "$bases" "$@" | sha256sum | cut -d' ' -f1)
  # 鍵のディレクトリの実体を世代とする。旧世代は取り消した走行の一時物として回収する。
  generation="$cache/$key"
  if $rerun && { exec 8<"$generation"; } 2>/dev/null; then
    # 並走する --rerun が先に旧世代を移し、同名の次の世代まで作っている場合もある。
    if ! mv -T "$generation" "$scratch/revoked" 2>/dev/null && [[ /proc/self/fd/8 -ef "$generation" ]]; then
      echo "heavy-run: 前回の合格を取り消せない: $generation" >&2
      exit 1
    fi
  fi
  mkdir -p "$generation"
  if ! { exec 8<"$generation"; } 2>/dev/null; then
    # 作成から open までに別の走行が取り消した。受入だけを行う。
    reuse=false
  elif ! $rerun && [[ -f /proc/self/fd/8/pass/meta ]] && finished=$(sed -n 's/^finished=//p' /proc/self/fd/8/pass/meta); then
    echo "heavy-run: 再利用。同じ入力（tree ${tree:0:12}）の受入は $finished に合格した。出力は $generation/pass/log。流し直すなら --rerun" >&2
    exit 0
  fi
fi

# 兄弟の位置に置き、`../<別の repo>` を参照する入口もそのまま動かす。object は元の repository を参照し、branch、tag、remote の
# ref と設定も元と同じに見せて、比較元を取る検査を動かす。checkout の hook は走らせない
export GIT_AUTHOR_NAME=heavy-run GIT_AUTHOR_EMAIL=heavy-run@localhost GIT_COMMITTER_NAME=heavy-run GIT_COMMITTER_EMAIL=heavy-run@localhost
parents=()
head=$(git -C "$top" rev-parse --verify --quiet HEAD) && parents=(-p "$head")
snapshot=$(git -C "$top" commit-tree "$tree" "${parents[@]}" -m "heavy-run accept")
common=$(git -C "$top" rev-parse --path-format=absolute --git-common-dir)
copy=$(mktemp -d "$parent/$name-XXXXXX")
stamp=$(identity "$copy")
printf '%s\0%s\n' "$copy" "$stamp" >"$scratch/clone"
git -c core.hooksPath=/dev/null clone --quiet --shared --no-checkout "$top" "$copy"
git -C "$copy" update-ref --no-deref HEAD "$snapshot"
git -C "$copy" fetch --quiet --prune --update-shallow --no-write-fetch-head "$top" '+refs/*:refs/*'
git -C "$copy" config --remove-section remote.origin
git -C "$copy" config include.path "$common/config"
git -C "$copy" -c core.hooksPath=/dev/null checkout --quiet --force --detach "$snapshot"
cd "$copy/$prefix"

# コマンドが継承した FD を閉じても、終了までは flock がロックを保つ。
run=(flock -s "$scratch" "${run[@]}")
# 鍵を作ってから fetch までに比較元が動いた場合は、取り出した内容で実行するが合格を残さない。
if ! $reuse || ! actual=$(inputs) || [[ "$actual" != "$bases" ]]; then
  "${run[@]}"
  exit $?
fi
started=$(date +%s)
set +e
"${run[@]}" 8<&- 2>&1 | tee "$scratch/log"
statuses=("${PIPESTATUS[@]}")
set -e
[[ "${statuses[0]}" -eq 0 ]] || exit "${statuses[0]}"
[[ "${statuses[1]}" -eq 0 ]] || exit "${statuses[1]}"

mkdir "$scratch/record"
mv "$scratch/log" "$scratch/record/log"
{
  printf 'tree=%s\nhead=%s\nsource=%s\nprefix=%s\ncommand=%s\n' "$tree" "${head:-}" "$top" "$prefix" "$(printf '%q ' "$@")"
  printf '%s\n' "$bases"
  printf 'finished=%s\nseconds=%s\n' "$(date -Iseconds)" "$(($(date +%s) - started))"
} >"$scratch/record/meta"
# 名前を引き直さず、開始時に開いた実体にだけ公開する。並走する --rerun 後の世代には書き込めない。
if mv -T "$scratch/record" /proc/self/fd/8/pass 2>/dev/null && [[ /proc/self/fd/8 -ef "$generation" ]]; then
  echo "heavy-run: 合格を記録した。同じ入力の受入は再利用する（$generation/pass）" >&2
fi
