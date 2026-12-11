#!/usr/bin/env bash
# Copies a Gate 2 proof, SHA-256 and the Live report to a unique export directory.
set -Eeuo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$REPO_ROOT/lib/bootstrap.sh"
engine_bootstrap
source "$REPO_ROOT/lib/validation_gates.sh"

[[ $# -eq 2 ]] || { echo 'Usage: scripts/validation/export-proof.sh GATE DESTINATION_DIR' >&2; exit "$EXIT_USAGE"; }
case "$1" in 2) ;; *) echo 'Only the native Live proof (2) can be exported' >&2; exit "$EXIT_USAGE" ;; esac
source "$REPO_ROOT/lib/install_lock.sh"
install_lock_acquire || exit $?
validation_require_clean_source || exit $?
exported="$(validation_export_proof "$1" "$2")" || {
  ui_error "Gate $1 export failed; check the current proof and the writable destination"
  exit "$EXIT_PRECHECK_FAILED"
}
ui_check OK "Gate $1 proof exported" "$exported"
ui_meta SHA256 "$(validation_file_sha256 "$exported")"
