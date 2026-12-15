#!/usr/bin/env bash
# REPO_ROOT is intentionally injected by the repository entrypoints before this library is sourced.
# shellcheck disable=SC2153
# shellcheck source=lib/run_id.sh
source "$(dirname "${BASH_SOURCE[0]}")/run_id.sh"

logging_init() {
  # RUN_ID becomes a directory name below: validate it before building any path.
  run_id_resolve || return 1
  LOG_ROOT="$REPO_ROOT/logs"
  REPORT_ROOT="$REPO_ROOT/reports"
  STATE_ROOT="$REPO_ROOT/state"
  LOG_DIR="$LOG_ROOT/$RUN_ID"
  local directory
  for directory in "$LOG_ROOT" "$REPORT_ROOT" "$STATE_ROOT" "$STATE_ROOT/releases"; do
    [[ ! -L "$directory" ]] || return 1
    (umask 077; mkdir -p "$directory") || return 1
    chmod 0700 "$directory" || return 1
  done
  (umask 077; mkdir -p "$LOG_DIR") || return 1
  [[ ! -L "$LOG_DIR" ]] || { printf 'Refus : dossier de journaux symbolique.\n' >&2; return 1; }
  chmod 0700 "$LOG_DIR"
  MAIN_LOG="$LOG_DIR/main.log"
  MODULE_LOG="$LOG_DIR/modules.log"
  [[ ! -L "$MAIN_LOG" && ! -L "$MODULE_LOG" ]] || { printf 'Refus : fichier journal symbolique.\n' >&2; return 1; }
  (umask 077; : >> "$MAIN_LOG"; : >> "$MODULE_LOG")
  chmod 0600 "$MAIN_LOG" "$MODULE_LOG"
  export RUN_ID LOG_ROOT REPORT_ROOT STATE_ROOT LOG_DIR MAIN_LOG MODULE_LOG
}

_log() {
  local level="$1" scope="$2"; shift 2
  printf '%s [%s] [%s] %s\n' "$(date -u +%FT%TZ)" "$level" "$scope" "$*" | tee -a "$MAIN_LOG" >&2
}
log_info() { _log INFO "$@"; }
log_warn() { _log WARN "$@"; }
log_error() { _log ERROR "$@"; }
