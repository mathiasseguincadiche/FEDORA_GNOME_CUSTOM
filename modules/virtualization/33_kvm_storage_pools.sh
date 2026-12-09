#!/usr/bin/env bash
set -Eeuo pipefail

# Stockage KVM dédié : second SSD monté manuellement en /data, jamais partitionné ni formaté ; arborescence /data/libvirt, règle SELinux virt_image_t, pool devops-data défini et démarré de façon idempotente.
# Contrat de module : precheck, plan, apply, postcheck (docs/ARCHITECTURE.md, section « Contrat d'exécution »).

kvm_storage_validate_mount() {
  persistent_data_validate_mount_at "${KVM_DATA_MOUNT:-/data}" || return 1
  local mount="${KVM_DATA_MOUNT:-/data}" target fstype root_source data_source
  target="$(findmnt -n -T "$mount" -o TARGET 2>/dev/null || true)"
  fstype="$(findmnt -n -T "$mount" -o FSTYPE 2>/dev/null || true)"
  [[ "$target" == "$mount" ]] || { log_error KVM "$mount must be a dedicated mountpoint"; return 1; }
  [[ "$fstype" == "${KVM_DATA_FSTYPE:-ext4}" ]] || { log_error KVM "$mount must use ${KVM_DATA_FSTYPE:-ext4}, detected ${fstype:-unknown}"; return 1; }
  root_source="$(findmnt -n -T / -o SOURCE 2>/dev/null || true)"
  data_source="$(findmnt -n -T "$mount" -o SOURCE 2>/dev/null || true)"
  [[ -n "$data_source" && "$data_source" != "$root_source" ]] || { log_error KVM 'virtualization storage must not share the root filesystem source'; return 1; }
}

# Distinguish an absent pool from an unavailable libvirt inventory. Verify
# both runtime and persistent definitions before allowing any mutation.
kvm_storage_pool_state() {
  local pool="$1" path="$2" uri="${LIBVIRT_URI:-qemu:///system}" inventory xml
  inventory="$(sudo virsh --connect "$uri" pool-list --all --name)" || return 1
  if ! grep -Fxq "$pool" <<<"$inventory"; then
    printf '%s\n' absent
    return 0
  fi
  xml="$(sudo virsh --connect "$uri" pool-dumpxml "$pool")" || return 1
  kvm_contract_validate_pool_xml "$xml" "$pool" "$path" || return 1
  xml="$(sudo virsh --connect "$uri" pool-dumpxml "$pool" --inactive)" || return 1
  kvm_contract_validate_pool_xml "$xml" "$pool" "$path" || return 1
  printf '%s\n' present
}

