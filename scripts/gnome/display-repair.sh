#!/usr/bin/env bash
# Display repair, installed as ~/.local/libexec/fedora-gnome-display-repair. --check (default)
# only prints the layout; --snapshot and --restore keep the layout across sleep;
# --reset-certified reapplies the certified mode on the single certified screen.
set -Eeuo pipefail

state_root="${XDG_STATE_HOME:-$HOME/.local/state}/fedora-gnome-custom"
mkdir -p "$state_root"
action="${1:---check}"
case "$action" in --check|--snapshot|--restore|--reset-certified) ;; *) echo 'Usage: display-repair [--check|--snapshot|--restore|--reset-certified]' >&2; exit 2;; esac
[[ "$action" != --snapshot ]] || rm -f "$state_root/display-before-suspend.json"
# A restore attempt that stops before its outcome is recorded must not leave an earlier success behind.
[[ "$action" != --restore ]] || rm -f "$state_root/display-repair-last.txt"
policy="$state_root/display-policy.env"
[[ ! -r "$policy" ]] || source "$policy"
profile="$state_root/display-profile.env"
[[ -r "$profile" ]] || { echo "Certified display profile missing: $profile" >&2; exit 1; }
helper="$(dirname "${BASH_SOURCE[0]}")/fedora-gnome-display-state.py"
[[ -r "$helper" ]] || helper="$(dirname "${BASH_SOURCE[0]}")/display-state.py"
display_state() { python3 -I "$helper" "$@"; }

profile_value() {
  local key="$1"
  awk -F= -v wanted="$key" '$1==wanted {sub(/^[^=]*=/, ""); print; exit}' "$profile"
}

expected_edid="$(profile_value edid_sha256)"
[[ "$expected_edid" =~ ^[0-9a-f]{64}$ ]] || { echo 'Certified EDID hash missing or invalid.' >&2; exit 1; }
[[ "${XDG_SESSION_TYPE:-}" == wayland ]] || { echo 'Display repair requires the GNOME Wayland session.' >&2; exit 1; }
command -v gdctl >/dev/null || { echo 'gdctl is unavailable (Mutter tooling missing).' >&2; exit 1; }

# The certified screen is found by its validated EDID on the Arc B580, wherever
# it is plugged: the DRM card number and the connector name may change.
connectors="$(display_state connectors 8086 e20b)" || { echo 'Intel Arc B580 8086:e20b or its DRM card not found.' >&2; exit 1; }
matches="$(awk -F'\t' -v edid="$expected_edid" '$5==edid' <<<"$connectors")"
count="$(grep -c . <<<"$matches" || true)"
(( count == 1 )) || { echo "Expected exactly one connected B580 connector matching certified EDID; found $count." >&2; exit 1; }
IFS=$'\t' read -r _ bdf card connector _ <<<"$matches"
connector="${connector#"$card"-}"

if [[ "$action" == --check ]]; then
  gdctl show --verbose
  exit 0
fi
snapshot="$state_root/display-before-suspend.json"
if [[ "$action" == --snapshot ]]; then
  # The watcher passes the pre-sleep deadline (epoch seconds): a late capture is discarded.
  display_state snapshot "$snapshot" ${DISPLAY_SNAPSHOT_DEADLINE:+"$DISPLAY_SNAPSHOT_DEADLINE"}
  exit 0
fi
if [[ "$action" == --restore ]]; then
  # The marker binds the outcome to this boot and to the pre-sleep snapshot it
  # consumed; a failure replaces any earlier success, so it cannot be reused.
  snapshot_epoch="$(stat -c %Y -- "$snapshot" 2>/dev/null || echo none)"
  rc=0; display_state restore "$snapshot" || rc=$?
  result=verified; (( rc == 0 )) || result=failed
  tmp="$(mktemp "$state_root/.display-repair.XXXXXX")"
  printf 'utc=%s\nepoch=%s\nboot_id=%s\nrestore_id=%s\nsnapshot_epoch=%s\nbdf=%s\nconnector=%s\nedid_sha256=%s\naction=restore-preserved-layout\nresult=%s\n' \
    "$(date -u +%FT%TZ)" "$(date +%s)" "$(</proc/sys/kernel/random/boot_id)" "$(</proc/sys/kernel/random/uuid)" "$snapshot_epoch" \
    "$bdf" "$connector" "$expected_edid" "$result" > "$tmp"
  mv -f "$tmp" "$state_root/display-repair-last.txt"
  exit "$rc"
