#!/usr/bin/env bash
# Real Live proof serialization/import/export on disposable files and real Git
# repositories (the Live contract is computed from HEAD). Runtime, cleanliness
# and hardware callbacks are fixtures; no host hardware is inspected.
# The fixture subshell confines the variables it changes (SC2030 is intended).
# shellcheck disable=SC2030,SC2034,SC2329
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fixture_root="$(mktemp -d)"
trap 'rm -rf -- "$fixture_root"' EXIT
fail() { echo "Live proof behavior: FAIL: $*" >&2; exit 1; }
git_fixture() { git -C "$1" -c user.name=Fixture -c user.email=fixture@example.invalid "${@:2}"; }
commit_fixture() { git_fixture "$1" add -A && git_fixture "$1" commit -qm "$2"; }
mkdir -p "$fixture_root/repo/lib" "$fixture_root/repo/manifests"
cp "$ROOT/lib/live_validation.py" "$ROOT/lib/live_preflight_probe.sh" "$ROOT/lib/live_contract.exclude" \
  "$fixture_root/repo/lib/"
printf 'fixture.preflight|SYSTEM||modules/preflight.sh\n' > "$fixture_root/repo/manifests/module-plan.conf"
cp "$fixture_root/repo/manifests/module-plan.conf" "$fixture_root/original-plan"
git init -q "$fixture_root/repo"
commit_fixture "$fixture_root/repo" 'Live proof fixture'

