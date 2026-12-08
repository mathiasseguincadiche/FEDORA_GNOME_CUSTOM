#!/usr/bin/env bash
# Secret Service policy for Fedora 45: oo7 is the single provider of org.freedesktop.secrets.
# Read-only helpers shared by modules/desktop/26_desktop_integration.sh and its doctor; they change nothing.

# Fedora 45 replaced GNOME Keyring by oo7. Both daemons claim the same session
# bus name, so a legacy package beside oo7 makes the owner depend on start order.
SECRET_SERVICE_LEGACY_PACKAGES=(gnome-keyring gnome-keyring-pam)

# Prints every installed legacy package, one per line; empty output means none.
secret_service_legacy_installed() {
  local pkg
  for pkg in "${SECRET_SERVICE_LEGACY_PACKAGES[@]}"; do
    if rpm -q "$pkg" >/dev/null 2>&1; then printf '%s\n' "$pkg"; fi
  done
  return 0
}

# Comma-separated list for dnf --exclude: weak dependencies must not bring
# GNOME Keyring back during the desktop transaction.
secret_service_legacy_exclude() {
  local IFS=,
  printf '%s\n' "${SECRET_SERVICE_LEGACY_PACKAGES[*]}"
}

# True when org.freedesktop.secrets answers on the session bus and its owner is
# oo7-daemon. The introspection call may start the provider; ownership is read
# afterwards from the bus credentials, never assumed from installed packages.
secret_service_owner_is_oo7() {
  local status
  busctl --user introspect org.freedesktop.secrets /org/freedesktop/secrets >/dev/null 2>&1 || return 1
  status="$(busctl --user status org.freedesktop.secrets 2>/dev/null)" || return 1
  grep -Eq '^(Comm=oo7-daemon|Exe=.*/oo7-daemon)$' <<<"$status"
}
