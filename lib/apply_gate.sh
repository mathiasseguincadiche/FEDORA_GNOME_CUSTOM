#!/usr/bin/env bash
# REPO_ROOT is intentionally injected by the repository entrypoints before this library is sourced.
# shellcheck disable=SC2153

apply_gate_dryrun_proof_path() { printf '%s/dryrun-%s.ok' "$STATE_ROOT" "$(repo_commit)"; }

# An attempted recheck invalidates the old proof before visiting any module.
# A diagnostic-only collect-all run never publishes an APPLY authorization.
apply_gate_invalidate_dryrun() {
  local proof
  proof="$(apply_gate_dryrun_proof_path)" || return 1
  rm -f -- "$proof" || return 1
  [[ ! -e "$proof" && ! -L "$proof" ]]
}

apply_gate_dryrun_identity() {
  local commit config plan hardware
  commit="$(repo_commit)" || return 1
  config="$(effective_config_sha256)" || return 1
  plan="$(module_plan_sha256)" || return 1
  hardware="$(evidence_hardware_fingerprint)" || return 1
  [[ "$commit" =~ ^[0-9a-f]{40}$ && "$config" =~ ^[0-9a-f]{64}$ &&
     "$plan" =~ ^[0-9a-f]{64}$ && -n "$hardware" ]] || return 1
  printf 'commit=%s\neffective_config_sha256=%s\nmodule_plan_sha256=%s\nhardware_fingerprint=%s\n' \
    "$commit" "$config" "$plan" "$hardware"
}

apply_gate_complete_dryrun() {
  local before="$1" after proof commit
  after="$(apply_gate_dryrun_identity)" || return 1
  [[ -n "$before" && "$after" == "$before" ]] || return 1
  apply_gate_require_clean_git || return 1
  commit="$(repo_commit)" || return 1
  [[ "$commit" =~ ^[0-9a-f]{40}$ && "$before" == "commit=$commit"$'\n'* ]] || return 1
  proof="$STATE_ROOT/dryrun-$commit.ok"
  {
    printf 'verdict=PASS\nrun_id=%s\nutc=%s\n' "$RUN_ID" "$(date -u +%FT%TZ)"
    printf '%s\n' "$before"
  } | evidence_atomic_write "$proof" 0600 || return 1
  if ! apply_gate_require_dryrun; then
    rm -f -- "$proof" || return 1
    return 1
  fi
}

apply_gate_write_dryrun_proof() {
  local proof
  proof="$(apply_gate_dryrun_proof_path)"
  {
    printf 'verdict=PASS\n'
    printf 'commit=%s\n' "$(repo_commit)"
    printf 'run_id=%s\n' "$RUN_ID"
    printf 'utc=%s\n' "$(date -u +%FT%TZ)"
    printf 'effective_config_sha256=%s\n' "$(effective_config_sha256)"
    printf 'module_plan_sha256=%s\n' "$(module_plan_sha256)"
    printf 'hardware_fingerprint=%s\n' "$(evidence_hardware_fingerprint)"
  } | evidence_atomic_write "$proof" 0600
}

apply_gate_require_runtime() { runtime_is_baremetal && ! runtime_is_live; }

apply_gate_require_clean_git() {
  local status
  is_true "${REQUIRE_CLEAN_GIT:-true}" || return 0
  # A Git failure (not a checkout, unsafe ownership) is not a clean tree.
  status="$(git -C "$REPO_ROOT" status --porcelain)" || return 1
  [[ -z "$status" ]]
}

apply_gate_require_live_proof() { validation_require_imported_gate 2 fresh; }

apply_gate_require_dryrun() {
  is_true "${REQUIRE_SAME_COMMIT_DRYRUN:-true}" || return 0
  local proof
  proof="$(apply_gate_dryrun_proof_path)"
  [[ -f "$proof" && ! -L "$proof" && -s "$proof" ]] || return 1
  grep -Fxq 'verdict=PASS' "$proof" || return 1
  evidence_require_current_identity "$proof"
}

apply_gate_require_backup() {
  is_true "${REQUIRE_PREAPPLY_BACKUP:-true}" || return 0
  local marker="$STATE_ROOT/preapply-backup.ok" age now ts max
  [[ -s "$marker" ]] || return 1
  evidence_require_current_identity "$marker" || return 1
  ts="$(stat -c %Y "$marker")"; now="$(date +%s)"; max=$(( ${BACKUP_MAX_AGE_HOURS:-24} * 3600 ))
  age=$(( now - ts ))
  (( age >= 0 && age <= max )) || return 1
  backup_runtime_validate_preapply_marker "$marker"
}

