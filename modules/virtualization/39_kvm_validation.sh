#!/usr/bin/env bash
set -Eeuo pipefail

# Validation KVM : AMD-V, accès opérateur direct à qemu:///system, capacités de domaine, UEFI/TPM, pool T705 dédié, NAT isolé, pile CLI complète, profil Rocky et outillage d'E/S mesuré.
# Contrat de module : precheck, plan, apply, postcheck (docs/ARCHITECTURE.md, section « Contrat d'exécution »).
kvm_validation_precheck() { :; }
kvm_validation_plan() { echo 'Validate AMD KVM, direct qemu:///system operator access, domain capabilities, UEFI/TPM, dedicated T705 pool, isolated NAT, complete CLI stack, the Rocky guest profile and measured I/O tooling.'; }
kvm_validation_apply() { :; }
kvm_validation_postcheck() {
  local pool="${KVM_POOL_NAME:-devops-data}" network="${KVM_NETWORK_NAME:-devops-nat}" mount="${KVM_DATA_MOUNT:-/data}" helper
  is_true "${DRY_RUN:-true}" && return 0; is_true "${ENABLE_KVM:-true}" || return 0
  [[ -c /dev/kvm && -d /sys/module/kvm_amd ]] || return "$EXIT_POSTCHECK_FAILED"; is_true "${ALLOW_GPU_PASSTHROUGH:-false}" && return "$EXIT_POSTCHECK_FAILED"; [[ "$(getenforce 2>/dev/null || true)" == Enforcing ]] || return "$EXIT_POSTCHECK_FAILED"
  [[ "$(findmnt -n -T "$mount" -o TARGET 2>/dev/null || true)" == "$mount" && "$(findmnt -n -T "$mount" -o FSTYPE 2>/dev/null || true)" == "${KVM_DATA_FSTYPE:-ext4}" ]] || return "$EXIT_POSTCHECK_FAILED"
  virsh --connect "${LIBVIRT_URI:-qemu:///system}" list --all >/dev/null || return "$EXIT_POSTCHECK_FAILED"
  sudo virsh --connect "${LIBVIRT_URI:-qemu:///system}" pool-info "$pool" | grep -E '^State:[[:space:]]+running' >/dev/null || return "$EXIT_POSTCHECK_FAILED"; sudo virsh --connect "${LIBVIRT_URI:-qemu:///system}" net-info "$network" | grep -E '^Active:[[:space:]]+yes' >/dev/null || return "$EXIT_POSTCHECK_FAILED"
  firewall-cmd --state >/dev/null 2>&1 || return "$EXIT_POSTCHECK_FAILED"; sudo systemctl is-active --quiet fedora-gnome-custom-kvm-guard.service || return "$EXIT_POSTCHECK_FAILED"; sudo nft list table inet "${KVM_NFT_TABLE:-fedora_gnome_custom_kvm}" >/dev/null || return "$EXIT_POSTCHECK_FAILED"
  for cmd in virsh virt-admin virt-host-validate virt-xml-validate virt-install virt-clone virt-xml qemu-img qemu-io qemu-nbd qemu-storage-daemon virt-manager virt-viewer remote-viewer swtpm swtpm_setup osinfo-query cloud-localds openssl guestfish virt-filesystems virt-customize virt-sysprep virt-resize virt-sparsify virt-builder virt-top virt-v2v virt-qemu-qmp-proxy ssh scp sftp rsync; do command_exists "$cmd" || return "$EXIT_POSTCHECK_FAILED"; done
  find /usr/share -maxdepth 5 -type f \( -name 'OVMF_CODE*.fd' -o -path '*/qemu/firmware/*.json' \) -print -quit 2>/dev/null | grep . >/dev/null || return "$EXIT_POSTCHECK_FAILED"
  [[ "${ROCKY_SERVER_RELEASE:-}" == "10.3" && "${ROCKY_SERVER_RAM_MB:-}" == "16384" ]] || return "$EXIT_POSTCHECK_FAILED"
  "$REPO_ROOT/diagnostics/kvm-domain-doctor" --quiet || return "$EXIT_POSTCHECK_FAILED"
  for helper in guest/rocky-devops/bootstrap-devops.sh guest/rocky-devops/verify-devops.sh scripts/kvm/create_rocky_devops_vm.sh scripts/kvm/runtime_certification.sh diagnostics/kvm-io-doctor diagnostics/kvm-domain-doctor; do [[ -r "$REPO_ROOT/$helper" ]] || return "$EXIT_POSTCHECK_FAILED"; done
  printf '%s\n' 'KVM CONTRACT READY — capabilities and operator access are certified; guest XML/agents/live traffic are certified after guest creation'
}
