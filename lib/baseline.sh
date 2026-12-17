#!/usr/bin/env bash
# Hardware baseline helpers: state paths, read-only sysfs inventory (CPU, GPU, NVMe,
# memory, EDID) and the fingerprint the pre-APPLY baseline is bound to.

baseline_state_dir() { printf '%s/baseline' "$STATE_ROOT"; }
baseline_evidence_dir() { printf '%s/evidence' "$(baseline_state_dir)"; }
baseline_certification_path() { printf '%s/certified.ok' "$(baseline_state_dir)"; }
baseline_ensure_dirs() { mkdir -p "$(baseline_evidence_dir)"; }

baseline_hw_value() {
  local path="$1" fallback="${2:-unknown}"
  if [[ -r "$path" ]]; then
    tr -d '\000' < "$path" | sed -n 1p
  else
    printf '%s\n' "$fallback"
  fi
}

baseline_cpu_model() {
  awk -F: '/model name/ {gsub(/^[ \t]+/, "", $2); print $2; exit}' /proc/cpuinfo 2>/dev/null || printf 'unknown\n'
}

baseline_find_expected_gpu() {
  local dev vendor device driver expected_vendor expected_device
  expected_vendor="$(normalize_hex "${EXPECTED_GPU_PCI_VENDOR:-8086}")"
  expected_device="$(normalize_hex "${EXPECTED_GPU_PCI_DEVICE:-e20b}")"
  for dev in /sys/bus/pci/devices/*; do
    [[ -r "$dev/vendor" && -r "$dev/device" ]] || continue
    vendor="$(normalize_hex "$(<"$dev/vendor")")"
    device="$(normalize_hex "$(<"$dev/device")")"
    [[ "$vendor" == "$expected_vendor" && "$device" == "$expected_device" ]] || continue
    driver=unbound
    [[ -L "$dev/driver" ]] && driver="$(basename "$(readlink -f "$dev/driver")")"
    printf '%s|%s\n' "${dev##*/}" "$driver"
    return 0
  done
  return 1
}

baseline_gpu_inventory() {
  local found driver
  found="$(baseline_find_expected_gpu 2>/dev/null || true)"
  [[ -n "$found" ]] || { printf 'missing\n'; return; }
  driver="${found#*|}"
  printf '%s:%s|driver=%s\n' "${EXPECTED_GPU_PCI_VENDOR:-8086}" "${EXPECTED_GPU_PCI_DEVICE:-e20b}" "$driver"
}

baseline_nvme_inventory() {
  local d
  for d in /sys/class/nvme/nvme*; do
    [[ -d "$d" ]] || continue
    printf 'model=%s|serial=%s|firmware=%s\n' \
      "$(baseline_hw_value "$d/model")" \
      "$(baseline_hw_value "$d/serial")" \
      "$(baseline_hw_value "$d/firmware_rev")"
  done | sort
}

baseline_nvme_model_count() {
  baseline_nvme_inventory | grep -Fc "model=${EXPECTED_NVME_MODEL:-CT1000T705SSD3}" || true
}

# Installed-memory class, rounded up to 4 GiB. MemTotal excludes what each kernel
# build reserves for itself, so its exact value changes between the Fedora kernel
# used for the baseline and upstream N or any later kernel. Rounding keeps a
# hardware identity (a different kit still changes the class) that survives the
# kernel switch done by APPLY; kernel identity is tracked by the runtime fingerprint.
baseline_memory_class_gib() {
  local meminfo="${1:-/proc/meminfo}" kib
  kib="$(awk '$1=="MemTotal:" {print $2; exit}' "$meminfo" 2>/dev/null || true)"
  [[ "$kib" =~ ^[0-9]+$ ]] || { printf 'unknown\n'; return 0; }
  local blocks=$(( (kib + 4194303) / 4194304 ))   # 4 GiB blocks, rounded up
  printf '%s\n' "$(( blocks * 4 ))"
}

