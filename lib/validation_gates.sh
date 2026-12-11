#!/usr/bin/env bash
# Native Live USB observations followed by installed-system qualification.
# shellcheck disable=SC2153
source "$REPO_ROOT/lib/live_preflight_probe.sh"

validation_root() { printf '%s/validation\n' "$STATE_ROOT"; }
validation_outbox_dir() { printf '%s/outbox\n' "$(validation_root)"; }
validation_import_dir() { printf '%s/imported\n' "$(validation_root)"; }
validation_live_report_path() { printf '%s/live-preflight.tsv\n' "$(validation_root)"; }
validation_live_decision() {
  local report
  report="$(validation_live_report_path)"
  [[ -f "$report" ]] || { printf 'PENDING\n'; return; }
  awk -F '\t' '$1 == "DECISION" {decision = $2; count++}
    END {
      if (count == 1 && decision ~ /^(GO|NO-GO|A_VERIFIER)$/) print decision
      else print "INCOMPLETE"
    }' "$report"
}
validation_gate_proof_path() { [[ "$1" == 2 ]] || return 1; printf '%s/live-%s.json\n' "$(validation_outbox_dir)" "$(repo_commit)"; }
validation_imported_proof_path() { [[ "$1" == 2 ]] || return 1; printf '%s/live.json\n' "$(validation_import_dir)"; }
# Same OS identity (FEDORA_OS_RELEASE_FILE, ID=fedora) as the release selection.
validation_require_selected_fedora() { fedora_require_selected || return "$EXIT_PRECHECK_FAILED"; }
validation_runtime_is_live() { runtime_is_live; }
validation_require_installed_runtime() {
  if ! runtime_is_baremetal || validation_runtime_is_live; then
    ui_error 'This action requires installed Fedora on the physical PC; a Live session cannot certify installed services'
    return "$EXIT_SECURITY_BLOCK"
  fi
}
validation_require_live_runtime() {
  if ! runtime_is_baremetal || ! validation_runtime_is_live; then
    ui_error 'Live qualification requires a native Live USB session on the physical PC'
    return "$EXIT_SECURITY_BLOCK"
  fi
}
validation_source_is_clean() {
  local status
  status="$(git -C "$REPO_ROOT" status --porcelain)" || return 1
  [[ -z "$status" ]]
}
validation_require_clean_source() {
  validation_source_is_clean || { ui_error 'Use a clean Git checkout for portable Live evidence'; return "$EXIT_SECURITY_BLOCK"; }
}
validation_file_sha256() { [[ -r "$1" ]] || return 1; sha256sum -- "$1" | awk '{print $1}'; }
validation_hardware_fingerprint() {
  python3 "$REPO_ROOT/lib/live_validation.py" hardware \
    --nvme-model "${EXPECTED_NVME_MODEL:-CT1000T705SSD3}" --nvme-count "${EXPECTED_NVME_COUNT:-2}"
}
validation_write_live_proof() {
  local report="$1" path temporary hardware
  validation_require_live_runtime || return $?
  validation_require_clean_source || return $?
  hardware="$(validation_hardware_fingerprint)" || return "$EXIT_PRECHECK_FAILED"
  path="$(validation_gate_proof_path 2)"
  mkdir -p "$(dirname "$path")" || return "$EXIT_PRECHECK_FAILED"
  temporary="$(mktemp)" || return "$EXIT_PRECHECK_FAILED"
  if ! python3 "$REPO_ROOT/lib/live_validation.py" create --file "$report" --catalog "$(live_check_catalog)" \
      --commit "$(repo_commit)" --module-plan "$(module_plan_sha256)" --hardware "$hardware" --kernel "$(uname -r)" > "$temporary"; then
    rm -f "$temporary"; return "$EXIT_PRECHECK_FAILED"
  fi
  evidence_atomic_write "$path" 0600 < "$temporary" || { rm -f "$temporary"; return "$EXIT_PRECHECK_FAILED"; }
  rm -f "$temporary"
  printf '%s\n' "$path"
}
validation_verify_proof() {
  local file="$1" expected_gate="$2" hardware age
  local -a age_args=()
  if [[ "${3:-historical}" == fresh ]]; then
    age="${LIVE_PROOF_MAX_AGE_DAYS:-7}"
    [[ "$age" =~ ^[1-9][0-9]{0,2}$ ]] && (( age <= 365 )) || return 1
    age_args=(--max-age-days "$age")
  fi
  [[ "$expected_gate" == 2 && -s "$file" ]] || return 1
  validation_source_is_clean || return 1
  hardware="$(validation_hardware_fingerprint)" || return 1
  python3 "$REPO_ROOT/lib/live_validation.py" verify --file "$file" --catalog "$(live_check_catalog)" \
    --commit "$(repo_commit)" --module-plan "$(module_plan_sha256)" --hardware "$hardware" "${age_args[@]}"
}
# Compare a canonical sidecar against the staged bytes. Treat its filename as text.
validation_checked_digest() {
  local file="$1" sidecar="$2" name="$3" checksum recorded
  [[ -f "$file" && ! -L "$file" && -s "$file" &&
     -f "$sidecar" && ! -L "$sidecar" && -s "$sidecar" ]] || return 1
  checksum="$(validation_file_sha256 "$file")" || return 1
  [[ "$checksum" =~ ^[0-9a-f]{64}$ ]] || return 1
  recorded="$(cat -- "$sidecar")" || return 1
  [[ "$recorded" == "$checksum  $name" ]] || return 1
  printf '%s\n' "$checksum"
}
validation_require_imported_gate() {
  local file
  file="$(validation_imported_proof_path "$1")" || return 1
  validation_checked_digest "$file" "$file.sha256" "$(basename -- "$file")" >/dev/null || return 1
  validation_verify_proof "$file" 2 "${2:-historical}"
}
validation_import_proof() (
  local source="$1" destination checksum
  [[ -f "$source" && ! -L "$source" && -s "$source" ]] || {
    ui_error "Live proof missing or not a regular file: $source"
    return "$EXIT_PRECHECK_FAILED"
  }
  destination="$(validation_imported_proof_path 2)"
  mkdir -p "$(dirname "$destination")" || return "$EXIT_PRECHECK_FAILED"
  staged="$(mktemp "$(dirname "$destination")/.live-import.XXXXXXXX")" || return "$EXIT_PRECHECK_FAILED"
  trap 'rm -f -- "$staged"' EXIT
  cat -- "$source" > "$staged" || return "$EXIT_PRECHECK_FAILED"
  checksum="$(validation_checked_digest "$staged" "$source.sha256" "$(basename -- "$source")")" || {
    ui_error 'Live transfer checksum is missing or does not match the JSON; copy both original files again'
    return "$EXIT_SECURITY_BLOCK"
  }
  validation_verify_proof "$staged" 2 fresh || {
    ui_error 'Live proof is incomplete, stale or belongs to another source/hardware'
    return "$EXIT_SECURITY_BLOCK"
  }
  # Only validated input can supersede an existing import. The local checksum
  # is the completion marker and is published after the exact staged bytes.
  rm -f -- "$destination.sha256" || return "$EXIT_PRECHECK_FAILED"
  evidence_atomic_write "$destination" 0600 < "$staged" || return "$EXIT_PRECHECK_FAILED"
  printf '%s  %s\n' "$checksum" "$(basename -- "$destination")" |
    evidence_atomic_write "$destination.sha256" 0600 || return "$EXIT_PRECHECK_FAILED"
  if ! validation_require_imported_gate 2; then
    rm -f -- "$destination.sha256" || return "$EXIT_PRECHECK_FAILED"
    return "$EXIT_SECURITY_BLOCK"
  fi
  printf '%s\n' "$destination"
)
# Kept as a common internal predicate: Live observations -> installed qualification.
validation_require_chain() { validation_require_imported_gate 2; }

