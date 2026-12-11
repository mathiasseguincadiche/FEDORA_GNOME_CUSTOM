#!/usr/bin/env bash
# REPO_ROOT is intentionally injected by repository entrypoints before this library is sourced.
# shellcheck disable=SC2153

config_load() {
  local f local_override="$REPO_ROOT/config/local.conf"
  local validator="$REPO_ROOT/scripts/config/validate-config.sh"

  [[ -x "$validator" || -r "$validator" ]] || {
    echo "Missing config validator: $validator" >&2
    return 60
  }

  # Validate canonical configuration and local overrides before sourcing any
  # configuration as shell. Keep normal bootstrap output clean; validation
  # failures remain actionable on stderr.
  bash "$validator" "$REPO_ROOT/config" >/dev/null || return $?

  source "$REPO_ROOT/config/gnome-extensions.lock"

  for f in "$REPO_ROOT"/config/*.conf; do
    [[ "$f" == "$local_override" ]] && continue
    [[ -f "$f" && ! -L "$f" && -r "$f" ]] || return 60
    # shellcheck disable=SC1090
    source "$f"
  done

  [[ ! -L "$local_override" ]] || return 60
  if [[ -e "$local_override" ]]; then
    [[ -f "$local_override" && -r "$local_override" ]] || return 60
    # Local machine-specific values must always win over versioned defaults.
    # shellcheck disable=SC1090
    source "$local_override"
  fi
  if ! declare -F fedora_load_profile_extensions >/dev/null; then
    # shellcheck disable=SC1091
    source "$REPO_ROOT/lib/fedora_release.sh"
  fi
  fedora_load_profile_extensions || return $?
}
