#!/usr/bin/env bash
# Exercise the actual install entrypoint with an isolated catalog and identity.
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
fixture="$tmp/repo"
mkdir -p "$fixture/lib" "$fixture/state" "$fixture/scripts/gnome"
# Cache check stand-in: the real one (lib/gnome_rpm_cache.sh) is exercised with
# real rpm/DNF5 in test_gnome_rpm_cache_f45_behavior.sh. Here only its digest
# outcome matters, called through the real apply_gate_require_extension_rpms.
cat > "$fixture/scripts/gnome/install-fedora45-rpm-extensions.sh" <<'CHECK'
#!/usr/bin/env bash
set -Eeuo pipefail
[[ "${1:-}" == --cache-check ]] || exit 2
cache="$(cd "$(dirname "$0")/../.." && pwd)/state/artifacts/gnome-rpms"
echo check >> "$cache/../calls"
printf '%s  %s\n' "$(cat "$cache/../expected")" "$cache/fixture.rpm" | sha256sum --check --quiet >/dev/null 2>&1
CHECK
# Same stand-in for the archive cache (lib/gnome_extension_cache.sh, exercised for
# real in test_gnome_extension_cache_f45_behavior.sh), through the real
# apply_gate_require_extension_archives. It must be asked for Tiling Assistant,
# required by default.
cat > "$fixture/scripts/gnome/install-pinned-extension.sh" <<'CHECK'
#!/usr/bin/env bash
set -Eeuo pipefail
[[ "${1:-}" == --cache-check && " $* " == *' TILING_ASSISTANT '* ]] || exit 2
cache="$(cd "$(dirname "$0")/../.." && pwd)/state/artifacts/gnome-extensions"
echo archive-check >> "$cache/../calls"
printf '%s  %s\n' "$(cat "$cache/../expected-zip")" "$cache/fixture.zip" | sha256sum --check --quiet >/dev/null 2>&1
CHECK
cache="$fixture/state/artifacts/gnome-rpms"
reset_cache() {
  mkdir -p "$cache" "$cache/../gnome-extensions"; printf 'qualified rpm\n' > "$cache/fixture.rpm"
  printf 'qualified archive\n' > "$cache/../gnome-extensions/fixture.zip"
  sha256sum "$cache/fixture.rpm" | cut -d' ' -f1 > "$cache/../expected"
  sha256sum "$cache/../gnome-extensions/fixture.zip" | cut -d' ' -f1 > "$cache/../expected-zip"; : > "$cache/../calls"
}
reset_cache
cp "$ROOT/install.sh" "$fixture/"
cp "$ROOT/lib/apply_gate.sh" "$ROOT/lib/evidence.sh" "$fixture/lib/"
printf 'install_lock_acquire() { :; }\n' > "$fixture/lib/install_lock.sh"
# The stand-in body is written literally; STATE_ROOT expands when it runs.
# shellcheck disable=SC2016
printf 'apply_incident_require_clear() { :; }\napply_incident_begin() { echo opened > "$STATE_ROOT/incident-opened"; }\napply_incident_close() { :; }\n' > "$fixture/lib/apply_incident.sh"
cat > "$fixture/lib/bootstrap.sh" <<'BOOT'
# Load real libraries before defining fixture overrides: sourcing during
# engine_bootstrap would replace the test's identity and APPLY callbacks.
source "$REPO_ROOT/lib/evidence.sh"
source "$REPO_ROOT/lib/apply_gate.sh"
engine_bootstrap() {
  STATE_ROOT="$REPO_ROOT/state"; LOG_DIR="$STATE_ROOT"; RUN_ID=fixture
  EXIT_SECURITY_BLOCK=50
  ENABLE_GNOME_EXTENSIONS=true
}
repo_commit() { printf '%040d\n' 1; }
effective_config_sha256() { printf '%064d\n' "$(cat "$REPO_ROOT/state/config")"; }
module_plan_sha256() { printf '%064d\n' 3; }
baseline_fingerprint() { printf 'fixture-hardware\n'; }
runtime_is_baremetal() { return 0; }
is_true() { [[ "$1" == true ]]; }
ui_banner() { :; }
ui_summary() { :; }
ui_error() { echo "$*" >&2; }
module_catalog_load() { :; }
module_catalog_validate() { [[ "${T_SCENARIO:-}" != invalid-catalog ]]; }
apply_gate_require_clean_git() { return 0; }
apply_gate_require_live_proof() { :; }
apply_gate_require_backup() { :; }
config_load() { :; }
# Secure Boot detection outcome, read from a file so that it can change while the
# confirmation waits; every call is counted. The gate check that reads it,
# apply_gate_require_secure_boot_disabled, is the real one.
kernel_lifecycle_secure_boot_state() {
  echo sb >> "$STATE_ROOT/sb-calls"
  case "$(cat "$STATE_ROOT/sb")" in fail) return 1 ;; *) cat "$STATE_ROOT/sb" ;; esac
}
orchestrator_run_all() {
  echo started > "$STATE_ROOT/modules-started"
  [[ ! -e "$STATE_ROOT/dryrun-$(repo_commit).ok" ]] || return 91
  case "${T_SCENARIO:-}" in
    fail) return 37 ;;
    interrupted) exit 37 ;;
    changed) printf '9\n' > "$STATE_ROOT/config" ;;
  esac
}
orchestrator_report() {
  if [[ "${T_SCENARIO:-}" == report-fail ]]; then
    false
  fi
  printf 'fixture report\n'
}
# Other APPLY gates are verified separately in their own real behavior tests.
apply_gate_open() {
  apply_gate_require_dryrun || return 1
  # First Secure Boot check: the real gate function, before the confirmation.
  apply_gate_require_secure_boot_disabled || return $?
  # First cache check: the real gate function, before the confirmation.
  apply_gate_require_extension_rpms || return 50
  apply_gate_require_extension_archives || return 50
  case "${T_SCENARIO:-}" in
    confirm-drift) printf '9\n' > "$STATE_ROOT/config" ;;
    # The confirmation waits; meanwhile a cached RPM disappears or is altered.
    rpm-vanished) rm -f "$STATE_ROOT/artifacts/gnome-rpms/fixture.rpm" ;;
    rpm-corrupted) printf 'tampered\n' >> "$STATE_ROOT/artifacts/gnome-rpms/fixture.rpm" ;;
    archive-vanished) rm -f "$STATE_ROOT/artifacts/gnome-extensions/fixture.zip" ;;
    archive-corrupted) printf 'tampered\n' >> "$STATE_ROOT/artifacts/gnome-extensions/fixture.zip" ;;
    # The confirmation waits; meanwhile Secure Boot is reported enabled, unknown or
    # undetectable (simulated: a running session cannot change the firmware).
    sb-enabled) echo enabled > "$STATE_ROOT/sb" ;;
    sb-unknown) echo unknown > "$STATE_ROOT/sb" ;;
    sb-fail) echo fail > "$STATE_ROOT/sb" ;;
  esac
}
# The second kernel selection itself is verified in test_apply_gate_behavior.sh;
# here only its place: after the confirmation, before any module.
apply_gate_confirm_kernel_target() { echo kernel >> "$STATE_ROOT/kernel-confirmed"; [[ "${T_SCENARIO:-}" != kernel-changed ]] || return 50; }
orchestrator_capture_rpm_inventory() { echo "$1" >> "$STATE_ROOT/rpm-inventory"; }
BOOT
proof="$fixture/state/dryrun-$(printf '%040d' 1).ok"
printf '2\n' > "$fixture/state/config"
echo disabled > "$fixture/state/sb"
run() { bash "$fixture/install.sh" "$@"; }
valid() { run --dry-run; [[ -s "$proof" ]]; }
for scenario in fail interrupted changed report-fail invalid-catalog; do
  printf '2\n' > "$fixture/state/config"
  valid
  if T_SCENARIO="$scenario" run --dry-run; then
    echo "Unexpected dry-run success: $scenario" >&2; exit 1
  fi
  [[ ! -e "$proof" ]] || { echo "Old proof survived: $scenario" >&2; exit 1; }
