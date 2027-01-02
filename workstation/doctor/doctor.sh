#!/usr/bin/env bash
# dotfiles-doctor: a short list of checks that each name an action. Exit 1 when any check fails.
set -uo pipefail

case "${1:-}" in
  auth) shift; exec @python@ -I @auth@ "$@" ;;
  -h | --help) echo 'usage: dotfiles-doctor [auth PID [YYYY-MM-DDTHH:MM[:SS][+09:00]]]'; exit 0 ;;
  '') ;;
  *) echo 'usage: dotfiles-doctor [auth PID [YYYY-MM-DDTHH:MM[:SS][+09:00]]]' >&2; exit 2 ;;
esac

repo=@dotfilesDir@
minimum_free_gib=@minimumFreeGiB@
omp_broker_url=@ompBrokerUrl@
standard_dir=@standardDir@
host=@hostName@
profile=@profile@
distro=@distroName@
powershell=@powershell@

failures=0
pass() { printf 'PASS  %s\n' "$1"; }
warn() { printf 'WARN  %s\n      -> %s\n' "$1" "$2"; }
fail() { printf 'FAIL  %s\n      -> %s\n' "$1" "$2"; failures=$((failures + 1)); }

# 1. The running system is built from the checkout's HEAD.
running=$(nixos-version --configuration-revision 2>/dev/null || true)
head=$(git -C "$repo" rev-parse HEAD 2>/dev/null || true)
if [ -z "$head" ]; then
  warn "checkout $repo is not readable" "clone the repository there or fix the path in the host profile"
elif [ "$running" = "$head" ]; then
  pass "running system is built from HEAD ${head:0:12}"
else
  warn "running system revision ${running:-unknown} differs from HEAD ${head:0:12}" "run dotfiles-rebuild after committing"
fi

# The same plan drives first boot, post-login clones and this offline check.
if dotfiles-bootstrap "$host" --check; then
  pass "repositories for $host ($profile)"
else
  fail "missing or conflicting repository for $host" "resolve conflicts first; dotfiles-bootstrap $host --finish only clones missing checkouts"
fi

# 2. Failed units, system and user. An unreachable bus is not an empty list.
if ! failed_system=$(systemctl --failed --no-legend --plain 2>/dev/null | awk '{print $1}' | paste -sd' ') ||
   ! failed_user=$(systemctl --user --failed --no-legend --plain 2>/dev/null | awk '{print $1}' | paste -sd' '); then
  fail "cannot query systemd" "check systemctl status and systemctl --user status from a WSL login"
elif [ -z "$failed_system$failed_user" ]; then
  pass "no failed systemd units"
else
  fail "failed units: ${failed_system:-} ${failed_user:-}" "journalctl -u UNIT (system) or journalctl --user -u UNIT (user) shows the cause"
fi

# 3. Disk space for the root filesystem, which holds /nix/store.
if ! free_bytes=$(df --output=avail -B1 / | tail -1 | tr -d '[:space:]') || [[ ! $free_bytes =~ ^[0-9]+$ ]]; then
  fail "free space on / is unknown" "check df -B1 / before starting a large job"
elif (( free_bytes < minimum_free_gib * 1024 ** 3 )); then
  fail "$free_bytes bytes free on / (below $minimum_free_gib GiB)" "check the largest directories and verify ownership and active work before cleanup"
else
  pass "$((free_bytes / 1024 ** 3)) GiB free on /"
fi

# 4. A full stall can be local to one slice even when the host looks idle.
slice_cgroup=$(systemctl --user show -P ControlGroup agents.slice 2>/dev/null)
@python@ -I @pressure@ "$slice_cgroup" @supportSlice@ ||
  warn "resource pressure unknown" "check /proc/pressure and /sys/fs/cgroup/user.slice"

