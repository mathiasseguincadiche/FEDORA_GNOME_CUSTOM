#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=.github/scripts/fedora-greeter-ready.sh
source "$ROOT/.github/scripts/fedora-greeter-ready.sh"
step=0
bus_ready=true
usb_ready=true
power_owner_ready=true
power_property_ready=true
power_property_mode=value
calls_file="$(mktemp)"
trap 'rm -f "$calls_file"' EXIT
calls() { wc -l <"$calls_file"; }
nokbd='Error: GDBus.Error:org.freedesktop.DBus.Error.Failed: Failed to get property Brightness on interface org.gnome.SettingsDaemon.Power.Keyboard'
loginctl() {
  if [[ "$1" == list-sessions ]]; then
    if (( step >= 1 )); then echo 'c1 60578 gdm-greeter seat0 tty1'; fi
    return 0
  fi
  case "$4" in
    Class) echo greeter ;; Type) echo wayland ;; Active) echo yes ;; User) echo 60578 ;;
  esac
}
systemctl() { (( step >= 2 )); }
pgrep() { (( step >= 3 )); }
sudo() {
  if [[ "$*" == *org.freedesktop.DBus.NameHasOwner* ]]; then
    case "${!#}" in
      org.gnome.SettingsDaemon.UsbProtection)
        if (( step >= 5 )) && "$usb_ready"; then echo '(true,)'; else echo '(false,)'; fi ;;
      org.gnome.SettingsDaemon.Power)
        if (( step >= 6 )) && "$power_owner_ready"; then echo '(true,)'; else echo '(false,)'; fi ;;
      *) return 2 ;;
    esac
  elif [[ "$*" == *org.freedesktop.DBus.Properties.Get* ]]; then
    [[ "$*" == *'--timeout=2 --dest org.gnome.SettingsDaemon.Power --object-path /org/gnome/SettingsDaemon/Power --method org.freedesktop.DBus.Properties.Get org.gnome.SettingsDaemon.Power.Keyboard Brightness' ]] || return 2
    # Count readiness probes only; the timeout diagnostics read it once more.
    (( step >= 90 )) || echo call >>"$calls_file"
    if ! (( step >= 7 )) || ! "$power_property_ready"; then
      echo 'Error: GDBus.Error:org.freedesktop.DBus.Error.NoReply: Timeout was reached' >&2; return 1
    fi
    case "$power_property_mode" in
      value) echo '(<-1>,)' ;;
      nokbd) echo "$nokbd" >&2; return 1 ;;
      *) echo "$power_property_mode" >&2; return 1 ;;
    esac
  else
    (( step >= 4 )) && "$bus_ready"
  fi
}
sleep() { ((step+=1)); }
fedora_lab_wait_greeter
[[ "$step" == 7 && "$(calls)" == 2 ]]
step=0
bus_ready=false
if fedora_lab_wait_greeter >/dev/null 2>&1; then
  echo 'greeter without a ready GNOME bus was accepted' >&2; exit 1
fi
[[ "$step" == 90 ]]
step=0
bus_ready=true
usb_ready=true
power_owner_ready=false
: >"$calls_file"
if fedora_lab_wait_greeter >/dev/null 2>&1; then
  echo 'greeter with unowned Power bus was accepted' >&2; exit 1
fi
[[ "$step" == 90 && "$(calls)" == 0 ]]
step=0
power_owner_ready=true
power_property_ready=false
if fedora_lab_wait_greeter >/dev/null 2>&1; then
  echo 'greeter with owned Power name but unresponsive property handler was accepted' >&2; exit 1
fi
[[ "$step" == 90 && "$(calls)" -gt 0 ]]
step=0
bus_ready=true
usb_ready=false
power_property_ready=true
: >"$calls_file"
if fedora_lab_wait_greeter >/dev/null 2>&1; then
  echo 'greeter with unregistered USB protection was accepted' >&2; exit 1
fi
[[ "$step" == 90 && "$(calls)" == 0 ]]
# gsd-power's own handler error (no keyboard backlight, upower 1.91.6 in QEMU)
# is a reply from its main loop and is accepted, after the same steps.
step=0
usb_ready=true
power_property_mode=nokbd
: >"$calls_file"
fedora_lab_wait_greeter >/dev/null
[[ "$step" == 7 && "$(calls)" == 2 ]]
# Any other answer is not a reply from that handler and still blocks.
for power_property_mode in \
  'Error: GDBus.Error:org.freedesktop.DBus.Error.NoReply: Timeout was reached' \
  'Error: GDBus.Error:org.freedesktop.DBus.Error.ServiceUnknown: The name is not activatable' \
  'Error: GDBus.Error:org.freedesktop.DBus.Error.UnknownObject: No such object path /org/gnome/SettingsDaemon/Power' \
  'Error: GDBus.Error:org.freedesktop.DBus.Error.InvalidArgs: No such interface org.gnome.SettingsDaemon.Power.Keyboard' \
  'Error: GDBus.Error:org.freedesktop.DBus.Error.InvalidArgs: No such property Brightness' \
  'Error: GDBus.Error:org.freedesktop.DBus.Error.Failed: Failed to get property Steps on interface org.gnome.SettingsDaemon.Power.Keyboard' \
  "$nokbd (trailing)" \
  "Error: GDBus.Error:org.freedesktop.DBus.Error.NoReply: $nokbd"; do
  step=0
  : >"$calls_file"
  if fedora_lab_wait_greeter >/dev/null 2>&1; then
    echo "greeter accepted a Power answer not produced by its handler: $power_property_mode" >&2; exit 1
  fi
  [[ "$step" == 90 && "$(calls)" -gt 0 ]]
done
# The timeout names the unmet criterion and prints the bounded diagnostics.
step=0
power_property_mode=value
power_property_ready=false
timeout_log="$(fedora_lab_wait_greeter 2>&1 >/dev/null || true)"
grep -Fx 'Last unmet greeter criterion: session c1: Power.Keyboard Brightness property read failed' <<<"$timeout_log" >/dev/null
grep -Fx -- '--- end greeter diagnostics ---' <<<"$timeout_log" >/dev/null
power_property_ready=true
guest="$(cat "$ROOT/.github/scripts/fedora-gnome-guest.sh")"
python3 - "$guest" <<'PY'
import sys
section=sys.argv[1].split("  end-session)",1)[1].split("  session)",1)[0]
assert section.index("gnome-session-quit --logout") < section.index("fedora_lab_wait_greeter") < section.index("systemctl stop gdm") < section.index("journal_health 0")
assert "reset-failed" not in section
print("Fedora greeter synchronization: PASS (scope/process/Shell/USB and Power handler reply observed; other Power errors and timeout block)")
PY