(
  REPO_ROOT="$fixture_root/repo"
  STATE_ROOT="$fixture_root/live-state"
  RUNTIME_ENVIRONMENT=baremetal
  FIXTURE_LIVE=true
  FIXTURE_CLEAN=true
  FIXTURE_COMMIT=1111111111111111111111111111111111111111
  FIXTURE_HARDWARE=3333333333333333333333333333333333333333333333333333333333333333
  FIXTURE_KERNEL='7.1.8-live.fc45.x86_64'
  FIXTURE_FAIL_WRITE=''
  FIXTURE_FAIL_HASH=''
  FIXTURE_CAT_FAIL=false
  FIXTURE_EXPORT_FAILURE=''
  source "$ROOT/lib/constants.sh"
  source "$ROOT/lib/evidence.sh"
  source "$ROOT/lib/validation_gates.sh"
  source "$ROOT/lib/apply_gate.sh"

  repo_commit() { printf '%s\n' "$FIXTURE_COMMIT"; }
  runtime_environment() { printf '%s\n' "$RUNTIME_ENVIRONMENT"; }
  runtime_is_baremetal() { [[ "$RUNTIME_ENVIRONMENT" == baremetal ]]; }
  # Override after source: these tests never infer a Live boot from the host.
  validation_runtime_is_live() { [[ "$FIXTURE_LIVE" == true ]]; }
  validation_hardware_fingerprint() { printf '%s\n' "$FIXTURE_HARDWARE"; }
  validation_source_is_clean() { [[ "$FIXTURE_CLEAN" == true ]]; }
  ui_error() { printf 'ERROR: %s\n' "$*" >&2; }
  uname() { [[ "$*" == -r ]] || return 98; printf '%s\n' "$FIXTURE_KERNEL"; }
  # shellcheck disable=SC2120
  # Invoked indirectly by evidence_atomic_write; ShellCheck 0.9 uses SC2317.
  # shellcheck disable=SC2317
  cat() {
    if [[ "$FIXTURE_CAT_FAIL" == true ]]; then
      printf 'truncated fixture stream'
      return 37
    fi
    command cat "$@"
  }
  cp() {
    local target="${*: -1}"
    case "$FIXTURE_EXPORT_FAILURE" in
      json) [[ "$target" != *.json ]] || return 37 ;;
      report) [[ "$target" != */live-preflight.tsv ]] || return 37 ;;
      checksum) [[ "$target" != *.json ]] || mkdir -- "$target.sha256" || return 37 ;;
    esac
    command cp "$@"
  }
  # Keep the actual atomic writer for normal paths and inject a precise failure
  # for the selected artifact. This also works when the runner itself is root.
  eval "$(declare -f evidence_atomic_write | sed '1s/evidence_atomic_write/fixture_atomic_write/')"
  evidence_atomic_write() {
    [[ "$1" != "$FIXTURE_FAIL_WRITE" ]] || return 37
    fixture_atomic_write "$@"
  }
  eval "$(declare -f validation_file_sha256 | sed '1s/validation_file_sha256/fixture_file_sha256/')"
  validation_file_sha256() {
    [[ "$1" != "$FIXTURE_FAIL_HASH" && "$1" != "$fixture_root/export-hash-failure/"* ]] || return 37
    fixture_file_sha256 "$@"
  }
  assert_fails() {
    local label="$1" output
    shift
    if output="$("$@" 2> "$fixture_root/rejected.log")"; then
      fail "$label was incorrectly reported successful"
    fi
    [[ -z "$output" ]] || fail "$label returned a successful artifact path on failure: $output"
  }
  check_sidecar() {
    local artifact="$1"
    [[ -s "$artifact" && -s "$artifact.sha256" ]] || fail 'artifact or checksum is missing'
    (cd "$(dirname "$artifact")" && sha256sum --check --status "$(basename "$artifact").sha256") \
      || fail "incorrect transport checksum: $artifact"
  }

  report="$fixture_root/live.tsv"
  {
    printf 'SCHEMA\tfgc-live-preflight\t2\nSTATUS\tCHECK\tDETAIL\n'
    while IFS=$'\t' read -r identifier requirement evidence; do
      if [[ "$requirement" == required ]]; then status=PASS; else status=NOT_TESTED; fi
      printf '%s\t%s\trequirement=%s evidence=%s; captured fixture\n' "$status" "$identifier" "$requirement" "$evidence"
    done < <(live_check_catalog)
    printf 'SUMMARY\tFAIL=0\trequired NOT_TESTED=0\n'
    printf 'DECISION\tGO\tpreinstallation only; installed system NOT_CERTIFIED\n'
  } > "$report"

  mkdir -p "$(validation_root)"
  cp "$report" "$(validation_live_report_path)"
  validation_require_live_runtime || fail 'native Live runtime was rejected'
  assert_fails 'Live runtime certifying installed services' validation_require_installed_runtime
  identity="$(validation_live_identity)" || fail 'Live contract of the real Git fixture unavailable'
  # The observations must leave the checkout and its parameters unchanged.
  assert_fails 'proof without the identity captured before the observations' validation_write_live_proof "$report"
  assert_fails 'identity changed during the observations' validation_write_live_proof "$report" \
    "${identity/live_parameters_sha256=/live_parameters_sha256=0}"
  [[ ! -e "$(validation_gate_proof_path 2)" ]] || fail 'a changed identity produced a proof'
  proof="$(validation_write_live_proof "$report" "$identity")" || fail 'Live proof creation failed'
  [[ -s "$proof" && "$(stat -c '%a' "$proof")" == 600 ]] || fail 'proof file or mode is wrong'
  validation_verify_proof "$proof" 2 || fail 'fresh Live proof rejected'
  assert_fails 'obsolete gate 1 verification' validation_verify_proof "$proof" 1
  python3 -B - "$proof" <<'PY_VALIDATE'