# 5. WSL connection health. A failed 512 KiB VMBus ring allocation leaves a Relay waiting forever and new
#    wsl.exe connections hang; the cause is a lack of contiguous free memory in the guest.
ring_frames=$(journalctl -k -b 0 -q --no-pager -o cat --grep='vmbus_alloc_ring\+0x' 2>/dev/null | wc -l)
stuck_relays=$(ps -e -o ppid=,etimes=,comm= | awk '$1 == 1 && $3 == "Relay" && $2 >= 300 { n++ } END { print n + 0 }')
if [ "$ring_frames" -eq 0 ] && [ "$stuck_relays" -eq 0 ]; then
  pass "no VMBus ring allocation failures and no stuck WSL relays this boot"
else
  warn "this boot has $ring_frames vmbus_alloc_ring stack frames and $stuck_relays stuck Relay processes" \
    "if new WSL terminals hang, check memory pressure and active work before considering a restart (docs/operations.md)"
fi

# 6. Leftover processes in agent scopes whose client has exited.
if [ -n "$slice_cgroup" ]; then
  for scope_dir in /sys/fs/cgroup"$slice_cgroup"/*.scope; do
    procs="$scope_dir/cgroup.procs"
    [ -r "$procs" ] || continue
    comms=$(xargs -r -I{} cat /proc/{}/comm <"$procs" 2>/dev/null | sort -u | paste -sd' ')
    [ -n "$comms" ] || continue
    case " $comms " in
      *" omp "*) continue ;;
    esac
    # The OMP worker daemon is shared by all sessions and stays in the scope of the session that started it.
    # A session that is still starting runs the dotfiles-omp wrapper until it execs omp.
    if xargs -r -I{} cat /proc/{}/cmdline <"$procs" 2>/dev/null | tr '\0' ' ' | grep -q -e __omp_worker_daemon -e '-dotfiles-omp '; then
      continue
    fi
    # 自分の scope に agent を持たない heavy-run
    # HEAVY_RUN_OWNER に設定された呼び手の cgroup
    # 呼び手に process が残る間は走行中
    owner=$(xargs -r -I{} cat /proc/{}/environ <"$procs" 2>/dev/null | tr '\0' '\n' | sed -n 's/^HEAVY_RUN_OWNER=//p' | sed -n 1p)
    if [ -n "$owner" ] && [ -n "$(cat "/sys/fs/cgroup$owner/cgroup.procs" 2>/dev/null)" ]; then
      continue
    fi
    scope=${scope_dir##*/}
    warn "$scope has processes without a visible agent: $comms" "check the owner and active work with systemctl --user status $scope"
  done
fi

# 7. A transcript can stay unchanged while a child or a remote operation is still running.
unchanged_days=3
now=$(date +%s)
unchanged=()
without_broker=()
for pid in $(pgrep -x omp 2>/dev/null); do
  tr '\0' ' ' <"/proc/$pid/cmdline" 2>/dev/null | grep -q -e __omp_worker -e browser-relay && continue
  file=$(find "/proc/$pid/fd" -maxdepth 1 -lname "$HOME/.omp/agent/sessions/*" -printf '%l\n' 2>/dev/null |
    grep -E "^$HOME/\.omp/agent/sessions/[^/]+/[^/]+\.jsonl$" | head -n 1)
  [ -n "$file" ] || continue
  # 起動時の接続先
  # 別プロファイルを使うか接続先を明示的に指定した session は対象外
  # 環境変数の値は非表示
  if grep -zFxq "HOME=$HOME" "/proc/$pid/environ" 2>/dev/null &&
     ! grep -zEq '^(OMP_AUTH_BROKER_URL=|(PI_CODING_AGENT_DIR|PI_CONFIG_DIR|OMP_PROFILE|PI_PROFILE)=.)' "/proc/$pid/environ" 2>/dev/null &&
     ! grep -zEq '^--profile(=|$)' "/proc/$pid/cmdline" 2>/dev/null; then
    without_broker+=("$pid")
  fi
  modified=$(stat -c %Y -- "$file" 2>/dev/null) || continue
  age=$(((now - modified) / 86400))
  [ "$age" -ge "$unchanged_days" ] || continue
  rss=$(awk '/^VmRSS/ { print int($2 / 1024) }' "/proc/$pid/status" 2>/dev/null)
  version=$(readlink "/proc/$pid/exe" | grep -oE 'omp-[0-9][0-9.]*' | head -n 1)
  unchanged+=("$pid(${version:-omp},${age}d,RSS ${rss:-?}MiB,$(readlink "/proc/$pid/cwd"))")