baseline_memory_inventory() {
  printf 'mem_class_gib=%s|expected_gib=%s|kit_spd_mt_s=%s|kit_xmp_mt_s=%s|required_mt_s=6000\n' \
    "$(baseline_memory_class_gib)" \
    "${EXPECTED_RAM_GIB:-48}" \
    "${BASELINE_MEMORY_SPD_MT_S:-5600}" \
    "${BASELINE_MEMORY_XMP_MT_S:-6000}"
}

# Read the configured speed (not the DIMM's advertised maximum) of the
# populated memory devices only: an empty slot reports "Size: No Module
# Installed" and "Configured Memory Speed: Unknown" on the 4-slot board with
# 2 DIMMs. Distinct values, an Unknown or missing speed on a populated device,
# no populated device and failed reads must not certify 6000 MT/s.
baseline_memory_configured_speed() {
  local dmi speeds
  dmi="$(sudo dmidecode --type 17 2>/dev/null)" || return 1
  speeds="$(awk 'BEGIN { RS = ""; FS = "\n"; populated = 0 }
    {
      device = 0; empty = 0; speed = "missing"
      for (i = 1; i <= NF; i++) {
        line = $i; sub(/^[ \t]+/, "", line); sub(/[ \t]+$/, "", line)
        if (line == "Memory Device") device = 1
        else if (line ~ /^Size: (No Module Installed|Not Installed)$/) empty = 1
        else if (line ~ /^Configured Memory Speed:/) { speed = line; sub(/^Configured Memory Speed:[ \t]*/, "", speed) }
      }
      if (device && !empty) { print speed; populated++ }
    }
    END { if (populated == 0) exit 1 }' <<<"$dmi")" || return 1
  sort -u <<<"$speeds" | paste -sd, -
}

# Only the certified screen's EDID (lot 4C): plugging or removing another screen
# no longer invalidates the hardware evidence. An absent, invalid or ambiguous
# certified screen is recorded as unavailable, and evidence writers refuse it.
baseline_edid_hashes() {
  local edid
  if edid="$(hardware_b580_identity_edid_sha256 2>/dev/null)"; then
    printf 'edid=%s\n' "$edid"
  else
    printf 'edid=unavailable\n'
  fi
}
baseline_require_display_identity() {
  hardware_b580_identity_edid_sha256 >/dev/null 2>&1 && return 0
  log_error BASELINE 'certified display EDID absent, invalid or ambiguous on the Arc B580; no evidence written'
  return 1
}

