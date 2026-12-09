#!/usr/bin/env bash
# KVM runtime certification of rocky-devops: domain, guest agent, network, SSH, DevOps stack
# and LAN isolation tested from inside the VM. Prints OK/WARN/KO and fails on any KO.
set -Eeuo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$REPO_ROOT/config/virtualization.conf"
source "$REPO_ROOT/config/hardware-components.conf"
source "$REPO_ROOT/config/vm-profiles.conf"

uri="${LIBVIRT_URI:-qemu:///system}"
rocky="${ROCKY_SERVER_NAME:-rocky-devops}"
network="${KVM_NETWORK_NAME:-devops-nat}"
username="${ROCKY_SERVER_USERNAME:-mathias}"
guard_unit="fedora-gnome-custom-kvm-guard.service"
guard_helper="/usr/local/libexec/fedora-gnome-custom/kvm-network-guard"
ok=0
warn=0
ko=0

record() {
  printf '%-4s %-32s %s\n' "$1" "$2" "$3"
  case "$1" in
    OK) ((ok+=1)) ;;
    WARN) ((warn+=1)) ;;
    KO) ((ko+=1)) ;;
  esac
}

vsh() { sudo virsh --connect "$uri" "$@"; }

domain_ip() {
  local dom="$1" ip="" mac=""
  ip="$(vsh domifaddr "$dom" --source agent 2>/dev/null | awk '/ipv4/ && !done {sub(/\/.*/, "", $4); print $4; done=1}')"
  if [[ -z "$ip" ]]; then
    mac="$(vsh domiflist "$dom" 2>/dev/null | awk -v net="$network" '$3 == net && !done {print $5; done=1}')"
    if [[ -n "$mac" ]]; then
      ip="$(vsh net-dhcp-leases "$network" 2>/dev/null | awk -v mac="$mac" '$0 ~ mac && $0 ~ /ipv4/ && !done {sub(/\/.*/, "", $5); print $5; done=1}')"
    fi
  fi
  printf '%s' "$ip"
}

domain_xml_has() { vsh dumpxml "$1" 2>/dev/null | grep -E "$2" >/dev/null; }
agent_ping() { vsh qemu-agent-command "$1" '{"execute":"guest-ping"}' >/dev/null 2>&1; }
remote_ping() {
  local target="$1"
  printf '%s\n' "$target" | ssh "${ssh_base[@]}" "${username}@${rocky_ip}" 'read -r target; ping -c 1 -W 2 "$target" >/dev/null'
}

if vsh dominfo "$rocky" >/dev/null 2>&1; then record OK "domain $rocky" present; else record KO "domain $rocky" missing; fi
((ko == 0)) || exit 1

if "$REPO_ROOT/diagnostics/kvm-domain-doctor" --quiet --require-guests; then
  record OK 'Golden guest XML contract' 'Rocky matches exact q35/CPU/storage/network/security policy'
else
  record KO 'Golden guest XML contract' 'libvirt capabilities or domain XML differs from policy'
fi
((ko == 0)) || exit 1

if domain_xml_has "$rocky" 'org.qemu.guest_agent.0'; then record OK "$rocky QGA channel" present; else record KO "$rocky QGA channel" missing; fi
if domain_xml_has "$rocky" '<rng'; then record OK "$rocky VirtIO RNG" present; else record KO "$rocky VirtIO RNG" missing; fi
if domain_xml_has "$rocky" '<memballoon[^>]+model=.virtio.'; then record OK "$rocky balloon" virtio; else record KO "$rocky balloon" missing; fi
if agent_ping "$rocky"; then record OK "$rocky guest agent" responding; else record KO "$rocky guest agent" 'guest-ping failed'; fi

