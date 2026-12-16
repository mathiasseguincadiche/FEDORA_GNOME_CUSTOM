#!/usr/bin/env bash
# Behavioral test of the REAL APPLY gate (lib/apply_gate.sh), executed in a
# real pseudo-terminal (util-linux `script`). Every precondition must block on
# its own with EXIT_SECURITY_BLOCK and a message naming it; the dry-run proof is
# checked with the real evidence library (commit, config, plan and hardware).
# shellcheck disable=SC2016
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
command -v script >/dev/null || { echo 'script (util-linux) required' >&2; exit 20; }
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
fail() { echo "apply gate behavior: FAIL: $*" >&2; exit 1; }

cat > "$tmp/driver.sh" <<'DRIVER'
set -Eeuo pipefail
ROOT="$1"; STATE_ROOT="$2"; REPO_ROOT="$ROOT"; RUN_ID=test
source "$ROOT/lib/constants.sh"
source "$ROOT/lib/evidence.sh"
is_true() { [[ "${1,,}" == true ]]; }
ui_error() { printf 'GATE-ERROR: %s\n' "$*"; }
runtime_environment() { printf '%s\n' "${T_RUNTIME:-baremetal}"; }
runtime_is_baremetal() { [[ "${T_RUNTIME:-baremetal}" == baremetal ]]; }
runtime_is_live() { [[ "${T_LIVE:-false}" == true ]]; }
repo_commit() { printf '%s\n' "${T_COMMIT:-1111111111111111111111111111111111111111}"; }
effective_config_sha256() { printf '%s\n' "${T_CONFIG:-aaaa}"; }
module_plan_sha256() { printf 'bbbb\n'; }
baseline_fingerprint() { printf '%s\n' "${T_HARDWARE-hw-1}"; }
# The extension archive cache is verified by section 8b; no module needs one here.
GNOME_POLISH_ENABLED=false
source "$ROOT/lib/apply_gate.sh"
# Only this prerequisite is simulated to exercise the other gate stages.
# Actual target/profile/os-release selection is tested in test_fedora_release_behavior.sh.
fedora_require_install_target() { [[ "${T_TARGET_READY:-true}" == true ]]; }
# Secure Boot detection outcome; the real detection (mokutil) is used in section 10.
# The gate function itself, apply_gate_require_secure_boot_disabled, is real.
kernel_lifecycle_secure_boot_state() {
  case "${T_SB:-disabled}" in
    fail) return 1 ;;
    fail-disabled) echo disabled; return 1 ;;
    empty) ;;
    *) printf '%b\n' "${T_SB:-disabled}" ;;
  esac
}
# Git and the two heavier proofs are isolated here; the dry-run proof is real.
apply_gate_require_clean_git() { [[ "${T_CLEAN:-true}" == true ]]; }
validation_require_imported_gate() { [[ "$1" == 2 && "${T_LIVE_PROOF:-true}" == true ]]; }
apply_gate_require_baseline() { [[ "${T_BASELINE:-true}" == true ]]; }
apply_gate_require_backup() { [[ "${T_BACKUP:-true}" == true ]]; }
apply_gate_require_kernel_target() { [[ "${T_KERNEL:-true}" == true ]]; }
apply_gate_require_extension_rpms() { [[ "${T_EXT_RPMS:-true}" == true ]]; }
apply_gate_require_extension_archives() { [[ "${T_EXT_ARCHIVES:-true}" == true ]]; }
REAL_APPLY_FEATURE_ENABLED="${T_FEATURE:-true}"
REAL_MACHINE_APPROVED="${T_APPROVED:-true}"
APPLY_CONFIRMATION="${T_PHRASE-APPLY FEDORA 45 WORKSTATION}"
if [[ "${T_WRITE_PROOF:-false}" == true ]]; then apply_gate_write_dryrun_proof; exit 0; fi
rc=0; apply_gate_open || rc=$?
printf '\nGATE-RC=%s\n' "$rc"
DRIVER

state="$tmp/state"
run_gate() {   # run_gate <stdin answer> [VAR=value...] -> output in $out
  local answer="$1"; shift
  out="$(printf '%s\n' "$answer" | env "$@" script -qec "bash '$tmp/driver.sh' '$ROOT' '$state'" /dev/null 2>&1 | tr -d '\r')"
}
expect_block() {   # expect_block <message fragment> [VAR=value...]
  local fragment="$1"; shift
  run_gate 'APPLY FEDORA 45 WORKSTATION' "$@"
  grep -Fq 'GATE-RC=50' <<<"$out" || fail "not blocked ($*): $out"
  grep -Fq "$fragment" <<<"$out" || fail "blocked for the wrong reason ($*), expected '$fragment': $out"
}

