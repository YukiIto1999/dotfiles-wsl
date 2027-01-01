#!/usr/bin/env bash
set -euo pipefail

# disk の待ち行列の設定を変え、変える前の値へ戻す。戻すための記録は unit の RuntimeDirectory に置く

# 一行が一つの設定で、path、この unit が書く値、変える前の値を tab で区切る
changes=$RUNTIME_DIRECTORY/changes

value_of() {
  local value
  value=$(<"$1") || return
  # scheduler は選べる名前を並べ、選んでいるものを [] で囲む
  value=${value##*\[}
  printf '%s\n' "${value%%\]*}"
}

change() {
  local path=$1 value=$2 original
  original=$(value_of "$path")
  # もともと同じ値なら、止めるときに戻すものが無い
  if [ "$original" = "$value" ]; then
    return
  fi
  # 書く前に記録する。途中で失敗しても、書き終えた分を戻せる
  printf '%s\t%s\t%s\n' "$path" "$value" "$original" >>"$changes"
  echo "$value" >"$path"
}

restore() {
  local path value original current status=0
  if [ ! -e "$changes" ]; then
    return
  fi
  # 一つを戻せなくても残りは戻し、最後に失敗を返す
  while IFS=$'\t' read -r path value original; do
    if ! current=$(value_of "$path"); then
      status=1
    elif [ "$current" = "$original" ]; then
      continue
    elif [ "$current" != "$value" ]; then
      echo "$path: 起動後に $current へ変わっているため、$original へ戻さない" >&2
    elif ! echo "$original" >"$path"; then
      status=1
    fi
  done <"$changes"
  return "$status"
}

case ${1-} in
apply)
  block=$2
  change "$block/device/queue_depth" 8
  change "$block/queue/scheduler" bfq
  change "$block/queue/read_ahead_kb" 128
  ;;
restore) restore ;;
*)
  echo "usage: dotfiles-disk-queue apply <block> | restore" >&2
  exit 2
  ;;
esac