done
if [ ${#unchanged[@]} -eq 0 ]; then
  pass "no open OMP transcripts found unchanged for $unchanged_days days or more"
else
  warn "${#unchanged[@]} OMP transcript(s) unchanged for $unchanged_days+ days: ${unchanged[*]}" \
    "work may still be running; have the owner check jobs, children and pending writes before closing (docs/operations.md)"
fi

# 8. Account-backed services are absent on a public machine.
if [ "$profile" != public ]; then
  if [ -s "$HOME/.config/gh/hosts.yml" ] && git config --global --includes --get user.name >/dev/null &&
     git config --global --includes --get user.email >/dev/null; then
    pass "Git identity and gh configuration available locally"
  else
    fail "missing Git identity or gh configuration" "check docs/sops-enrollment.md and the activation log; then run gh auth status"
  fi
  # A healthy endpoint does not mean that memories arrive, so run the recall of a first prompt within
  # the limit that the sessions give it (RUN_TIMEOUT_MS in knowledge/memory/project-memory.ts).
  recall_bytes=$(printf '{"cwd":"%s","prompt":"開発機の設定を変えて配備する"}' "$repo" |
    timeout 8 dotfiles-memory hook --harness omp prompt-submit | wc -c)
  case $? in
    0)
      if [ "$recall_bytes" -gt 0 ]; then
        pass "project memory recall finishes within 8 seconds"
      else
        warn "no memories returned; time to deliver a memory is unverified" \
          "check for saved memories in this project or the user preferences before measuring again"
      fi
      ;;
    124)
      warn "project memory recall did not finish within 8 seconds" \
        "sessions start without memories; compare the load above with the Reranking lines of docker logs --since 10m hindsight"
      ;;
    *) fail "project memory recall failed" "systemctl status docker-hindsight.service" ;;
  esac
fi

# 9. The auth broker refreshes the OMP logins. Sessions started while it is down fall back to agent.db.
if curl -fsS -m 5 "$omp_broker_url/v1/healthz" >/dev/null 2>&1; then
  pass "OMP auth broker health endpoint answers at $omp_broker_url (not a login check)"
else
  fail "OMP auth broker does not answer at $omp_broker_url" "check journalctl --user -u omp-auth-broker -n 50; if stopped, systemctl --user start omp-auth-broker"
fi
if [ "${#without_broker[@]}" -gt 0 ]; then
  warn "OMP session(s) started without a broker URL: ${without_broker[*]}" \
    "for No API key, run dotfiles-doctor auth PID; check pending work before reopening (docs/operations.md)"
fi

# 10. Scheduled jobs (agent jobs, updates, project checks): a failed last run is a failure until the next success.
#    Result is reset to success when a deploy reloads the unit, while ExecMainStatus keeps the last exit code.
for unit in $(systemctl --user list-units --all --no-legend --plain 'dotfiles-*.service' 2>/dev/null | awk '{print $1}'); do
  result=$(systemctl --user show -P Result "$unit")
  status=$(systemctl --user show -P ExecMainStatus "$unit")
  last=$(systemctl --user show -P ExecMainStartTimestamp "$unit")
  if [ "$result" = success ] && [ "${status:-0}" = 0 ]; then
    pass "$unit last run ${last:-never}: success"
  else
    fail "$unit last run $last: result $result, exit status $status" "journalctl --user -u $unit -n 20"
  fi
done