# The valid dry-run proof for the current identity (written by the real code).
env T_WRITE_PROOF=true bash "$tmp/driver.sh" "$ROOT" "$state"
[[ -s "$state/dryrun-1111111111111111111111111111111111111111.ok" ]] || fail 'dry-run proof not written'

# 1. Every precondition blocks on its own, with its own message.
expect_block 'forbidden outside bare-metal' T_RUNTIME=vm
expect_block 'Production APPLY requires running Fedora 45' T_TARGET_READY=false
expect_block 'REAL APPLY feature disabled' T_FEATURE=false
expect_block 'REAL_MACHINE_APPROVED=false' T_APPROVED=false
expect_block 'Git working tree must be clean' T_CLEAN=false
expect_block 'Gate 2 imported Live USB proof missing' T_LIVE_PROOF=false
# No confirmation prompt can be reached when the imported proof is refused.
if grep -Fq 'Type exactly' <<<"$out"; then fail 'missing Gate 2 reached confirmation'; fi
expect_block 'hardware baseline certification missing' T_BASELINE=false
expect_block 'pre-APPLY Borg archive is missing' T_BACKUP=false
expect_block 'GNOME extension archives' T_EXT_ARCHIVES=false
if grep -Fq 'Type exactly' <<<"$out"; then fail 'missing extension archive reached confirmation'; fi
expect_block 'no complete stable kernel can be verified' T_KERNEL=false
expect_block 'APPLY would stop at the GNOME extensions step' T_EXT_RPMS=false

# 1b. Secure Boot: only "disabled" passes; enabled, unknown, a failed detection
# or any unexpected answer blocks before the confirmation prompt.
sb_block() {  # sb_block <message fragment> <T_SB>
  expect_block "$1" T_SB="$2"
  if grep -Fq 'Type exactly' <<<"$out"; then fail "Secure Boot '$2' reached the confirmation"; fi
  if grep -Fq 'GATE-RC=0' <<<"$out"; then fail "Secure Boot '$2' opened the gate"; fi
}
sb_block 'Secure Boot is enabled' enabled
sb_block 'Secure Boot state cannot be proven disabled' unknown
sb_block 'Secure Boot detection failed or returned an unexpected state' fail
sb_block 'Secure Boot detection failed or returned an unexpected state' fail-disabled
sb_block 'Secure Boot detection failed or returned an unexpected state' empty
sb_block 'Secure Boot detection failed or returned an unexpected state' Disabled
sb_block 'Secure Boot detection failed or returned an unexpected state' 'disabled\nenabled'
sb_block 'Secure Boot detection failed or returned an unexpected state' 'disabled '

# 2. The real dry-run proof is bound to commit, configuration and hardware.
expect_block 'dry-run proof is missing/stale' T_COMMIT=2222222222222222222222222222222222222222
expect_block 'dry-run proof is missing/stale' T_CONFIG=changed
expect_block 'dry-run proof is missing/stale' T_HARDWARE=hw-2

# 3. No terminal, no APPLY (e.g. a cron job or a pipe).
out="$(printf 'APPLY FEDORA 45 WORKSTATION\n' | bash "$tmp/driver.sh" "$ROOT" "$state" 2>&1)"
grep -Fq 'GATE-RC=50' <<<"$out" || fail "non-interactive APPLY not refused: $out"
grep -Fq 'interactive TTY required' <<<"$out" || fail "non-interactive APPLY refused for the wrong reason: $out"

# 4. Everything valid: only the exact typed phrase opens the gate.
run_gate 'APPLY FEDORA 44 WORKSTATION'
grep -Fq 'GATE-RC=50' <<<"$out" || fail "historic Fedora 44 confirmation accepted: $out"
run_gate 'apply fedora 45 workstation'
grep -Fq 'GATE-RC=50' <<<"$out" || fail "approximate confirmation accepted: $out"
run_gate 'APPLY FEDORA 45 WORKSTATION'
grep -Fq 'GATE-RC=0' <<<"$out" || fail "valid APPLY refused: $out"
# Without the upstream kernel channel no unsigned kernel is installed: the same
# condition as system.kernel and the kernel target.
run_gate 'APPLY FEDORA 45 WORKSTATION' T_SB=enabled ENABLE_KERNEL_VANILLA_STABLE=false
grep -Fq 'GATE-RC=0' <<<"$out" || fail "Secure Boot checked with the upstream kernel channel disabled: $out"

expect_block 'Live USB session' T_LIVE=true

# 5. An emptied confirmation phrase never accepts an empty answer.
run_gate '' T_PHRASE=
if ! grep -Fq 'GATE-RC=50' <<<"$out" || ! grep -Fq 'APPLY_CONFIRMATION is empty' <<<"$out"; then fail "empty confirmation phrase accepted: $out"; fi