kvm_storage_precheck() {
  is_true "${ENABLE_KVM:-true}" || return 0
  if ! command_exists findmnt || ! command_exists lsblk; then return "$EXIT_PRECHECK_FAILED"; fi
  if is_true "${KVM_REQUIRE_DEDICATED_STORAGE:-true}"; then
    kvm_storage_validate_mount || return "$EXIT_PRECHECK_FAILED"
  fi
  [[ "${KVM_POOL_PATH:-}" == "${KVM_DATA_MOUNT:-/data}"/* ]] || {
    log_error KVM 'KVM_POOL_PATH must live below the dedicated KVM data mount'
    return "$EXIT_PRECHECK_FAILED"
  }
}

kvm_storage_plan() {
  cat <<'EOF'
DEDICATED KVM STORAGE:
- require the second virtualization SSD to be mounted manually at /data as EXT4
- never partition or format any disk
- create /data/libvirt/{images,iso,cloud-init,nvram,snapshots,exports}
- persist a SELinux virt_image_t file-context rule and restore labels
- define/start/autostart the devops-data directory pool idempotently
- keep VM system disks in qcow2 unless a profile explicitly documents another format
EOF
}

kvm_storage_apply() {
  local root="${KVM_DATA_MOUNT:-/data}/libvirt" pool="${KVM_POOL_NAME:-devops-data}" path="${KVM_POOL_PATH:-/data/libvirt/images}"
  local selinux_type="${KVM_STORAGE_SELINUX_TYPE:-virt_image_t}" pattern state
  is_true "${ENABLE_KVM:-true}" || return 0
  if ! is_true "${DRY_RUN:-true}"; then
    state="$(kvm_storage_pool_state "$pool" "$path")" || {
      log_error KVM 'Cannot prove existing libvirt pool identity; refusing mutation'
      return "$EXIT_APPLY_FAILED"
    }
  fi

  run_mutating KVM sudo install -d -m 0755 "$root" "$root/images" "$root/iso" "$root/cloud-init" "$root/nvram" "$root/snapshots" "$root/exports" || return "$EXIT_APPLY_FAILED"

  pattern="${root}(/.*)?"
  if is_true "${DRY_RUN:-true}"; then
    run_mutating KVM sudo semanage fcontext -a -t "$selinux_type" "$pattern" || return "$EXIT_APPLY_FAILED"
    run_mutating KVM sudo restorecon -R "$root" || return "$EXIT_APPLY_FAILED"
    run_mutating KVM sudo virsh --connect "${LIBVIRT_URI:-qemu:///system}" pool-define-as "$pool" dir --target "$path" || return "$EXIT_APPLY_FAILED"
    run_mutating KVM sudo virsh --connect "${LIBVIRT_URI:-qemu:///system}" pool-start "$pool" || return "$EXIT_APPLY_FAILED"
    run_mutating KVM sudo virsh --connect "${LIBVIRT_URI:-qemu:///system}" pool-autostart "$pool" || return "$EXIT_APPLY_FAILED"
    return 0
  fi

  if sudo semanage fcontext -l 2>/dev/null | grep -F "$root" >/dev/null; then
    run_mutating KVM sudo semanage fcontext -m -t "$selinux_type" "$pattern" || return "$EXIT_APPLY_FAILED"
  else
    run_mutating KVM sudo semanage fcontext -a -t "$selinux_type" "$pattern" || return "$EXIT_APPLY_FAILED"
  fi
  run_mutating KVM sudo restorecon -R "$root" || return "$EXIT_APPLY_FAILED"

  if [[ "$state" == absent ]]; then
    run_mutating KVM sudo virsh --connect "${LIBVIRT_URI:-qemu:///system}" pool-define-as "$pool" dir --target "$path" || return "$EXIT_APPLY_FAILED"
  fi
  [[ "$(kvm_storage_pool_state "$pool" "$path")" == present ]] || return "$EXIT_APPLY_FAILED"
  if ! sudo virsh --connect "${LIBVIRT_URI:-qemu:///system}" pool-info "$pool" 2>/dev/null | grep -E '^State:[[:space:]]+running' >/dev/null; then
    run_mutating KVM sudo virsh --connect "${LIBVIRT_URI:-qemu:///system}" pool-start "$pool" || return "$EXIT_APPLY_FAILED"
  fi
  if is_true "${KVM_POOL_AUTOSTART:-true}"; then
    run_mutating KVM sudo virsh --connect "${LIBVIRT_URI:-qemu:///system}" pool-autostart "$pool" || return "$EXIT_APPLY_FAILED"
  fi
  run_mutating KVM sudo virsh --connect "${LIBVIRT_URI:-qemu:///system}" pool-refresh "$pool" || return "$EXIT_APPLY_FAILED"
}

kvm_storage_postcheck() {
  local root="${KVM_DATA_MOUNT:-/data}/libvirt" pool="${KVM_POOL_NAME:-devops-data}" context
  is_true "${DRY_RUN:-true}" && return 0
  is_true "${ENABLE_KVM:-true}" || return 0
  kvm_storage_validate_mount || return "$EXIT_POSTCHECK_FAILED"
  [[ "$(kvm_storage_pool_state "$pool" "${KVM_POOL_PATH:-/data/libvirt/images}")" == present ]] || return "$EXIT_POSTCHECK_FAILED"
  sudo virsh --connect "${LIBVIRT_URI:-qemu:///system}" pool-info "$pool" | grep -E '^State:[[:space:]]+running' >/dev/null || return "$EXIT_POSTCHECK_FAILED"
  sudo virsh --connect "${LIBVIRT_URI:-qemu:///system}" pool-info "$pool" | grep -E '^Autostart:[[:space:]]+yes' >/dev/null || return "$EXIT_POSTCHECK_FAILED"
  context="$(stat -c '%C' "$root/images" 2>/dev/null || true)"
  if ! grep -Fq "${KVM_STORAGE_SELINUX_TYPE:-virt_image_t}" <<<"$context"; then
    log_error KVM 'libvirt storage SELinux label is not correct'
    return "$EXIT_POSTCHECK_FAILED"
  fi
}
