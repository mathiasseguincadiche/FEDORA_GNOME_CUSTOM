#!/usr/bin/env bash
# Behavioral test of the remote-access modules with simulated system commands:
# disabled profile is a strict no-op; enabled profile issues exactly the intended mutations;
# unsafe configuration or a missing SSH key is refused before any change.
# shellcheck disable=SC1090,SC2034,SC2030,SC2031
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
labdir="$(mktemp -d)"
trap 'rm -rf "$labdir"' EXIT
fail() { echo "remote modules behavior: FAIL: $*" >&2; exit 1; }

# Simulated system commands (PATH stubs).
mkdir -p "$labdir/bin"
for tool in dnf systemctl firewall-cmd nmcli python3-stub; do :; done
cat > "$labdir/bin/sudo" <<'STUB'
#!/usr/bin/env bash
exec "$@"
STUB
cat > "$labdir/bin/firewall-cmd" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  *--get-default-zone*) echo FedoraWorkstation ;;
  *--get-zones*) echo 'FedoraWorkstation libvirt' ;;
  *--get-zone-of-interface*) echo FedoraWorkstation ;;
  *--query-service*) [[ -n "${STUB_SSH_OPEN:-}" ]]; exit ;;
esac
exit 0
STUB
cat > "$labdir/bin/nmcli" <<'STUB'
#!/usr/bin/env bash
case "$*" in *GENERAL.CONNECTION*) echo 'Wired connection 1' ;; esac
exit 0
STUB
cat > "$labdir/bin/dnf" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
cat > "$labdir/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
# sshd -t validates (STUB_SSHD_T_RC); sshd -T reports the effective policy of the installed drop-in.
cat > "$labdir/bin/sshd" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  -t) exit "${STUB_SSHD_T_RC:-0}" ;;
  -T) awk '!/^#/ && NF {print tolower($1), $2}' "$REMOTE_SSHD_DROPIN" ;;
esac
STUB
cat > "$labdir/bin/getenforce" <<'STUB'
#!/usr/bin/env bash
echo "${STUB_ENFORCE:-Enforcing}"
STUB
chmod +x "$labdir/bin/"*
export PATH="$labdir/bin:$PATH"

# Fake sysfs with the wired r8169 interface, a fake HOME and a fake KVM guard unit.
sysfs="$labdir/sys"
mkdir -p "$sysfs/class/net/enp5s0/device" "$sysfs/bus/pci/drivers/r8169" "$labdir/home/.ssh"
ln -s "$sysfs/bus/pci/drivers/r8169" "$sysfs/class/net/enp5s0/device/driver"
export REMOTE_SYSFS_ROOT="$sysfs" HOME="$labdir/home" REMOTE_KVM_GUARD_UNIT="$labdir/guard.service"
export REMOTE_STATE_DIR="$labdir/state" REMOTE_GDM_CONF="$labdir/custom.conf"

REPO_ROOT="$ROOT"
source "$ROOT/lib/constants.sh"
source "$ROOT/lib/common.sh"
source "$ROOT/config/remote.conf"
CALLS="$labdir/calls"
log_error() { printf 'ERROR %s\n' "$*" >> "$labdir/log"; }
log_warn() { printf 'WARN %s\n' "$*" >> "$labdir/log"; }
log_info() { printf 'INFO %s\n' "$*" >> "$labdir/log"; }
# Records each mutation; RUN_REAL=1 also performs it (sudo is a pass-through stub).
run_mutating() { shift; printf '%s\n' "$*" >> "$CALLS"; [[ -z "${RUN_REAL:-}" ]] || "$@"; }
install_manifest_packages() { printf 'PKGS %s\n' "$(basename "$2")" >> "$CALLS"; }

# Run one module phase in a subshell; remaining arguments are VAR=value overrides. Prints the return code.
phase() {
  local file="$1" fn="$2"; shift 2
  : > "$CALLS"
  (
    for assignment in "$@"; do export "${assignment?}"; done
    source "$ROOT/modules/remote/$file"
    set +e; "$fn"; echo $?
  )
}
expect_rc() { [[ "$1" == "$2" ]] || fail "$3 (rc=$1, expected $2)"; }
calls_have() { grep -Fq -- "$1" "$CALLS" || fail "expected call missing: $1 --- got: $(tr '\n' ';' < "$CALLS")"; }
calls_lack() { if grep -Fq -- "$1" "$CALLS"; then fail "unexpected call: $1"; fi; }

