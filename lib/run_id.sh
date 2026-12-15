#!/usr/bin/env bash
# RUN_ID names directories and files: logs/<RUN_ID>/, reports/run-<RUN_ID>.*,
# state/preapply-staging/<RUN_ID> (removed with rm -rf) and the APPLY incident history.
# One rule for every user: 1 to 64 characters, letters, digits, '_', '.', '-', starting
# with a letter or digit, and never "..". Validate BEFORE building any path from it.
RUN_ID_PATTERN='^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$'

run_id_is_valid() {
  [[ "$1" =~ $RUN_ID_PATTERN && "$1" != *..* ]]
}

# Default identifier: UTC timestamp with nanoseconds, then the process id.
run_id_generate() {
  printf '%s-%s\n' "$(date -u +%Y%m%dT%H%M%S%NZ)" "$$"
}

# run_id_resolve: an unset RUN_ID gets the generated default; a RUN_ID that is set,
# even to the empty string, must be valid.
run_id_resolve() {
  if [[ -z "${RUN_ID+set}" ]]; then
    RUN_ID="$(run_id_generate)"
  fi
  if ! run_id_is_valid "$RUN_ID"; then
    printf 'Refus : RUN_ID invalide (%q). Attendu : 1 à 64 caractères parmi A-Z a-z 0-9 _ . -, commençant par une lettre ou un chiffre, sans "..".\n' "$RUN_ID" >&2
    return 1
  fi
}
