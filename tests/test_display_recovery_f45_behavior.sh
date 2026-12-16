#!/usr/bin/env bash
# Display recovery against a real Mutter 51 on Fedora 45 (lot 4C): headless
# Mutter with virtual monitors, its real org.gnome.Mutter.DisplayConfig D-Bus
# API and the real gdctl. Proves the helper's contract with Mutter (state,
# mode classification, read-back verification, temporary restore, refusals,
# unavailability) and the watcher's behavior on real MonitorsChanged signals.
# Virtual monitors are not the physical ASUS OLED: they prove no EDID, no
# 240 Hz panel and no RGB behavior of the real screen.
# Requires: Fedora 45, mutter (with gdctl), python3-gobject, dbus-daemon,
# runuser; root to create the throwaway test user.
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "display recovery F45 behavior: FAIL: $*" >&2; exit 1; }
grep -Eq '^VERSION_ID="?45"?$' /etc/os-release || fail 'requires Fedora 45'
for cmd in mutter gdctl dbus-run-session python3 runuser useradd flock; do
  command -v "$cmd" >/dev/null || fail "missing $cmd"
done
mutter_version="$(mutter --version)"
[[ "$mutter_version" =~ ^mutter\ 51[.] ]] || fail "requires Mutter 51, found: ${mutter_version%%$'\n'*}"
python3 -c 'import gi; gi.require_version("Gio", "2.0")' || fail 'missing python3-gobject'
(( EUID == 0 )) || fail 'requires root to create the throwaway test user'
user=fgcdisplay
id "$user" >/dev/null 2>&1 || useradd --create-home "$user"
tmp="$(mktemp -d)"
trap 'pkill -u "$user" -x mutter 2>/dev/null || true; rm -rf -- "$tmp"' EXIT
chmod 0755 "$tmp"
mkdir -p "$tmp/repo"
cp "$ROOT/scripts/gnome/display-state.py" "$ROOT/scripts/gnome/display-repair.sh" "$ROOT/scripts/gnome/display-watch.sh" "$tmp/repo/"
chmod -R a+rX "$tmp/repo"

cat > "$tmp/inner.sh" <<'INNER'
set -Eeuo pipefail
repo="$1"; work="$(mktemp -d)"
fail() { echo "display recovery F45 behavior: FAIL: $*" >&2; exit 1; }
export XDG_RUNTIME_DIR="$work/run" HOME="$work/home" XDG_STATE_HOME="$work/home/.local/state" XDG_CONFIG_HOME="$work/home/.config"
mkdir -p -m 0700 "$XDG_RUNTIME_DIR"; mkdir -p "$HOME"
helper() { python3 -I "$repo/display-state.py" "$@"; }
value() { awk -F= -v key="$1" '$1==key {sub(/^[^=]*=/, ""); print; exit}'; }
mutter_pid=''
start_mutter() {
  mutter --headless --wayland --no-x11 "$@" > "$work/mutter.log" 2>&1 & mutter_pid=$!
  local _
  for _ in $(seq 90); do
    if helper status Meta-0 >/dev/null 2>&1; then return 0; fi
    kill -0 "$mutter_pid" 2>/dev/null || break
    sleep 1
  done
  tail -n 20 "$work/mutter.log" >&2; fail "Mutter did not start with: $*"
}
stop_mutter() { kill "$mutter_pid" 2>/dev/null || true; wait "$mutter_pid" 2>/dev/null || true; mutter_pid=''; }

# A. Two virtual monitors: the OLED target mode and a 1080p screen.
start_mutter --virtual-monitor 2560x1440@240 --virtual-monitor 1920x1080
status="$(helper status Meta-0)"
[[ "$(value current_mode <<<"$status")" == 2560x1440@240.000 && "$(value current_refresh <<<"$status")" == 240.000 ]] || fail "status: $status"
[[ "$(value primary <<<"$status")" == yes && "$(value scale <<<"$status")" == 1.0 && "$(value monitor_count <<<"$status")" == 2 ]] || fail "layout: $status"
[[ -n "$(value rgb_range <<<"$status")" ]] || fail 'Mutter 51 no longer reports rgb-range'
[[ "$(helper status Meta-1 | value current_mode)" == 1920x1080@60.000 ]] || fail 'second monitor state'
rc=0; helper status DP-9 2>/dev/null || rc=$?; [[ "$rc" == 3 ]] || fail "unknown connector rc=$rc"
plan() { local rc=0 out; out="$(helper plan Meta-0 "$@")" || rc=$?; printf '%s:%s\n' "$rc" "${out%%$'\t'*}"; }
[[ "$(plan 2560 1440 240 1.0)" == 0:exact ]] || fail '10: exact 240 Hz mode not classified exact'
[[ "$(plan 2560 1440 239.5 1.0)" == 0:tolerance ]] || fail '11: mode within the tolerance not classified'
[[ "$(plan 2560 1440 144 1.0)" == 4:degraded ]] || fail '12: far refresh not classified degraded'
[[ "$(plan 3840 2160 240 1.0)" == 5:unavailable ]] || fail 'missing resolution not classified unavailable'
helper verify Meta-0 2560x1440@240.000 1.0 "$(value rgb_range <<<"$status")" default || fail 'actual state not verified'
rc=0; helper verify Meta-0 2560x1440@240.000 2.0 "$(value rgb_range <<<"$status")" default 2>/dev/null || rc=$?
[[ "$rc" == 1 ]] || fail 'wrong scale verified'
# Each other field is read back from the real state: a mismatch is never verified.
rgb_now="$(value rgb_range <<<"$status")"; rgb_other=limited; [[ "$rgb_now" != limited ]] || rgb_other=full
rc=0; helper verify Meta-0 2560x1440@240.000 1.0 "$rgb_other" default 2>/dev/null || rc=$?; [[ "$rc" == 1 ]] || fail 'wrong RGB range verified'
rc=0; helper verify Meta-0 2560x1440@60.000 1.0 "$rgb_now" default 2>/dev/null || rc=$?; [[ "$rc" == 1 ]] || fail 'wrong mode verified'
rc=0; helper verify Meta-1 1920x1080@60.000 1.0 "$(helper status Meta-1 | value rgb_range)" default 2>/dev/null || rc=$?; [[ "$rc" == 1 ]] || fail 'non-primary monitor verified as primary'

