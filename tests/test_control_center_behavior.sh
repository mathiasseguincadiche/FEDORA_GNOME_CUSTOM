#!/usr/bin/env bash
# Real ./control.sh and ./menu.sh runs in a copy of the repository whose
# engines are replaced by recorders: every public command reaches the right
# engine with the right arguments, invalid commands reach none. Also runs the
# dashboard, its proof states and the transient-artifact retention.
# shellcheck disable=SC2016,SC2329,SC2030,SC2031
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
fail() { echo "control center behavior: FAIL: $*" >&2; exit 1; }

# The core dispatch and interactive presentation must not compete to define
# the same menu: a single source of truth prevents silent future overrides.
for function_name in cc_header cc_doctor_menu cc_kvm_menu cc_main_menu cc_help; do
  [[ "$(grep -Ec "^${function_name}[(][)] [{]" "$ROOT/lib/control_center.sh" "$ROOT/lib/control_center_presentation.sh" | awk -F: '{total += $2} END {print total+0}')" == 1 ]] ||
    fail "multiple/missing definitions of $function_name"
  grep -Eq "^${function_name}[(][)] [{]" "$ROOT/lib/control_center_presentation.sh" ||
    fail "interactive $function_name must belong to the presentation layer"
done
# Same rule for the kernel menu: one definition, the rolling N/N-1 one.
cc_libs=("$ROOT/lib/control_center.sh" "$ROOT/lib/control_center_kernel_rolling.sh" "$ROOT/lib/control_center_presentation.sh")
for function_name in cc_kernel_menu cc_show_kernel_inventory; do
  [[ "$(grep -Ech "^${function_name}[(][)] [{]" "${cc_libs[@]}" | awk '{total += $1} END {print total+0}')" == 1 ]] ||
    fail "multiple/missing definitions of $function_name"
  grep -Eq "^${function_name}[(][)] [{]" "$ROOT/lib/control_center_kernel_rolling.sh" ||
    fail "$function_name must belong to the rolling kernel layer"
done

fixture="$tmp/repo"
mkdir -p "$fixture" "$tmp/bin"
(cd "$ROOT" && git ls-files -z | xargs -0 cp --parents -t "$fixture")
git -C "$fixture" init -q
git -C "$fixture" -c user.name=t -c user.email=t@t add -A
git -C "$fixture" -c user.name=t -c user.email=t@t commit -qm fixture
export CC_CALLS="$tmp/calls" NO_COLOR=1
cat > "$tmp/bin/sudo" <<'SH'
#!/usr/bin/env bash
exec "$@"
SH
chmod +x "$tmp/bin/sudo"
export PATH="$tmp/bin:$PATH"

"$fixture/control.sh" help > "$tmp/help" || fail 'public help failed'
[[ "$(grep -Fc './control.sh update check|scope|all|dnf|flatpak|firmware|status|log|reboot|finalize' "$tmp/help")" == 1 ]] ||
  fail 'update lifecycle help is duplicated or incomplete'
# Fedora 44 is removed (ADR 0023): no 44 -> 45 upgrade command remains.
if grep -Fq './control.sh upgrade' "$tmp/help"; then fail 'the removed upgrade command is still in the help'; fi

engines=(
  install.sh prepare-preapply-backup.sh diagnostic.sh
  scripts/maintenance/update-system.sh
  scripts/backup/backup-now.sh scripts/backup/daily-user-backup.sh scripts/backup/restore.sh
  scripts/backup/disaster-recovery.sh scripts/collect-boot-failure.sh
  scripts/kernel/kernel-lifecycle.sh scripts/kernel/rollback-to-fedora.sh
  scripts/kvm/kvm_network_guard.sh scripts/kvm/runtime_certification.sh
  scripts/kvm/configure_nautilus_vm_access.sh scripts/kvm/create_rocky_devops_vm.sh
  scripts/performance/profile.sh scripts/performance/nvme-scheduler-benchmark.sh
  scripts/performance/game-performance.sh scripts/release/seal-golden-archive.sh
  scripts/validation/status.sh scripts/validation/live-usb.sh scripts/validation/import-proof.sh
  scripts/validation/export-proof.sh scripts/validation/gate3-baremetal.sh
  diagnostics/baseline-doctor diagnostics/kernel-doctor diagnostics/graphics-doctor
  diagnostics/storage-doctor diagnostics/display-doctor diagnostics/gnome-doctor
  diagnostics/applications-doctor diagnostics/media-doctor diagnostics/virtualization-doctor
  diagnostics/backup-doctor diagnostics/final-certification diagnostics/data-storage-doctor
  diagnostics/gaming-doctor diagnostics/ntfs-doctor diagnostics/polish-doctor diagnostics/remote-doctor
  diagnostics/performance-doctor diagnostics/sched-ext-doctor diagnostics/zram-doctor
  diagnostics/nvme-scheduler-doctor diagnostics/frametime-doctor
)
for engine in "${engines[@]}"; do
  [[ -f "$fixture/$engine" ]] || fail "routed engine missing from the repository: $engine"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "%s $*" >> "$CC_CALLS"\n' "$engine" > "$fixture/$engine"
  chmod +x "$fixture/$engine"
done

# route "COMMAND ARGS" "ENGINE ARGS": exactly one engine call, with these arguments.
route() {
  local command="$1" expected="$2" rc=0
  : > "$CC_CALLS"
  read -r -a args <<<"$command"
  "$fixture/control.sh" "${args[@]}" > "$tmp/out" 2>&1 || rc=$?
  [[ "$rc" == 0 ]] || { cat "$tmp/out" >&2; fail "./control.sh $command exited $rc"; }
  [[ "$(sed 's/ *$//' "$CC_CALLS")" == "${expected% }" ]] || fail "./control.sh $command called '$(paste -sd'|' "$CC_CALLS")', expected '$expected'"
}
refused() {
  local rc=0
  : > "$CC_CALLS"
  "$fixture/control.sh" "$@" > "$tmp/out" 2>&1 < /dev/null || rc=$?
  [[ "$rc" == 2 ]] || fail "./control.sh $* exited $rc, expected usage error 2"
  [[ ! -s "$CC_CALLS" ]] || fail "./control.sh $* still ran $(cat "$CC_CALLS")"
}

route 'install prepare-tools' 'diagnostics/baseline-doctor prepare-tools'
route 'install dry-run' 'install.sh --dry-run'
route 'install backup' 'prepare-preapply-backup.sh '
route 'install apply' 'install.sh --apply'
route 'update check' 'scripts/maintenance/update-system.sh --check'
route 'update all' 'scripts/maintenance/update-system.sh --apply'
route 'update dnf' 'scripts/maintenance/update-system.sh --dnf-only'
route 'update flatpak' 'scripts/maintenance/update-system.sh --flatpak-only'
route 'update firmware' 'scripts/maintenance/update-system.sh --firmware-check'
route 'update reboot' 'scripts/maintenance/update-system.sh --offline-reboot'
route 'update finalize' 'scripts/maintenance/update-system.sh --finalize'
route 'update status' 'scripts/maintenance/update-system.sh --offline-status'
route 'update log' 'scripts/maintenance/update-system.sh --offline-log'
route 'backup now' 'scripts/backup/backup-now.sh '
route 'backup daily' 'scripts/backup/daily-user-backup.sh '
route 'backup list' 'scripts/backup/restore.sh list'
route 'backup check' 'diagnostics/backup-doctor '
route 'backup deep' 'diagnostics/backup-doctor --deep'
route 'backup restore' 'scripts/backup/restore.sh restore latest'
route 'backup restore fgc-full-20261001' 'scripts/backup/restore.sh restore fgc-full-20261001'
route 'backup dr-plan' 'scripts/backup/disaster-recovery.sh '
route 'backup prune' 'scripts/backup/backup-now.sh --prune'
route 'doctor all' 'diagnostic.sh '
route 'doctor baseline' 'diagnostics/baseline-doctor status'
for domain in kernel graphics storage display gnome media backup; do
  route "doctor $domain" "diagnostics/$domain-doctor "
done
route 'doctor apps' 'diagnostics/applications-doctor '
route 'doctor kvm' 'diagnostics/virtualization-doctor '
for domain in data ntfs gaming polish remote; do
  expected="diagnostics/$domain-doctor "
  [[ "$domain" != data ]] || expected='diagnostics/data-storage-doctor '
  route "doctor $domain" "$expected"
done
route 'kernel doctor' 'diagnostics/kernel-doctor '
for action in install-latest prune rollback fallback refresh-fallback; do
  route "kernel $action" "scripts/kernel/kernel-lifecycle.sh $action"
done
route 'kernel rollback-fedora' 'scripts/kernel/rollback-to-fedora.sh '
route 'kvm status' 'diagnostics/virtualization-doctor '
route 'kvm guard-check' 'scripts/kvm/kvm_network_guard.sh check'
route 'kvm guard-reconcile' 'scripts/kvm/kvm_network_guard.sh reconcile'
route 'kvm certify' 'scripts/kvm/runtime_certification.sh '
route 'kvm nautilus-refresh' 'scripts/kvm/configure_nautilus_vm_access.sh refresh'
route 'kvm create-rocky --cloud-image /data/libvirt/iso/rocky.qcow2 --rocky-key-file /tmp/key' \
  'scripts/kvm/create_rocky_devops_vm.sh --cloud-image /data/libvirt/iso/rocky.qcow2 --rocky-key-file /tmp/key'
route 'perf status' 'diagnostics/performance-doctor '
for profile in balanced performance powersave; do route "perf $profile" "scripts/performance/profile.sh $profile"; done
route 'perf sched-status' 'diagnostics/sched-ext-doctor '
route 'perf sched-smoke' 'diagnostics/sched-ext-doctor --smoke'
route 'perf zram' 'diagnostics/zram-doctor '
route 'perf nvme' 'diagnostics/nvme-scheduler-doctor '
route 'perf nvme-benchmark' 'scripts/performance/nvme-scheduler-benchmark.sh '
route 'perf frametime run.csv' 'diagnostics/frametime-doctor run.csv'
route 'perf game steam -applaunch 42' 'scripts/performance/game-performance.sh steam -applaunch 42'
route 'cert status' 'diagnostics/final-certification status'
route 'cert record-suspend' 'diagnostics/final-certification record-suspend'
route 'cert certify' 'diagnostics/final-certification certify'
route 'cert baseline-status' 'diagnostics/baseline-doctor status'
route 'cert baseline-certify' 'diagnostics/baseline-doctor certify'
route 'cert archive /mnt/archive payload.iso payload.qcow2' 'scripts/release/seal-golden-archive.sh /mnt/archive payload.iso payload.qcow2'
route 'logs boot-failure' 'scripts/collect-boot-failure.sh '
route 'validate' 'scripts/validation/status.sh '
route 'validate live' 'scripts/validation/live-usb.sh plan'
route 'validate live run' 'scripts/validation/live-usb.sh run'
route 'validate import proof.json' 'scripts/validation/import-proof.sh proof.json'
route 'validate export live /mnt/usb' 'scripts/validation/export-proof.sh 2 /mnt/usb'
route 'validate gate3 certify' 'scripts/validation/gate3-baremetal.sh certify'
route 'remote' 'diagnostics/remote-doctor '
route 'remote info' 'diagnostics/remote-doctor --info'

# The historical entrypoint is the same Control Center.
: > "$CC_CALLS"
"$fixture/menu.sh" install dry-run > /dev/null
[[ "$(cat "$CC_CALLS")" == 'install.sh --dry-run' ]] || fail 'menu.sh is not an alias of control.sh'

# Unknown or incomplete commands are usage errors that run nothing.
refused bogus
refused upgrade
refused upgrade plan
for domain in install update backup doctor kernel kvm cert logs; do refused "$domain" bogus; done
refused perf bogus
refused perf frametime
refused perf game
refused cert archive /mnt/archive
refused validate bogus
refused validate import
refused validate export live
refused remote bogus
refused kvm create-windows
refused

# Read-only dashboard, outside Fedora and bare metal.
"$fixture/control.sh" status > "$tmp/status" || fail 'status dashboard failed'
for line in Projet Runtime Kernel Data Gaming Performance; do
  grep -q "$line" "$tmp/status" || fail "dashboard misses its $line line"
done
if grep -q $'\e\[' "$tmp/status"; then fail 'NO_COLOR=1 still prints ANSI colours'; fi

# Interactive menu, driven through stdin on bare metal with recorded probes.
for probe in needs-restarting virsh; do
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "%s $*" >> "$CC_CALLS"\n' "$probe" > "$tmp/bin/$probe"
  chmod +x "$tmp/bin/$probe"
done
# menu INPUT: runs the real menu of the fixture, in its own process with the
# shell options of control.sh (errexit included); output in $tmp/menu.
cat > "$tmp/menu-run.sh" <<'SH'
#!/usr/bin/env bash
set -Eeuo pipefail
REPO_ROOT="$1"
cd "$REPO_ROOT"
source lib/bootstrap.sh
engine_bootstrap
source lib/validation_gates.sh
source lib/control_center.sh
source lib/control_center_kernel_rolling.sh
source lib/control_center_presentation.sh
runtime_is_baremetal() { true; }
cc_init_colors
printf '%b' "$2" | cc_main_menu
SH
menu() {
  : > "$CC_CALLS"
  bash "$tmp/menu-run.sh" "$fixture" "$1" > "$tmp/menu" 2>&1 || { cat "$tmp/menu" >&2; fail "menu input '$1' did not return to the shell"; }
}
probes() { grep -Ec '^(diagnostics/performance-doctor --quiet --core|needs-restarting -r)$' "$CC_CALLS" || true; }

# Moving between seven screens computes the dashboard probes once.
menu '4\n0\n5\n0\n6\n0\n0\n'
[[ "$(probes)" == 2 ]] || fail "dashboard probes ran $(probes) times while browsing, expected once each"
# An action discards the cache: the next screen shows fresh states.
menu '4\n1\n0\n0\n'
grep -Fxq 'diagnostic.sh ' "$CC_CALLS" || fail 'doctor menu action did not run'
[[ "$(probes)" == 4 ]] || fail "dashboard not refreshed after a menu action ($(probes) probe runs)"
# The cache expires: with no lifetime, every screen computes again.
CC_DASHBOARD_TTL=0 menu '4\n0\n0\n'
[[ "$(probes)" == 6 ]] || fail "expired dashboard reused ($(probes) probe runs for three screens)"

# Kernel menu: N-1 and the signed Fedora fallback are reachable.
menu '5\n5\no\n7\no\n0\n0\n'
grep -Fxq 'scripts/kernel/kernel-lifecycle.sh rollback' "$CC_CALLS" || fail 'kernel menu has no N-1 rollback'
grep -Fxq 'scripts/kernel/kernel-lifecycle.sh fallback' "$CC_CALLS" || fail 'kernel menu has no Fedora fallback'

# Validation menu: same routes as ./control.sh validate, active tests confirmed.
menu '11\n1\n2\n3\no\n4\n/mnt/usb\n5\n/tmp/live.json\n6\n7\n8\no\n9\no\n10\no\n11\no\n12\no\n0\n0\n'
expected_validation='scripts/validation/status.sh |scripts/validation/live-usb.sh plan|scripts/validation/live-usb.sh run|scripts/validation/export-proof.sh 2 /mnt/usb|scripts/validation/import-proof.sh /tmp/live.json|scripts/validation/gate3-baremetal.sh status|scripts/validation/gate3-baremetal.sh physical-status|scripts/validation/gate3-baremetal.sh gpu-soak|scripts/validation/gate3-baremetal.sh network-lan|scripts/validation/gate3-baremetal.sh network-wifi|scripts/validation/gate3-baremetal.sh audio-cert|scripts/validation/gate3-baremetal.sh display-cert'
[[ "$(grep -Ev '^(diagnostics/performance-doctor|needs-restarting|virsh) ' "$CC_CALLS" | paste -sd'|')" == "$expected_validation" ]] ||
  fail "validation menu called '$(paste -sd'|' "$CC_CALLS")'"
# Declined or empty answers run nothing.
menu '11\n3\nn\n8\nn\n4\n\n5\n\n0\n0\n'
if grep -q '^scripts/validation/' "$CC_CALLS"; then fail "declined validation action still ran: $(cat "$CC_CALLS")"; fi

# Diagnostics menu: desktop polish and the remote-access profile.
menu '4\n14\n15\n16\n0\n0\n'
[[ "$(grep -E '^diagnostics/(polish|remote)-doctor' "$CC_CALLS" | paste -sd'|')" == 'diagnostics/polish-doctor |diagnostics/remote-doctor |diagnostics/remote-doctor --info' ]] ||
  fail "diagnostics menu called '$(paste -sd'|' "$CC_CALLS")'"

# A read-only view that fails reports its code and returns to the menu.
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "status-failed" >> "$CC_CALLS"\nexit 3\n' > "$fixture/scripts/validation/status.sh"
menu '11\n1\n0\n0\n'
grep -Fq 'Consultation terminée avec rc=3.' "$tmp/menu" || fail 'failing read-only view did not report its code'
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "%s $*" >> "$CC_CALLS"\n' scripts/validation/status.sh > "$fixture/scripts/validation/status.sh"

# Proof states shown by the dashboard follow the real certificate and backup
# identity checks (validation_gates.sh, evidence.sh), not marker presence.
(
  REPO_ROOT="$fixture"
  source "$fixture/lib/constants.sh"
  source "$fixture/lib/evidence.sh"
  source "$fixture/lib/validation_gates.sh"
  source "$fixture/lib/control_center.sh"
  STATE_ROOT="$tmp/state"
  mkdir -p "$STATE_ROOT/final" "$STATE_ROOT/validation/imported"
  printf '{"live": "proof"}\n' > "$STATE_ROOT/validation/imported/live.json"
  is_true() { [[ "${1,,}" == true ]]; }
  runtime_is_baremetal() { [[ "${T_RUNTIME:-baremetal}" == baremetal ]]; }
  validation_runtime_is_live() { return 1; }
  validation_require_chain() { [[ -z "${T_NO_CHAIN:-}" ]]; }
  workstation_runtime_fingerprint() { echo "${T_FINGERPRINT:-fp1}"; }
  baseline_fingerprint() { echo "${T_HARDWARE:-hw1}"; }
  effective_config_sha256() { echo "${T_CONFIG:-cfg1}"; }
  module_plan_sha256() { echo plan1; }
  repo_commit() { echo "${T_COMMIT:-1111111111111111111111111111111111111111}"; }
  live_sha="$(sha256sum "$STATE_ROOT/validation/imported/live.json" | awk '{print $1}')"
  cert="$STATE_ROOT/final/certified.ok"
  write_cert() {
    printf '%s\n' verdict=PASS validation_chain=PASS driver_contract=PASS application_runtime_contract=PASS \
      backup_runtime_contract=PASS physical_runtime_contract=PASS performance_contract=PASS gaming_contract=PASS \
      gaming_profile=true kvm_domain_contract=PASS kvm_runtime_contract=PASS fingerprint=fp1 hardware_fingerprint=hw1 \
      effective_config_sha256=cfg1 module_plan_sha256=plan1 "live_proof_sha256=$live_sha" > "$cert"
  }
  [[ "$(cc_cert_state)" == PENDING ]] || fail 'missing certificate not PENDING'
  write_cert
  [[ "$(cc_cert_state)" == VALID ]] || fail 'current certificate not VALID'
  runtime_environment() { echo baremetal; }
  validation_gate_state() { echo PASS; }
  summary="$(validation_pipeline_status)"
  grep -Fxq 'gate3_certificate=VALID' <<< "$summary" || fail 'summary did not show the recorded certificate'
  grep -Fxq 'gate3_runtime=NOT_CHECKED' <<< "$summary" || fail 'summary claimed current runtime verification'
  (
    REPO_ROOT="$tmp/runtime-probes"
    mkdir -p "$REPO_ROOT/diagnostics"
    GAMING_ENABLE=true
    ENABLE_KVM=false
    for name in driver application-runtime physical-runtime performance gaming; do
      printf '#!/usr/bin/env bash\nexit 0\n' > "$REPO_ROOT/diagnostics/$name-doctor"
      chmod +x "$REPO_ROOT/diagnostics/$name-doctor"
    done
    printf '#!/usr/bin/env bash\n[[ "$*" == "--certify-status --quiet" && "${T_BORG_OFFLINE:-false}" == false ]]\n' > "$REPO_ROOT/diagnostics/backup-doctor"
    chmod +x "$REPO_ROOT/diagnostics/backup-doctor"
    validation_final_runtime_valid || fail 'healthy runtime status refused'
    if T_BORG_OFFLINE=true validation_final_runtime_valid; then fail 'runtime status accepted unavailable Borg'; fi
  )
  [[ "$(cc_cert_state)" == VALID ]] || fail 'recorded certificate changed after a current runtime failure'
  [[ "$(T_FINGERPRINT=fp2 cc_cert_state)" == STALE ]] || fail 'certificate for another runtime not STALE'
  [[ "$(T_CONFIG=cfg2 cc_cert_state)" == STALE ]] || fail 'certificate for another config not STALE'
  # Checked by the shared validator, not by the old 4-field dashboard check.
  [[ "$(T_HARDWARE=hw2 cc_cert_state)" == STALE ]] || fail 'certificate for another hardware baseline not STALE'
  [[ "$(T_NO_CHAIN=1 cc_cert_state)" == STALE ]] || fail 'certificate without the Live proof chain not STALE'
  [[ "$(T_RUNTIME=vm cc_cert_state)" == STALE ]] || fail 'certificate shown VALID outside bare metal'
  printf '{"live": "other"}\n' > "$STATE_ROOT/validation/imported/live.json"
  [[ "$(cc_cert_state)" == STALE ]] || fail 'certificate bound to another Live proof not STALE'
  printf '{"live": "proof"}\n' > "$STATE_ROOT/validation/imported/live.json"
  for field in performance_contract gaming_contract kvm_runtime_contract driver_contract; do
    write_cert; sed -i "s/^$field=PASS$/$field=FAIL/" "$cert"
    [[ "$(cc_cert_state)" == STALE ]] || fail "certificate with a failed $field not STALE"
  done
  [[ "$(cc_backup_state)" == PENDING ]] || fail 'missing backup not PENDING'
  printf 'commit=1111111111111111111111111111111111111111\neffective_config_sha256=cfg1\nmodule_plan_sha256=plan1\nhardware_fingerprint=hw1\nutc=2026-10-01T00:00:00Z\n' > "$STATE_ROOT/last-full-backup.ok"
  [[ "$(cc_backup_state)" == PASS ]] || fail 'current backup not PASS'
  [[ "$(T_COMMIT=2222222222222222222222222222222222222222 cc_backup_state)" == WARN ]] || fail 'backup from another commit not WARN'
  [[ "$(T_CONFIG=cfg2 cc_backup_state)" == WARN ]] || fail 'backup of another configuration not WARN'
  [[ "$(T_HARDWARE=hw2 cc_backup_state)" == WARN ]] || fail 'backup of another hardware not WARN'
) || exit 1

# Retention removes only old logs and reports; state/ and releases are kept.
mkdir -p "$fixture/logs/old-run" "$fixture/logs/recent-run" "$fixture/reports" "$fixture/state/releases"
touch "$fixture/reports/old.txt" "$fixture/reports/recent.txt" "$fixture/state/old.ok" "$fixture/state/releases/old.tar"
touch -d '200 days ago' "$fixture/logs/old-run" "$fixture/reports/old.txt" "$fixture/state/old.ok" "$fixture/state/releases/old.tar" "$fixture/state/releases" "$fixture/state"
"$fixture/control.sh" logs retention > "$tmp/retention"
[[ -d "$fixture/logs/old-run" && -f "$fixture/reports/old.txt" ]] || fail 'logs retention (check) deleted files'
grep -q 'Old log runs: 1' "$tmp/retention" || fail 'old log run not reported'
"$fixture/control.sh" logs prune > /dev/null
[[ ! -e "$fixture/logs/old-run" && ! -e "$fixture/reports/old.txt" ]] || fail 'old logs or reports not pruned'
[[ -d "$fixture/logs/recent-run" && -f "$fixture/reports/recent.txt" ]] || fail 'recent logs or reports pruned'
[[ -f "$fixture/state/old.ok" && -f "$fixture/state/releases/old.tar" ]] || fail 'Golden state or release pruned'
# Incident metadata and unclassified failures survive even the manual 90-day
# pruning route; the incident directory itself must never be removed.
mkdir -p "$fixture/logs/incidents" "$fixture/logs/incident-open" "$fixture/logs/error-no-marker"
printf '{"status":"open"}\n' > "$fixture/logs/incidents/incident-open.json"
printf '2026-01-01T00:00:00Z [ERROR] [SYSTEM] operation failed\n' > "$fixture/logs/error-no-marker/main.log"
touch -d '200 days ago' "$fixture/logs/incidents" "$fixture/logs/incident-open" "$fixture/logs/error-no-marker"
"$fixture/control.sh" logs prune > /dev/null
[[ -d "$fixture/logs/incidents" && -f "$fixture/logs/incidents/incident-open.json" ]] || fail 'incident store deleted by retention'
[[ -d "$fixture/logs/incident-open" ]] || fail 'open incident evidence deleted by retention'
[[ -d "$fixture/logs/error-no-marker" ]] || fail 'unclassified error evidence deleted by retention'
"$fixture/control.sh" logs prune > "$tmp/prune-repeat"
grep -Fq 'Pruned 0 safe old log runs' "$tmp/prune-repeat" || fail 'repeated prune was not a safe no-op'
[[ -d "$fixture/logs/incident-open" && -d "$fixture/logs/error-no-marker" ]] || fail 'repeat prune lost incident evidence'
sed -i 's/^preserve_state=true$/preserve_state=false/' "$fixture/config/operator-retention.policy"
rc=0; "$fixture/control.sh" logs prune > /dev/null 2>&1 || rc=$?
[[ "$rc" != 0 ]] || fail 'retention ran with a policy that does not preserve state/'

echo 'control center behavior: PASS'
