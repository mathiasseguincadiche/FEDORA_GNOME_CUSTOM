#!/usr/bin/env bash
# KVM contract: expected I/O profile, validation of the libvirt domain capabilities and
# guest XML, and the fingerprint used by the KVM certification.

# A named pool is not sufficient evidence: the type and exact target matter.
kvm_contract_validate_pool_xml() {
  local xml="$1" name="$2" path="$3"
  python3 -c '
import sys
import xml.etree.ElementTree as ET

try:
    root = ET.parse(sys.stdin).getroot()
    names = root.findall("name")
    targets = root.findall("target")
    paths = root.findall("target/path")
    if (root.tag != "pool" or root.get("type") != "dir" or
            len(names) != 1 or names[0].text != sys.argv[1] or
            len(targets) != 1 or len(paths) != 1 or paths[0].text != sys.argv[2]):
        raise ValueError("unexpected storage pool type, name or target")
except (ET.ParseError, ValueError) as error:
    print(f"Invalid libvirt storage pool: {error}", file=sys.stderr)
    sys.exit(1)
' "$name" "$path" <<<"$xml"
}

kvm_contract_expected_io() {
  local state="${KVM_IO_PROFILE_STATE:-${HOME}/.local/state/fedora-gnome-custom/kvm-io-profile.env}" selected=""
  if [[ -r "$state" ]]; then
    selected="$(awk -F= '$1=="KVM_IO_SELECTED_PROFILE" {print $2; exit}' "$state")"
  fi
  case "$selected" in io_uring|native|threads) printf '%s\n' "$selected" ;; *) printf '%s\n' "${VM_DISK_IO_DEFAULT:-io_uring}" ;; esac
}

kvm_contract_validate_domcaps_file() {
  local xml="$1"
  [[ -s "$xml" ]] || return 1
  python3 - "$xml" <<'PY'
import sys
import xml.etree.ElementTree as ET
root = ET.parse(sys.argv[1]).getroot()
def text(path):
    node = root.find(path)
    return (node.text or '').strip() if node is not None else ''
def fail(msg):
    print(msg, file=sys.stderr); raise SystemExit(1)
if root.tag != 'domainCapabilities': fail('unexpected domcaps root')
if text('domain') != 'kvm': fail('KVM domain type unavailable')
if text('arch') != 'x86_64': fail('x86_64 KVM unavailable')
if 'q35' not in text('machine').lower(): fail('q35 machine unavailable')
host_passthrough = root.find("./cpu/mode[@name='host-passthrough']")
if host_passthrough is None or host_passthrough.get('supported') != 'yes': fail('host-passthrough CPU unavailable')
os_node = root.find('./os')
if os_node is None or os_node.get('supported') != 'yes': fail('guest OS capability unavailable')
firmware_values = {(v.text or '').strip().lower() for e in root.findall(".//enum[@name='firmware']") for v in e.findall('value')}
loader_values = [(v.text or '').strip().lower() for v in root.findall('.//loader/value')]
if 'efi' not in firmware_values and not any('ovmf' in v or v.endswith('.fd') for v in loader_values): fail('EFI/OVMF unavailable')
PY
}

