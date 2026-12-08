#!/usr/bin/env bash
set -Eeuo pipefail

# RPM Fusion pour les paquets multimédia et jeu explicitement approuvés, Flathub pour les applications du bureau ; jamais de dépôt de pilote GPU.
# Contrat de module : precheck, plan, apply, postcheck (docs/ARCHITECTURE.md, section « Contrat d'exécution »).
system_sources_precheck() { command_exists dnf; }
system_sources_plan() { echo 'Enable RPM Fusion only for explicitly approved multimedia and gaming packages and Flathub for curated desktop apps; never add GPU driver repositories.'; }
system_sources_apply() {
  if is_true "${ENABLE_RPMFUSION:-true}"; then
    local fedora; fedora="$(rpm -E %fedora)"
    local channel
    for channel in free nonfree; do
      run_mutating SYSTEM sudo bash "$REPO_ROOT/scripts/packages/install-rpmfusion-release.sh" "$fedora" "$channel" \
        "https://mirrors.rpmfusion.org/${channel}/fedora/rpmfusion-${channel}-release-${fedora}.noarch.rpm" \
        "https://download1.rpmfusion.org/${channel}/fedora/rpmfusion-${channel}-release-${fedora}.noarch.rpm" \
        || return "$EXIT_APPLY_FAILED"
    done
  fi
  if is_true "${ENABLE_FLATHUB:-true}"; then
    run_mutating SYSTEM sudo dnf -y install flatpak || return "$EXIT_APPLY_FAILED"
    run_mutating SYSTEM flatpak remote-add --system --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo || return "$EXIT_APPLY_FAILED"
    # Declining third-party repositories at Fedora's first boot leaves a
    # disabled "flathub" remote: --if-not-exists then changes nothing and every
    # Flatpak installation would fail later, in the middle of APPLY.
    run_mutating SYSTEM flatpak remote-modify --system --enable flathub || return "$EXIT_APPLY_FAILED"
  fi
}

# Exactly one enabled system remote named flathub, on the official endpoint and
# with GPG verification. Disabled remotes are not listed by `flatpak remotes`.
system_sources_flathub_ready() {
  local inventory
  inventory="$(flatpak remotes --system --columns=name,url,options 2>/dev/null)" || return 1
  awk '$1 == "flathub" && $2 ~ /^https:\/\/(dl[.])?flathub[.]org\/repo\/?$/ && $0 !~ /disabled|no-gpg-verify/ { found++ }
    END { exit found != 1 }' <<<"$inventory"
}

system_sources_postcheck() {
  is_true "${DRY_RUN:-true}" && return 0
  if is_true "${ENABLE_FLATHUB:-true}" && ! system_sources_flathub_ready; then
    log_error SYSTEM 'Flathub system remote missing, disabled, unofficial or without GPG verification'
    return "$EXIT_POSTCHECK_FAILED"
  fi
  if is_true "${ALLOW_THIRD_PARTY_GPU_REPOS:-false}"; then return 0; fi
  local inventory
  inventory="$(LC_ALL=C dnf repolist --all)" || { log_error SYSTEM 'DNF repository inventory unavailable'; return "$EXIT_POSTCHECK_FAILED"; }
  [[ -n "$inventory" ]] || { log_error SYSTEM 'DNF repository inventory empty'; return "$EXIT_POSTCHECK_FAILED"; }
  if grep -Ei 'intel.*gpu|graphics.*driver|mesa-git|copr.*mesa' <<<"$inventory" >/dev/null; then
    log_error SYSTEM 'unexpected third-party GPU repository detected'
    return "$EXIT_POSTCHECK_FAILED"
  fi
  return 0
}