# Explicit replacement of the certified screen. Nothing is accepted automatically:
# the user names the EDID SHA-256 of the single valid 2560x1440 candidate on the
# B580. That screen is recorded as the only acceptable one, then the hardware
# evidence, the certification and both profile copies are withdrawn: the full
# baseline qualification must be run again, and certify binds that screen only.
baseline_reenroll_display(){
  runtime_is_baremetal || return "$EXIT_SECURITY_BLOCK"
  local confirm="${1:-}" current path bdf card name edid file user_profile
  local -a connectors=()
  mapfile -t connectors < <(hardware_b580_connected_connectors)
  if (( ${#connectors[@]} != 1 )); then
    log_error BASELINE "display re-enrollment needs exactly one connected 2560x1440 screen with a valid EDID on the Arc B580; found ${#connectors[@]}; nothing changed"
    return 1
  fi
  IFS=$'\t' read -r path bdf card name edid <<<"${connectors[0]}"
  current="$(hardware_b580_expected_edid_sha256 2>/dev/null || true)"
  if [[ "$edid" == "$current" ]]; then
    printf 'The connected screen (%s) is already the certified display; nothing changed.\n' "${name#"$card"-}"
    return 0
  fi
  if [[ "$confirm" != "$edid" ]]; then
    printf 'Candidate screen: %s on %s, EDID SHA-256 %s\n' "${name#"$card"-}" "$bdf" "$edid"
    printf 'Certified screen: %s\n' "${current:-none}"
    printf 'To replace it, run: diagnostics/baseline-doctor reenroll-display %s\n' "$edid"
    [[ -z "$confirm" ]] || log_error BASELINE 'the confirmation does not match the connected candidate; nothing changed'
    return 1
  fi
  user_profile="${XDG_STATE_HOME:-$HOME/.local/state}/fedora-gnome-custom/display-profile.env"
  # The confirmed screen is recorded first: from then on it is the only screen the
  # identity, the evidence and certify accept (the previous one, plugged back, is not).
  printf 'edid_sha256=%s\nconnector=%s\nbdf=%s\nprevious_edid_sha256=%s\nutc=%s\n' "$edid" "${name#"$card"-}" "$bdf" "${current:-none}" "$(date -u +%FT%TZ)" \
    | evidence_atomic_write "$(hardware_display_reenroll_path)" 0600 || { log_error BASELINE 'cannot record the confirmed screen; nothing changed'; return 1; }
  # Then every proof of the previous qualification: hardware evidence, certification,
  # both profile copies. An interruption leaves an uncertified state, never a mixed one.
  shopt -s nullglob
  local -a withdrawn=("$(baseline_evidence_dir)"/*.ok)
  shopt -u nullglob
  for file in "${withdrawn[@]}" "$(baseline_certification_path)" "$(hardware_display_profile_path)" "$user_profile"; do
    rm -f -- "$file" && [[ ! -e "$file" ]] || { log_error BASELINE "cannot withdraw $file; re-enrollment incomplete"; return 1; }
  done
  printf 'Previous certified display withdrawn, hardware certification revoked. Run the hardware baseline qualification again, then certify, with only the new screen connected.\n'
}

baseline_fingerprint_payload(){
  printf 'board_vendor=%s\n' "$(baseline_hw_value /sys/class/dmi/id/board_vendor)"
  printf 'board=%s\n' "$(baseline_hw_value /sys/class/dmi/id/board_name)"
  printf 'bios_vendor=%s\n' "$(baseline_hw_value /sys/class/dmi/id/bios_vendor)"
  printf 'bios=%s\n' "$(baseline_hw_value /sys/class/dmi/id/bios_version)"
  printf 'bios_date=%s\n' "$(baseline_hw_value /sys/class/dmi/id/bios_date)"
  printf 'product_uuid=%s\n' "$(baseline_hw_value /sys/class/dmi/id/product_uuid)"
  printf 'cpu=%s\n' "$(baseline_cpu_model)"
  printf 'cpu_scaling_driver=%s\n' "$(hardware_platform_cpu_scaling_driver 2>/dev/null || echo unknown)"
  printf 'amd_pstate=%s\n' "$(hardware_platform_cpu_pstate_status 2>/dev/null || echo unknown)"
  printf 'cpu_boost=%s\n' "$(hardware_platform_cpu_boost_value 2>/dev/null || echo unknown)"
  printf 'gpu=%s\n' "$(baseline_gpu_inventory)"
  printf '[memory]\n%s\n' "$(baseline_memory_inventory)"
  printf '[nvme]\n%s\n' "$(baseline_nvme_inventory)"
  printf '[edid]\n%s\n' "$(baseline_edid_hashes)"
  printf 'persistent_data=%s\n' "$(persistent_data_probe 2>/dev/null || echo unavailable)"
}
baseline_fingerprint() {
  baseline_fingerprint_payload | sha256sum | awk '{print $1}'
}

baseline_write_evidence() {
  runtime_is_baremetal || return "$EXIT_SECURITY_BLOCK"
  local name="$1" status="$2" detail="${3:-}" path
  baseline_require_display_identity || return 1
  baseline_ensure_dirs
  path="$(baseline_evidence_dir)/$name.ok"
  {
    printf 'name=%s\nstatus=%s\nutc=%s\nfingerprint=%s\ndetail=%s\n' \
      "$name" "$status" "$(date -u +%FT%TZ)" "$(baseline_fingerprint)" "$detail"
  } | evidence_atomic_write "$path" 0600
}
baseline_evidence_valid(){
  runtime_is_baremetal || return 1
  local name="$1" file detail
  file="$(baseline_evidence_dir)/$name.ok"; [[ -s "$file" ]] || return 1
  grep -Fxq 'status=PASS' "$file" || return 1
  grep -Fxq "fingerprint=$(baseline_fingerprint)" "$file" || return 1
  detail="$(sed -n 's/^detail=//p' "$file")"
  case "$name" in
    memory-5600|memory-6000)
      physical_soak_evidence_detail_valid memory "$detail" || return 1
      [[ "$(physical_soak_detail_value "$detail" speed)" == "${name#memory-}" ]] || return 1
      ;;
    cpu-soak) physical_soak_evidence_detail_valid cpu "$detail" || return 1;;
  esac
  case "$name" in memory-5600|memory-6000|nvme-root|nvme-data|cpu-soak) grep -Eq '^detail=.*automated=true.*sha256=[0-9a-f]{64}' "$file";; esac
}
baseline_evidence_device() {
  awk -F'device=' '/^detail=/ {split($2,a," "); print a[1]; exit}' "$(baseline_evidence_dir)/$1.ok"
}

baseline_automatic_health_check(){
  runtime_is_baremetal || return 1
  persistent_data_validate_mount || return 1
  fedora_require_selected || return 1
  local configured_speed
  configured_speed="$(baseline_memory_configured_speed)" || configured_speed=unknown
  [[ "$configured_speed" == '6000 MT/s' ]] || { log_error BASELINE "DDR5 configured speed must be 6000 MT/s (reported: ${configured_speed:-unknown})"; return 1; }
  lscpu 2>/dev/null | grep -F "${EXPECTED_CPU:-AMD Ryzen 7 7700}" >/dev/null || return 1
  hardware_platform_validate_dmi || { log_error BASELINE 'MSI MAG B850M MORTAR WIFI DMI/AMI BIOS validation failed'; return 1; }
  hardware_platform_validate_cpu_power || { log_error BASELINE 'Ryzen AMD P-State/boost validation failed'; return 1; }
  hardware_platform_wifi_lock_valid || { log_error BASELINE 'Wi-Fi identity lock missing/stale'; return 1; }
  physical_bluetooth_lock_valid || { log_error BASELINE 'Bluetooth USB/btusb identity lock missing/stale'; return 1; }
  hardware_platform_validate_hwmon || { log_error BASELINE 'NCT6687D hwmon validation failed'; return 1; }
  physical_cooling_lock_valid || { log_error BASELINE 'pump/CPU/system fan channel lock missing/stale'; return 1; }
  driver_contract_validate || { log_error BASELINE 'critical kernel driver binding/provenance contract failed'; return 1; }
  local gpu driver
  gpu="$(baseline_find_expected_gpu)" || return 1; driver="${gpu#*|}"; [[ "$driver" == "${EXPECTED_GPU_KERNEL_DRIVER:-xe}" ]] || return 1
  (( $(baseline_nvme_model_count) >= ${EXPECTED_NVME_COUNT:-2} )) || return 1
  hardware_b580_pcie_validate || { log_error BASELINE 'Arc B580 PCIe x8 / ReBAR validation failed'; return 1; }
  storage_nvme_validate_all_expected || { log_error BASELINE 'strict T705 SMART/PCIe health validation failed'; return 1; }
  kernel_journal_require_clean 'kernel panic|Oops:|watchdog.*hard LOCKUP|MCE:.*Hardware Error|Machine Check|EDAC.*(UE|uncorrected)|xe.*(wedged|reset failed)|PCIe Bus Error: severity=Uncorrected|nvme.*(I/O error|reset controller)'
}

baseline_certify(){
  runtime_is_baremetal || return "$EXIT_SECURITY_BLOCK"
  baseline_evidence_valid memory-6000 || return 1
  baseline_evidence_valid nvme-root || return 1; baseline_evidence_valid nvme-data || return 1
  baseline_evidence_valid cpu-soak || return 1
  local rd dd path
  rd="$(baseline_evidence_device nvme-root)"; dd="$(baseline_evidence_device nvme-data)"
  [[ -n "$rd" && -n "$dd" && "$rd" != "$dd" ]] || { log_error BASELINE 'root and /data must be backed by two distinct physical NVMe devices'; return 1; }
  baseline_automatic_health_check || return 1
  hardware_b580_capture_display_profile || { log_error BASELINE 'unable to bind exactly one valid 2560x1440 display EDID to the Arc B580'; return 1; }
  baseline_require_display_identity || return 1
  baseline_ensure_dirs; path="$(baseline_certification_path)"
  {
    printf 'verdict=PASS\nfingerprint=%s\ncertified_utc=%s\nmemory_6000=PASS\ncpu_soak=PASS\nnvme_root=%s\nnvme_data=%s\n' "$(baseline_fingerprint)" "$(date -u +%FT%TZ)" "$rd" "$dd"
    printf 'display_edid_sha256=%s\n' "$(hardware_b580_expected_edid_sha256)"
    printf 'dmi_platform=PASS\namd_pstate=PASS\ncpu_boost=PASS\nwifi_identity_lock=PASS\nbluetooth_identity_lock=PASS\nnct6687_hwmon=PASS\ncooling_channels=PASS\n'
    printf 'driver_contract=PASS\nb580_pcie_x8=PASS\nrebar=PASS\nt705_pcie_x4=PASS\n'
  } | evidence_atomic_write "$path" 0600
}

baseline_certification_valid(){
  runtime_is_baremetal || return 1
  persistent_data_validate_mount || return 1
  local marker; marker="$(baseline_certification_path)"; [[ -s "$marker" ]] || return 1
  for required in verdict=PASS dmi_platform=PASS amd_pstate=PASS cpu_boost=PASS wifi_identity_lock=PASS bluetooth_identity_lock=PASS nct6687_hwmon=PASS cooling_channels=PASS driver_contract=PASS cpu_soak=PASS memory_6000=PASS; do grep -Fxq "$required" "$marker" || return 1; done
  grep -Fxq "fingerprint=$(baseline_fingerprint)" "$marker" || return 1
  hardware_platform_wifi_lock_valid || return 1
  physical_bluetooth_lock_valid || return 1
  physical_cooling_lock_valid || return 1
  baseline_evidence_valid cpu-soak || return 1
  baseline_evidence_valid memory-6000 || return 1
  driver_contract_validate || return 1
  [[ "$(evidence_marker_value "$marker" display_edid_sha256 2>/dev/null || true)" == "$(hardware_b580_expected_edid_sha256)" ]]
}

runtime_component_version() {
  rpm_installed_query '%{VERSION}-%{RELEASE}.%{ARCH}' "$1" || printf 'missing\n'
}

workstation_runtime_fingerprint_payload() {
  local pkg
  printf 'hardware=%s\n' "$(baseline_fingerprint)"
  printf 'kernel=%s\n' "$(uname -r)"
  if runtime_is_baremetal; then
    printf 'drivers=%s\n' "$(driver_contract_fingerprint)"
    printf 'applications=%s\n' "$(application_runtime_fingerprint)"
    if is_true "${ENABLE_KVM:-true}"; then
      printf 'kvm=%s\n' "$(kvm_contract_fingerprint)"
    fi
  fi
  for pkg in ${FINAL_CERT_FINGERPRINT_PACKAGES:-linux-firmware intel-gpu-firmware mesa-dri-drivers mesa-vulkan-drivers mutter gnome-shell}; do
    printf '%s=%s\n' "$pkg" "$(runtime_component_version "$pkg")"
  done
}

workstation_runtime_fingerprint() {
  workstation_runtime_fingerprint_payload | sha256sum | awk '{print $1}'
}
