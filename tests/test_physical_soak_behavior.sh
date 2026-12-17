#!/usr/bin/env bash
# Fixtures exercise refusal/cleanup paths; they never certify physical hardware.
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# dmidecode --type 17 fixtures (printf %b): the board has 4 slots and the kit
# 2 DIMMs, so empty slots report "Configured Memory Speed: Unknown".
dmi_header='# dmidecode 3.6\nGetting SMBIOS data from sysfs.\nSMBIOS 3.6.0 present.\n'
dmi_empty='\nHandle 0x0010, DMI type 17, 92 bytes\nMemory Device\n\tSize: No Module Installed\n\tSpeed: Unknown\n\tConfigured Memory Speed: Unknown\n'
dmi_dimm() { printf '%s%s' '\nHandle 0x0011, DMI type 17, 92 bytes\nMemory Device\n\tSize: 24 GB\n\tSpeed: 5600 MT/s\n' "${1:+\tConfigured Memory Speed: $1\n}"; }
dmi_ok="$dmi_header$dmi_empty$(dmi_dimm '6000 MT/s')$dmi_empty$(dmi_dimm '6000 MT/s')"
dmi_refused=(
  "$dmi_header$dmi_empty$(dmi_dimm '5600 MT/s')$dmi_empty$(dmi_dimm '5600 MT/s')"
  "$dmi_header$dmi_empty$(dmi_dimm 'Unknown')$dmi_empty$(dmi_dimm '6000 MT/s')"
  "$dmi_header$(dmi_dimm '')$(dmi_dimm '')"
  "$dmi_header$dmi_empty$(dmi_dimm '6000 MT/s')$dmi_empty$(dmi_dimm '5600 MT/s')"
  "$dmi_header$dmi_empty$dmi_empty"
)
source "$ROOT/lib/physical_certification.sh"
for kind in cpu memory gpu; do
  case "$kind" in cpu) minimum=1800;; memory) minimum=3600;; gpu) minimum=900;; esac
  physical_soak_parameters_valid "$kind" "$minimum" 1
  physical_soak_parameters_valid "$kind" 86400 8
  for seconds in 0 1 "$((minimum-1))" 86401 -1 0900 999999999999999999999 not-a-number; do
    if physical_soak_parameters_valid "$kind" "$seconds" 1; then echo "accepted unsafe $kind duration $seconds" >&2; exit 1; fi
  done
  for workers in 0 9 -1 999999999999999999999; do
    if physical_soak_parameters_valid "$kind" "$minimum" "$workers"; then exit 1; fi
  done
  physical_soak_evidence_detail_valid "$kind" "qualification_policy=2 seconds=$minimum elapsed_seconds=$minimum instances=1"
  for detail in \
    "seconds=$minimum elapsed_seconds=$minimum instances=1" \
    "qualification_policy=2 seconds=$minimum elapsed_seconds=$((minimum-1)) instances=1" \
    "qualification_policy=2 seconds=$minimum seconds=$minimum elapsed_seconds=$minimum instances=1" \
    "qualification_policy=2 seconds=0 elapsed_seconds=$minimum instances=1"; do
    if physical_soak_evidence_detail_valid "$kind" "$detail"; then echo 'accepted missing/short/ambiguous proof' >&2; exit 1; fi
  done
done
physical_cpu_temp_millic() { printf '%s\n' "$fixture_cpu_temperature"; }
fixture_cpu_temperature=45000
[[ "$(physical_cpu_sample_checked 95000)" == 45000 ]]
for fixture_cpu_temperature in 0 invalid 95000 96000; do
  if physical_cpu_sample_checked 95000 >/dev/null 2>&1; then exit 1; fi
done
fixture_cpu_temperature=45000
if physical_cpu_sample_checked 96000 >/dev/null 2>&1; then exit 1; fi
physical_cpu_temp_millic() { return 1; }
if physical_cpu_sample_checked 95000 >/dev/null 2>&1; then exit 1; fi