# 1. Disabled profile: every phase of every module succeeds without a single mutation.
for spec in 70_remote_preflight.sh:remote_preflight 71_remote_network.sh:remote_network 72_remote_ssh.sh:remote_ssh 73_remote_desktop.sh:remote_desktop 79_remote_validation.sh:remote_validation; do
  file="${spec%%:*}"; prefix="${spec##*:}"
  for step in precheck plan apply postcheck; do
    out="$(phase "$file" "${prefix}_${step}" REMOTE_ENABLE=false DRY_RUN=false | tail -n1)"
    expect_rc "$out" 0 "disabled profile: ${prefix}_${step} must succeed"
    [[ ! -s "$CALLS" ]] || fail "disabled profile: ${prefix}_${step} mutated the system: $(cat "$CALLS")"
  done
done

# 1b. Without any configuration the profile defaults to disabled.
for spec in 70_remote_preflight.sh:remote_preflight 71_remote_network.sh:remote_network 72_remote_ssh.sh:remote_ssh 73_remote_desktop.sh:remote_desktop 79_remote_validation.sh:remote_validation; do
  file="${spec%%:*}"; prefix="${spec##*:}"
  out="$(unset REMOTE_ENABLE; phase "$file" "${prefix}_apply" DRY_RUN=false | tail -n1)"
  expect_rc "$out" 0 "unconfigured profile: ${prefix}_apply must succeed"
  [[ ! -s "$CALLS" ]] || fail "unconfigured profile: ${prefix}_apply mutated the system: $(cat "$CALLS")"
done

# 2. Enabled, dry-run: network module.
expect_rc "$(phase 71_remote_network.sh remote_network_apply REMOTE_ENABLE=true DRY_RUN=true | tail -n1)" 0 'network apply'
calls_have 'bash '"$ROOT"'/scripts/packages/install-vendor-repo.sh tailscale-stable'
calls_have 'PKGS packages-remote-fedora.txt'
calls_have "sudo bash $ROOT/scripts/packages/install-vendor-package.sh tailscale-stable tailscale"
calls_have 'systemctl enable --now tailscaled.service'
calls_have 'firewall-cmd --permanent --new-zone=fgc-tailnet'
calls_have 'firewall-cmd --permanent --zone=fgc-tailnet --add-service=ssh'
calls_have 'firewall-cmd --permanent --zone=fgc-tailnet --add-interface=tailscale0'
calls_have '802-3-ethernet.wake-on-lan magic'
calls_have 'nmcli connection up Wired connection 1'
calls_lack '--add-port'
calls_lack 'copr'
calls_lack '80-fgc-wol.link'
calls_lack 'kvm-guard'

# 2b. Sunshine ports only when Sunshine is opted in; never the web UI.
phase 71_remote_network.sh remote_network_apply REMOTE_ENABLE=true DRY_RUN=true REMOTE_SUNSHINE_ENABLE=true >/dev/null
calls_have '--zone=fgc-tailnet --add-port=47984/tcp'
calls_have '--zone=fgc-tailnet --add-port=47998/udp'
calls_lack '--add-port=47990'
calls_have 'port port="47990" protocol="tcp" drop'

# 2c. WoL link fallback and KVM guard drop-in when their preconditions hold.
: > "$labdir/guard.service"
phase 71_remote_network.sh remote_network_apply REMOTE_ENABLE=true DRY_RUN=true REMOTE_WOL_LINK_FALLBACK=true >/dev/null
calls_have '80-fgc-wol.link'
calls_have 'kvm-guard.service.d/50-fgc-remote.conf'
calls_have 'systemctl reload-or-restart fedora-gnome-custom-kvm-guard.service'
phase 71_remote_network.sh remote_network_apply REMOTE_ENABLE=true DRY_RUN=true REMOTE_WOL_ENABLE=false >/dev/null
calls_lack 'wake-on-lan'
rm -f "$labdir/guard.service"

# 2d. Turning Sunshine off reconciles only previously managed firewalld ports.
mkdir -p "$labdir/state"
printf 'fgc-tailnet:47984/tcp\nfgc-tailnet:47998/udp\n' > "$labdir/state/sunshine-ports.managed"
phase 71_remote_network.sh remote_network_firewall REMOTE_ENABLE=true DRY_RUN=true REMOTE_SUNSHINE_ENABLE=false >/dev/null
calls_have '--remove-port=47984/tcp'
calls_have '--remove-port=47998/udp'
calls_lack '--add-port=47984/tcp'
rm -f "$labdir/state/sunshine-ports.managed"