# 6. A proof written outside Git (commit "unknown") or without a hardware
# fingerprint (unreadable baseline) is no current identity, even when the
# current state is equally unknown.
env T_WRITE_PROOF=true T_COMMIT=unknown bash "$tmp/driver.sh" "$ROOT" "$state"
expect_block 'dry-run proof is missing/stale' T_COMMIT=unknown
env T_WRITE_PROOF=true T_HARDWARE= bash "$tmp/driver.sh" "$ROOT" "$state"
expect_block 'dry-run proof is missing/stale' T_HARDWARE=

# 7. The real clean-tree check: a Git failure is never a clean tree.
clean_git() { (REPO_ROOT="$1"; is_true() { [[ "${1,,}" == true ]]; }; source "$ROOT/lib/apply_gate.sh"; apply_gate_require_clean_git) 2>/dev/null; }
mkdir -p "$tmp/not-a-checkout" "$tmp/checkout"
if clean_git "$tmp/not-a-checkout"; then fail 'a directory outside Git passed the clean-tree check'; fi
git -C "$tmp/checkout" init -q
printf 'x\n' > "$tmp/checkout/tracked"
git -C "$tmp/checkout" add tracked && git -C "$tmp/checkout" -c user.name=t -c user.email=t@t commit -qm init
clean_git "$tmp/checkout" || fail 'a clean checkout failed the clean-tree check'
printf 'y\n' >> "$tmp/checkout/tracked"
if clean_git "$tmp/checkout"; then fail 'a modified checkout passed the clean-tree check'; fi

# 8. The real extension pin check: the read-only cache check (no download),
# refusing on failure, skipped when the extensions are disabled.
gate_fx="$tmp/gate-repo"
mkdir -p "$gate_fx/scripts/gnome"
cat > "$gate_fx/scripts/gnome/install-fedora45-rpm-extensions.sh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$T_CACHE_LOG"
exit "${T_CACHE_RC:-0}"
SH
pins() { (REPO_ROOT="$gate_fx"; T_CACHE_LOG="$tmp/cache.log"; export T_CACHE_LOG T_CACHE_RC
  is_true() { [[ "${1,,}" == true ]]; }; source "$ROOT/lib/apply_gate.sh"; apply_gate_require_extension_rpms) 2>/dev/null; }
ENABLE_GNOME_EXTENSIONS=true T_CACHE_RC=0 pins || fail 'verified cache refused by the gate'
[[ "$(cat "$tmp/cache.log")" == --cache-check ]] || fail "gate does not run the read-only cache check: $(cat "$tmp/cache.log")"
if ENABLE_GNOME_EXTENSIONS=true T_CACHE_RC=11 pins; then fail 'gate accepted a missing or invalid cached build'; fi
: > "$tmp/cache.log"
ENABLE_GNOME_EXTENSIONS=false T_CACHE_RC=11 pins || fail 'disabled extensions still checked at the gate'
[[ ! -s "$tmp/cache.log" ]] || fail 'cache check ran with the GNOME extensions disabled'

# 8b. The extension archives: the archives of the enabled modules only (with the
# modules' defaults), read-only cache check, refusal on failure.
cat > "$gate_fx/scripts/gnome/install-pinned-extension.sh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$T_CACHE_LOG"
exit "${T_CACHE_RC:-0}"
SH
archives() { (REPO_ROOT="$gate_fx"; T_CACHE_LOG="$tmp/archives.log"; export T_CACHE_LOG T_CACHE_RC
  is_true() { [[ "${1,,}" == true ]]; }; source "$ROOT/lib/apply_gate.sh"; apply_gate_require_extension_archives) 2>/dev/null; }
: > "$tmp/archives.log"
ENABLE_GNOME_EXTENSIONS=true ENABLE_DESKTOP_ICONS_NG=true ENABLE_SHOW_DESKTOP_PLUS=true ENABLE_RESOURCE_MONITOR=true \
  T_CACHE_RC=0 archives || fail 'verified archive cache refused by the gate'
[[ "$(cat "$tmp/archives.log")" == '--cache-check DING SHOW_DESKTOP_PLUS RESOURCE_MONITOR TILING_ASSISTANT' ]] ||
  fail "gate does not check the four enabled archives read-only: $(cat "$tmp/archives.log")"
if ENABLE_RESOURCE_MONITOR=true T_CACHE_RC=11 archives; then fail 'gate accepted a missing or invalid cached archive'; fi
: > "$tmp/archives.log"
ENABLE_GNOME_EXTENSIONS=false ENABLE_DESKTOP_ICONS_NG=true ENABLE_TILING_ASSISTANT=false T_CACHE_RC=0 archives || fail 'archive gate with Vitals only'
[[ -z "$(cat "$tmp/archives.log")" ]] || fail "disabled extensions still checked: $(cat "$tmp/archives.log")"
GNOME_POLISH_ENABLED=false ENABLE_RESOURCE_MONITOR=true T_CACHE_RC=0 archives
[[ "$(cat "$tmp/archives.log")" == '--cache-check RESOURCE_MONITOR' ]] || fail "polish disabled: $(cat "$tmp/archives.log")"

