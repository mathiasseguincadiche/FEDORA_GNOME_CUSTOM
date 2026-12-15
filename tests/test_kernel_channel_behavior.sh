#!/usr/bin/env bash
# Real helper execution of the kernel target selection (ADR 0027): the newest
# complete stable set of the authorized repositories, never ahead of kernel.org,
# never a pre-release, never a downgrade. DNF and rpm are fakes; the real-DNF
# counterpart is tests/test_kernel_selection_f45_behavior.sh.
# shellcheck disable=SC2317,SC2034,SC2329
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
fail() { echo "kernel channel behavior: FAIL: $*" >&2; exit 1; }
mkdir "$tmp/bin"
# FAKE_INVENTORY: "NAME VERSION-RELEASE.ARCH" lines published by the repositories.
cat > "$tmp/bin/dnf5" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${FAKE_DNF_LOG:-/dev/null}"
if [[ "$*" == *'repo list'* ]]; then
  [[ "${FAKE_NO_COPR:-0}" == 1 ]] && { printf 'repo id repo name\nfedora Fedora\n'; exit 0; }
  printf 'repo id repo name\nfedora Fedora\ncopr:copr.fedorainfracloud.org:group_kernel-vanilla:stable Stable\ncopr:copr.fedorainfracloud.org:group_kernel-vanilla:fedora Vanilla Fedora\ncopr:copr.fedorainfracloud.org:group_kernel-vanilla:mainline Mainline\n'
