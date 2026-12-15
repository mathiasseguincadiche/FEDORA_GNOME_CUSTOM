#!/usr/bin/env bash
# Live USB checks behind ./control.sh validate live: plan lists, run observes and asks,
# status reads. Never installs packages or writes to the SSDs.
set -Eeuo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$REPO_ROOT/lib/bootstrap.sh"
engine_bootstrap
source "$REPO_ROOT/lib/validation_gates.sh"

usage() {
  cat <<'TXT'
Usage: ./control.sh validate live [plan|run|status]
  plan    Show the native Live USB checks without running them.
  run     Observe this PC, collect explicit human answers and save a portable record.
  status  Show the last Live decision and the available proof.

After a successful run, save the record outside the temporary Live session:
  ./control.sh validate export live /path/to/writable/external-support
After installation, clone the same audited commit and import the saved JSON. A later
commit is accepted only if its Live contract (every file outside lib/live_contract.exclude)
is unchanged:
  ./control.sh validate import /path/to/export-directory/live-COMMIT.json
TXT
}

live_run() {
  local report proof identity
  validation_require_live_runtime || return $?
  source "$REPO_ROOT/lib/install_lock.sh"
  install_lock_acquire || return $?
  umask 077
  report="$(validation_live_report_path)"
  # Invalidate the previous attempt before collecting new observations.
  rm -f -- "$report" "$(validation_gate_proof_path 2)" \
    "$(validation_imported_proof_path 2)" "$(validation_imported_proof_path 2).sha256"
  validation_require_live_inputs || return $?
  # Captured before the observations; the proof is written only if it is unchanged after them.
  identity="$(validation_live_identity)" || {
    ui_error 'Cannot compute the Live contract of this checkout'
    return "$EXIT_PRECHECK_FAILED"
  }
  mkdir -p "$(dirname "$report")"
  # The diagnostic can confirm observations only. Publish the GO row after
  # the portable proof exists. Keep failed observations visible as they arrive.
  if ! EXPECTED_NVME_MODEL="${EXPECTED_NVME_MODEL:-CT1000T705SSD3}" \
      EXPECTED_NVME_COUNT="${EXPECTED_NVME_COUNT:-2}" bash "$REPO_ROOT/diagnostics/live-preflight.sh" |
      awk -F '\t' '$1 != "DECISION" || $2 != "GO" { print; fflush() }' | tee "$report"; then
    ui_error "Live checks are incomplete or failed; review $report"
    return "$EXIT_PRECHECK_FAILED"
  fi
  if ! proof="$(validation_write_live_proof "$report" "$identity")"; then
    printf 'DECISION\tA_VERIFIER\tObservations completed but no portable Live proof could be created\n' | tee -a "$report"
    ui_error "No portable proof is available; review the identity or write error above and retry"
    return "$EXIT_PRECHECK_FAILED"
  fi
  if ! printf 'DECISION\tGO\tPREINSTALL_ONLY: portable proof ready; installed system NOT_CERTIFIED\n' >> "$report"; then
    rm -f -- "$proof"
    ui_error "Cannot record the final Live decision in $report"
    return "$EXIT_PRECHECK_FAILED"
  fi
  printf 'DECISION\tGO\tPREINSTALL_ONLY: portable proof ready; installed system NOT_CERTIFIED\n'
  ui_check OK 'Live USB compatibility record' "$proof"
  printf '\nSave this JSON outside the Live HOME before rebooting. The session is temporary.\n'
  printf 'This records pre-installation observations only; installed services and Rocky remain to qualify.\n'
}

case "${1:-plan}" in
  plan)
    usage
    printf '\nCHECK\tREQUIREMENT\tEVIDENCE\n'
    live_check_catalog
    ;;
  run) live_run ;;
  status)
    ui_banner 'LIVE USB PRE-INSTALLATION' 'CURRENT SOURCE AND PHYSICAL IDENTITIES'
    printf 'live_decision=%s\nlive_usb=%s\n' "$(validation_live_decision)" "$(validation_gate_state 2)"
    ;;
  -h|--help) usage ;;
  *) usage >&2; exit "$EXIT_USAGE" ;;
esac
