# 重い走行を自分の systemd の scope に置いて走らせる（docs/tools.md の「重い走行」）。
# project の受入の入口が自分でこれを呼べば、置き場が呼んだ agent の選択に依らない。
#   heavy-run verify --memory <GB> -- <command>...   検証。agents.slice、メモリの上限つき
#   heavy-run analysis [--runtime <秒>] -- <command>...  分析。agents-analysis.slice、時間の上限つき（既定 3600）
# user の systemd が無い環境（CI、container）と、heavy-run の scope の中から呼んだ走行では、そのまま実行する。
set -euo pipefail

usage() {
  cat >&2 <<'USAGE'
usage: heavy-run verify --memory <GB> -- <command>...
       heavy-run analysis [--runtime <seconds>] -- <command>...
USAGE
  exit 2
}

[[ $# -ge 1 ]] || usage
kind="$1"
shift
memory=""
runtime=3600
while [[ $# -gt 0 && "$1" != "--" ]]; do
  case "$1" in
    --memory) memory="${2:?--memory needs GB}"; shift 2 ;;
    --runtime) runtime="${2:?--runtime needs seconds}"; shift 2 ;;
    *) usage ;;
  esac
done
[[ "${1:-}" == "--" ]] || usage
shift
[[ $# -ge 1 ]] || usage

case "$kind" in
  verify)
    [[ "$memory" =~ ^[0-9]+$ ]] || { echo "heavy-run: verify needs --memory <GB>" >&2; exit 2; }
    properties=(--slice=agents.slice -p "MemoryMax=${memory}G" -p MemorySwapMax=0)
    ;;
  analysis)
    [[ "$runtime" =~ ^[0-9]+$ ]] || { echo "heavy-run: --runtime must be seconds" >&2; exit 2; }
    properties=(--slice=agents-analysis.slice -p "RuntimeMaxSec=${runtime}" -p TimeoutStopSec=30)
    ;;
  *) usage ;;
esac

if [[ -n "${HEAVY_RUN_SCOPE:-}" ]] || ! systemctl --user show --property=Version >/dev/null 2>&1; then
  # 外側の scope の上限をそのまま使う。入れ子の scope は作らない
  exec "$@"
fi
exec systemd-run --user --scope --quiet --collect "${properties[@]}" -- \
  env HEAVY_RUN_SCOPE="$kind" choom -n 500 -- "$@"