# 15. Temporary drift, then restore through the real ApplyMonitorsConfig and read-back.
snap="$work/snapshot.json"
helper snapshot "$snap"
gdctl set --logical-monitor --primary --monitor Meta-1 --logical-monitor --monitor Meta-0 --scale 1.25 --right-of Meta-1 \
  || fail 'could not change the layout'
[[ "$(helper status Meta-0 | value primary)" == no ]] || fail 'layout change not observed'
out="$(helper restore "$snap")" || fail "restore failed: $out"
[[ "$out" == 'Restored the complete pre-suspend layout' && ! -e "$snap" ]] || fail "restore result: $out"
status="$(helper status Meta-0)"
[[ "$(value primary <<<"$status")" == yes && "$(value scale <<<"$status")" == 1.0 ]] || fail "layout not restored: $status"
# 14. Resume without change: no mutation.
helper snapshot "$snap"
[[ "$(helper restore "$snap")" == 'Layout unchanged; no display mutation' ]] || fail 'unchanged layout was re-applied'
# 20. A voluntary, persistent change made before sleep is what is preserved.
gdctl set --persistent --logical-monitor --primary --monitor Meta-0 --scale 1.25 --logical-monitor --monitor Meta-1 --right-of Meta-0 \
  || fail 'could not make a persistent user change'
helper snapshot "$snap"
[[ "$(helper restore "$snap")" == 'Layout unchanged; no display mutation' && "$(helper status Meta-0 | value scale)" == 1.25 ]] \
  || fail 'the voluntary layout was replaced'
# 8. Mutter unavailable: refused, and the snapshot is kept.
helper snapshot "$snap"
stop_mutter
start=$SECONDS; rc=0; helper restore "$snap" 2>"$work/err" || rc=$?
[[ "$rc" == 3 && -e "$snap" ]] && grep -Fq 'Mutter DisplayConfig unavailable' "$work/err" || fail "unavailable Mutter (rc=$rc)"
(( SECONDS - start <= 15 )) || fail 'unavailable Mutter not bounded in time'

# 16. Real topology change: only one monitor after the restart; the kept
# two-monitor snapshot is refused and nothing is applied.
start_mutter --virtual-monitor 2560x1440@240
rc=0; helper restore "$snap" 2>"$work/err" || rc=$?
[[ "$rc" != 0 ]] && grep -Fq 'Monitor topology changed' "$work/err" || fail 'changed topology restored'
[[ "$(helper status Meta-0 | value monitor_count)" == 1 ]] || fail 'state changed by a refused restore'

# Certified-profile repair (display-repair.sh) on the real Mutter: the EDID and
# GPU association come from a sysfs fixture whose connector is Meta-0.
libexec="$HOME/.local/libexec"; state="$XDG_STATE_HOME/fedora-gnome-custom"; mkdir -p "$libexec" "$state"
cp "$repo/display-repair.sh" "$libexec/fedora-gnome-display-repair"
sysfs="$work/sys"; card="$sysfs/bus/pci/devices/0000:03:00.0/drm/card1"; mkdir -p "$card/card1-Meta-0" "$sysfs/class/drm"
printf '0x8086\n' > "$sysfs/bus/pci/devices/0000:03:00.0/vendor"; printf '0xe20b\n' > "$sysfs/bus/pci/devices/0000:03:00.0/device"
printf 'connected\n' > "$card/card1-Meta-0/status"; printf '2560x1440\n' > "$card/card1-Meta-0/modes"
python3 -I - "$card/card1-Meta-0/edid" <<'PY'
import sys
b = bytearray(128); b[0:8] = bytes([0, 255, 255, 255, 255, 255, 255, 0]); b[18], b[19] = 1, 4
b[127] = (-sum(b[:127])) % 256
open(sys.argv[1], 'wb').write(bytes(b))
PY
edid="$(helper edid "$card/card1-Meta-0/edid")"
printf 'edid_sha256=%s\n' "$edid" > "$state/display-profile.env"
cat > "$libexec/fedora-gnome-display-state.py" <<PY
import runpy, sys
if sys.argv[1:2] == ['connectors']:
    sys.argv[1:2] = ['connectors', '--sysfs', '$sysfs']