if [[ "${KVM_BLOCK_PHYSICAL_LAN:-true}" == true ]]; then
  if sudo systemctl is-active --quiet "$guard_unit"; then
    record OK 'KVM guard service' active
  else
    record KO 'KVM guard service' inactive
  fi

  if [[ -x "$guard_helper" ]]; then
    if sudo systemctl reload "$guard_unit" >/dev/null 2>&1; then
      record OK 'KVM guard reconcile' 'reload completed through emergency state'
    else
      record KO 'KVM guard reconcile' 'reload failed; inspect systemctl/journalctl before continuing'
    fi

    guard_check="$(sudo "$guard_helper" check 2>/dev/null || true)"
    if grep -Fq 'guard_mode=normal' <<<"$guard_check"; then
      record OK 'KVM guard mode' normal
    else
      record KO 'KVM guard mode' "$(grep '^guard_mode=' <<<"$guard_check" | cut -d= -f2- || printf unknown)"
    fi
  else
    guard_check=""
    record KO 'KVM guard helper' missing
  fi

  nft_guard="$(sudo nft list table inet "${KVM_NFT_TABLE:-fedora_gnome_custom_kvm}" 2>/dev/null || true)"
  if grep -Fq 'blocked_host_ipv4' <<<"$nft_guard" \
    && grep -Fq 'normal block VM to protected host networks' <<<"$nft_guard" \
    && grep -Fq 'normal block protected host networks to VM' <<<"$nft_guard" \
    && grep -Fq "${KVM_BRIDGE_NAME:-virbr50}" <<<"$nft_guard"; then
    record OK 'KVM host-network guard rules' 'LAN/VPN routed forwarding isolation loaded'
  else
    record KO 'KVM host-network guard rules' 'normal nft isolation rules missing'
  fi

  protected_networks="$(awk -F= '$1=="protected_networks" {print $2}' <<<"$guard_check")"
  if [[ -n "$protected_networks" && "$protected_networks" != none-connected ]]; then
    # Address-range proof on the set itself: nft prints /32 elements without a
    # prefix and auto-merge folds contained networks, so text search is wrong.
    nft_set="$(sudo nft -j list set inet "${KVM_NFT_TABLE:-fedora_gnome_custom_kvm}" blocked_host_ipv4 2>/dev/null || true)"
    if uncovered="$(python3 "$REPO_ROOT/scripts/kvm/nft-set-coverage.py" "$protected_networks" <<<"$nft_set" 2>&1)"; then
      record OK 'KVM protected CIDR coverage' "$protected_networks"
    else
      record KO 'KVM protected CIDR coverage' "guard set does not cover: ${uncovered//$'\n'/,}"
    fi
  else
    record WARN 'KVM protected CIDR coverage' 'no non-default host CIDR to prove'
  fi
fi

rocky_ip="$(domain_ip "$rocky")"
if [[ -n "$rocky_ip" ]]; then record OK 'Rocky IP' "$rocky_ip"; else record KO 'Rocky IP' unavailable; fi

physical_gateway="$(ip -4 route show default 2>/dev/null | awk 'NR==1 {for (i=1;i<=NF;i++) if ($i=="via") {print $(i+1); break}}')"
kvm_gateway="${KVM_GATEWAY:-192.168.50.254}"

ssh_base=(-o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new)
if [[ -n "$rocky_ip" ]] && ssh "${ssh_base[@]}" "${username}@${rocky_ip}" true >/dev/null 2>&1; then
  record OK 'HOST → Rocky SSH' reachable

  # Allocate a terminal for the guest sudo password; SSH itself remains key-only.
  if ssh -t "${ssh_base[@]}" "${username}@${rocky_ip}" 'sudo /usr/local/sbin/devops-verify.sh'; then record OK 'Rocky DevOps stack' verified; else record KO 'Rocky DevOps stack' failed; fi
  if ssh "${ssh_base[@]}" "${username}@${rocky_ip}" 'getent ahostsv4 example.com >/dev/null && curl -fsS --max-time 10 https://example.com >/dev/null'; then record OK 'Rocky DNS/Internet' working; else record KO 'Rocky DNS/Internet' failed; fi
  if remote_ping "$kvm_gateway"; then record OK 'Rocky → KVM gateway' reachable; else record KO 'Rocky → KVM gateway' failed; fi

  if [[ "${KVM_BLOCK_PHYSICAL_LAN:-true}" == true && -n "$physical_gateway" ]]; then
    if ping -c 1 -W 2 "$physical_gateway" >/dev/null 2>&1; then
      if remote_ping "$physical_gateway" >/dev/null 2>&1; then
        record KO 'Rocky → physical LAN' "live gateway $physical_gateway unexpectedly reachable"
      else
        record OK 'Rocky → physical LAN' "live host-reachable gateway blocked ($physical_gateway)"
      fi
    else
      record WARN 'Rocky → physical LAN' "host cannot prove gateway $physical_gateway is ping-responsive; nft rules were validated statically"
    fi
  elif [[ "${KVM_BLOCK_PHYSICAL_LAN:-true}" == true ]]; then
    record WARN 'Rocky → physical LAN' 'no physical default gateway available for live proof'
  fi
else
  record KO 'HOST → Rocky SSH' unavailable
fi

if "$REPO_ROOT/diagnostics/kvm-io-doctor" --quiet; then record OK 'T705 KVM I/O profile' benchmarked; else record WARN 'T705 KVM I/O profile' 'default profile in use'; fi
record WARN 'LAN/VPN → VM live proof' 'run an external-host/VPN test when certifying a new routed environment; host-side rules are already checked here'

printf '\nRuntime certification summary: OK=%d WARN=%d KO=%d\n' "$ok" "$warn" "$ko"
((ko == 0))
