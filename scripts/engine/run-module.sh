#!/usr/bin/env bash
# shellcheck disable=SC2153
# Internal runner. Never call phase functions from an if/|| condition here.
set -Eeuo pipefail
shopt -s inherit_errexit
path="$1"; prefix="$2"; status_file="$3"; id="$4"; scope="$5"
phase=bootstrap
detail=
finish() {
  local rc=$?
  trap - EXIT
  if (( rc == 0 )) && [[ "$phase" != complete ]]; then rc=60; detail="premature successful exit"; fi
  if (( rc == 0 )); then
    printf 'OK|complete|0|complete\n' > "$status_file"
  else
    printf 'KO|%s|%s|%s\n' "$phase" "$rc" "${detail:-$phase rc=$rc}" > "$status_file"
  fi
  exit "$rc"
}
trap finish EXIT
source "$REPO_ROOT/lib/bootstrap.sh"
engine_load_libraries
# Detect ordinary operator edits before configuration loading and each phase.
check_apply_identity() {
  [[ -n "${FGC_APPLY_CONFIG_SHA256:-}" ]] || return 0
  local actual
  actual="$(effective_config_sha256)" || return "$EXIT_SECURITY_BLOCK"
  if ! [[ "$actual" == "$FGC_APPLY_CONFIG_SHA256" && "$(repo_commit)" == "$FGC_APPLY_COMMIT" ]] || ! apply_gate_require_clean_git; then
    detail="APPLY source/config identity changed"
    return "$EXIT_SECURITY_BLOCK"
  fi
}
check_apply_identity
config_load
check_apply_identity
phase=source
source "$path"
phase=contract
for step in precheck plan apply postcheck; do
  declare -F "${prefix}_${step}" >/dev/null || { detail="contract missing ${prefix}_${step}"; exit "$EXIT_CONFIG_FAILED"; }
done
ui_check INFO "$id" "$scope"
phase=precheck
check_apply_identity
"${prefix}_precheck" >> "$MODULE_LOG" 2>&1
for phase in plan apply postcheck; do
  check_apply_identity
  "${prefix}_${phase}" >> "$MODULE_LOG" 2>&1
done
check_apply_identity
phase=complete
