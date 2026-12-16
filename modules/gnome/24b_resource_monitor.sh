#!/usr/bin/env bash
set -Eeuo pipefail

# Moniteur de ressources : Vitals depuis l'artefact relu, télémétrie compacte en haut à droite ; la charge de l'Arc B580 reste non mesurée tant qu'un fondation xe n'est pas qualifiée.
# Contrat de module : precheck, plan, apply, postcheck (docs/ARCHITECTURE.md, section « Contrat d'exécution »).

resource_monitor_extension_dir() {
  printf '%s/%s' "${XDG_DATA_HOME:-$HOME/.local/share}/gnome-shell/extensions" "${RESOURCE_MONITOR_UUID:-Vitals@CoreCoding.com}"
}

resource_monitor_schema_dir() {
  printf '%s/schemas' "$(resource_monitor_extension_dir)"
}

resource_monitor_find_cpu_sensor() {
  local hwmon chip input base label fallback=""
  for hwmon in /sys/class/hwmon/hwmon*; do
    [[ -d "$hwmon" && -r "$hwmon/name" ]] || continue
    chip="$(<"$hwmon/name")"
    case "$chip" in k10temp|zenpower) ;; *) continue ;; esac
    for input in "$hwmon"/temp*_input; do
      [[ -r "$input" ]] || continue
      base="${input%_input}"
      label="$(cat "${base}_label" 2>/dev/null || true)"
      [[ -n "$fallback" ]] || fallback="$input|${label:-$chip}"
      if [[ "$label" == "Tctl" ]]; then
        printf '%s|%s\n' "$input" "$label"
        return 0
      fi
    done
  done
  [[ -n "$fallback" ]] || return 1
  printf '%s\n' "$fallback"
}

resource_monitor_find_b580_card() {
  local card vendor device
  for card in /sys/class/drm/card[0-9]*; do
    [[ -r "$card/device/vendor" && -r "$card/device/device" ]] || continue
    vendor="$(tr '[:upper:]' '[:lower:]' < "$card/device/vendor")"
    device="$(tr '[:upper:]' '[:lower:]' < "$card/device/device")"
    if [[ "$vendor" == "0x8086" && "$device" == "0xe20b" ]]; then
      basename "$card"
      return 0
    fi
  done
  return 1
}

resource_monitor_gpu_temperature_path() {
  local card="$1" path
  for path in "/sys/class/drm/$card/device/hwmon"/hwmon*/temp*_input; do
    [[ -r "$path" ]] && { printf '%s\n' "$path"; return 0; }
  done
  return 1
}

resource_monitor_set() {
  local key="$1" value="$2"
  run_mutating GNOME gsettings --schemadir "$(resource_monitor_schema_dir)" set \
    "${RESOURCE_MONITOR_SCHEMA:-org.gnome.shell.extensions.vitals}" "$key" "$value"
}

# Telemetry role (prefix RESOURCE_MONITOR_*, kept for configuration
# compatibility): Vitals, the only GNOME 51 identity in the lock.
resource_monitor_vitals_position() {
  case "${RESOURCE_MONITOR_POSITION:-right}" in
    left) printf '0' ;;
    center) printf '1' ;;
    right) printf '2' ;;
    *) return 1 ;;
  esac
}

# Top-bar sensors Vitals can address by a stable identifier. CPU/GPU temperature sensor
# identifiers depend on the detected hwmon chips, so they are pinned from the Vitals menu.
resource_monitor_vitals_hot_sensors() {
  local sensors=()
  is_true "${RESOURCE_MONITOR_CPU_USAGE:-true}" && sensors+=("'_processor_usage_'")
  is_true "${RESOURCE_MONITOR_RAM:-true}" && sensors+=("'_memory_usage_'")
  if is_true "${RESOURCE_MONITOR_NETWORK:-true}"; then
    sensors+=("'__network-rx_max__'" "'__network-tx_max__'")
  fi
  local joined=""
  local item
  for item in "${sensors[@]}"; do joined+="${joined:+, }$item"; done
  printf '[%s]' "$joined"
}

