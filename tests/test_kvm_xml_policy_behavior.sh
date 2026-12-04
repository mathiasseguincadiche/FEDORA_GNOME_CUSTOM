#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/kvm_contract.sh
source "$ROOT/lib/kvm_contract.sh"

tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/domcaps.xml" <<'XML'
<domainCapabilities>
  <path>/usr/bin/qemu-system-x86_64</path><domain>kvm</domain><machine>pc-q35-10.0</machine><arch>x86_64</arch>
  <os supported='yes'><enum name='firmware'><value>bios</value><value>efi</value></enum></os>
  <cpu><mode name='host-passthrough' supported='yes'/></cpu>
  <devices/>
</domainCapabilities>
XML
kvm_contract_validate_domcaps_file "$tmp/domcaps.xml"
sed 's/host-passthrough/host-model/' "$tmp/domcaps.xml" > "$tmp/bad-domcaps.xml"
if kvm_contract_validate_domcaps_file "$tmp/bad-domcaps.xml" >/dev/null 2>&1; then echo 'domcaps without host-passthrough was accepted' >&2; exit 1; fi

export KVM_NETWORK_NAME=devops-nat KVM_POOL_PATH=/data/libvirt/images VM_DISK_IO_DEFAULT=io_uring
export ROCKY_SERVER_NAME=rocky-devops ROCKY_SERVER_VCPU=6 ROCKY_SERVER_RAM_MB=16384
cat > "$tmp/rocky.xml" <<'XML'
<domain type='kvm'>
  <name>rocky-devops</name><memory unit='MiB'>16384</memory><vcpu>6</vcpu>
  <os firmware='efi'><type arch='x86_64' machine='pc-q35-10.0'>hvm</type></os>
  <cpu mode='host-passthrough'/>
  <devices>
    <disk type='file' device='disk'><driver name='qemu' type='qcow2' cache='none' io='io_uring' discard='unmap'/><source file='/data/libvirt/images/rocky-devops.qcow2'/><target dev='vda' bus='virtio'/></disk>
    <interface type='network'><source network='devops-nat'/><model type='virtio'/></interface>
    <channel type='unix'><target type='virtio' name='org.qemu.guest_agent.0'/></channel>
    <rng model='virtio'/><memballoon model='virtio'/>
  </devices>
</domain>
XML
kvm_contract_validate_guest_file rocky "$tmp/rocky.xml" io_uring
sed "s/source network='devops-nat'/source network='default'/" "$tmp/rocky.xml" > "$tmp/bad-rocky.xml"
if kvm_contract_validate_guest_file rocky "$tmp/bad-rocky.xml" io_uring >/dev/null 2>&1; then echo 'wrong VM network was accepted' >&2; exit 1; fi
sed "s#</devices>#<hostdev mode='subsystem' type='pci'/></devices>#" "$tmp/rocky.xml" > "$tmp/hostdev-rocky.xml"
if kvm_contract_validate_guest_file rocky "$tmp/hostdev-rocky.xml" io_uring >/dev/null 2>&1; then echo 'hostdev passthrough was accepted' >&2; exit 1; fi

# Memory in any libvirt unit: 16 GiB is accepted, a decimal 16 GB (~15259 MiB) is not.
for memory in "unit='KiB'>16777216" "unit='k'>16777216" "unit='G'>16" "unit='GiB'>16" "unit='M'>16384"; do
  sed "s#<memory unit='MiB'>16384#<memory $memory#" "$tmp/rocky.xml" > "$tmp/unit-rocky.xml"
  kvm_contract_validate_guest_file rocky "$tmp/unit-rocky.xml" io_uring || { echo "16 GiB as $memory refused" >&2; exit 1; }
done
for memory in "unit='GB'>16" "unit='MB'>16384" "unit='parsec'>16"; do
  sed "s#<memory unit='MiB'>16384#<memory $memory#" "$tmp/rocky.xml" > "$tmp/unit-rocky.xml"
  if kvm_contract_validate_guest_file rocky "$tmp/unit-rocky.xml" io_uring >/dev/null 2>&1; then echo "memory $memory accepted as 16 GiB" >&2; exit 1; fi
done

# Exact directory pool contract, including conflicting persistent definitions.
pool_xml="<pool type='dir'><name>devops-data</name><target><path>/data/libvirt/images</path></target></pool>"
kvm_contract_validate_pool_xml "$pool_xml" devops-data /data/libvirt/images
for invalid in "${pool_xml/\/data\/libvirt\/images/\/var\/lib\/libvirt\/images}" \
  "${pool_xml/type=\'dir\'/type=\'fs\'}" "${pool_xml/devops-data/other}" '<pool>' \
  "${pool_xml/<\/target>/<path>\/other<\/path><\/target>}"; do
  if kvm_contract_validate_pool_xml "$invalid" devops-data /data/libvirt/images 2>/dev/null; then
    echo 'invalid pool XML accepted' >&2; exit 1
  fi
done

(
  source "$ROOT/lib/constants.sh"
  source "$ROOT/modules/virtualization/33_kvm_storage_pools.sh"
  is_true() { [[ "${1,,}" == true ]]; }
  log_error() { :; }
  run_mutating() { printf '%s\n' "$*" >> "$tmp/pool-mutations"; }
  sudo() {
    case "$4" in
      pool-list) [[ "$scenario" != inventory-failed ]] || return 42
        if [[ "$scenario" != absent ]]; then printf 'devops-data\n'; fi ;;
      pool-dumpxml)
        [[ "$scenario" != xml-failed ]] || return 42
        if [[ "$scenario" == wrong-target || ( "$scenario" == wrong-inactive && "${6:-}" == --inactive ) ]]; then
          printf '%s\n' "${pool_xml/\/data\/libvirt\/images/\/var\/lib\/libvirt\/images}"
        else
          printf '%s\n' "$pool_xml"
        fi ;;
      *) return 99 ;;
    esac
  }
  scenario=absent
  [[ "$(kvm_storage_pool_state devops-data /data/libvirt/images)" == absent ]]
  scenario=valid
  [[ "$(kvm_storage_pool_state devops-data /data/libvirt/images)" == present ]]
  for scenario in inventory-failed xml-failed wrong-target wrong-inactive; do
    rc=0
    DRY_RUN=false kvm_storage_apply >/dev/null 2>&1 || rc=$?
    [[ "$rc" == "$EXIT_APPLY_FAILED" && ! -e "$tmp/pool-mutations" ]] || {
      echo "invalid pool accepted or mutated: $scenario" >&2; exit 1;
    }
  done
)

echo 'KVM XML policy behavior: PASS'