# 3. SSH module: hardened drop-in, LAN closure only when not opted out.
expect_rc "$(phase 72_remote_ssh.sh remote_ssh_apply REMOTE_ENABLE=true DRY_RUN=true REMOTE_SSHD_DROPIN="$labdir/00-fgc-remote.conf" | tail -n1)" 0 'ssh apply'
calls_have "install -Dm0644 "
calls_have '00-fgc-remote.conf'
calls_have 'systemctl enable --now sshd.service'
calls_have 'firewall-cmd --permanent --zone=FedoraWorkstation --remove-service=ssh'
phase 72_remote_ssh.sh remote_ssh_apply REMOTE_ENABLE=true DRY_RUN=true REMOTE_SSH_LAN=true REMOTE_SSHD_DROPIN="$labdir/00-fgc-remote.conf" >/dev/null
calls_lack '--remove-service=ssh'

# 3b. Real SSH apply: the rendered drop-in passes sshd -t and yields the hardened effective policy.
dropin="$labdir/sshd/00-fgc-remote.conf"
ssh_phase() { phase 72_remote_ssh.sh "$1" REMOTE_ENABLE=true DRY_RUN=false REMOTE_SSHD_DROPIN="$dropin" "${@:2}" | tail -n1; }
expect_rc "$(ssh_phase remote_ssh_apply RUN_REAL=1)" 0 'real ssh apply'
grep -Fxq "AllowUsers $(id -un)" "$dropin" || fail 'SSH drop-in not rendered for the workstation user'
calls_have 'firewall-cmd --permanent --zone=FedoraWorkstation --remove-service=ssh'
expect_rc "$(ssh_phase remote_ssh_postcheck)" 0 'hardened sshd postcheck'
expect_rc "$(ssh_phase remote_ssh_postcheck STUB_SSH_OPEN=1)" "$EXIT_POSTCHECK_FAILED" 'ssh still open on the LAN must fail'
expect_rc "$(ssh_phase remote_ssh_postcheck STUB_SSH_OPEN=1 REMOTE_SSH_LAN=true)" 0 'ssh on the LAN is an explicit opt-in'
cp "$dropin" "$labdir/dropin.ok"
for weak in 's/^PasswordAuthentication no$/PasswordAuthentication yes/' 's/^PermitRootLogin no$/PermitRootLogin yes/' 's/^AllowUsers .*/AllowUsers someone/'; do
  sed "$weak" "$labdir/dropin.ok" > "$dropin"
  expect_rc "$(ssh_phase remote_ssh_postcheck)" "$EXIT_POSTCHECK_FAILED" "weakened sshd policy accepted: $weak"
done
# sshd -t rejecting the drop-in restores the previous one, or removes it if none existed.
printf 'PermitRootLogin no\n# previous working drop-in\n' > "$dropin"
expect_rc "$(ssh_phase remote_ssh_apply RUN_REAL=1 STUB_SSHD_T_RC=1)" "$EXIT_APPLY_FAILED" 'invalid sshd configuration must fail'
[[ "$(tail -n1 "$dropin")" == '# previous working drop-in' ]] || fail 'previous SSH drop-in not restored after sshd -t failure'
calls_lack 'systemctl enable --now sshd.service'
rm -f "$dropin"
expect_rc "$(ssh_phase remote_ssh_apply RUN_REAL=1 STUB_SSHD_T_RC=1)" "$EXIT_APPLY_FAILED" 'invalid first sshd configuration must fail'
[[ ! -e "$dropin" ]] || fail 'invalid SSH drop-in left in place'

