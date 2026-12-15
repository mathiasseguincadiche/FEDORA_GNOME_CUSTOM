#!/usr/bin/env bash
# REPO_ROOT is intentionally assigned by each public entrypoint before this library is sourced.
# shellcheck disable=SC2153

engine_load_libraries() {
  export LC_ALL=C
  source "$REPO_ROOT/lib/constants.sh"
  source "$REPO_ROOT/lib/common.sh"
  source "$REPO_ROOT/lib/logging.sh"
  source "$REPO_ROOT/lib/ui.sh"
  source "$REPO_ROOT/lib/config.sh"
  source "$REPO_ROOT/lib/fedora_release.sh"
  source "$REPO_ROOT/lib/mutations.sh"
  source "$REPO_ROOT/lib/module_catalog.sh"
  source "$REPO_ROOT/lib/orchestrator.sh"
  source "$REPO_ROOT/lib/hardware_platform.sh"
  source "$REPO_ROOT/lib/driver_contract.sh"
  source "$REPO_ROOT/lib/kvm_contract.sh"
  source "$REPO_ROOT/lib/application_runtime.sh"
  source "$REPO_ROOT/lib/baseline.sh"
  source "$REPO_ROOT/lib/evidence.sh"
  source "$REPO_ROOT/lib/hardware_profile.sh"
  source "$REPO_ROOT/lib/storage_health.sh"
  source "$REPO_ROOT/lib/persistent_data.sh"
  source "$REPO_ROOT/lib/backup_runtime.sh"
  source "$REPO_ROOT/lib/physical_certification.sh"
  source "$REPO_ROOT/lib/peripheral_identity.sh"
  source "$REPO_ROOT/lib/validation_gates.sh"
  source "$REPO_ROOT/lib/apply_gate.sh"
}

engine_bootstrap() {
  engine_load_libraries
  logging_init || return 1
  config_load
  RUNTIME_ENVIRONMENT="$(runtime_environment_detect)"
  export RUNTIME_ENVIRONMENT
}