done
printf '2\n' > "$fixture/state/config"
valid
run --dry-run --collect-all
[[ ! -e "$proof" ]]
valid
if T_SCENARIO=confirm-drift run --apply; then echo "Identity drift authorized APPLY" >&2; exit 1; fi
printf '2\n' > "$fixture/state/config"
valid
if T_SCENARIO=kernel-changed run --apply; then echo "Changed kernel target authorized APPLY" >&2; exit 1; fi
[[ -s "$proof" ]] || { echo 'Changed kernel target consumed the dry-run proof' >&2; exit 1; }
for scenario in rpm-vanished rpm-corrupted archive-vanished archive-corrupted; do
  printf '2\n' > "$fixture/state/config"; reset_cache
  valid; rm -f "$fixture/state/modules-started"
  if out="$(T_SCENARIO="$scenario" run --apply 2>&1)"; then echo "APPLY accepted after $scenario during the confirmation" >&2; exit 1; fi
  kind=RPM; [[ "$scenario" == rpm-* ]] || kind=archive
  grep -Fq "extension $kind is missing from the local cache or fails verification after the confirmation" <<<"$out" || { echo "$scenario: wrong refusal: $out" >&2; exit 1; }
  # Before the confirmation: both caches; after it: the RPM check, then (if it
  # passed) the archive check.
  want=4; [[ "$scenario" != rpm-* ]] || want=3
  [[ "$(wc -l < "$cache/../calls")" == "$want" ]] || { echo "$scenario: the caches were not checked before and after the confirmation: $(tr '\n' ' ' < "$cache/../calls")" >&2; exit 1; }
  [[ ! -e "$fixture/state/modules-started" ]] || { echo "$scenario: a module started" >&2; exit 1; }
  [[ -s "$proof" ]] || { echo "$scenario: the refused APPLY consumed the dry-run proof" >&2; exit 1; }
