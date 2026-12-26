#!/usr/bin/env bash
# Operator entrypoint (Workstation Control Center): routes ./control.sh DOMAIN ACTION to
# the engines (install.sh, scripts/, diagnostics/, lib/control_center.sh). It holds no
# business logic and removes no safeguard. Reference: docs/CONTROL_CENTER.md.
set -Eeuo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$REPO_ROOT/lib/bootstrap.sh"
engine_bootstrap

# Kernel lifecycle commands are routed directly to the rolling N/N-1 engine.
# Complete system updates install latest-stable automatically; these commands
# provide status, explicit maintenance and rollback surfaces.
if [[ "${1:-}" == kernel ]]; then
  case "${2:-}" in
    probe-latest)
      [[ $# == 2 ]] || exit "$EXIT_USAGE"
      fedora_require_selected || exit "$EXIT_PRECHECK_FAILED"
      source "$REPO_ROOT/lib/kernel_lifecycle.sh"
      kernel_lifecycle_probe_latest_stable
      exit $?
      ;;
    install-latest|prune|rollback|fallback|refresh-fallback)
      exec bash "$REPO_ROOT/scripts/kernel/kernel-lifecycle.sh" "$2"
      ;;
    rollback-fedora)
      exec bash "$REPO_ROOT/scripts/kernel/rollback-to-fedora.sh"
      ;;
  esac
fi

# Advanced update lifecycle actions stay in the dedicated DNF5 offline engine.
# Routine check/all/dnf/flatpak/firmware actions continue through the Control Center.
if [[ "${1:-}" == update ]]; then
  case "${2:-}" in
    reboot)
      exec bash "$REPO_ROOT/scripts/maintenance/update-system.sh" --offline-reboot
      ;;
    finalize)
      exec bash "$REPO_ROOT/scripts/maintenance/update-system.sh" --finalize
      ;;
    status)
      exec bash "$REPO_ROOT/scripts/maintenance/update-system.sh" --offline-status
      ;;
    log)
      exec bash "$REPO_ROOT/scripts/maintenance/update-system.sh" --offline-log
      ;;
  esac
fi

# Local cache of the qualified Fedora RPM builds of the GNOME extensions
# (profiles/fedora45/gnome-rpms.json): fetching is explicit and separate from the
# dry-run, which only verifies the cache, read-only and without network.
if [[ "${1:-}" == artifacts ]]; then
  case "${2:-}" in
    # One preparation path for every qualified GNOME artifact: the two extension
    # RPMs, then the four extension archives. Both run; the first failure is returned.
    fetch|check)
      [[ $# == 2 ]] || exit "$EXIT_USAGE"
      artifacts_flag=--fetch
      if [[ "$2" == check ]]; then artifacts_flag=--cache-check; fi
      artifacts_rc=0
      bash "$REPO_ROOT/scripts/gnome/install-fedora45-rpm-extensions.sh" "$artifacts_flag" || artifacts_rc=$?
      archives_rc=0
      bash "$REPO_ROOT/scripts/gnome/install-pinned-extension.sh" "$artifacts_flag" || archives_rc=$?
      (( artifacts_rc )) || artifacts_rc="$archives_rc"
      exit "$artifacts_rc"
      ;;
    *)
      echo 'Usage: ./control.sh artifacts fetch|check' >&2
      exit "$EXIT_USAGE"
      ;;
  esac
fi

# The canonical Gaming and persistent-data pillars have dedicated read-only
# diagnostic routes without duplicating their business logic in the facade.
if [[ "${1:-}" == doctor ]]; then
  case "${2:-}" in
    data)
      exec "$REPO_ROOT/diagnostics/data-storage-doctor"
      ;;
    gaming)
      exec "$REPO_ROOT/diagnostics/gaming-doctor"
      ;;
    ntfs)
      exec "$REPO_ROOT/diagnostics/ntfs-doctor"
      ;;
    polish)
      exec "$REPO_ROOT/diagnostics/polish-doctor"
      ;;
    remote)
      exec "$REPO_ROOT/diagnostics/remote-doctor"
      ;;
  esac
fi

# Optional remote-access profile (Tailscale + SSH + Wake-on-LAN, Sunshine opt-in): read-only routes.
if [[ "${1:-}" == remote ]]; then
  case "${2:-status}" in
    status|doctor)
      exec "$REPO_ROOT/diagnostics/remote-doctor"
      ;;
    info)
      exec "$REPO_ROOT/diagnostics/remote-doctor" --info
      ;;
    *)
      echo 'Usage: ./control.sh remote [status|doctor|info]' >&2
      exit 2
      ;;
  esac
fi