import json
import sys
proof=json.load(open(sys.argv[1]))
assert proof['schema']==3 and proof['gate']==2 and proof['environment']=='live-usb'
assert proof['project_commit']=='1'*40
assert all(len(proof[key])==64 for key in ('live_contract_sha256', 'live_parameters_sha256'))
assert proof['hardware_certification']=='PREINSTALL_ONLY'
assert proof['live_kernel']=='7.1.8-live.fc45.x86_64'
assert len(proof['checks'])==16
assert any(row['status']=='NOT_TESTED' for row in proof['checks'])
assert all(row['status']!='FAIL' for row in proof['checks'])
PY_VALIDATE
  [[ ! -e "$STATE_ROOT/final/certified.ok" ]] || fail 'Live proof creation issued a final certificate'
  if validation_final_certificate_valid; then fail 'Live observations became Golden PASS'; fi
  pipeline="$(validation_pipeline_status)"
  grep -Fxq 'live_usb=PASS' <<< "$pipeline" || fail 'Live proof state was lost'
  grep -Fxq 'gate3_certificate=PENDING' <<< "$pipeline" || fail 'Live status claims installed certification'

  exported="$(validation_export_proof 2 "$fixture_root/external-support")" || fail 'Live export failed'
  cmp -s "$proof" "$exported" || fail 'export changed the proof bytes'
  check_sidecar "$exported"
  cmp -s "$report" "$(dirname "$exported")/live-preflight.tsv" || fail 'exported report differs'
  repeated="$(validation_export_proof 2 "$fixture_root/external-support")" || fail 'second export failed'
  [[ "$exported" != "$repeated" ]] || fail 'second export overwrote an earlier bundle'
  FIXTURE_EXPORT_FAILURE=report
  assert_fails 'report copy interrupted' validation_export_proof 2 "$fixture_root/export-report-failure"
  FIXTURE_EXPORT_FAILURE=''
  [[ -z "$(find "$fixture_root/export-report-failure" -name '*.sha256' -print)" ]] ||
    fail 'incomplete export has a completion checksum'
  printf 'DECISION\tNO-GO\tfailed subsequent attempt\n' > "$(validation_live_report_path)"
  assert_fails 'latest attempt failed' validation_export_proof 2 "$fixture_root/external-support"
  check_sidecar "$exported"
  assert_fails 'obsolete gate 1 export' validation_export_proof 1 "$fixture_root/obsolete-export"

  # Same source and physical identities after installation, with a different
  # root filesystem and kernel. Neither is part of the portable Live identity.
  STATE_ROOT="$fixture_root/installed-state"
  FIXTURE_LIVE=false
  FIXTURE_KERNEL='7.3.2-vanilla.fc45.x86_64'
  validation_require_installed_runtime || fail 'installed physical runtime was rejected'
  assert_fails 'installed runtime posing as Live' validation_require_live_runtime
  imported="$(validation_import_proof "$exported")" || fail 'installed import rejected a different running kernel'
  cmp -s "$exported" "$imported" || fail 'import changed the proof bytes'
  check_sidecar "$imported"
  validation_require_imported_gate 2 || fail 'current imported Live proof rejected'
  validation_require_chain || fail 'installed qualification did not find its matching Live proof'
  apply_gate_require_live_proof || fail 'real APPLY prerequisite refused valid imported proof'
  cp "$imported.sha256" "$fixture_root/valid-sidecar"
  mkdir -p "$fixture_root/interrupted-transfer"
  transfer="$fixture_root/interrupted-transfer/$(basename -- "$exported")"
  cp "$exported" "$transfer"
  assert_fails 'input checksum missing' validation_import_proof "$transfer"
  cp "$exported.sha256" "$transfer.sha256"
  printf '\n' >> "$transfer"
  assert_fails 'input bytes changed with unchanged semantics' validation_import_proof "$transfer"
  printf '{' > "$transfer"
  assert_fails 'interrupted input JSON' validation_import_proof "$transfer"
  cmp -s "$imported" "$exported" || fail 'invalid transport replaced the previously imported JSON'
  cmp -s "$imported.sha256" "$fixture_root/valid-sidecar" || fail 'invalid transport replaced the previously imported checksum'
  apply_gate_require_live_proof || fail 'invalid transport revoked the previous valid import'
  rm -f "$imported.sha256"
  assert_fails 'missing imported checksum' validation_require_imported_gate 2
  assert_fails 'APPLY with missing Gate 2 checksum' apply_gate_require_live_proof
  [[ "$(validation_gate_state 2)" == PENDING ]] || fail 'missing checksum displayed PASS'
  printf '%s  %s\n' "$(printf '%064d' 0)" live.json > "$imported.sha256"
  assert_fails 'incorrect imported checksum' apply_gate_require_live_proof
  cp "$fixture_root/valid-sidecar" "$imported.sha256"
  cp "$imported" "$fixture_root/valid-import"
  printf '\n' >> "$imported"
  assert_fails 'modified imported JSON even with same semantic content' apply_gate_require_live_proof
  cp "$fixture_root/valid-import" "$imported"
  apply_gate_require_live_proof || fail 'restored exact proof refused'
  assert_fails 'obsolete gate 1 import requirement' validation_require_imported_gate 1
  second_export="$(validation_export_proof 2 "$fixture_root/re-export")" || fail 'export did not fall back to the imported Live proof'
  cmp -s "$imported" "$second_export" || fail 're-export changed the proof bytes'
  check_sidecar "$second_export"
  assert_fails 'installed runtime creating Live proof' validation_write_live_proof "$report" "$identity"

  # The commit is only recorded. Another commit with the same Live contract keeps
  # the proof; a committed change of any included file invalidates it.
  FIXTURE_COMMIT=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
  validation_verify_proof "$imported" 2 || fail 'another commit with the same Live contract was refused'
  FIXTURE_COMMIT=1111111111111111111111111111111111111111
  mkdir -p "$REPO_ROOT/docs" "$REPO_ROOT/tests"
  printf 'guide\n' > "$REPO_ROOT/docs/guide.txt"
  printf 'true\n' > "$REPO_ROOT/tests/test_fixture.sh"
  commit_fixture "$REPO_ROOT" 'documentation and tests only'
  validation_verify_proof "$imported" 2 || fail 'an excluded-only commit invalidated the Live proof'
  apply_gate_require_live_proof || fail 'APPLY refused an excluded-only commit'
  printf '# changed\n' >> "$REPO_ROOT/lib/live_preflight_probe.sh"
  commit_fixture "$REPO_ROOT" 'Live code change'
  assert_fails 'changed Live contract' validation_verify_proof "$imported" 2
  assert_fails 'APPLY with a changed Live contract' apply_gate_require_live_proof
  git_fixture "$REPO_ROOT" reset -q --hard HEAD~1
  validation_verify_proof "$imported" 2 || fail 'restoring the Live contract did not restore validity'
  # Effective Live parameters (config/local.conf included on the host) are bound.
  EXPECTED_NVME_MODEL=CT2000T705SSD3
  assert_fails 'different effective Live parameter' validation_verify_proof "$imported" 2
  assert_fails 'APPLY with a different Live parameter' apply_gate_require_live_proof
  unset EXPECTED_NVME_MODEL
  validation_verify_proof "$imported" 2 || fail 'restoring the Live parameters did not restore validity'
  # Test and repository overrides never verify Live evidence.
  for override in DRM_SYSFS_ROOT FEDORA_OS_RELEASE_FILE HARDWARE_SYSFS_ROOT GIT_DIR GIT_WORK_TREE \
      GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR; do
    declare "$override=$fixture_root/override"
    assert_fails "verification with $override" validation_verify_proof "$imported" 2
    assert_fails "APPLY with $override" apply_gate_require_live_proof
    unset "$override"
  done
  # The environment may shorten the APPLY freshness window, never extend it.
  for age in 8 30 365 0 07 -1 x 9999999999999999999999; do
    LIVE_PROOF_MAX_AGE_DAYS="$age"
    assert_fails "APPLY with LIVE_PROOF_MAX_AGE_DAYS=$age" apply_gate_require_live_proof
  done
  # An empty value is the default (7 days), like an unset one.
  for age in 1 7 ''; do
    LIVE_PROOF_MAX_AGE_DAYS="$age"
    apply_gate_require_live_proof || fail "a fresh proof was refused with LIVE_PROOF_MAX_AGE_DAYS=$age"
  done
  unset LIVE_PROOF_MAX_AGE_DAYS
  printf 'different module plan\n' > "$REPO_ROOT/manifests/module-plan.conf"
  assert_fails 'different module plan' validation_verify_proof "$imported" 2
  assert_fails 'APPLY with stale plan' apply_gate_require_live_proof
  cp "$fixture_root/original-plan" "$REPO_ROOT/manifests/module-plan.conf"
  FIXTURE_HARDWARE=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
  assert_fails 'different physical hardware' validation_verify_proof "$imported" 2
  assert_fails 'APPLY with mismatched hardware' apply_gate_require_live_proof
  FIXTURE_HARDWARE=3333333333333333333333333333333333333333333333333333333333333333
  validation_verify_proof "$imported" 2 || fail 'matching identities were not restored'
  FIXTURE_CLEAN=false
  assert_fails 'dirty current checkout verifying a clean-source record' validation_verify_proof "$imported" 2
  assert_fails 'dirty current checkout importing a clean-source record' validation_import_proof "$exported"
  FIXTURE_CLEAN=true
  validation_verify_proof "$imported" 2 || fail 'restored clean current checkout was rejected'

  before="$(validation_file_sha256 "$imported")"
  for variant in old-schema schema-two virtualbox failed-check; do
    forged="$fixture_root/$variant.json"
    python3 -B - "$exported" "$forged" "$variant" <<'PY_FORGE'