# Cover the startup race where setsid has not created a group yet.
sleep 60 & startup_pid=$!
physical_stop_process_group "$startup_pid"
if kill -0 "$startup_pid" 2>/dev/null; then echo 'startup process was not stopped' >&2; exit 1; fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/lib" "$tmp/diagnostics" "$tmp/bin" "$tmp/reports"
# Existing markers without complete timing must become stale too.
source "$ROOT/lib/baseline.sh"
source "$ROOT/lib/evidence.sh"
STATE_ROOT="$tmp/state"
runtime_is_baremetal() { :; }
persistent_data_validate_mount() { [[ "${FIXTURE_STORAGE_VALID:-true}" == true ]]; }
baseline_fingerprint() { echo fixture; }
physical_runtime_fingerprint() { echo fixture; }
effective_config_sha256() { echo fixture; }
mkdir -p "$(baseline_evidence_dir)" "$(physical_runtime_evidence_dir)"
digest="$(printf 'a%.0s' {1..64})"
for kind in cpu memory gpu; do
  case "$kind" in
    cpu) name='cpu-soak'; minimum=1800; path="$(baseline_evidence_dir)/$name.ok";;
    memory) name='memory-6000'; minimum=3600; path="$(baseline_evidence_dir)/$name.ok";;
    gpu) name='gpu-soak'; minimum=900; path="$(physical_runtime_evidence_path "$name")";;
  esac
  printf 'status=PASS\nfingerprint=fixture\neffective_config_sha256=fixture\ndetail=automated=true sha256=%s seconds=%s instances=1\n' "$digest" "$minimum" >"$path"
  if [[ "$kind" == memory ]]; then sed -i '/^detail=/s/$/ speed=6000/' "$path"; fi
  if [[ "$kind" == gpu ]]; then check=physical_runtime_evidence_valid; else check=baseline_evidence_valid; fi
  if "$check" "$name"; then echo 'old marker accepted without policy/elapsed proof' >&2; exit 1; fi
  sed -i "s/detail=/detail=qualification_policy=2 elapsed_seconds=$minimum /" "$path"
  "$check" "$name"
done
# The real health check (also used by the APPLY gate) must reject a changed
# speed before reaching the remaining hardware checks. Stop the fixture at DMI.
(
  fedora_require_selected() { :; }
  log_error() { :; }
  sudo() {
    [[ "$1" == dmidecode ]] || return 1
    printf '%b\n' "$fixture_memory_speed"
  }
  lscpu() {
    touch "$tmp/health-reached"
    echo 'AMD Ryzen 7 7700'
  }
  hardware_platform_validate_dmi() { return 1; }
  for fixture_memory_speed in "${dmi_refused[@]}"; do
    rm -f "$tmp/health-reached"
    if baseline_automatic_health_check; then echo 'wrong speed accepted by hardware health check' >&2; exit 1; fi
    [[ ! -e "$tmp/health-reached" ]]
  done
  fixture_memory_speed="$dmi_ok"
  baseline_automatic_health_check || :
  [[ -e "$tmp/health-reached" ]]
)

# Exercise actual baseline publication and revalidation with fixture identities.
# 6000 alone is sufficient; a missing, renamed or incomplete proof is not.
hardware_platform_wifi_lock_valid() { :; }
physical_bluetooth_lock_valid() { :; }
physical_cooling_lock_valid() { :; }
driver_contract_validate() { :; }
hardware_b580_expected_edid_sha256() { echo fixture; }
baseline_automatic_health_check() { :; }
hardware_b580_capture_display_profile() { :; }
baseline_require_display_identity() { :; }
evidence_marker_value() { awk -F= -v key="$2" '$1==key {print $2; exit}' "$1"; }
for target in root data; do
  printf 'status=PASS\nfingerprint=fixture\ndetail=automated=true sha256=%s device=/dev/nvme-%s\n' "$digest" "$target" >"$(baseline_evidence_dir)/nvme-$target.ok"
done
ram="$(baseline_evidence_dir)/memory-6000.ok"
spd="$(baseline_evidence_dir)/memory-5600.ok"
marker="$(baseline_certification_path)"
baseline_certify
grep -Fxq 'memory_6000=PASS' "$marker"
if grep -Fq 'memory_5600=' "$marker"; then echo 'certificate claims optional SPD proof' >&2; exit 1; fi
[[ ! -e "$spd" ]]
baseline_certification_valid
cp "$ram" "$tmp/ram-good"
sed 's/speed=6000/speed=5600/' "$ram" >"$spd"
rm -f "$ram"
if baseline_certify || baseline_certification_valid; then echo 'baseline accepted 5600-only evidence' >&2; exit 1; fi
cp "$spd" "$ram"
if baseline_certify || baseline_certification_valid; then echo 'baseline accepted renamed 5600 evidence' >&2; exit 1; fi
for bad in 'speed=6000 speed=6000' 'speed=unknown' ''; do
  sed "s/speed=6000/$bad/" "$tmp/ram-good" >"$ram"
  if baseline_certify || baseline_certification_valid; then echo 'baseline accepted missing/ambiguous RAM speed' >&2; exit 1; fi
