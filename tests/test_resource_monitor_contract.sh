#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONF="$ROOT/config/gnome.conf"
INSTALLER="$ROOT/scripts/gnome/install-resource-monitor.sh"
MODULE="$ROOT/modules/gnome/24b_resource_monitor.sh"
DOCTOR="$ROOT/diagnostics/resource-monitor-doctor"
PLAN="$ROOT/manifests/module-plan.conf"

for file in "$CONF" "$INSTALLER" "$MODULE" "$DOCTOR" "$PLAN"; do
  [[ -f "$file" ]] || { echo "Resource Monitor contract file missing: $file" >&2; exit 1; }
done
bash -n "$INSTALLER"; bash -n "$MODULE"; bash -n "$DOCTOR"

for token in \
  'ENABLE_RESOURCE_MONITOR="true"' \
  'RESOURCE_MONITOR_REFRESH_SECONDS="2"'; do
  grep -Fq "$token" "$CONF" || { echo "Resource Monitor config missing: $token" >&2; exit 1; }
done

grep -Fq 'gnome.telemetry|GNOME|gnome.extensions|modules/gnome/24b_resource_monitor.sh' "$PLAN"
grep -Fq 'gnome.polish|GNOME|gnome.telemetry|modules/gnome/24c_ubuntu_polish.sh' "$ROOT/manifests/module-plan.conf"
grep -Fq 'gnome.display_repair|GNOME|gnome.polish|modules/gnome/25_display_repair.sh' "$PLAN"



for token in \
  '0x8086' '0xe20b' 'k10temp|zenpower' \
  'update-time' 'position-in-panel' 'show-processor' 'show-memory' 'show-network' \
  'show-temperature' 'show-gpu' 'hot-sensors' 'runtime_is_baremetal'; do
  grep -Fq "$token" "$MODULE" || { echo "Vitals telemetry module invariant missing: $token" >&2; exit 1; }
done

# Vitals is the only GNOME 51 telemetry identity: the GNOME 50 Resource Monitor
# and Show Desktop Plus settings and their configuration keys are gone.
for gone in itemsposition cpustatus ramstatus netethstatus diskstatsstatus thermalcputemperaturestatus refreshtime; do
  if grep -Fq "$gone" "$MODULE" "$DOCTOR"; then echo "GNOME 50 Resource Monitor setting still used: $gone" >&2; exit 1; fi
done
for gone in left-click-action middle-click-action show-hidden-count icon-style; do
  if grep -Fq "$gone" "$ROOT/modules/gnome/24_gnome_extensions.sh"; then echo "GNOME 50 Show Desktop Plus setting still used: $gone" >&2; exit 1; fi
done
for gone in RESOURCE_MONITOR_SHOW_ICONS SHOW_DESKTOP_PLUS_LEFT_CLICK_ACTION SHOW_DESKTOP_PLUS_MIDDLE_CLICK_ACTION \
  SHOW_DESKTOP_PLUS_CURRENT_MONITOR_ONLY SHOW_DESKTOP_PLUS_ICON_STYLE SHOW_DESKTOP_PLUS_SHOW_HIDDEN_COUNT; do
  if grep -q "^$gone=" "$CONF"; then echo "configuration key without effect: $gone" >&2; exit 1; fi
done

for token in 'Ryzen CPU temperature source' 'Intel Arc B580' 'B580 GPU load source' 'B580 temperature source' 'EXPECTED' 'runtime_is_baremetal'; do
  grep -Fq "$token" "$DOCTOR" || { echo "Resource Monitor doctor invariant missing: $token" >&2; exit 1; }
done

for forbidden in 'run_mutating' 'sudo ' 'dnf -y install' 'gnome-extensions install'; do
  if grep -Fq "$forbidden" "$DOCTOR"; then
    echo "Resource Monitor doctor must remain read-only: $forbidden" >&2; exit 1
  fi
done

if grep -RFiq 'Astra Monitor' "$ROOT/config" "$ROOT/manifests" "$ROOT/modules/gnome" "$ROOT/scripts/gnome"; then
  echo 'Astra Monitor must not be part of the Golden telemetry profile' >&2; exit 1
fi

echo 'Resource Monitor telemetry contract: PASS'