import json
import sys
data=json.load(open(sys.argv[1]))
if sys.argv[3]=='old-schema': data['schema']=1
elif sys.argv[3]=='schema-two':
    data['schema']=2
    del data['live_contract_sha256'], data['live_parameters_sha256']
elif sys.argv[3]=='virtualbox': data['environment']='virtualbox'
else: data['checks'][-1]['status']='FAIL'
with open(sys.argv[2], 'w') as handle: json.dump(data,handle)
PY_FORGE
    (cd "$fixture_root" && sha256sum -- "$(basename "$forged")") > "$forged.sha256"
    assert_fails "$variant import" validation_import_proof "$forged"
    [[ "$(validation_file_sha256 "$imported")" == "$before" ]] || fail 'rejected proof overwrote a valid imported record'
  done

  # JSON and checksum failures must remain failures even under $(...) ||/if,
  # where Bash otherwise disables errexit inside the called function.
  STATE_ROOT="$fixture_root/write-error-state"
  FIXTURE_LIVE=true
  FIXTURE_FAIL_WRITE="$(validation_gate_proof_path 2)"
  assert_fails 'proof JSON write failure' validation_write_live_proof "$report" "$identity"
  [[ ! -e "$FIXTURE_FAIL_WRITE" ]] || fail 'failed writer produced a proof'
  FIXTURE_FAIL_WRITE=''
  FIXTURE_CAT_FAIL=true
  assert_fails 'atomic writer stream failure' validation_write_live_proof "$report" "$identity"
  FIXTURE_CAT_FAIL=false
  [[ ! -e "$(validation_gate_proof_path 2)" ]] || fail 'failed atomic stream became a published proof'
  FIXTURE_CLEAN=false
  assert_fails 'dirty checkout creating Live proof' validation_write_live_proof "$report" "$identity"
  FIXTURE_CLEAN=true
  for runtime in wsl2 vm container; do
    RUNTIME_ENVIRONMENT="$runtime"
    assert_fails "non-native $runtime Live creation" validation_write_live_proof "$report" "$identity"
  done
  RUNTIME_ENVIRONMENT=baremetal
  # Live evidence comes from the versioned configuration, without any override.
  mkdir -p "$REPO_ROOT/config"
  printf 'EXPECTED_NVME_COUNT="2"\n' > "$REPO_ROOT/config/local.conf"
  assert_fails 'Live creation with config/local.conf' validation_write_live_proof "$report" "$identity"
  rm -f "$REPO_ROOT/config/local.conf"
  ln -s /dev/null "$REPO_ROOT/config/local.conf"
  assert_fails 'Live creation with a config/local.conf link' validation_write_live_proof "$report" "$identity"
  rm -f "$REPO_ROOT/config/local.conf"
  for override in DRM_SYSFS_ROOT FEDORA_OS_RELEASE_FILE HARDWARE_SYSFS_ROOT GIT_DIR GIT_WORK_TREE \
      GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR; do
    declare "$override="
    assert_fails "Live creation with $override" validation_write_live_proof "$report" "$identity"
    unset "$override"
  done
  [[ ! -e "$(validation_gate_proof_path 2)" ]] || fail 'a refused Live input produced a proof'
  RUNTIME_ENVIRONMENT=baremetal
  FIXTURE_LIVE=false
  FIXTURE_FAIL_WRITE="$(validation_imported_proof_path 2)"
  assert_fails 'import JSON write failure' validation_import_proof "$exported"
  FIXTURE_FAIL_WRITE="$(validation_imported_proof_path 2).sha256"
  assert_fails 'import checksum write failure' validation_import_proof "$exported"
  assert_fails 'partial import must not authorize APPLY' apply_gate_require_live_proof
  FIXTURE_FAIL_WRITE=''
  imported="$(validation_import_proof "$exported")" || fail 'import failed after restoring the writer'
  check_sidecar "$imported"
  FIXTURE_FAIL_HASH="$(validation_imported_proof_path 2)"
  assert_fails 'import checksum calculation failure' validation_import_proof "$exported"
  FIXTURE_FAIL_HASH=''
  assert_fails 'hash failure invalidates incomplete import' apply_gate_require_live_proof
  imported="$(validation_import_proof "$exported")" || fail 'reimport after hash failure failed'
  FIXTURE_EXPORT_FAILURE=json
  assert_fails 'export JSON copy failure' validation_export_proof 2 "$fixture_root/export-json-failure"
  FIXTURE_EXPORT_FAILURE=checksum
  assert_fails 'export checksum write failure' validation_export_proof 2 "$fixture_root/export-checksum-failure"
  FIXTURE_EXPORT_FAILURE=''
  assert_fails 'export destination checksum calculation failure' validation_export_proof 2 "$fixture_root/export-hash-failure"
  exported_after_error="$(validation_export_proof 2 "$fixture_root/export-recovered")" || fail 'export failed after restoring the target'
  check_sidecar "$exported_after_error"
)