done
cp "$tmp/ram-good" "$ram"
rm -f "$spd"
baseline_certify
baseline_certification_valid
if FIXTURE_STORAGE_VALID=false baseline_certification_valid; then echo 'changed data disk accepted by baseline revalidation' >&2; exit 1; fi
sed -i 's/qualification_policy=2/qualification_policy=1/' "$ram"
if baseline_certification_valid; then echo 'certified baseline accepted old RAM policy' >&2; exit 1; fi

cp "$ROOT/diagnostics/baseline-doctor" "$ROOT/diagnostics/physical-runtime-doctor" "$tmp/diagnostics/"
printf '#!/usr/bin/env bash\nexit 0\n' >"$tmp/diagnostics/graphics-doctor"
chmod +x "$tmp/diagnostics/graphics-doctor"
export SOAK_TEST_ROOT="$ROOT" SOAK_TEST_TMP="$tmp" SOAK_TEST_RAM_OK="$dmi_ok"
cat >"$tmp/lib/bootstrap.sh" <<'STUB'
source "$SOAK_TEST_ROOT/lib/physical_certification.sh"
source "$SOAK_TEST_ROOT/lib/baseline.sh"
STATE_ROOT="$SOAK_TEST_TMP/state"
engine_bootstrap() { :; }
runtime_is_baremetal() { [[ "${SOAK_TEST_RUNTIME:-baremetal}" == baremetal ]]; }
runtime_environment() { printf '%s\n' "${SOAK_TEST_RUNTIME:-baremetal}"; }
ui_error() { echo "$*" >&2; }
ui_check() { :; }
ui_meta() { :; }
ui_banner() { :; }
command_exists() { command -v "$1" >/dev/null; }
lsmod() { echo nct6683; }
hardware_platform_validate_cpu_power() { :; }
kernel_journal_require_clean() { :; }
baseline_write_evidence() { echo PASS >"$SOAK_TEST_TMP/evidence"; }
physical_runtime_write_evidence() { echo PASS >"$SOAK_TEST_TMP/evidence"; }
physical_cpu_temp_millic() {
  local count=0
  [[ ! -f "$SOAK_TEST_TMP/samples" ]] || count="$(cat "$SOAK_TEST_TMP/samples")"
  count=$((count+1)); echo "$count" >"$SOAK_TEST_TMP/samples"
  if (( count == 1 )) || [[ "$SOAK_TEST_MODE" == early ]]; then echo 45000;
  elif [[ "$SOAK_TEST_MODE" == missing ]]; then return 1;
  else echo 95000; fi
}
sudo() {
  [[ "$1" == dmidecode ]] || return 1
  [[ "${SOAK_TEST_DMI_FAIL:-false}" != true ]] || return 1
  printf '%b\n' "${SOAK_TEST_RAM_SPEED-$SOAK_TEST_RAM_OK}"
}
EXIT_SECURITY_BLOCK=50
EXIT_CONFIG_FAILED=10
EXIT_PRECHECK_FAILED=20
EXIT_POSTCHECK_FAILED=40
EXIT_USAGE=2
REPORT_ROOT="$SOAK_TEST_TMP/reports"
RUN_ID=test
STUB
# PID files are written atomically: the doctor may kill a workload between the
# shell creating the file and writing the PID, which left an empty file.
cat >"$tmp/bin/stress-ng" <<'STUB'
#!/usr/bin/env bash
echo "$$" >"$SOAK_TEST_TMP/workload.pid.$$" && mv -f "$SOAK_TEST_TMP/workload.pid.$$" "$SOAK_TEST_TMP/workload.pid"
if [[ "$SOAK_TEST_MODE" == early ]]; then exit 0; fi
sleep 60 &
echo "$!" >"$SOAK_TEST_TMP/worker.pid.$$" && mv -f "$SOAK_TEST_TMP/worker.pid.$$" "$SOAK_TEST_TMP/worker.pid"
wait
STUB
cat >"$tmp/bin/vkcube-wayland" <<'STUB'
#!/usr/bin/env bash
if [[ "$SOAK_TEST_MODE" == gpu_mixed ]]; then
  # Exactly one instance stays healthy. A kernel lock picks it: concurrent mkdir
  # is not atomic on every tmpfs (both calls succeed on WSL2 now and then).
  exec 9>>"$SOAK_TEST_TMP/gpu.lock"
  flock 9
  order="$(cat "$SOAK_TEST_TMP/gpu.count" 2>/dev/null || echo 0)"
  echo "$((order + 1))" >"$SOAK_TEST_TMP/gpu.count"
  flock -u 9
  exec 9>&-
  if (( order == 0 )); then
    echo "$$" >"$SOAK_TEST_TMP/workload.pid.$$" && mv -f "$SOAK_TEST_TMP/workload.pid.$$" "$SOAK_TEST_TMP/workload.pid"
    sleep 60 &
    echo "$!" >"$SOAK_TEST_TMP/worker.pid.$$" && mv -f "$SOAK_TEST_TMP/worker.pid.$$" "$SOAK_TEST_TMP/worker.pid"
    wait
  else
    exit 7
  fi