resource_monitor_vitals_apply() {
  local position
  position="$(resource_monitor_vitals_position)" || return "$EXIT_APPLY_FAILED"
  resource_monitor_set update-time "${RESOURCE_MONITOR_REFRESH_SECONDS:-2}" || return "$EXIT_APPLY_FAILED"
  resource_monitor_set position-in-panel "$position" || return "$EXIT_APPLY_FAILED"
  resource_monitor_set show-processor "${RESOURCE_MONITOR_CPU_USAGE:-true}" || return "$EXIT_APPLY_FAILED"
  resource_monitor_set show-memory "${RESOURCE_MONITOR_RAM:-true}" || return "$EXIT_APPLY_FAILED"
  resource_monitor_set show-network "${RESOURCE_MONITOR_NETWORK:-true}" || return "$EXIT_APPLY_FAILED"
  resource_monitor_set show-temperature "${RESOURCE_MONITOR_CPU_TEMPERATURE:-true}" || return "$EXIT_APPLY_FAILED"
  resource_monitor_set show-gpu "${RESOURCE_MONITOR_GPU_USAGE:-false}" || return "$EXIT_APPLY_FAILED"
  resource_monitor_set hot-sensors "$(resource_monitor_vitals_hot_sensors)" || return "$EXIT_APPLY_FAILED"
}

resource_monitor_vitals_check() {
  local schema="${RESOURCE_MONITOR_SCHEMA:-org.gnome.shell.extensions.vitals}"
  local schema_dir position
  schema_dir="$(resource_monitor_schema_dir)"
  position="$(resource_monitor_vitals_position)" || return "$EXIT_POSTCHECK_FAILED"
  [[ "$(gsettings --schemadir "$schema_dir" get "$schema" update-time)" == "${RESOURCE_MONITOR_REFRESH_SECONDS:-2}" ]] || return "$EXIT_POSTCHECK_FAILED"
  [[ "$(gsettings --schemadir "$schema_dir" get "$schema" position-in-panel)" == "$position" ]] || return "$EXIT_POSTCHECK_FAILED"
  # Verify exactly what resource_monitor_vitals_apply wrote from the configuration.
  [[ "$(gsettings --schemadir "$schema_dir" get "$schema" show-processor)" == "${RESOURCE_MONITOR_CPU_USAGE:-true}" ]] || return "$EXIT_POSTCHECK_FAILED"
  [[ "$(gsettings --schemadir "$schema_dir" get "$schema" show-memory)" == "${RESOURCE_MONITOR_RAM:-true}" ]] || return "$EXIT_POSTCHECK_FAILED"
  [[ "$(gsettings --schemadir "$schema_dir" get "$schema" show-network)" == "${RESOURCE_MONITOR_NETWORK:-true}" ]] || return "$EXIT_POSTCHECK_FAILED"
  [[ "$(gsettings --schemadir "$schema_dir" get "$schema" show-temperature)" == "${RESOURCE_MONITOR_CPU_TEMPERATURE:-true}" ]] || return "$EXIT_POSTCHECK_FAILED"
  [[ "$(gsettings --schemadir "$schema_dir" get "$schema" show-gpu)" == "${RESOURCE_MONITOR_GPU_USAGE:-false}" ]] || return "$EXIT_POSTCHECK_FAILED"
  [[ "$(gsettings --schemadir "$schema_dir" get "$schema" hot-sensors)" == "$(resource_monitor_vitals_hot_sensors)" ]] || return "$EXIT_POSTCHECK_FAILED"
}

gnome_telemetry_precheck() {
  is_true "${ENABLE_RESOURCE_MONITOR:-false}" || return 0
  [[ "${RESOURCE_MONITOR_REFRESH_SECONDS:-}" == "2" ]] || return "$EXIT_PRECHECK_FAILED"
  command_exists python3 || return "$EXIT_PRECHECK_FAILED"
  gnome_extension_archive_cached Vitals RESOURCE_MONITOR || return "$EXIT_PRECHECK_FAILED"
}