kvm_contract_validate_guest_file() {
  local profile="$1" xml="$2" expected_io="${3:-$(kvm_contract_expected_io)}"
  [[ -s "$xml" ]] || return 1
  python3 - "$profile" "$xml" "${KVM_NETWORK_NAME:-devops-nat}" "${KVM_POOL_PATH:-/data/libvirt/images}" "$expected_io" "${ROCKY_SERVER_NAME:-rocky-devops}" "${ROCKY_SERVER_VCPU:-6}" "${ROCKY_SERVER_RAM_MB:-16384}" <<'PY'
import sys
import xml.etree.ElementTree as ET
(profile, path, network, pool_path, expected_io, rocky_name, rocky_vcpu, rocky_ram) = sys.argv[1:]
root = ET.parse(path).getroot()
def fail(msg):
    print(msg, file=sys.stderr); raise SystemExit(1)
def memory_mib(node):
    if node is None or not (node.text or '').strip().isdigit(): return None
    value=int((node.text or '').strip()); unit=(node.get('unit') or 'KiB').lower()
    # libvirt units: k/KiB/M/MiB/G/GiB are powers of 1024, KB/MB/GB powers of 1000.
    factors={'b':1/1048576,'bytes':1/1048576,'k':1/1024,'kib':1/1024,'kb':1000/1048576,
             'm':1,'mib':1,'mb':1000000/1048576,'g':1024,'gib':1024,'gb':1000000000/1048576}
    if unit not in factors: return None
    return round(value*factors[unit])
if root.tag != 'domain': fail('unexpected domain XML')
name=(root.findtext('name') or '').strip()
if profile=='rocky': expected_name, expected_vcpu, expected_ram=rocky_name,int(rocky_vcpu),int(rocky_ram)
else: fail('unknown profile')
if name != expected_name: fail(f'domain name mismatch: {name}')
os_type=root.find('./os/type')
if os_type is None or os_type.get('arch')!='x86_64' or 'q35' not in (os_type.get('machine') or '').lower(): fail('domain must use x86_64 q35')
cpu=root.find('./cpu')
if cpu is None or cpu.get('mode')!='host-passthrough': fail('CPU is not host-passthrough')
vcpu=root.find('./vcpu')
if vcpu is None or int((vcpu.text or '0').strip()) != expected_vcpu: fail('vCPU count mismatch')
if memory_mib(root.find('./memory')) != expected_ram: fail('memory size mismatch')
if root.find('./devices/hostdev') is not None: fail('host device passthrough is forbidden')
interfaces=root.findall("./devices/interface[@type='network']")
if not any(i.find('source') is not None and i.find('source').get('network')==network and i.find('model') is not None and i.find('model').get('type')=='virtio' for i in interfaces): fail('VirtIO network or libvirt network mismatch')
main_disk=None; expected_disk=f"{pool_path.rstrip('/')}/{expected_name}.qcow2"
for disk in root.findall("./devices/disk[@device='disk']"):
    src=disk.find('source')
    if src is not None and src.get('file')==expected_disk: main_disk=disk; break
if main_disk is None: fail(f'main qcow2 disk mismatch: {expected_disk}')
driver=main_disk.find('driver'); target=main_disk.find('target')
if driver is None or driver.get('type')!='qcow2' or driver.get('cache')!='none' or driver.get('discard')!='unmap': fail('disk driver/cache/discard contract mismatch')
if expected_io and driver.get('io') != expected_io: fail(f'disk I/O mismatch: expected {expected_io}')
if target is None or target.get('bus')!='virtio': fail('main disk is not VirtIO')
channels=root.findall('./devices/channel')
if not any(c.find('target') is not None and c.find('target').get('name')=='org.qemu.guest_agent.0' for c in channels): fail('QEMU Guest Agent channel missing')
if not any((r.get('model') or '')=='virtio' for r in root.findall('./devices/rng')): fail('VirtIO RNG missing')
balloon=root.find('./devices/memballoon')
if balloon is None or balloon.get('model')!='virtio': fail('VirtIO balloon missing')
if root.find('./devices/graphics') is not None: fail('Rocky DevOps must remain headless')
PY
}

kvm_contract_xml_sha256() {
  local uri="$1" kind="$2" name="$3" xml
  case "$kind" in
    domain) xml="$(virsh --connect "$uri" dumpxml --inactive "$name" 2>/dev/null || true)" ;;
    network) xml="$(virsh --connect "$uri" net-dumpxml "$name" 2>/dev/null || true)" ;;
    pool) xml="$(virsh --connect "$uri" pool-dumpxml "$name" 2>/dev/null || true)" ;;
    *) return 1 ;;
  esac
  [[ -n "$xml" ]] || { printf 'missing\n'; return 0; }
  printf '%s\n' "$xml" | sha256sum | awk '{print $1}'
}

kvm_contract_fingerprint_payload() {
  local uri="${LIBVIRT_URI:-qemu:///system}"
  printf 'io=%s\n' "$(kvm_contract_expected_io)"
  if ! command -v virsh >/dev/null 2>&1 || ! virsh --connect "$uri" list --all >/dev/null 2>&1; then printf 'libvirt=unavailable\n'; return; fi
  printf 'network=%s\n' "$(kvm_contract_xml_sha256 "$uri" network "${KVM_NETWORK_NAME:-devops-nat}")"
  printf 'pool=%s\n' "$(kvm_contract_xml_sha256 "$uri" pool "${KVM_POOL_NAME:-devops-data}")"
  printf 'rocky=%s\n' "$(kvm_contract_xml_sha256 "$uri" domain "${ROCKY_SERVER_NAME:-rocky-devops}")"
}

kvm_contract_fingerprint() { kvm_contract_fingerprint_payload | sha256sum | awk '{print $1}'; }