apply_gate_require_baseline() {
  is_true "${REQUIRE_HARDWARE_BASELINE_CERTIFIED:-true}" || return 0
  baseline_certification_valid && baseline_automatic_health_check
}

# The upstream kernels are unsigned: with the Vanilla Stable channel enabled, the
# Golden HOST policy requires Secure Boot disabled, and system.kernel refuses it
# (kernel_lifecycle_require_host_gate). That module runs after system.updates, so
# the same read-only detection runs here, before the confirmation and again after
# it, before any module. Anything but "disabled" blocks; the firmware is never
# changed.
apply_gate_require_secure_boot_disabled() {
  is_true "${ENABLE_KERNEL_VANILLA_STABLE:-true}" || return 0
  declare -F kernel_lifecycle_secure_boot_state >/dev/null || source "$REPO_ROOT/lib/kernel_lifecycle.sh"
  local state
  state="$(kernel_lifecycle_secure_boot_state)" || state=''
  case "$state" in
    disabled) return 0 ;;
    enabled) ui_error 'Secure Boot is enabled; the unsigned upstream kernel is blocked by the Golden HOST policy. Nothing was changed. Disable Secure Boot in the UEFI setup yourself, reboot, then run the dry-run and the APPLY again.' ;;
    unknown) ui_error 'Secure Boot state cannot be proven disabled (mokutil and the EFI SecureBoot variable are unreadable); APPLY is blocked fail-closed. Nothing was changed.' ;;
    *) ui_error 'Secure Boot detection failed or returned an unexpected state; APPLY is blocked fail-closed. Nothing was changed.' ;;
  esac
  return "$EXIT_SECURITY_BLOCK"
}

# The dry-run already selected a kernel; the repositories may have changed since,
# so the gate selects again, read-only, and shows the target before the
# confirmation. apply_gate_confirm_kernel_target repeats the selection after the
# confirmation: it must give the same release, which is then the only kernel the
# APPLY may install (KERNEL_APPLY_TARGET).
APPLY_KERNEL_TARGET=''
apply_gate_require_kernel_target() {
  is_true "${ENABLE_KERNEL_VANILLA_STABLE:-true}" || return 0
  declare -F kernel_lifecycle_probe_latest_stable >/dev/null || source "$REPO_ROOT/lib/kernel_lifecycle.sh"
  APPLY_KERNEL_TARGET="$(kernel_lifecycle_probe_latest_stable)" || return $?
  ui_check INFO 'Kernel target' "this APPLY installs exactly $APPLY_KERNEL_TARGET (newest available stable)"
}

apply_gate_confirm_kernel_target() {
  is_true "${ENABLE_KERNEL_VANILLA_STABLE:-true}" || return 0
  local again
  again="$(kernel_lifecycle_probe_latest_stable)" || return $?
  [[ -n "$APPLY_KERNEL_TARGET" && "$again" == "$APPLY_KERNEL_TARGET" ]] || {
    ui_error "The kernel target changed during the confirmation (shown: ${APPLY_KERNEL_TARGET:-none}, now: $again); nothing was changed. Rerun the APPLY to review the new target."
    return "$EXIT_SECURITY_BLOCK"
  }
  KERNEL_APPLY_TARGET="$APPLY_KERNEL_TARGET"
  export KERNEL_APPLY_TARGET
}

# Same read-only proof as the gnome.extensions precheck, again just before the
# confirmation: every qualified RPM build is installed exactly or present in the
# local cache and verified (lib/gnome_rpm_cache.sh). No network, no download.
apply_gate_require_extension_rpms() {
  is_true "${ENABLE_GNOME_EXTENSIONS:-false}" || return 0
  bash "$REPO_ROOT/scripts/gnome/install-fedora45-rpm-extensions.sh" --cache-check >/dev/null
}

# The archives the enabled modules will install, with the modules' own defaults:
# gnome.extensions (Gtk4 DING, Show Desktop Button), gnome.telemetry (Vitals),
# gnome.polish (Tiling Assistant).
apply_gate_extension_archives_required() {
  if is_true "${ENABLE_GNOME_EXTENSIONS:-false}"; then
    if is_true "${ENABLE_DESKTOP_ICONS_NG:-false}"; then printf 'DING\n'; fi
    if is_true "${ENABLE_SHOW_DESKTOP_PLUS:-false}"; then printf 'SHOW_DESKTOP_PLUS\n'; fi
  fi
  if is_true "${ENABLE_RESOURCE_MONITOR:-false}"; then printf 'RESOURCE_MONITOR\n'; fi
  if is_true "${GNOME_POLISH_ENABLED:-true}" && is_true "${ENABLE_TILING_ASSISTANT:-true}"; then printf 'TILING_ASSISTANT\n'; fi
}