# 11. Every deployed skill resolves, and the architecture-standard skills resolve into the checkout whose text the agents read.
skills="$HOME/.omp/agent/skills"
broken=$(find "$skills" -mindepth 1 -maxdepth 1 -xtype l -printf '%f ' 2>/dev/null)
stale=""
for name in standard-apply standard-conformance standard-feedback standard-update property-testing cli-design; do
  target=$(readlink -f "$skills/$name" 2>/dev/null || true)
  if [ "$target" != "$standard_dir/skills/$name" ] || [ ! -f "$target/SKILL.md" ]; then
    stale="$stale$name "
  fi
done
if [ ! -d "$standard_dir/skills" ]; then
  fail "architecture-standard checkout missing at $standard_dir" "dotfiles-bootstrap $host --finish"
elif [ -n "$stale" ]; then
  fail "architecture-standard skills not served from $standard_dir: $stale" "check the checkout and run dotfiles-rebuild"
elif [ -n "$broken" ]; then
  fail "skills without a source: $broken" "restore the skill in its checkout or drop it from agents/module.nix"
else
  pass "all skills resolve; architecture-standard skills come from $standard_dir"
fi

# 12. Windows prerequisites. Use the script in the running generation, not a mutable checkout.
if [ -n "${WSL_DISTRO_NAME:-}" ] && [ "$WSL_DISTRO_NAME" != "$distro" ]; then
  fail "WSL distribution is $WSL_DISTRO_NAME, expected $distro" "check dotfiles.workstation.wsl.distroName in hosts/$host.nix"
fi
notes_config=@notesConfig@
windows_args=(-DistroName "$distro")
if [ -n "$notes_config" ]; then
  if notes_path=$(/bin/wslpath -w "$notes_config"); then
    windows_args+=(-NotesConfig "$notes_path")
  else
    fail "cannot convert notes configuration path" "check WSL interop and /etc/dotfiles/notes.json"
  fi
fi
if ! windows_check=$(/bin/wslpath -w @windowsCheck@); then
  fail "cannot convert Windows check path; VHDX free space unknown" "check WSL interop (docs/windows.md)"
elif timeout 30 "$powershell" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$windows_check" "${windows_args[@]}"; then
  pass "Windows interop and prerequisites"
else
  case $? in
    1) fail "Windows prerequisites" "see the Windows diagnostics above and docs/windows.md" ;;
    *) fail "Windows check did not complete; VHDX free space unconfirmed" "run windows.ps1 from Windows to isolate interop failures (docs/windows.md)" ;;
  esac
fi

# 13. Age alone cannot distinguish an interrupted test from a long-running one.
# testcontainers-rs before 0.29 sets only managed-by, Testcontainers for .NET only org.testcontainers.
# Docker combines label filters with AND, so each label needs its own query.
list_test_containers() {
  local label
  for label in org.testcontainers=true org.testcontainers.managed-by=testcontainers; do
    timeout 10 docker ps -a --filter "label=$label" --format '{{.ID}} {{.State}} {{.CreatedAt}}' || return
  done
}
if ! containers=$(list_test_containers 2>/dev/null | sort -u); then
  fail "cannot list test containers" "systemctl status docker; check docker group membership after logging back in"
else
  now=$(date +%s)
  older=()
  while read -r id state created; do
    [ -n "$id" ] || continue
    # CreatedAt ends in a zone name after the offset ("+0900 JST"), which date rejects.
    if ! created_at=$(date -d "${created% *}" +%s 2>/dev/null); then
      warn "unknown creation time for test container $id" "docker inspect $id"
    elif [ $((now - created_at)) -ge 21600 ]; then
      older+=("$id($state)")
    fi
  done <<<"$containers"
  if [ ${#older[@]} -gt 0 ]; then
    warn "test containers aged 6h or more: ${older[*]}" "check ownership, mounts and active tests with docker inspect before cleanup"
  elif [ -z "$containers" ]; then
    pass "no test containers"
  else
    pass "test containers listed"
  fi
fi

exit $((failures > 0))