# Exercise the real Live wrapper: a failed new observation must invalidate both
# possible successful-record locations. It must not silently fall back to an
# imported record from a previous run when status/export is requested later.
wrapper_repo="$fixture_root/wrapper-repo"
mkdir -p "$wrapper_repo/lib" "$wrapper_repo/scripts/validation" "$wrapper_repo/diagnostics"
cp "$ROOT/scripts/validation/live-usb.sh" "$wrapper_repo/scripts/validation/live-usb.sh"
cp "$ROOT/lib/validation_gates.sh" "$ROOT/lib/live_preflight_probe.sh" "$ROOT/lib/install_lock.sh" \
  "$ROOT/lib/live_validation.py" "$ROOT/lib/live_contract.exclude" "$wrapper_repo/lib/"
command cat > "$wrapper_repo/lib/bootstrap.sh" <<'BOOTSTRAP'
engine_bootstrap() {
  STATE_ROOT="${FGC_TEST_LIVE_STATE:?}"
  source "${FGC_TEST_REAL_ROOT:?}/lib/constants.sh"
  runtime_is_baremetal() { return 0; }
  runtime_is_live() { return 0; }
  repo_commit() { printf '1111111111111111111111111111111111111111\n'; }
  ui_error() { printf 'ERROR: %s\n' "$*" >&2; }
}
BOOTSTRAP
command cat > "$wrapper_repo/diagnostics/live-preflight.sh" <<'DIAGNOSTIC'
printf 'STATUS\tCHECK\tDETAIL\nSCHEMA\tfgc-live-preflight\t2\nFAIL\tgpu\tfixture GPU failure\n'
exit 20
DIAGNOSTIC
git init -q "$wrapper_repo"
commit_fixture "$wrapper_repo" 'Live wrapper fixture'
wrapper_state="$fixture_root/wrapper-state"
old_outbox="$wrapper_state/validation/outbox/live-1111111111111111111111111111111111111111.json"
old_imported="$wrapper_state/validation/imported/live.json"
mkdir -p "$(dirname "$old_outbox")" "$(dirname "$old_imported")"
printf 'previous proof\n' > "$old_outbox"
cp "$old_outbox" "$old_imported"
printf 'previous checksum\n' > "$old_imported.sha256"
if FGC_TEST_LIVE_STATE="$wrapper_state" FGC_TEST_REAL_ROOT="$ROOT" XDG_RUNTIME_DIR="$fixture_root" \
    bash "$wrapper_repo/scripts/validation/live-usb.sh" run > "$fixture_root/wrapper-output.log" 2>&1; then
  fail 'failed new Live observations were incorrectly reported successful'