# Workstation performance controls are explicit. Read-only probes remain
# available everywhere; mutations and bounded smoke tests enforce bare-metal
# guards inside their dedicated engines.
if [[ "${1:-}" == perf ]]; then
  case "${2:-status}" in
    status)
      exec "$REPO_ROOT/diagnostics/performance-doctor"
      ;;
    balanced|performance|powersave)
      exec bash "$REPO_ROOT/scripts/performance/profile.sh" "$2"
      ;;
    sched-status)
      exec "$REPO_ROOT/diagnostics/sched-ext-doctor"
      ;;
    sched-smoke)
      exec "$REPO_ROOT/diagnostics/sched-ext-doctor" --smoke
      ;;
    zram)
      exec "$REPO_ROOT/diagnostics/zram-doctor"
      ;;
    nvme)
      exec "$REPO_ROOT/diagnostics/nvme-scheduler-doctor"
      ;;
    nvme-benchmark)
      exec bash "$REPO_ROOT/scripts/performance/nvme-scheduler-benchmark.sh"
      ;;
    frametime)
      [[ -n "${3:-}" ]] || { echo 'Usage: ./control.sh perf frametime MANGOHUD.csv' >&2; exit "$EXIT_USAGE"; }
      exec "$REPO_ROOT/diagnostics/frametime-doctor" "$3"
      ;;
    game)
      shift 2
      (($# > 0)) || { echo 'Usage: ./control.sh perf game COMMAND [ARG ...]' >&2; exit "$EXIT_USAGE"; }
      exec bash "$REPO_ROOT/scripts/performance/game-performance.sh" "$@"
      ;;
    *)
      echo 'Usage: ./control.sh perf status|balanced|performance|powersave|sched-status|sched-smoke|zram|nvme|nvme-benchmark|frametime FILE|game COMMAND...' >&2
      exit "$EXIT_USAGE"
      ;;
  esac
fi

# VM creation is explicit and parameterized. Route the remaining CLI arguments
# directly to the hardened creation engines so documented media/hash options are
# actually usable through the public Control Center entrypoint.
if [[ "${1:-}" == kvm ]]; then
  case "${2:-}" in
    create-rocky)
      shift 2
      exec bash "$REPO_ROOT/scripts/kvm/create_rocky_devops_vm.sh" "$@"
      ;;
  esac
fi

# Transient logs/reports have an explicit retention policy. Golden state and
# release evidence are excluded by the maintenance engine itself.
if [[ "${1:-}" == logs ]]; then
  case "${2:-}" in
    retention)
      exec bash "$REPO_ROOT/scripts/maintenance/prune-project-artifacts.sh" --check
      ;;
    prune)
      exec bash "$REPO_ROOT/scripts/maintenance/prune-project-artifacts.sh" --apply
      ;;
  esac
fi

# Long-term payload sealing is opt-in and requires an already certified Golden
# release plus an off-repository destination and operator-supplied payloads.
if [[ "${1:-}" == cert && "${2:-}" == archive ]]; then
  [[ -n "${3:-}" && -n "${4:-}" ]] || {
    echo 'Usage: ./control.sh cert archive DESTINATION PAYLOAD [PAYLOAD ...]' >&2
    exit "$EXIT_USAGE"
  }
  exec bash "$REPO_ROOT/scripts/release/seal-golden-archive.sh" "${@:3}"
fi

# Native Live observations are separate from installed-system qualification.
if [[ "${1:-}" == validate ]]; then
  case "${2:-status}" in
    status) exec bash "$REPO_ROOT/scripts/validation/status.sh" ;;
    live) exec bash "$REPO_ROOT/scripts/validation/live-usb.sh" "${3:-plan}" ;;
    import)
      [[ -n "${3:-}" ]] || { echo 'Usage: ./control.sh validate import LIVE_PROOF.json' >&2; exit "$EXIT_USAGE"; }
      exec bash "$REPO_ROOT/scripts/validation/import-proof.sh" "$3"
      ;;
    export)
      [[ "${3:-}" == live && -n "${4:-}" ]] || { echo 'Usage: ./control.sh validate export live DESTINATION_DIR' >&2; exit "$EXIT_USAGE"; }
      exec bash "$REPO_ROOT/scripts/validation/export-proof.sh" 2 "$4"
      ;;
    gate3) exec bash "$REPO_ROOT/scripts/validation/gate3-baremetal.sh" "${3:-status}" ;;
    help|-h|--help)
      cat <<'EOF'
Native Fedora validation:
  ./control.sh validate live [plan|run|status]
  ./control.sh validate export live DESTINATION_DIR
  ./control.sh validate import LIVE_PROOF.json
  ./control.sh validate status
  ./control.sh validate gate3 [status|record-suspend|certify]
  ./control.sh validate gate3 [gpu-soak|network-lan|network-wifi|audio-cert|display-cert|physical-status]
EOF
      exit 0 ;;
    *) echo 'Unknown validation command. Use: ./control.sh validate help' >&2; exit "$EXIT_USAGE" ;;
  esac
fi

# shellcheck source=lib/validation_gates.sh
source "$REPO_ROOT/lib/validation_gates.sh"
# shellcheck source=lib/control_center.sh
source "$REPO_ROOT/lib/control_center.sh"
# shellcheck source=lib/control_center_kernel_rolling.sh
source "$REPO_ROOT/lib/control_center_kernel_rolling.sh"
# shellcheck source=lib/control_center_presentation.sh
source "$REPO_ROOT/lib/control_center_presentation.sh"
control_center_main "$@"