fi

# The factory profile is an explicit manual action, limited to a single display,
# and serialized with the watcher's automatic recovery.
exec 9>"$state_root/display-repair.lock"
flock -w 30 9 || { echo 'Another display recovery is still running; nothing was changed.' >&2; exit 1; }
# Mutter lists every connected monitor, on every GPU, even one left disabled.
monitors="$(display_state status "$connector" | awk -F= '$1=="monitor_count" {print $2}')" || { echo "Mutter display state unavailable for $connector; nothing was changed." >&2; exit 3; }
[[ "$monitors" == 1 ]] || { echo "Certified-profile reset refuses a multi-monitor layout (${monitors:-unknown} monitors); nothing was changed." >&2; exit 1; }

width="${DISPLAY_TARGET_WIDTH:-2560}"
height="${DISPLAY_TARGET_HEIGHT:-1440}"
refresh="${DISPLAY_TARGET_REFRESH_HZ:-240}"
tolerance="${DISPLAY_CERT_TOLERANCE_HZ:-1.0}"
scale="${DISPLAY_TARGET_SCALE:-1.0}"
color_mode="${DISPLAY_TARGET_COLOR_MODE:-default}"
rgb_range="${DISPLAY_TARGET_RGB_RANGE:-full}"

# Same tolerance as the certification: a farther refresh rate is never applied.
rc=0
plan="$(display_state plan "$connector" "$width" "$height" "$refresh" "$tolerance")" || rc=$?
IFS=$'\t' read -r kind mode advertised <<<"$plan"
case "$rc:$kind" in
  0:exact|0:tolerance) ;;
  4:degraded) echo "Degraded: the best ${width}x${height} mode on $connector is ${advertised} Hz, outside ${refresh} ± ${tolerance} Hz; nothing was changed." >&2; exit 4 ;;
  5:unavailable) echo "Unavailable: no ${width}x${height} mode advertised by certified connector $connector; nothing was changed." >&2; exit 5 ;;
  *) echo "Mutter display state unavailable for $connector; nothing was changed." >&2; exit 3 ;;
esac

gdctl_args=(--logical-monitor --primary --scale "$scale" --monitor "$connector" --mode "$mode" --color-mode "$color_mode" --rgb-range "$rgb_range")
gdctl set --verify "${gdctl_args[@]}" >/dev/null 2>&1 || { echo "Mode $mode cannot be verified on certified connector $connector; nothing was changed." >&2; exit 1; }
gdctl set --persistent "${gdctl_args[@]}" || { echo "Repair failed: Mutter refused the certified configuration on $connector." >&2; exit 1; }

# The accepted D-Bus call is not proof: read the resulting state back.
rc=0
verified="$(display_state verify "$connector" "$mode" "$scale" "$rgb_range" "$color_mode")" || rc=$?
(( rc == 0 )) || { echo "Repair failed: the state Mutter reports on $connector differs from the certified profile; no repair marker written." >&2; exit 1; }
rgb_result=verified
[[ "$verified" != *rgb_range=unverified* ]] || { rgb_result=unverified; echo "Warning: Mutter does not report the RGB range of $connector; it is not proven." >&2; }

tmp="$(mktemp "$state_root/.display-repair.XXXXXX")"
{
  printf 'utc=%s\n' "$(date -u +%FT%TZ)"
  printf 'bdf=%s\n' "$bdf"
  printf 'card=%s\n' "$card"
  printf 'connector=%s\n' "$connector"
  printf 'edid_sha256=%s\n' "$expected_edid"
  printf 'action=reset-certified\n'
  printf 'mode=%s\n' "$mode"
  printf 'mode_class=%s\n' "$kind"
  printf 'rgb_range=%s\n' "$rgb_result"
  printf 'result=verified\n'
  gdctl show --verbose 2>&1 || true
} > "$tmp"
chmod 0600 "$tmp"
mv -f "$tmp" "$state_root/display-repair-last.txt"
echo "Certified profile applied and verified on $connector: $mode ($kind)."
