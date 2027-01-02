#!/usr/bin/env bash
set -euo pipefail

# /sys の代わりに一時 directory を使う動作確認
# 確認項目は適用・停止時の復元・途中での失敗・他者による変更の保護
# 通常の file は書いた値だけを返すため scheduler の [] が付くのは適用前の値だけ
# DISK_QUEUE は dotfiles-disk-queue の実行 file
: "${DISK_QUEUE:?DISK_QUEUE must point to dotfiles-disk-queue}"

workspace=$(mktemp -d)
trap 'rm -rf "$workspace"' EXIT
block=$workspace/block
export RUNTIME_DIRECTORY=$workspace/run

fail() {
  echo "$1" >&2
  exit 1
}

reset() {
  rm -rf "$block" "$RUNTIME_DIRECTORY"
  mkdir -p "$block/device" "$block/queue" "$RUNTIME_DIRECTORY"
  echo "$1" >"$block/device/queue_depth"
  echo "$2" >"$block/queue/scheduler"
  echo "$3" >"$block/queue/read_ahead_kb"
}

expect() {
  local found
  found="$(<"$block/device/queue_depth") $(<"$block/queue/scheduler") $(<"$block/queue/read_ahead_kb")"
  [ "$found" = "$2" ] || fail "$1: expected '$2', found '$found'"
}

reset 1900 'none [mq-deadline] bfq' 8192
"$DISK_QUEUE" apply "$block"
expect 'apply' '8 bfq 128'
"$DISK_QUEUE" restore
expect 'restore' '1900 mq-deadline 8192'

# 適用の途中で失敗した unit は systemd が ExecStopPost で復元
reset 1900 '[none] mq-deadline bfq' 8192
chmod a-w "$block/queue/scheduler"
if "$DISK_QUEUE" apply "$block"; then fail 'apply: succeeded without the scheduler'; fi
expect 'partial apply' '8 [none] mq-deadline bfq 8192'
"$DISK_QUEUE" restore
expect 'restore after a partial apply' '1900 [none] mq-deadline bfq 8192'

# 起動後に他者が変えた値はそのままにして自分が設定した値だけを復元
reset 1900 '[none] mq-deadline bfq' 8192
"$DISK_QUEUE" apply "$block"
echo 32 >"$block/device/queue_depth"
"$DISK_QUEUE" restore
expect 'restore after another change' '32 none 8192'

# 書けない設定や読めない設定があっても残りの設定は復元
# その場合の戻り値は失敗
reset 1900 '[none] mq-deadline bfq' 8192
"$DISK_QUEUE" apply "$block"
chmod a-w "$block/device/queue_depth"
if "$DISK_QUEUE" restore; then fail 'restore: hid a value it could not write'; fi
expect 'restore with an unwritable value' '8 none 8192'
reset 1900 '[none] mq-deadline bfq' 8192
"$DISK_QUEUE" apply "$block"
rm "$block/device/queue_depth"
if "$DISK_QUEUE" restore; then fail 'restore: hid a value it could not read'; fi
echo absent >"$block/device/queue_depth"
expect 'restore with an unreadable value' 'absent none 8192'

# 他者がもともと同じ値にしていた設定は停止時も変更なし
reset 8 'none mq-deadline [bfq]' 8192
"$DISK_QUEUE" apply "$block"
"$DISK_QUEUE" restore
expect 'restore of values that were already set' '8 none mq-deadline [bfq] 8192'

# 何も変えずに起動に失敗した後でも停止処理は成功
reset 1900 '[none] mq-deadline bfq' 8192
"$DISK_QUEUE" restore
expect 'restore without changes' '1900 [none] mq-deadline bfq 8192'
