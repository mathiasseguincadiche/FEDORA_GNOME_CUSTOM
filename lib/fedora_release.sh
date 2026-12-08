#!/usr/bin/env bash
# Selected release contract: Fedora 45 is the only supported release and
# requires its reviewed, promoted profile (Fedora 44 removed, ADR 0023).
fedora_install_target_release() { printf '45\n'; }

fedora_require_install_target() {
  [[ "${HOST_RELEASE:-45}" == "$(fedora_install_target_release)" ]] || return 1
  # Includes the actual OS identity and final signed-media/profile validation.
  fedora_require_selected
}

fedora_actual_release() {
  local os_file="${FEDORA_OS_RELEASE_FILE:-/etc/os-release}"
  [[ -r "$os_file" ]] || return 1
  grep -Eq '^ID="?fedora"?$' "$os_file" || return 1
  awk -F= '$1=="VERSION_ID" {gsub(/"/,"",$2); print $2; exit}' "$os_file"
}
fedora_expected_gnome_major() {
  case "${HOST_RELEASE:-45}" in 45) printf '51\n' ;; *) return 1 ;; esac
}
fedora_require_profile() {
  local release="${1:-${HOST_RELEASE:-45}}"
  case "$release" in
    45) python3 "$REPO_ROOT/scripts/development/fedora-profile.py" validate "$REPO_ROOT" 45 ;;
    *) return 1 ;;
  esac
}
fedora_require_selected() {
  fedora_require_profile "${HOST_RELEASE:-45}" || return 1
  [[ "$(fedora_actual_release)" == "${HOST_RELEASE:-45}" ]]
}
fedora_shell_matches() {
  local major
  major="$(fedora_expected_gnome_major)" || return 1
  [[ "$1" =~ ^GNOME[[:space:]]Shell[[:space:]]([0-9]+)([.]|$) &&
     "${BASH_REMATCH[1]}" == "$major" ]]
}
# Configuration/manifest selection is read-only and may inspect a pending profile.
# Production mutation remains guarded by fedora_require_install_target/profile.
fedora_load_profile_extensions() {
  case "${HOST_RELEASE:-45}" in
    45)
      source "$REPO_ROOT/config/gnome-extensions.lock"
      ;;
    *) return 60 ;;
  esac
}
