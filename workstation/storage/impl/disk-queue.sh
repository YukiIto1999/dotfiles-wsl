#!/usr/bin/env bash
set -euo pipefail

# disk の待ち行列設定の変更と元の値への復元
# unit の RuntimeDirectory に置く復元用の記録

# 一行に一つの設定を記録
# path・この unit が書く値・変更前の値を tab で区切る形式
changes=$RUNTIME_DIRECTORY/changes

value_of() {
  local value
  value=$(<"$1") || return
  # 選択中の名前を [] で囲んだ scheduler の候補一覧
  value=${value##*\[}
  printf '%s\n' "${value%%\]*}"
}

change() {
  local path=$1 value=$2 original
  original=$(value_of "$path")
  # もともと同じ値なら停止時の復元は不要
  if [ "$original" = "$value" ]; then
    return
  fi
  # 途中で失敗しても書き終えた分を戻せるよう書き込み前に記録
  printf '%s\t%s\t%s\n' "$path" "$value" "$original" >>"$changes"
  echo "$value" >"$path"
}

restore() {
  local path value original current status=0
  if [ ! -e "$changes" ]; then
    return
  fi
  # 一つを戻せなくても残りを戻して最後に失敗を返す処理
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