validation_suspend_evidence_valid() {
  local file="$1" field expected
  [[ -s "$file" ]] || return 1
  for field in fingerprint effective_config_sha256 live_proof_sha256 display_edid_sha256 driver_contract; do
    case "$field" in
      fingerprint) expected="$(workstation_runtime_fingerprint)" ;;
      effective_config_sha256) expected="$(effective_config_sha256)" ;;
      live_proof_sha256) expected="$(validation_file_sha256 "$(validation_imported_proof_path 2)")" || return 1 ;;
      display_edid_sha256) expected="$(hardware_b580_expected_edid_sha256)" || return 1 ;;
      driver_contract) expected=PASS ;;
    esac
    grep -Fxq "$field=$expected" "$file" || return 1
  done
  [[ "$(evidence_marker_value "$file" cycle_id)" =~ ^[0-9a-f]{64}$ ]]
}

validation_current_live_proof() {
  local file
  [[ "$(validation_live_decision)" == GO ]] || return 1
  file="$(validation_gate_proof_path 2)" || return 1
  validation_verify_proof "$file" 2 fresh || return 1
  printf '%s\n' "$file"
}

validation_export_proof() (
  local gate="$1" destination_dir="$2" source report='' bundle destination checksum
  case "$gate" in 2) ;; *) return "$EXIT_USAGE" ;; esac
  if validation_runtime_is_live; then
    source="$(validation_current_live_proof)" || return "$EXIT_PRECHECK_FAILED"
    report="$(validation_live_report_path)"
  else
    source="$(validation_imported_proof_path "$gate")"
    validation_require_imported_gate "$gate" || return "$EXIT_PRECHECK_FAILED"
  fi
  checksum="$(validation_file_sha256 "$source")" || return "$EXIT_PRECHECK_FAILED"
  [[ "$checksum" =~ ^[0-9a-f]{64}$ ]] || return "$EXIT_PRECHECK_FAILED"
  mkdir -p -- "$destination_dir" || return "$EXIT_PRECHECK_FAILED"
  bundle="$(mktemp -d -- "$destination_dir/live-$(repo_commit)-XXXXXXXX")" || return "$EXIT_PRECHECK_FAILED"
  destination="$bundle/$(basename -- "$source")"
  umask 077
  cp -- "$source" "$destination" || return "$EXIT_PRECHECK_FAILED"
  if [[ -n "$report" ]]; then
    cp -- "$report" "$bundle/live-preflight.tsv" || return "$EXIT_PRECHECK_FAILED"
  fi
  # Respect mount permissions on FAT/exFAT. Publish the completion sidecar
  # only after the JSON and its corresponding Live report have been copied.
  [[ "$(validation_file_sha256 "$destination")" == "$checksum" ]] || return "$EXIT_PRECHECK_FAILED"
  printf '%s  %s\n' "$checksum" "$(basename -- "$destination")" > "$bundle/.sha256.tmp" || return "$EXIT_PRECHECK_FAILED"
  mv -T -- "$bundle/.sha256.tmp" "$destination.sha256" || return "$EXIT_PRECHECK_FAILED"
  printf '%s\n' "$destination"
)