# 4. Desktop module: every step is an explicit opt-in.
phase 73_remote_desktop.sh remote_desktop_apply REMOTE_ENABLE=true DRY_RUN=true >/dev/null
[[ ! -s "$CALLS" ]] || fail "desktop module must do nothing without opt-in: $(cat "$CALLS")"
phase 73_remote_desktop.sh remote_desktop_apply REMOTE_ENABLE=true DRY_RUN=true REMOTE_SUNSHINE_ENABLE=true >/dev/null
calls_have 'dnf -y copr enable lizardbyte/stable'
calls_have 'PKGS packages-remote-sunshine.txt'
calls_have 'systemctl --user enable sunshine.service'
calls_have 'sunshine-config.py'
calls_have 'sunshine-managed'
mkdir -p "$labdir/state"
touch "$labdir/state/sunshine-managed"
phase 73_remote_desktop.sh remote_desktop_apply REMOTE_ENABLE=true DRY_RUN=true REMOTE_SUNSHINE_ENABLE=false >/dev/null
calls_have 'systemctl --user disable --now sunshine.service'
rm -f "$labdir/state/sunshine-managed"
phase 73_remote_desktop.sh remote_desktop_apply REMOTE_ENABLE=true DRY_RUN=true REMOTE_AUTOLOGIN=true >/dev/null
calls_have 'gdm_autologin.py enable --user'
calls_have 'systemctl --user enable fgc-remote-lock.service'
calls_have 'lock-graphical-session.sh'
phase 73_remote_desktop.sh remote_desktop_apply REMOTE_ENABLE=true DRY_RUN=true REMOTE_AUTOLOGIN=true REMOTE_LOCK_ON_AUTOLOGIN=false >/dev/null
calls_lack 'fgc-remote-lock'
phase 73_remote_desktop.sh remote_desktop_apply REMOTE_ENABLE=true DRY_RUN=true REMOTE_POWEROFF_POLKIT=true REMOTE_POLKIT_RULE="$labdir/rule" >/dev/null
calls_have 'install -Dm0644'
calls_have "$labdir/rule"
# Without the marker a hand-made GDM configuration is never touched, even with REMOTE_AUTOLOGIN=false.
printf '[daemon]\nAutomaticLoginEnable=True\nAutomaticLogin=someone\n' > "$labdir/custom.conf"
phase 73_remote_desktop.sh remote_desktop_apply REMOTE_ENABLE=true DRY_RUN=true >/dev/null
calls_lack 'gdm_autologin.py disable'

# 5. Preflight refusals, before any change.
expect_rc "$(phase 70_remote_preflight.sh remote_preflight_precheck REMOTE_ENABLE=true DRY_RUN=true | tail -n1)" 0 'valid dry-run preflight'
expect_rc "$(phase 70_remote_preflight.sh remote_preflight_precheck REMOTE_ENABLE=true DRY_RUN=true REMOTE_SUNSHINE_TCP_PORTS='47984 99999' | tail -n1)" 20 'invalid port must be refused'
expect_rc "$(phase 70_remote_preflight.sh remote_preflight_precheck REMOTE_ENABLE=true DRY_RUN=true REMOTE_SUNSHINE_TCP_PORTS='47984;ls' | tail -n1)" 20 'injected port list must be refused'
expect_rc "$(phase 70_remote_preflight.sh remote_preflight_precheck REMOTE_ENABLE=true DRY_RUN=true REMOTE_SUNSHINE_UDP_PORTS='47990' | tail -n1)" 20 'the Sunshine web UI port must be refused'
expect_rc "$(phase 70_remote_preflight.sh remote_preflight_precheck REMOTE_ENABLE=true DRY_RUN=false | tail -n1)" 20 'missing SSH public key must be refused'
printf 'not-a-key\n' > "$labdir/home/.ssh/authorized_keys"
expect_rc "$(phase 70_remote_preflight.sh remote_preflight_precheck REMOTE_ENABLE=true DRY_RUN=false | tail -n1)" 20 'a file without a public key must be refused'
ssh-keygen -q -t ed25519 -N '' -f "$labdir/tablet-key" >/dev/null
cp "$labdir/tablet-key.pub" "$labdir/home/.ssh/authorized_keys"
expect_rc "$(phase 70_remote_preflight.sh remote_preflight_precheck REMOTE_ENABLE=true DRY_RUN=false | tail -n1)" 0 'complete real preflight'
expect_rc "$(phase 70_remote_preflight.sh remote_preflight_precheck REMOTE_ENABLE=true DRY_RUN=false STUB_ENFORCE=Permissive | tail -n1)" 20 'SELinux not enforcing must be refused'
expect_rc "$(phase 70_remote_preflight.sh remote_preflight_precheck REMOTE_ENABLE=true DRY_RUN=false REMOTE_SYSFS_ROOT="$labdir/empty-sys" | tail -n1)" 20 'missing wired interface must be refused'

echo 'remote modules behavior: PASS'
