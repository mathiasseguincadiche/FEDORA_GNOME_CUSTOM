#!/usr/bin/env bash
# Kernel lifecycle commands behind ./control.sh kernel: status reads; install-latest, prune,
# rollback and the fallback actions change the installed kernels or the GRUB default.
set -Eeuo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$REPO_ROOT/lib/install_lock.sh"
# `status` is read-only; every other action mutates the boot chain.
if [[ "${1:-status}" != status ]]; then install_lock_acquire || exit $?; fi
source "$REPO_ROOT/lib/bootstrap.sh"
engine_bootstrap
source "$REPO_ROOT/lib/kernel_lifecycle.sh"

case "${1:-status}" in
  status) kernel_lifecycle_status ;;
  # install-latest [TARGET]: TARGET is the exact release confirmed by the APPLY gate.
  install-latest) kernel_lifecycle_install_latest "${2:-}" ;;
  prune) kernel_lifecycle_prune_old ;;
  rollback) kernel_lifecycle_rollback ;;
  fallback) kernel_lifecycle_select_fallback ;;
  refresh-fallback)
    kernel_lifecycle_require_install_gate || exit $?
    kernel_lifecycle_ensure_dnf_retention || exit $?
    kernel_lifecycle_ensure_fedora_fallback refresh
    ;;
  *)
    echo 'Usage: kernel-lifecycle.sh [status|install-latest|prune|rollback|fallback|refresh-fallback]' >&2
    exit "$EXIT_USAGE"
    ;;
esac
