#!/usr/bin/env bash
set -Eeuo pipefail

# Intégration du poste de travail : Secret Service oo7 (seul fournisseur, comme Fedora 45), impression CUPS/IPP sans pilote, Avahi/AirScan, intégration VPN GNOME, pont TuneD, dictionnaires français et polices compatibles.
# Contrat de module : precheck, plan, apply, postcheck (docs/ARCHITECTURE.md, section « Contrat d'exécution »).

source "$REPO_ROOT/lib/secret_service.sh"

desktop_integration_precheck() {
  command_exists dnf || return "$EXIT_PRECHECK_FAILED"
  # Two Secret Service daemons would race for org.freedesktop.secrets. Removing
  # GNOME Keyring can cascade to dependent packages: the operator decides it.
  local legacy
  legacy="$(secret_service_legacy_installed)"
  [[ -z "$legacy" ]] || {
    log_error DESKTOP "GNOME Keyring is installed beside the Fedora 45 oo7 Secret Service: ${legacy//$'\n'/ }. Review and remove it (sudo dnf remove ${legacy//$'\n'/ }), then rerun the dry-run."
    return "$EXIT_PRECHECK_FAILED"
  }
}

desktop_integration_plan() {
  cat <<'EOF'
Complete Fedora GNOME daily-workstation integration:
- Secret Service: oo7 only (Fedora 45 default), login unlock through pam_oo7, Flatpak secret portal
- driverless CUPS/IPP + Avahi + AirScan capability
- OpenVPN/OpenConnect GNOME integration
- Fedora TuneD power-profile bridge
- French dictionaries and document-compatible fonts
- Remmina RDP/VNC/SSH client stack
- mobile/iPhone filesystem support
- Intel Arc Level Zero/OpenCL compute
- functional Wayland/Flatpak portal surfaces
- legacy input-method workaround remains opt-in and is never coupled to Nautilus
EOF
}

desktop_integration_apply() {
  install_manifest_packages DESKTOP "$REPO_ROOT/manifests/packages-desktop-integration.txt" \
    "--exclude=$(secret_service_legacy_exclude)" || return "$EXIT_APPLY_FAILED"
  # Fedora enables this user unit by preset; explicitly ensure it is active
  # even if the current user configuration disabled it.
  run_mutating DESKTOP systemctl --user enable --now oo7-daemon.service || return "$EXIT_APPLY_FAILED"

  if is_true "${REMOVE_IBUS_TYPING_BOOSTER:-false}" && rpm -q ibus-typing-booster >/dev/null 2>&1; then
    run_mutating DESKTOP sudo dnf -y remove ibus-typing-booster || return "$EXIT_APPLY_FAILED"
  fi

  run_mutating DESKTOP sudo systemctl enable --now cups.socket || return "$EXIT_APPLY_FAILED"
  run_mutating DESKTOP sudo systemctl enable --now avahi-daemon.service || return "$EXIT_APPLY_FAILED"
  run_mutating DESKTOP sudo systemctl enable --now tuned.service || return "$EXIT_APPLY_FAILED"
  run_mutating DESKTOP sudo systemctl start tuned-ppd.service || return "$EXIT_APPLY_FAILED"

  if is_true "${DESKTOP_REQUIRE_FRENCH_LANGUAGE:-true}"; then
    run_mutating DESKTOP sudo localectl set-locale "LANG=${DESKTOP_LOCALE:-fr_FR.UTF-8}" || return "$EXIT_APPLY_FAILED"
  fi
}

desktop_integration_postcheck() {
  is_true "${DRY_RUN:-true}" && return 0
  "$REPO_ROOT/diagnostics/desktop-integration-doctor" --quiet || return "$EXIT_POSTCHECK_FAILED"
  "$REPO_ROOT/diagnostics/portal-doctor" --quiet || return "$EXIT_POSTCHECK_FAILED"
  "$REPO_ROOT/diagnostics/arc-compute-doctor" --quiet || return "$EXIT_POSTCHECK_FAILED"
}