fi
[[ ! -e "$old_outbox" && ! -e "$old_imported" ]] \
  || fail 'failed new Live observations retained a previous successful record'
grep -Fq 'fixture GPU failure' "$wrapper_state/validation/live-preflight.tsv" \
  || fail 'the failed Live report was not retained for diagnosis'


# Live records always describe exact committed sources, even when the separate
# production APPLY policy deliberately disables its clean-Git requirement.
(
  REPO_ROOT="$fixture_root/real-git-repo"
  STATE_ROOT="$fixture_root/real-git-state"
  REQUIRE_CLEAN_GIT=false
  RUNTIME_ENVIRONMENT=baremetal
  mkdir -p "$REPO_ROOT/lib" "$REPO_ROOT/manifests"
  cp "$ROOT/lib/live_validation.py" "$ROOT/lib/live_preflight_probe.sh" "$ROOT/lib/live_contract.exclude" \
    "$REPO_ROOT/lib/"
  cp "$fixture_root/original-plan" "$REPO_ROOT/manifests/module-plan.conf"
  printf 'committed source\n' > "$REPO_ROOT/fixture.txt"
  git -C "$REPO_ROOT" init -q
  git -C "$REPO_ROOT" add .
  git -C "$REPO_ROOT" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm 'Live source fixture'
  source "$ROOT/lib/constants.sh"
  source "$ROOT/lib/common.sh"
  source "$ROOT/lib/evidence.sh"
  source "$ROOT/lib/apply_gate.sh"
  source "$ROOT/lib/validation_gates.sh"
  runtime_is_baremetal() { return 0; }
  validation_runtime_is_live() { return 0; }
  validation_hardware_fingerprint() { printf '%s\n' 3333333333333333333333333333333333333333333333333333333333333333; }
  ui_error() { printf 'ERROR: %s\n' "$*" >&2; }
  identity="$(validation_live_identity)" || fail 'real clean Git fixture has no Live contract'
  record="$(validation_write_live_proof "$fixture_root/live.tsv" "$identity")" || fail 'real clean Git fixture was rejected'
  validation_verify_proof "$record" 2 || fail 'real clean Git proof failed verification'
  printf 'uncommitted change\n' >> "$REPO_ROOT/fixture.txt"
  apply_gate_require_clean_git || fail 'fixture did not disable the separate APPLY clean-Git policy'
  if validation_require_clean_source 2>/dev/null; then fail 'APPLY policy bypassed Live clean-source requirement'; fi
  if validation_verify_proof "$record" 2; then fail 'APPLY policy allowed a dirty source to reuse Live evidence'; fi
  if validation_write_live_proof "$fixture_root/live.tsv" "$identity" >/dev/null 2>&1; then
    fail 'APPLY policy allowed a dirty source to issue Live evidence'
  fi
  git -C "$REPO_ROOT" checkout -- fixture.txt
  validation_verify_proof "$record" 2 || fail 'restoring exact real Git sources did not restore validity'
  # Index flags hide local changes from git status: they never qualify a source.
  mkdir -p "$REPO_ROOT/docs"
  printf 'note\n' > "$REPO_ROOT/docs/note.txt"
  git -C "$REPO_ROOT" add docs/note.txt
  git -C "$REPO_ROOT" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm 'excluded note'
  validation_verify_proof "$record" 2 || fail 'an excluded-only commit invalidated the real Git proof'
  for flag in assume-unchanged skip-worktree; do
    for path in lib/live_preflight_probe.sh docs/note.txt; do
      git -C "$REPO_ROOT" update-index "--$flag" "$path"
      [[ "$path" == docs/* ]] || printf '# hidden change\n' >> "$REPO_ROOT/$path"
      [[ -z "$(git -C "$REPO_ROOT" status --porcelain)" ]] || fail "fixture: --$flag did not hide $path from git status"
      if validation_require_clean_source 2>/dev/null; then fail "--$flag $path treated as a clean source"; fi
      if validation_verify_proof "$record" 2 2>/dev/null; then fail "--$flag $path verified Live evidence"; fi
      if validation_write_live_proof "$fixture_root/live.tsv" "$identity" >/dev/null 2>&1; then
        fail "--$flag $path issued Live evidence"
      fi
      git -C "$REPO_ROOT" update-index "--no-$flag" "$path"
      git -C "$REPO_ROOT" checkout -- "$path"
      validation_verify_proof "$record" 2 || fail "removing --$flag on $path did not restore validity"
    done
  done
  # The content check does not depend on Git index flags: a hidden change to an
  # included file is refused even if the flag check were bypassed.
  git -C "$REPO_ROOT" update-index --assume-unchanged lib/live_preflight_probe.sh
  printf '# hidden change\n' >> "$REPO_ROOT/lib/live_preflight_probe.sh"
  if validation_live_identity >/dev/null 2>&1; then fail 'a hidden change kept a Live contract identity'; fi
  git -C "$REPO_ROOT" update-index --no-assume-unchanged lib/live_preflight_probe.sh
  git -C "$REPO_ROOT" checkout -- lib/live_preflight_probe.sh
  # An fsmonitor hook that reports no change hides it from git status; Live
  # checks disable it. An excluded file is used: the content check skips it.
  # Protocol v1: an empty answer means "nothing changed" (no NUL path list).
  printf '#!/bin/sh\nexit 0\n' > "$fixture_root/silent-fsmonitor"
  chmod +x "$fixture_root/silent-fsmonitor"
  git -C "$REPO_ROOT" config core.fsmonitor "$fixture_root/silent-fsmonitor"
  git -C "$REPO_ROOT" config core.fsmonitorHookVersion 1
  git -C "$REPO_ROOT" config core.untrackedCache false
  git -C "$REPO_ROOT" status --porcelain >/dev/null
  printf 'local change\n' >> "$REPO_ROOT/docs/note.txt"
  [[ -z "$(git -C "$REPO_ROOT" status --porcelain)" ]] || fail 'fixture: the fsmonitor hook did not hide the change'
  if validation_verify_proof "$record" 2 2>/dev/null; then fail 'an fsmonitor hook hid a change from Live verification'; fi
  git -C "$REPO_ROOT" checkout -- docs/note.txt
  git -C "$REPO_ROOT" config --unset core.fsmonitor
  # A repository setting that hides untracked files does not hide them here.
  git -C "$REPO_ROOT" config status.showUntrackedFiles no
  printf 'untracked\n' > "$REPO_ROOT/lib/untracked.sh"
  [[ -z "$(git -C "$REPO_ROOT" status --porcelain)" ]] || fail 'fixture: untracked file not hidden from git status'
  if validation_verify_proof "$record" 2 2>/dev/null; then fail 'a hidden untracked file verified Live evidence'; fi
  rm -f -- "$REPO_ROOT/lib/untracked.sh"
  git -C "$REPO_ROOT" config --unset status.showUntrackedFiles
  validation_verify_proof "$record" 2 || fail 'restoring the real Git configuration did not restore validity'
  mv "$REPO_ROOT/.git" "$fixture_root/removed-git-metadata"
  if validation_require_clean_source 2>/dev/null; then fail 'missing Git metadata was treated as a clean source'; fi
)

echo 'Native Live proof serialization/import/export and failure propagation: PASS (fixtures only)'