# Same read-only, offline proof for the extension archives (lib/gnome_extension_cache.sh):
# each required archive is in the local cache and verified. No download.
apply_gate_require_extension_archives() {
  local -a required
  mapfile -t required < <(apply_gate_extension_archives_required)
  (( ${#required[@]} )) || return 0
  bash "$REPO_ROOT/scripts/gnome/install-pinned-extension.sh" --cache-check "${required[@]}" >/dev/null
}

apply_gate_open() {
  apply_gate_require_runtime || {
    ui_error "REAL APPLY is forbidden outside bare-metal or from a Live USB session; install Fedora and reboot first; detected runtime=$(runtime_environment)"
    return "$EXIT_SECURITY_BLOCK"
  }
  fedora_require_install_target || {
    ui_error 'Production APPLY requires running Fedora 45 with HOST_RELEASE=45 and a promoted, authenticated Fedora 45 profile; any other release is blocked.'
    return "$EXIT_SECURITY_BLOCK"
  }
  is_true "${REAL_APPLY_FEATURE_ENABLED:-false}" || { ui_error 'REAL APPLY feature disabled'; return "$EXIT_SECURITY_BLOCK"; }
  is_true "${REAL_MACHINE_APPROVED:-false}" || { ui_error 'REAL_MACHINE_APPROVED=false; use config/local.conf after reviewing the target machine'; return "$EXIT_SECURITY_BLOCK"; }
  [[ -t 0 && -t 1 ]] || { ui_error 'interactive TTY required'; return "$EXIT_SECURITY_BLOCK"; }
  apply_gate_require_clean_git || { ui_error 'Git working tree must be clean'; return "$EXIT_SECURITY_BLOCK"; }
  apply_gate_require_live_proof || { ui_error 'Gate 2 imported Live USB proof missing, incomplete, altered, older than 7 days or stale for the current Live contract, Live parameters, module plan or physical hardware; run validate import with the matching proof'; return "$EXIT_SECURITY_BLOCK"; }
  apply_gate_require_dryrun || { ui_error 'dry-run proof is missing/stale for the current commit, effective configuration, module plan or hardware fingerprint'; return "$EXIT_SECURITY_BLOCK"; }
  apply_gate_require_baseline || { ui_error 'hardware baseline certification missing or invalid for the current hardware/BIOS fingerprint'; return "$EXIT_SECURITY_BLOCK"; }
  apply_gate_require_backup || { ui_error 'pre-APPLY Borg archive is missing, stale, no longer readable, or does not match current commit/config/hardware'; return "$EXIT_SECURITY_BLOCK"; }
  apply_gate_require_secure_boot_disabled || return $?
  apply_gate_require_kernel_target || { ui_error 'no complete stable kernel can be verified in the authorized repositories (or kernel.org is unreachable); APPLY would stop at the kernel step after earlier changes. Retry later; nothing was changed'; return "$EXIT_SECURITY_BLOCK"; }
  apply_gate_require_extension_rpms || { ui_error 'the qualified Fedora RPM builds of Dash to Dock or AppIndicator are not all in the local cache, or a cached copy fails verification (profiles/fedora45/gnome-rpms.json); APPLY would stop at the GNOME extensions step after earlier changes. Run ./control.sh artifacts fetch, then the dry-run again; nothing was changed'; return "$EXIT_SECURITY_BLOCK"; }
  apply_gate_require_extension_archives || { ui_error 'the qualified GNOME extension archives (Gtk4 DING, Show Desktop Button, Vitals, Tiling Assistant; profiles/fedora45/gnome-extensions.lock) are not all in the local cache, or a cached copy fails verification; APPLY would stop at a GNOME step after earlier changes. Run ./control.sh artifacts fetch, then the dry-run again; nothing was changed'; return "$EXIT_SECURITY_BLOCK"; }
  local answer
  [[ -n "${APPLY_CONFIRMATION:-}" ]] || { ui_error 'APPLY_CONFIRMATION is empty; an empty answer cannot approve a real APPLY'; return "$EXIT_SECURITY_BLOCK"; }
  printf 'Type exactly "%s": ' "$APPLY_CONFIRMATION"
  read -r answer
  [[ "$answer" == "$APPLY_CONFIRMATION" ]] || return "$EXIT_SECURITY_BLOCK"
}
