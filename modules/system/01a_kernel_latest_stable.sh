#!/usr/bin/env bash
set -Eeuo pipefail

# Noyau amont : installer la dernière version stable disponible du canal amont (minimum KERNEL_MIN_VERSION, jamais au-delà de kernel.org), la définir par défaut dans GRUB, garder N/N-1 de ce canal plus un noyau Fedora signé en repli, désactiver l'entrée rescue.
# Contrat de module : precheck, plan, apply, postcheck (docs/ARCHITECTURE.md, section « Contrat d'exécution »).

source "$REPO_ROOT/lib/kernel_lifecycle.sh"

system_kernel_precheck() {
  command_exists dnf5 || return "$EXIT_PRECHECK_FAILED"
  command_exists rpm || return "$EXIT_PRECHECK_FAILED"
  is_true "${ENABLE_KERNEL_VANILLA_STABLE:-true}" || return 0
  kernel_channel_require_platform || return $?
  # An unsigned upstream kernel cannot boot under Secure Boot, and the install
  # engine (kernel_lifecycle_require_host_gate) always blocks it: a different
  # setting would only let the dry-run pass where APPLY then fails.
  is_true "${KERNEL_BLOCK_SECURE_BOOT:-true}" || {
    log_error SYSTEM 'KERNEL_BLOCK_SECURE_BOOT must stay true: the upstream kernel install always requires Secure Boot disabled.'
    return "$EXIT_CONFIG_FAILED"
  }
  case "$(kernel_lifecycle_secure_boot_state)" in
    enabled)
      log_error SYSTEM "Secure Boot is enabled; $(kernel_channel_label) installation is blocked until an explicit trust/signing workflow exists."
      return "$EXIT_SECURITY_BLOCK"
      ;;
    unknown)
      log_error SYSTEM "Secure Boot state cannot be proven disabled. $(kernel_channel_label) installation is blocked fail-closed."
      return "$EXIT_SECURITY_BLOCK"
      ;;
  esac
  # Read-only. In a real APPLY the target was selected by the gate and confirmed
  # by the operator: only that exact release is checked again, never reselected.
  local target
  if [[ -n "${KERNEL_APPLY_TARGET:-}" ]]; then
    kernel_lifecycle_target_still_available "$KERNEL_APPLY_TARGET" || return $?
    target="$KERNEL_APPLY_TARGET"
  else
    is_true "${DRY_RUN:-true}" || { log_error SYSTEM 'Real APPLY without a kernel target confirmed by the APPLY gate'; return "$EXIT_SECURITY_BLOCK"; }
    target="$(kernel_lifecycle_probe_latest_stable)" || return $?
  fi
  log_info SYSTEM "Kernel target before APPLY: $target"
}

system_kernel_plan() {
  echo "Install the newest available stable $(kernel_channel_label) kernel from $(kernel_channel_copr) (complete package set, never ahead of kernel.org, minimum ${KERNEL_MIN_VERSION:-7.3.8}, no downgrade), set it as GRUB default, retain only N/N-1 of that channel plus one signed Fedora kernel as a non-default boot fallback, and disable Fedora's separate rescue boot entry."
}

system_kernel_apply() {
  is_true "${ENABLE_KERNEL_VANILLA_STABLE:-true}" || return 0
  run_mutating SYSTEM bash "$REPO_ROOT/scripts/kernel/kernel-lifecycle.sh" install-latest "${KERNEL_APPLY_TARGET:-}" || return $?
  run_mutating SYSTEM bash "$REPO_ROOT/scripts/kernel/enforce-two-entry-grub.sh" --apply
}

system_kernel_postcheck() {
  is_true "${DRY_RUN:-true}" && return 0
  is_true "${ENABLE_KERNEL_VANILLA_STABLE:-true}" || return 0
  local latest previous count limit default
  latest="$(kernel_lifecycle_latest_installed)"
  previous="$(kernel_lifecycle_previous_installed)"
  count="$(kernel_lifecycle_installed_count)"
  limit="$(kernel_lifecycle_max_installed)"
  default="$(kernel_lifecycle_default_release)"
  [[ -n "$latest" ]] || { log_error SYSTEM "No installed $(kernel_channel_core_package) found after $(kernel_channel_label) APPLY"; return "$EXIT_POSTCHECK_FAILED"; }
  kernel_lifecycle_release_is_stable "$latest" || { log_error SYSTEM "Latest installed kernel is not stable: $latest"; return "$EXIT_POSTCHECK_FAILED"; }
  kernel_lifecycle_version_at_least "$latest" || { log_error SYSTEM "Latest installed kernel is below ${KERNEL_MIN_VERSION:-7.3.8}: $latest"; return "$EXIT_POSTCHECK_FAILED"; }
  kernel_channel_release_matches "$latest" || { log_error SYSTEM "Latest installed kernel is not a $(kernel_channel_label) build: $latest"; return "$EXIT_POSTCHECK_FAILED"; }
  (( count <= limit && limit == 2 )) || { log_error SYSTEM "Kernel retention mismatch: installed=$count max=$limit"; return "$EXIT_POSTCHECK_FAILED"; }
  [[ "$default" == "$latest" ]] || { log_error SYSTEM "GRUB default mismatch: default=$default latest=$latest"; return "$EXIT_POSTCHECK_FAILED"; }
  bash "$REPO_ROOT/scripts/kernel/enforce-two-entry-grub.sh" --check >/dev/null || { log_error SYSTEM 'GRUB contains a rescue/extra kernel entry outside N/N-1 policy'; return "$EXIT_POSTCHECK_FAILED"; }
  log_info SYSTEM "N=$latest N-1=${previous:-none} installed=$count max=$limit; Fedora fallback=$(kernel_lifecycle_fedora_fallback); rescue entry disabled; latest stable is the persistent GRUB default"
}
