#!/usr/bin/env bash
# Display watcher (user service): snapshot before sleep and restore after resume; monitor
# and DRM changes only trigger --check. Driven by display-policy.env.
set -Eeuo pipefail
# The read loops run in this shell, so the sleep-delay lock below is tracked in one place.
shopt -s lastpipe
repair="$HOME/.local/libexec/fedora-gnome-display-repair"
[[ -x "$repair" ]] || exit 0
state_dir="${XDG_STATE_HOME:-$HOME/.local/state}/fedora-gnome-custom"; mkdir -p "$state_dir"
policy="$state_dir/display-policy.env"
[[ -r "$policy" ]] || { echo "Display policy missing: $policy" >&2; exit 1; }
# Installed by the module from schema-validated configuration.
source "$policy"
[[ "${DISPLAY_REPAIR_ENABLED:-false}" == true ]] || exit 0
log="$state_dir/display-repair-watch.log"
log_cap_bytes=$((512 * 1024))
trim_log(){
  # Every --check appends a full gdctl report: keep only the most recent half
  # once the cap is reached, dropping the first, partial line.
  local size; size="$(stat -c %s -- "$log" 2>/dev/null || echo 0)"
  (( size > log_cap_bytes )) || return 0
  tail -c "$((log_cap_bytes / 2))" -- "$log" | sed 1d > "$log.tmp" && mv -f -- "$log.tmp" "$log"
}
trigger(){
  local reason="$1" action="$2" lock="$state_dir/display-repair.lock"
  (
    flock 9
    if [[ "$action" == --restore ]]; then sleep 1; fi
    rc=0
    "$repair" "$action" >> "$log" 2>&1 || rc=$?
    printf '%s reason=%s rc=%s\n' "$(date -u +%FT%TZ)" "$reason" "$rc" >> "$log"
    trim_log
  ) 9>"$lock"
}
note(){ printf '%s %s\n' "$(date -u +%FT%TZ)" "$*" >> "$log"; }
now(){ date +%s.%N; }
# logind waits for delay locks (at most InhibitDelayMaxSec) after PrepareForSleep(true):
# without one, the snapshot can race the suspend and capture the post-resume layout.
# The lock only counts once logind lists it.
who='Fedora GNOME Custom display watch'
inhibitor=''; inhibitor_ok=false
hold_sleep_delay(){
  local _
  inhibitor_ok=false
  command -v systemd-inhibit >/dev/null || { note 'sleep delay lock unavailable: systemd-inhibit missing'; return 0; }
  systemd-inhibit --what=sleep --mode=delay --who="$who" --why='Save the display layout before sleep' sleep infinity &
  inhibitor=$!
  for _ in $(seq 20); do
    kill -0 "$inhibitor" 2>/dev/null || { inhibitor=''; note 'sleep delay lock refused by logind'; return 0; }
    if systemd-inhibit --list --no-pager --no-legend 2>/dev/null \
        | awk -v pid="$inhibitor" -v who="$who" 'index($0, who) && $NF == "delay" { for (i = 1; i <= NF; i++) if ($i == pid) found = 1 } END { exit !found }'; then
      inhibitor_ok=true; return 0
    fi
    sleep 0.1
  done
  note 'sleep delay lock not confirmed by logind'
}
release_sleep_delay(){
  [[ -z "$inhibitor" ]] || kill "$inhibitor" 2>/dev/null || true
  inhibitor=''; inhibitor_ok=false
}
# Time for the pre-sleep capture: logind's InhibitDelayMaxSec minus a margin,
# at most 3 s (5 s by default). Lock wait and Mutter read both fit in it.
sleep_budget(){
  local max_us
  max_us="$(busctl get-property org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager InhibitDelayMaxUSec 2>/dev/null | awk '$1 == "t" { print $2 }')" || true
  [[ "$max_us" =~ ^[0-9]+$ ]] || max_us=5000000
  awk -v us="$max_us" 'BEGIN { b = us / 1e6 - 1.5; if (b > 3) b = 3; printf "%.3f\n", b }'
}
snapshot_before_sleep(){
  local snap="$state_dir/display-before-suspend.json" lock="$state_dir/display-repair.lock" budget deadline
  budget="$(sleep_budget)"
  # Without a confirmed delay lock or time to capture, no snapshot is better than
  # a late one: the restore then fails visibly instead of replaying a wrong layout.
  if ! $inhibitor_ok || awk -v b="$budget" 'BEGIN { exit !(b < 0.5) }'; then
    rm -f -- "$snap"; note "reason=suspend rc=75 snapshot skipped: no confirmed sleep delay lock or time (budget ${budget}s)"; return 0
  fi
  deadline="$(awk -v n="$(now)" -v b="$budget" 'BEGIN { printf "%.3f\n", n + b }')"
  (
    if ! flock -w "$budget" 9; then
      rm -f -- "$snap"; note 'reason=suspend rc=75 snapshot skipped: recovery lock busy past the sleep deadline'; exit 0
    fi
    rc=0; remaining="$(awk -v d="$deadline" -v n="$(now)" 'BEGIN { printf "%.3f\n", d - n }')"
    if awk -v r="$remaining" 'BEGIN { exit !(r > 0.1) }'; then
      DISPLAY_SNAPSHOT_DEADLINE="$deadline" timeout -s KILL "$remaining" "$repair" --snapshot >> "$log" 2>&1 || rc=$?
    else
      rc=75
    fi
    (( rc == 0 )) || rm -f -- "$snap"
    note "reason=suspend rc=$rc"
    trim_log
  ) 9>"$lock"
}
# Bursts (one hotplug emits several events) produce one check, after a quiet
# period of 2 s, and at most 10 s after the first event.
drain_burst(){
  local deadline=$((SECONDS + 10)) _
  while (( SECONDS < deadline )) && IFS= read -r -t 2 _; do :; done
}
watch_sleep(){
  trap release_sleep_delay EXIT
  hold_sleep_delay
  gdbus monitor --system --dest org.freedesktop.login1 --object-path /org/freedesktop/login1 2>/dev/null | while IFS= read -r line; do
    case "$line" in
      *PrepareForSleep*true*) snapshot_before_sleep; release_sleep_delay ;;
      *PrepareForSleep*false*) [[ -n "$inhibitor" ]] || hold_sleep_delay; trigger resume --restore ;;
    esac
  done
}
watch_mutter(){
  # gdbus monitor follows the name: it survives a Mutter restart.
  gdbus monitor --session --dest org.gnome.Mutter.DisplayConfig --object-path /org/gnome/Mutter/DisplayConfig 2>/dev/null | while IFS= read -r line; do
    # Observation only: user changes must never replay an old layout.
    [[ "$line" == *MonitorsChanged* ]] || continue
    drain_burst
    trigger mutter-monitors-changed --check
  done
}
watch_drm(){
  udevadm monitor --udev --subsystem-match=drm 2>/dev/null | while IFS= read -r line; do
    [[ "$line" == *change*drm* ]] || continue
    drain_burst
    trigger drm-hotplug --check
  done
}
pids=()
if [[ "${DISPLAY_REPAIR_ON_RESUME:-false}" == true ]]; then watch_sleep & pids+=("$!"); fi
if [[ "${DISPLAY_REPAIR_ON_MONITOR_CHANGE:-false}" == true ]]; then watch_mutter & pids+=("$!"); fi
if [[ "${DISPLAY_REPAIR_ON_DRM_HOTPLUG:-false}" == true ]]; then watch_drm & pids+=("$!"); fi
(( ${#pids[@]} )) || exit 0
trap 'kill "${pids[@]}" 2>/dev/null || true' EXIT
trap 'exit 0' INT TERM
rc=0
wait -n "${pids[@]}" || rc=$?
# A monitor only ends when its bus or udev stream is lost: fail, so that systemd
# restarts the watcher (bounded by the unit's start limit) instead of leaving
# the session silently unwatched.
echo "Display watcher stopped: an event monitor ended (rc=$rc)." >&2
exit 1