elif [[ "$*" == *repoquery* ]]; then
  [[ "${FAKE_REPO_DOWN:-0}" == 1 ]] && exit 1
  [[ "$*" == *fgc-probe-kernel-vanilla-fedora* ]] && exit 1   # a missing chroot must not hide the other repository
  args=("$@"); fmt=''; names=()
  for ((i = 0; i < ${#args[@]}; i++)); do
    if [[ "${args[i]}" == --qf ]]; then fmt="${args[i+1]}"; names=("${args[@]:i+2}"); break; fi
  done
  while read -r name vr; do
    [[ -n "$name" ]] || continue
    for wanted in "${names[@]}"; do
      [[ "$wanted" == "$name" ]] || continue
      if [[ "$fmt" == *$'\t'* ]]; then printf '%s\t%s\n' "$name" "$vr"; else printf '%s-%s\n' "$name" "$vr"; fi
    done
  done <<< "${FAKE_INVENTORY:-}"
fi
SH
cat > "$tmp/bin/rpm" <<'SH'
#!/usr/bin/env bash
printf '%s\n' ${FAKE_INSTALLED-7.2.8-200.vanilla.fc45.x86_64 7.2.9-200.vanilla.fc45.x86_64}
SH
chmod +x "$tmp/bin/"*
export PATH="$tmp/bin:$PATH"
source "$ROOT/lib/constants.sh"
REPO_ROOT="$ROOT"
source "$ROOT/lib/kernel_lifecycle.sh"
# The fixture kernels are 7.2.x to 7.4.x: their own floor keeps this test about
# the selection rather than the configured floor.
KERNEL_MIN_VERSION=7.2.2
command_exists() { command -v "$1" >/dev/null; }
ui_error() { printf 'KO %s\n' "$*" >&2; }
ui_check() { printf '%s %s %s\n' "$1" "$2" "$3"; }
publish() {  # publish RELEASE [PACKAGE...]: the five required packages by default
  local release="$1" name; shift
  (( $# > 0 )) || set -- kernel kernel-core kernel-modules kernel-modules-core kernel-modules-extra
  for name in "$@"; do FAKE_INVENTORY+="$name $release"$'\n'; done
}
select_ok() {  # select_ok EXPECTED: the selection prints EXPECTED only
  local out rc=0
  out="$(kernel_lifecycle_probe_latest_stable 2> "$tmp/err")" || rc=$?
  [[ "$rc" == 0 && "$out" == "$1" ]] || { cat "$tmp/err" >&2; fail "expected $1, got '${out}' rc=$rc"; }
}
select_deferred() {  # select_deferred MESSAGE
  local out rc=0
  out="$(kernel_lifecycle_probe_latest_stable 2> "$tmp/err")" || rc=$?
  [[ "$rc" == "$EXIT_KERNEL_DEFERRED" && -z "$out" ]] || { cat "$tmp/err" >&2; fail "expected a deferral, got '${out}' rc=$rc"; }
  grep -Fq -- "$1" "$tmp/err" || { cat "$tmp/err" >&2; fail "missing message: $1"; }
}
export FAKE_INVENTORY FAKE_INSTALLED
R() { printf '%s-%s.vanilla.fc45.x86_64\n' "$1" "${2:-400}"; }

echo '== channel'
unset KERNEL_CHANNEL
[[ "$(kernel_channel)" == vanilla ]]
for KERNEL_CHANNEL in cachyos mainline stable-rc custom; do
  if kernel_channel >/dev/null; then fail "channel $KERNEL_CHANNEL accepted"; fi
done
KERNEL_CHANNEL=vanilla
KERNEL_VANILLA_COPR=@kernel-vanilla/stable
kernel_channel_require_platform
[[ "$(kernel_lifecycle_channel_repo_id)" == copr:copr.fedorainfracloud.org:group_kernel-vanilla:stable ]]
mapfile -t repos < <(kernel_lifecycle_repo_ids)
[[ "${repos[*]}" == 'copr:copr.fedorainfracloud.org:group_kernel-vanilla:fedora copr:copr.fedorainfracloud.org:group_kernel-vanilla:stable' ]] || fail "repositories: ${repos[*]}"
[[ "$(kernel_lifecycle_expected_nevra_count)" == 5 ]]
[[ "$(kernel_lifecycle_latest_installed)" == "$(R 7.2.9 200)" ]]
[[ "$(kernel_lifecycle_previous_installed)" == "$(R 7.2.8 200)" ]]

echo '== 1. installation of the newest available stable'
kernel_lifecycle_upstream_latest() { printf '7.3.9\n'; }
FAKE_INVENTORY=''; publish "$(R 7.3.8)"; publish "$(R 7.3.9)"
select_ok "$(R 7.3.9)"
grep -Fq "OK Kernel target $(R 7.3.9) = kernel.org stable 7.3.9" "$tmp/err" || fail 'exact match not reported'
# Several builds of one version: the newest release.
publish "$(R 7.3.9 401)"
select_ok "$(R 7.3.9 401)"

echo '== 2. update to a newer stable'
FAKE_INSTALLED="$(R 7.3.8) $(R 7.3.9)"
kernel_lifecycle_upstream_latest() { printf '7.3.10\n'; }
publish "$(R 7.3.10)"
select_ok "$(R 7.3.10)"
kernel_lifecycle_is_upgrade "$(R 7.3.10)" || fail 'a newer stable is not an upgrade'

echo '== 3. COPR behind kernel.org: the newest available is installed and the lag reported'
kernel_lifecycle_upstream_latest() { printf '7.3.11\n'; }
select_ok "$(R 7.3.10)"
grep -Fq 'kernel.org stable 7.3.11 is not available yet' "$tmp/err" || fail 'lag not reported'
grep -Fq 'The next update selects 7.3.11 once it is published' "$tmp/err" || fail 'next step not explained'

echo '== 4. new stable series'
kernel_lifecycle_upstream_latest() { printf '7.4\n'; }      # kernel.org names X.Y, RPM X.Y.0
publish "$(R 7.4.0)"
select_ok "$(R 7.4.0)"
kernel_lifecycle_upstream_latest() { printf '7.4.1\n'; }
select_ok "$(R 7.4.0)"
FAKE_INVENTORY=''; publish "$(R 7.3.10)"
select_ok "$(R 7.3.10)"                                       # new series not packaged yet

echo '== 5. RC, linux-next and pre-releases numbered like a final release are refused'
kernel_lifecycle_upstream_latest() { printf '7.3.10\n'; }
FAKE_INVENTORY=''; publish "$(R 7.3.9)"
publish 7.4.0-0.rc7.20261214git1a2b3c.vanilla.fc45.x86_64
publish 7.4.0-0.0.next.20261215.453.vanilla.fc45.x86_64
publish "$(R 7.4.0 363)"                                       # ahead of kernel.org: a pre-release
publish 7.3.10-400.fc45.x86_64                                 # patched Fedora build, not vanilla
publish 7.3.10-400.vanilla.fc45.aarch64
select_ok "$(R 7.3.9)"
for release in 7.4.0-0.rc7.vanilla.fc45.x86_64 7.4.0-0.0.next.20261215.453.vanilla.fc45.x86_64 7.3.10-0.400.vanilla.fc45.x86_64; do
  if kernel_lifecycle_candidate_acceptable "$release" 7.4.1; then fail "pre-release accepted: $release"; fi
done
if kernel_lifecycle_candidate_acceptable "$(R 7.2.1)" 7.3.10; then fail 'release below the floor accepted'; fi
FAKE_INVENTORY=''; publish 7.4.0-0.rc7.vanilla.fc45.x86_64; publish "$(R 7.4.0 363)"
select_deferred 'No complete stable Kernel Vanilla stable set at or below kernel.org 7.3.10'
KERNEL_VANILLA_COPR=@kernel-vanilla/mainline
if kernel_lifecycle_probe_latest_stable 2>/dev/null; then fail 'mainline COPR accepted'; fi
KERNEL_VANILLA_COPR=@kernel-vanilla/stable

echo '== 6. incomplete set: each required package is identified, a count is no proof'
FAKE_INVENTORY=''; publish "$(R 7.3.9)"
publish "$(R 7.3.10)" kernel kernel-core kernel-modules kernel-modules-core kernel-devel
select_ok "$(R 7.3.9)"
grep -Fq "$(R 7.3.10) is incomplete in @kernel-vanilla/stable (missing: kernel-modules-extra)" "$tmp/err" || fail 'incomplete set not explained'
FAKE_INVENTORY=''; publish "$(R 7.3.10)" kernel kernel-core kernel-modules kernel-modules-core
select_deferred 'newest candidate 7.3.10-400.vanilla.fc45.x86_64 is incomplete'
t="$(R 7.3.10)"
kernel_lifecycle_manifest_complete "$t" kernel-"$t" kernel-core-"$t" kernel-modules-"$t" kernel-modules-core-"$t" kernel-modules-extra-"$t" perf-"$t" || fail 'complete manifest refused'
for bad in "kernel-$t kernel-core-$t kernel-modules-$t kernel-modules-core-$t kernel-modules-core-$t" \
           "kernel-$t kernel-core-$t kernel-modules-$t kernel-modules-core-$t kernel-modules-extra-$(R 7.3.9)" \
           "kernel-$t kernel-core-$t kernel-modules-$t kernel-modules-core-$t kernel-modules-extra-$t kernel-modules-extra-$t" \
           "kernel-$t kernel-core-$t kernel-modules-$t kernel-modules-core-$t kernel-modules-extra-$t kernel-devel-$t"; do
  # shellcheck disable=SC2086
  if kernel_lifecycle_manifest_complete "$t" $bad; then fail "manifest accepted: $bad"; fi
done

echo '== 7. a package disappears after validation: no other kernel is selected'
FAKE_INVENTORY=''; publish "$(R 7.3.9)"; publish "$(R 7.3.10)"
kernel_lifecycle_target_still_available "$(R 7.3.10)" 2> "$tmp/err" || fail 'available target refused'
FAKE_INVENTORY=''; publish "$(R 7.3.9)"; publish "$(R 7.3.10)" kernel kernel-core kernel-modules kernel-modules-extra
rc=0; kernel_lifecycle_target_still_available "$(R 7.3.10)" > "$tmp/out" 2> "$tmp/err" || rc=$?
[[ "$rc" == "$EXIT_KERNEL_DEFERRED" && ! -s "$tmp/out" ]] || fail "vanished package not refused (rc=$rc)"
grep -Fq 'is no longer complete in @kernel-vanilla/stable (missing: kernel-modules-core)' "$tmp/err" || fail 'vanished package not named'
rc=0; kernel_lifecycle_target_still_available 7.4.0-0.rc7.vanilla.fc45.x86_64 2>/dev/null || rc=$?
[[ "$rc" == "$EXIT_SECURITY_BLOCK" ]] || fail 'a pre-release target was accepted for installation'
# A complete final set newer than kernel.org (7.3.10 here) is refused as an
# explicit target too; an unreadable kernel.org defers it.
FAKE_INVENTORY=''; publish "$(R 7.3.10)"; publish "$(R 7.3.11)"
rc=0; kernel_lifecycle_target_still_available "$(R 7.3.11)" 2> "$tmp/err" || rc=$?
[[ "$rc" == "$EXIT_SECURITY_BLOCK" ]] || fail "a target above kernel.org was accepted (rc=$rc)"
grep -Fq 'newer than kernel.org stable 7.3.10' "$tmp/err" || fail 'ceiling refusal not explained'
kernel_lifecycle_upstream_latest() { return 1; }
rc=0; kernel_lifecycle_target_still_available "$(R 7.3.10)" 2> "$tmp/err" || rc=$?
[[ "$rc" == "$EXIT_KERNEL_DEFERRED" ]] || fail "an unverifiable ceiling did not defer the target (rc=$rc)"
kernel_lifecycle_upstream_latest() { printf '7.3.10\n'; }

echo '== 8. repository or kernel.org unavailable: deferred, nothing selected'
FAKE_INVENTORY=''; publish "$(R 7.3.10)"
FAKE_REPO_DOWN=1 select_deferred 'The kernel is not changed'
kernel_lifecycle_upstream_latest() { return 1; }
select_deferred 'Cannot read the kernel.org stable release feed'
kernel_lifecycle_upstream_latest() { printf '7.3.10\n'; }

echo '== 9. no automatic downgrade'
FAKE_INSTALLED="$(R 7.3.9) $(R 7.3.10)"
if kernel_lifecycle_is_upgrade "$(R 7.3.10)"; then fail 'reinstalling N counted as an upgrade'; fi
if kernel_lifecycle_is_upgrade "$(R 7.3.9)"; then fail 'a downgrade counted as an upgrade'; fi
kernel_lifecycle_is_upgrade "$(R 7.3.10 401)" || fail 'a newer build of N is not an upgrade'
FAKE_INSTALLED=''
kernel_lifecycle_is_upgrade "$(R 7.3.9)" || fail 'first installation not an upgrade'

echo '== first APPLY: public repositories read through --repofrompath only'
export FAKE_DNF_LOG="$tmp/dnf.log"; : > "$FAKE_DNF_LOG"
FAKE_INVENTORY=''; publish "$(R 7.3.10)"
FAKE_NO_COPR=1 KERNEL_DNF_RELEASE=45 select_ok "$(R 7.3.10)"
grep -Fq -- '--repofrompath=fgc-probe-kernel-vanilla-stable,https://download.copr.fedorainfracloud.org/results/@kernel-vanilla/stable/fedora-45-x86_64/' "$FAKE_DNF_LOG"
if grep -Eq 'copr enable|(^| )install( |$)|config-manager' "$FAKE_DNF_LOG"; then fail 'the probe changed the system'; fi
unset FAKE_DNF_LOG

echo '== install-latest: exact manifest and installed packages verified'
# Mutating helpers are stubs; the real DNF path is in the F45 test. Here DNF
# may lose a package between the checks, or report success without it.
(
  export FAKE_DNF_LOG="$tmp/dnf.log"; : > "$FAKE_DNF_LOG"
  for f in require_install_gate ensure_tooling_and_repo ensure_dnf_retention ensure_fedora_fallback \
           pin_target set_latest_default prune_old write_state; do
    eval "kernel_lifecycle_$f() { return 0; }"
  done
  sudo() { "$@"; }
  is_true() { [[ "$1" == true ]]; }
  T_RPMDB="$(R 7.3.9)"
  rpm() {  # installed kernel-core releases, then exact NEVRA queries
    if [[ "$1 $2" == '-q --qf' ]]; then printf '%s\n' "$T_RPMDB"; return 0; fi
    [[ "${T_RPM_LOST:-}" != "$2" ]] && [[ "$2" == *-"$(R 7.3.10)" ]]
  }
  T_RPM_LOST="kernel-modules-extra-$(R 7.3.10)"
  FAKE_INVENTORY=''; publish "$(R 7.3.10)"
  rc=0; kernel_lifecycle_install_latest "$(R 7.3.10)" > "$tmp/out" 2>&1 || rc=$?
  [[ "$rc" == "$EXIT_POSTCHECK_FAILED" ]] && grep -Fq "not installed after the transaction: kernel-modules-extra-$(R 7.3.10)" "$tmp/out" ||
    fail "a package missing after the transaction was not detected (rc=$rc): $(cat "$tmp/out")"
  grep -Eq "(^| )install kernel-$(R 7.3.10) kernel-core-$(R 7.3.10) " "$FAKE_DNF_LOG" || fail 'DNF did not receive the exact NEVRA manifest'
  # Validated target lost one package before the manifest: nothing installed.
  : > "$FAKE_DNF_LOG"; T_RPM_LOST=''
  kernel_lifecycle_target_still_available() { return 0; }
  FAKE_INVENTORY=''; publish "$(R 7.3.10)" kernel kernel-core kernel-modules kernel-modules-core
  rc=0; kernel_lifecycle_install_latest "$(R 7.3.10)" > "$tmp/out" 2>&1 || rc=$?
  [[ "$rc" == "$EXIT_KERNEL_DEFERRED" ]] || fail "incomplete manifest accepted (rc=$rc): $(cat "$tmp/out")"
  if grep -Eq '(^| )install ' "$FAKE_DNF_LOG"; then fail 'an incomplete kernel set reached DNF'; fi
  # install-latest TARGET above kernel.org: refused before any change.
  : > "$FAKE_DNF_LOG"
  # shellcheck source=/dev/null  # the real check again, in place of the stub above
  source <(sed -n '/^kernel_lifecycle_target_still_available() {/,/^}/p' "$ROOT/lib/kernel_lifecycle.sh")
  FAKE_INVENTORY=''; publish "$(R 7.3.11)"
  rc=0; kernel_lifecycle_install_latest "$(R 7.3.11)" > "$tmp/out" 2>&1 || rc=$?
  [[ "$rc" == "$EXIT_SECURITY_BLOCK" ]] || fail "install-latest accepted a target above kernel.org (rc=$rc): $(cat "$tmp/out")"
  if grep -Eq '(^| )install ' "$FAKE_DNF_LOG"; then fail 'a target above kernel.org reached DNF'; fi
) || exit 1

python3 - "$ROOT" <<'PY'
import importlib.util, pathlib, sys
spec = importlib.util.spec_from_file_location("upstream", pathlib.Path(sys.argv[1]) / "scripts/kernel/upstream-release.py")
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
def feed(version, moniker="stable"):
    return {"latest_stable": {"version": version}, "releases": [{"version": version, "moniker": moniker, "iseol": False}]}
assert m.latest_stable(feed("7.2.9")) == "7.2.9"
assert m.latest_stable(feed("7.3", "mainline")) == "7.3"
for payload in (feed("7.3-rc6"), feed("7.3.0-rc1"), feed("7.2.9", "linux-next"), {"latest_stable": {"version": "7.2.9"}, "releases": []}):
    try: m.latest_stable(payload)
    except (ValueError, KeyError): pass
    else: raise AssertionError("non-final or missing upstream release accepted")
PY
echo 'kernel channel behavior: PASS'