sys.argv[0] = '$repo/display-state.py'
runpy.run_path('$repo/display-state.py', run_name='__main__')
PY
: > "$state/display-policy.env"
export XDG_SESSION_TYPE=wayland
marker="$state/display-repair-last.txt"
reset() { rm -f "$marker"; rc=0; "$libexec/fedora-gnome-display-repair" --reset-certified > "$work/out" 2>&1 || rc=$?; }
reset
[[ "$rc" == 0 ]] || { cat "$work/out" >&2; fail "certified profile not applied (rc=$rc)"; }
grep -Fxq 'result=verified' "$marker" && grep -Fxq 'mode_class=exact' "$marker" && grep -Fxq 'rgb_range=verified' "$marker" || fail 'repair marker content'
status="$(helper status Meta-0)"
[[ "$(value rgb_range <<<"$status")" == full && "$(value scale <<<"$status")" == 1.0 && "$(value primary <<<"$status")" == yes ]] || fail "certified state not reached: $status"
# Mutter stores no monitors.xml for virtual monitors: persistence across a
# reboot is a physical check (docs/PHYSICAL_QUALIFICATION_CHECKLIST.md).
stop_mutter
# 12. Only a far refresh rate: degraded, nothing applied, no marker.
start_mutter --virtual-monitor 2560x1440@100
reset
[[ "$rc" == 4 && ! -e "$marker" ]] && grep -Fq 'Degraded' "$work/out" || fail "degraded mode applied (rc=$rc)"
[[ "$(helper status Meta-0 | value current_mode)" == 2560x1440@100.000 ]] || fail 'degraded repair changed the state'
stop_mutter
# 17. Target resolution not advertised: unavailable.
start_mutter --virtual-monitor 1920x1080
reset
[[ "$rc" == 5 && ! -e "$marker" ]] || fail "unavailable mode not refused (rc=$rc)"
stop_mutter
# Two monitors: the mono-screen certified profile is refused.
start_mutter --virtual-monitor 2560x1440@240 --virtual-monitor 1920x1080
reset
[[ "$rc" == 1 && ! -e "$marker" ]] && grep -Fq 'multi-monitor' "$work/out" || fail "multi-monitor layout forced (rc=$rc)"

# 18. Watcher on real MonitorsChanged signals: a burst gives one check, and the
# watcher survives a Mutter restart.
cat > "$libexec/fedora-gnome-display-repair" <<'SH'
#!/usr/bin/env bash
printf 'repair %s\n' "$*" >> "$XDG_STATE_HOME/calls"
SH
chmod +x "$libexec/fedora-gnome-display-repair"
printf 'DISPLAY_REPAIR_ENABLED=true\nDISPLAY_REPAIR_ON_MONITOR_CHANGE=true\n' > "$state/display-policy.env"
bash "$repo/display-watch.sh" 2>"$work/watch.err" & watcher=$!
sleep 2
for scale in 1.25 2.0 1.0; do
  gdctl set --logical-monitor --primary --monitor Meta-0 --scale "$scale" --logical-monitor --monitor Meta-1 --right-of Meta-0 || fail 'layout change'
  sleep 0.3
done
sleep 5
[[ "$(grep -c '^repair --check' "$XDG_STATE_HOME/calls")" == 1 ]] || fail "burst not coalesced: $(cat "$XDG_STATE_HOME/calls")"
stop_mutter
start_mutter --virtual-monitor 2560x1440@240
sleep 1
kill -0 "$watcher" || fail 'watcher stopped when Mutter restarted'
gdctl set --logical-monitor --primary --monitor Meta-0 --scale 1.25 || fail 'layout change after restart'
sleep 5
[[ "$(grep -c '^repair --check' "$XDG_STATE_HOME/calls")" -ge 2 ]] || fail 'no check after the Mutter restart'
! grep -Eq '^repair --(restore|snapshot|reset-certified)' "$XDG_STATE_HOME/calls" || fail 'a monitor change replayed a layout'
kill -TERM "$watcher"; rc=0; wait "$watcher" || rc=$?
[[ "$rc" == 0 ]] || fail "watcher stop rc=$rc"
stop_mutter
rm -rf -- "$work"
echo 'display recovery F45 behavior: PASS'
INNER
chmod 0644 "$tmp/inner.sh"
cd /
runuser -u "$user" -- env -i PATH=/usr/bin:/usr/sbin XDG_DATA_DIRS=/usr/share \
  timeout 900 dbus-run-session -- bash "$tmp/inner.sh" "$tmp/repo"