done
# Secure Boot: refused before the confirmation (enabled, unknown, failed detection),
# or after it when the state changed while the confirmation waited. Every refusal
# comes before the incident, the RPM inventory, the kernel confirmation and any
# module, and keeps the dry-run proof.
sb_refused() {  # sb_refused <label> <expected Secure Boot calls> <message fragment>
  local label="$1" want="$2" fragment="$3"
  [[ "$rc_out" == 50 ]] || { echo "$label: not refused with EXIT_SECURITY_BLOCK (rc=$rc_out): $out" >&2; exit 1; }
  grep -Fq "$fragment" <<<"$out" || { echo "$label: wrong refusal: $out" >&2; exit 1; }
  [[ "$(wc -l < "$fixture/state/sb-calls")" == "$want" ]] || { echo "$label: Secure Boot checked $(wc -l < "$fixture/state/sb-calls") times, expected $want" >&2; exit 1; }
  for marker in modules-started incident-opened rpm-inventory kernel-confirmed; do
    [[ ! -e "$fixture/state/$marker" ]] || { echo "$label: $marker after the Secure Boot refusal" >&2; exit 1; }
  done
  [[ -s "$proof" ]] || { echo "$label: the refused APPLY consumed the dry-run proof" >&2; exit 1; }
}
sb_reset() {  # sb_reset <initial state>
  printf '2\n' > "$fixture/state/config"; reset_cache; echo disabled > "$fixture/state/sb"; valid
  rm -f "$fixture/state/modules-started" "$fixture/state/incident-opened" "$fixture/state/rpm-inventory" "$fixture/state/kernel-confirmed" "$fixture/state/sb-calls"
  echo "$1" > "$fixture/state/sb"
}
for state in enabled unknown fail; do
  sb_reset "$state"; rc_out=0; out="$(run --apply 2>&1)" || rc_out=$?
  fragment='Secure Boot detection failed'; [[ "$state" != enabled ]] || fragment='Secure Boot is enabled'; [[ "$state" != unknown ]] || fragment='cannot be proven disabled'
  sb_refused "before the confirmation, $state" 1 "$fragment"
done
for scenario in sb-enabled sb-unknown sb-fail; do
  sb_reset disabled; rc_out=0; out="$(T_SCENARIO="$scenario" run --apply 2>&1)" || rc_out=$?
  fragment='Secure Boot detection failed'; [[ "$scenario" != sb-enabled ]] || fragment='Secure Boot is enabled'; [[ "$scenario" != sb-unknown ]] || fragment='cannot be proven disabled'
  sb_refused "during the confirmation, $scenario" 2 "$fragment"
done
sb_reset disabled
run --apply
[[ "$(wc -l < "$fixture/state/sb-calls")" == 2 ]] || { echo 'Secure Boot not checked before and after the confirmation' >&2; exit 1; }
[[ -e "$fixture/state/incident-opened" && -e "$fixture/state/modules-started" ]] || { echo 'valid APPLY with Secure Boot disabled did not start' >&2; exit 1; }
printf '2\n' > "$fixture/state/config"; reset_cache
valid; rm -f "$fixture/state/modules-started"
run --apply
[[ "$(grep -cx check "$cache/../calls")" == 2 && "$(grep -cx archive-check "$cache/../calls")" == 2 && -e "$fixture/state/modules-started" ]]
[[ ! -e "$proof" ]]
if run --apply; then echo 'Consumed proof authorized another APPLY' >&2; exit 1; fi
valid
echo 'Dry-run lifecycle: PASS (failure, interruption, identity drift, Secure Boot not disabled before or during the confirmation, extension RPM or archive vanished or altered during the confirmation, report failure, collect-all and consumed proof)'
