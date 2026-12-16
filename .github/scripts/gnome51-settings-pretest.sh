#!/usr/bin/env bash
# Real schemas/settings in a disposable Fedora 45 CI container. No Shell or hardware PASS.
set -Eeuo pipefail
[[ "${CI:-}" == true && -f /.dockerenv ]] || exit 50
grep -Eq '^VERSION_ID="?45"?$' /etc/os-release || exit 50
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
python3 "$ROOT/scripts/development/fedora-profile.py" candidate "$ROOT" 45
if [[ "${1:-}" != --user ]]; then
  [[ "$EUID" == 0 ]] || exit 50
  useradd -m gnome51settings
  # The private archive cache belongs to the desktop user, as on the PC.
  install -d -m 0755 "$ROOT/state" "$ROOT/state/artifacts"
  install -d -o gnome51settings -g gnome51settings -m 0700 "$ROOT/state/artifacts/gnome-extensions"
  exec runuser -u gnome51settings -- env HOME=/home/gnome51settings \
    XDG_DATA_HOME=/home/gnome51settings/.local/share CI=true \
    dbus-run-session -- bash "$0" --user
fi
[[ "$EUID" != 0 && "$(id -un)" == gnome51settings ]] || exit 50
# shellcheck source=config/gnome-extensions.lock
source "$ROOT/config/gnome-extensions.lock"
# Production path: the explicit fetch from the exact lock URLs into the verified
# cache (only it is retried against mirror hiccups), then a real installation of
# each extension from that cache with the production installer.
installer="$ROOT/scripts/gnome/install-pinned-extension.sh"
for attempt in 1 2 3; do
  if bash "$installer" --fetch; then break; fi
  [[ "$attempt" != 3 ]] || { echo 'qualified extension archives could not be fetched' >&2; exit 1; }
  sleep 20
done
for prefix in DING SHOW_DESKTOP_PLUS RESOURCE_MONITOR TILING_ASSISTANT; do
  uuid="${prefix}_UUID"
  [[ ! -e "$XDG_DATA_HOME/gnome-shell/extensions/${!uuid}" ]] || { echo "${!uuid} preinstalled" >&2; exit 1; }
  bash "$installer" "$prefix" | grep -F "Installed reviewed extension: ${!uuid}"
  bash "$installer" --verify-installed "$prefix"
done
run_mutating() { shift; "$@"; }
is_true() { [[ "$1" == true ]]; }
EXIT_APPLY_FAILED=30
EXIT_POSTCHECK_FAILED=40
# These are the same production settings functions exercised in the QEMU session lab.
# shellcheck source=modules/gnome/24_gnome_extensions.sh
source "$ROOT/modules/gnome/24_gnome_extensions.sh"
# shellcheck source=modules/gnome/24b_resource_monitor.sh
source "$ROOT/modules/gnome/24b_resource_monitor.sh"
gnome_ding_settings_apply
gnome_show_desktop_button_settings_apply
gnome_show_desktop_button_settings_check
resource_monitor_vitals_apply
resource_monitor_vitals_check
test "$(xdg-user-dir DESKTOP)" = "$HOME/Bureau"
schema_dir="$(gnome_ding_schema_dir)"
test "$(gsettings --schemadir "$schema_dir" get "$DING_SCHEMA" show-trash)" = true
test "$(gsettings --schemadir "$schema_dir" get "$DING_SCHEMA" show-home)" = false
test "$(gsettings --schemadir "$schema_dir" get "$DING_SCHEMA" show-volumes)" = false
test "$(gsettings --schemadir "$schema_dir" get "$DING_SCHEMA" show-network-volumes)" = false
echo 'GNOME 51 reviewed schemas, desktop settings and Vitals: PASS; session activation and hardware remain separate.'