gnome_telemetry_plan() {
  cat <<EOF
VITALS PLAN (top-bar telemetry):
- install Vitals v${RESOURCE_MONITOR_VERSION} from reviewed artifact ${RESOURCE_MONITOR_REVIEW_ID} (GNOME Shell ${RESOURCE_MONITOR_SHELL_VERSION})
- top-right compact telemetry: CPU usage, RAM used %, network download|upload, refreshed every ${RESOURCE_MONITOR_REFRESH_SECONDS:-2} s
- CPU/GPU temperature sensors are discovered by Vitals from hwmon; pin them from the Vitals menu (their identifiers depend on the detected chips)
- Intel Arc B580 load is optional and unmeasured until an xe backend is qualified; no percentage is synthesized
EOF
}

gnome_telemetry_apply() {
  local uuid="${RESOURCE_MONITOR_UUID:-Vitals@CoreCoding.com}"
  is_true "${ENABLE_RESOURCE_MONITOR:-false}" || return 0

  run_mutating GNOME bash "$REPO_ROOT/scripts/gnome/install-resource-monitor.sh" \
    "${RESOURCE_MONITOR_SOURCE_URL:-}" "$uuid" "${RESOURCE_MONITOR_SHELL_VERSION:-51}" || return "$EXIT_APPLY_FAILED"

  resource_monitor_vitals_apply || return "$EXIT_APPLY_FAILED"
  if ! is_true "${DRY_RUN:-true}"; then
    if resource_monitor_find_b580_card >/dev/null 2>&1; then
      log_warn GNOME 'Vitals: B580 GPU load is unmeasured until an xe backend is qualified; temperature sensors can be pinned from its menu'
    fi
    gnome_extension_enable_checked Vitals "$uuid" || return "$EXIT_APPLY_FAILED"
  fi
}

gnome_telemetry_postcheck() {
  local uuid="${RESOURCE_MONITOR_UUID:-Vitals@CoreCoding.com}"
  local extension_dir gpu_card
  is_true "${DRY_RUN:-true}" && return 0
  is_true "${ENABLE_RESOURCE_MONITOR:-false}" || return 0
  extension_dir="$(resource_monitor_extension_dir)"

  [[ -r "$extension_dir/metadata.json" ]] || return "$EXIT_POSTCHECK_FAILED"
  grep -Fxq "source_url=${RESOURCE_MONITOR_SOURCE_URL:-}" "$extension_dir/.fedora-gnome-custom-source" || return "$EXIT_POSTCHECK_FAILED"
  grep -Fxq "review_id=${RESOURCE_MONITOR_REVIEW_ID:-}" "$extension_dir/.fedora-gnome-custom-source" || return "$EXIT_POSTCHECK_FAILED"
  gnome_extension_archive_installed RESOURCE_MONITOR || return "$EXIT_POSTCHECK_FAILED"
  gnome_extension_active_or_pending "$uuid" || return "$EXIT_POSTCHECK_FAILED"
  resource_monitor_vitals_check || return "$EXIT_POSTCHECK_FAILED"

  if runtime_is_baremetal; then
    resource_monitor_find_cpu_sensor >/dev/null || { log_error GNOME 'Vitals telemetry cannot resolve the Ryzen CPU temperature sensor'; return "$EXIT_POSTCHECK_FAILED"; }
    gpu_card="$(resource_monitor_find_b580_card 2>/dev/null)" || { log_error GNOME 'Vitals telemetry cannot resolve Intel Arc B580 8086:e20b'; return "$EXIT_POSTCHECK_FAILED"; }
    log_warn GNOME 'B580 GPU load is optional and unmeasured until an xe backend is qualified'
    if is_true "${RESOURCE_MONITOR_GPU_TEMPERATURE:-true}" && ! resource_monitor_gpu_temperature_path "$gpu_card" >/dev/null; then
      log_warn GNOME 'Vitals: optional B580 temperature hwmon source unavailable'
    fi
  fi
}