# 9. The kernel target: selected before the confirmation, selected again after
# it, and only an identical selection is handed to the modules.
kgate() {  # kgate FIRST SECOND: run the real gate functions with two selections
  (REPO_ROOT="$ROOT"; source "$ROOT/lib/constants.sh"
   is_true() { [[ "${1,,}" == true ]]; }; ui_error() { printf 'GATE-ERROR: %s\n' "$*"; }; ui_check() { printf '%s %s %s\n' "$@"; }
   source "$ROOT/lib/apply_gate.sh"; source "$ROOT/lib/kernel_lifecycle.sh"
   first="$1"; second="$2"; rm -f "$tmp/kprobe"
   # Selections run in command substitutions: the call count lives in a file.
   kernel_lifecycle_probe_latest_stable() { local v; if [[ ! -e "$tmp/kprobe" ]]; then : > "$tmp/kprobe"; v="$first"; else v="$second"; fi; [[ -n "$v" ]] || return "$EXIT_KERNEL_DEFERRED"; echo "$v"; }
   unset KERNEL_APPLY_TARGET
   apply_gate_require_kernel_target || exit $?
   apply_gate_confirm_kernel_target || exit $?
   printf 'EXPORTED=%s\n' "$(bash -c 'echo "${KERNEL_APPLY_TARGET:-}"')") 2>&1
}
K=7.3.9-400.vanilla.fc45.x86_64
out="$(kgate "$K" "$K")" || fail "identical kernel selections refused: $out"
grep -Fxq "EXPORTED=$K" <<<"$out" || fail "confirmed kernel target not exported to the modules: $out"
grep -Fq "this APPLY installs exactly $K" <<<"$out" || fail 'kernel target not shown before the confirmation'
rc=0; out="$(kgate "$K" 7.3.10-400.vanilla.fc45.x86_64)" || rc=$?
if [[ "$rc" != 50 ]] || ! grep -Fq 'The kernel target changed during the confirmation' <<<"$out"; then
  fail "a kernel target changed after confirmation was accepted (rc=$rc): $out"
fi
rc=0; out="$(kgate "$K" '')" || rc=$?
[[ "$rc" == 75 && "$out" != *EXPORTED=* ]] || fail "an unverifiable kernel after confirmation was accepted (rc=$rc): $out"
rc=0; out="$(kgate '' "$K")" || rc=$?
[[ "$rc" == 75 && "$out" != *'this APPLY installs'* && "$out" != *EXPORTED=* ]] || fail "an unverifiable kernel before confirmation did not stop the gate (rc=$rc): $out"

# 10. The Secure Boot check with the real detection (kernel_lifecycle_secure_boot_state)
# reading a fake mokutil: read-only, it never calls anything that changes the firmware.
mkdir -p "$tmp/sbbin"
cat > "$tmp/sbbin/mokutil" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$T_SB_LOG"
printf 'SecureBoot %s\n' "$T_SB_STATE"
SH
chmod +x "$tmp/sbbin/mokutil"
sbgate() {  # sbgate STATE -> rc of the real gate function, output in $out
  local rc=0
  out="$( (REPO_ROOT="$ROOT"; PATH="$tmp/sbbin:$PATH"; T_SB_STATE="$1"; T_SB_LOG="$tmp/mokutil.log"; export T_SB_STATE T_SB_LOG
     source "$ROOT/lib/constants.sh"; source "$ROOT/lib/common.sh"
     is_true() { [[ "${1,,}" == true ]]; }; ui_error() { printf 'GATE-ERROR: %s\n' "$*"; }
     source "$ROOT/lib/apply_gate.sh"; apply_gate_require_secure_boot_disabled) 2>&1)" || rc=$?
  return "$rc"
}
: > "$tmp/mokutil.log"
sbgate disabled || fail "real detection: Secure Boot disabled refused: $out"
rc=0; sbgate enabled || rc=$?
if [[ "$rc" != 50 ]] || ! grep -Fq 'Secure Boot is enabled' <<<"$out"; then fail "real detection: Secure Boot enabled not refused (rc=$rc): $out"; fi
[[ "$(sort -u "$tmp/mokutil.log")" == --sb-state ]] || fail "the gate ran mokutil for something else than reading the state: $(cat "$tmp/mokutil.log")"

echo 'apply gate behavior: PASS'