validation_gate_state() {
  local gate="$1"
  if validation_require_imported_gate "$gate" ||
     { [[ "$gate" == 2 ]] && validation_runtime_is_live && validation_current_live_proof >/dev/null; }; then
    printf 'PASS\n'
  else
    printf 'PENDING\n'
  fi
}

# Read-only certificate identity check shared by the dashboard and doctor.
# This checks recorded evidence; certify is responsible for live exercises.
validation_final_certificate_valid() {
  local cert="$STATE_ROOT/final/certified.ok" contract
  runtime_is_baremetal && ! validation_runtime_is_live || return 1
  validation_require_chain || return 1
  [[ -s "$cert" ]] || return 1
  for contract in verdict validation_chain driver_contract application_runtime_contract backup_runtime_contract physical_runtime_contract performance_contract gaming_contract; do
    grep -Fxq "$contract=PASS" "$cert" || return 1
  done
  grep -Fxq 'gaming_profile=true' "$cert" || return 1
  grep -Fxq "fingerprint=$(workstation_runtime_fingerprint)" "$cert" || return 1
  grep -Fxq "hardware_fingerprint=$(baseline_fingerprint)" "$cert" || return 1
  grep -Fxq "effective_config_sha256=$(effective_config_sha256)" "$cert" || return 1
  grep -Fxq "module_plan_sha256=$(module_plan_sha256)" "$cert" || return 1
  grep -Fxq "live_proof_sha256=$(validation_file_sha256 "$(validation_imported_proof_path 2)")" "$cert" || return 1
  if is_true "${ENABLE_KVM:-true}"; then
    for contract in kvm_domain_contract kvm_runtime_contract; do
      grep -Fxq "$contract=PASS" "$cert" || return 1
    done
  fi
}

validation_final_certificate_state() {
  if [[ ! -s "$STATE_ROOT/final/certified.ok" ]]; then
    printf 'PENDING\n'
  elif validation_final_certificate_valid; then
    printf 'VALID\n'
  else
    printf 'STALE\n'
  fi
}

validation_final_runtime_valid() {
  validation_require_installed_runtime || return 1
  "$REPO_ROOT/diagnostics/driver-doctor" --quiet || return 1
  "$REPO_ROOT/diagnostics/application-runtime-doctor" --quiet || return 1
  "$REPO_ROOT/diagnostics/backup-doctor" --certify-status --quiet || return 1
  "$REPO_ROOT/diagnostics/physical-runtime-doctor" --quiet status || return 1
  "$REPO_ROOT/diagnostics/performance-doctor" --quiet --certify || return 1
  is_true "${GAMING_ENABLE:-false}" || return 1
  "$REPO_ROOT/diagnostics/gaming-doctor" --quiet || return 1
  if is_true "${ENABLE_KVM:-true}"; then
    "$REPO_ROOT/diagnostics/kvm-domain-doctor" --quiet --require-guests || return 1
  fi
}

validation_pipeline_status() {
  printf 'runtime=%s\nproject_commit=%s\nlive_usb=%s\n' \
    "$(runtime_environment)" "$(repo_commit)" "$(validation_gate_state 2)"
  printf 'gate3_certificate=%s\ngate3_runtime=NOT_CHECKED\n' "$(validation_final_certificate_state)"
}