fi
exit 0
STUB
chmod +x "$tmp/bin/"*
export PATH="$tmp/bin:$PATH" XDG_SESSION_TYPE=wayland SOAK_TEST_MODE=early

expect_failure() {
  local expected="$1" result=0
  shift
  rm -f "$tmp/evidence" "$tmp/samples" "$tmp/workload.pid" "$tmp/worker.pid"
  "$@" >"$tmp/output" 2>&1 || result=$?
  [[ "$result" == "$expected" && ! -e "$tmp/evidence" ]] || { cat "$tmp/output" >&2; echo "unexpected refusal rc=$result expected=$expected" >&2; exit 1; }
}
expect_failure 10 env GPU_SOAK_INSTANCES=0 bash "$tmp/diagnostics/physical-runtime-doctor" gpu-soak
expect_failure 10 env GPU_SOAK_SECONDS=1 bash "$tmp/diagnostics/physical-runtime-doctor" gpu-soak
expect_failure 10 env BASELINE_CPU_SOAK_SECONDS=1 bash "$tmp/diagnostics/baseline-doctor" run-cpu-soak
expect_failure 10 env BASELINE_MEMORY_TEST_SECONDS=1 bash "$tmp/diagnostics/baseline-doctor" run-memory-test 6000
# A different, ambiguous, unknown or unreadable configured speed must refuse
# before starting stress-ng; advertised speed alone cannot authorize a test.
for reported in "${dmi_refused[@]}"; do
  expect_failure 20 env SOAK_TEST_RAM_SPEED="$reported" bash "$tmp/diagnostics/baseline-doctor" run-memory-test 6000
  [[ ! -e "$tmp/workload.pid" ]]
done
expect_failure 20 env SOAK_TEST_DMI_FAIL=true bash "$tmp/diagnostics/baseline-doctor" run-memory-test 6000
[[ ! -e "$tmp/workload.pid" ]]
expect_failure 40 bash "$tmp/diagnostics/physical-runtime-doctor" gpu-soak
expect_failure 40 bash "$tmp/diagnostics/baseline-doctor" run-cpu-soak
expect_failure 40 bash "$tmp/diagnostics/baseline-doctor" run-memory-test 6000
expect_failure 50 env SOAK_TEST_RUNTIME=kvm bash "$tmp/diagnostics/physical-runtime-doctor" gpu-soak

assert_stopped() {
  local file pid state
  for file in "$tmp/workload.pid" "$tmp/worker.pid"; do
    [[ -f "$file" ]] || continue
    pid="$(cat "$file")"
    [[ "$pid" =~ ^[1-9][0-9]*$ ]] || { echo "invalid workload PID: $pid" >&2; exit 1; }
    state="$(ps -o stat= -p "$pid" 2>/dev/null || true)"
    [[ -z "$state" || "$state" == Z* ]] || { echo "workload left alive: $pid $state" >&2; exit 1; }
  done
}
# One GPU instance fails while the other stays alive: detect it promptly.
export SOAK_TEST_MODE=gpu_mixed
started=$SECONDS
expect_failure 40 bash "$tmp/diagnostics/physical-runtime-doctor" gpu-soak
(( SECONDS-started < 10 )) || { echo 'GPU waited behind the healthy instance' >&2; exit 1; }
assert_stopped

for SOAK_TEST_MODE in overheat missing; do
  export SOAK_TEST_MODE
  mkdir -p "$(baseline_evidence_dir)" "$STATE_ROOT/final"
  echo OLD_PASS >"$(baseline_evidence_dir)/cpu-soak.ok"
  echo OLD_PASS >"$STATE_ROOT/final/certified.ok"
  expect_failure 40 bash "$tmp/diagnostics/baseline-doctor" run-cpu-soak
  [[ ! -e "$(baseline_evidence_dir)/cpu-soak.ok" && ! -e "$STATE_ROOT/final/certified.ok" ]]
  assert_stopped
done
echo 'Physical soak refusal/cleanup: PASS (fixture tests; hardware remains unqualified)'
