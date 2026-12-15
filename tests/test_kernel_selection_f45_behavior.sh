#!/usr/bin/env bash
# Real Fedora 45 dnf5 and rpm against the kernel target selection and the exact
# installation of lib/kernel_lifecycle.sh (ADR 0027). Two local repositories carry
# the real COPR repository ids (stable and its fedora dependency), a third one the
# mainline id; the packages are empty fixture builds of the five kernel packages.
# Host gates, GRUB and the Fedora fallback are stubbed; DNF, rpm, the versionlock
# pin and the retention are real. Run as root in a disposable Fedora 45 container.
# shellcheck disable=SC2317,SC2329,SC2034
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "kernel selection F45 behavior: FAIL: $*" >&2; exit 1; }
(( EUID == 0 )) || fail 'must run as root in a disposable Fedora 45 container'
[[ "$(rpm -E '%fedora')" == 45 ]] || fail 'Fedora 45 is required'
dnf5 config-manager --help >/dev/null 2>&1 || { echo 'missing test prerequisite: dnf5-plugins (config-manager)' >&2; exit 1; }
for tool in rpmbuild createrepo_c dnf5 python3; do command -v "$tool" >/dev/null || fail "missing test prerequisite: $tool"; done
rpm -qa 'kernel-core' | grep vanilla >/dev/null && fail 'a vanilla kernel is already installed here; use a disposable container'

tmp="$(mktemp -d)"
lock=/etc/dnf/versionlock.toml
repo_file=/etc/yum.repos.d/fgc-kernel-selection-test.repo
override_file=/etc/dnf/repos.override.d/99-fgc-kernel-selection-test.repo
[[ ! -e "$lock" ]] || cp -p "$lock" "$tmp/versionlock.orig"
cp -p /etc/dnf/dnf.conf "$tmp/dnf.conf.orig"   # the real retention step sets installonly_limit
cleanup() {
  local -a fixtures=()
  mapfile -t fixtures < <(rpm -qa --qf '%{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}\n' 'kernel*' 'perf' | grep -E '[.]vanilla[.]fc45[.]|-9999[.]fc45[.]' || true)
  (( ${#fixtures[@]} == 0 )) || rpm -e --nodeps "${fixtures[@]}" >/dev/null 2>&1 || true
  dnf5 offline clean >/dev/null 2>&1 || true
  rm -f "$repo_file" "$override_file"
  cp -p "$tmp/dnf.conf.orig" /etc/dnf/dnf.conf
  if [[ -e "$tmp/versionlock.orig" ]]; then cp -p "$tmp/versionlock.orig" "$lock"; else rm -f "$lock"; fi
  rm -rf -- "$tmp"
}
trap cleanup EXIT

# --- Fixture packages: one spec, the five required packages plus perf.
srv="$tmp/srv"; mkdir -p "$srv/stable" "$srv/fedora" "$srv/mainline" "$tmp/builds"
build() {  # build VERSION RELEASE: tmp/builds/VERSION-RELEASE/*.rpm
  local version="$1" release="$2" top="$tmp/rb-$1-$2" sub
  mkdir -p "$top/SPECS"
  { printf 'Name: kernel\nVersion: %s\nRelease: %s\nSummary: fixture\nLicense: GPL-2.0-only\n' "$version" "$release"
    printf '%%description\nfixture\n%%files\n'
    # Like Fedora's kernels: DNF keeps several versions side by side (installonly).
    for sub in core modules modules-core modules-extra; do
      printf '%%package %s\nSummary: fixture\nProvides: installonlypkg(%s)\n%%description %s\nfixture\n%%files %s\n' \
        "$sub" "$([[ "$sub" == core ]] && echo kernel || echo kernel-module)" "$sub" "$sub"
    done
    printf '%%package -n perf\nSummary: fixture\n%%description -n perf\nfixture\n%%files -n perf\n'
  } > "$top/SPECS/kernel.spec"
  rpmbuild --quiet -bb --define "_topdir $top" --define '_build_id_links none' --define 'debug_package %{nil}' \
    "$top/SPECS/kernel.spec" >/dev/null 2>&1 || fail "rpmbuild $version-$release"
  mkdir -p "$tmp/builds/$version-$release"
  cp "$top"/RPMS/x86_64/*.rpm "$tmp/builds/$version-$release/"
}
publish() {  # publish REPO VERSION RELEASE [PACKAGE...]: all packages by default
  local repo="$1" version="$2" release="$3" name; shift 3
  [[ -d "$tmp/builds/$version-$release" ]] || build "$version" "$release"
  if (( $# == 0 )); then cp "$tmp/builds/$version-$release"/*.rpm "$srv/$repo/"
  else for name in "$@"; do cp "$tmp/builds/$version-$release/$name-$version-$release.x86_64.rpm" "$srv/$repo/"; done; fi
}
withdraw() { rm -f "$srv/$1/$2-$3-$4.x86_64.rpm"; }   # withdraw REPO NAME VERSION RELEASE
refresh() { local d; for d in stable fedora mainline; do createrepo_c --quiet "$srv/$d" >/dev/null; done; }
{
  for d in stable fedora mainline; do
    printf '[copr:copr.fedorainfracloud.org:group_kernel-vanilla:%s]\nname=fixture %s\nbaseurl=file://%s/%s\nenabled=1\ngpgcheck=0\nmetadata_expire=0\n\n' "$d" "$d" "$srv" "$d"
  done
} > "$repo_file"

# --- The library, with the host surroundings stubbed.
REPO_ROOT="$ROOT"
source "$ROOT/lib/constants.sh"
source "$ROOT/lib/kernel_lifecycle.sh"
KERNEL_MIN_VERSION=7.3.8
command_exists() { command -v "$1" >/dev/null; }
is_true() { [[ "${1,,}" == true ]]; }
ui_error() { printf 'KO %s\n' "$*" >&2; }
ui_check() { printf '%s %s %s\n' "$1" "$2" "$3"; }
sudo() { "$@"; }
kernel_lifecycle_upstream_latest() { printf '%s\n' "$UPSTREAM"; }
kernel_lifecycle_require_install_gate() { :; }
kernel_lifecycle_ensure_tooling_and_repo() { kernel_lifecycle_channel_repo_id >/dev/null; }
kernel_lifecycle_ensure_fedora_fallback() { :; }
kernel_lifecycle_set_latest_default() { printf 'default=%s\n' "$(kernel_lifecycle_latest_installed)" >> "$tmp/grub.log"; }
kernel_lifecycle_write_state() { :; }
R() { printf '%s-400.vanilla.fc45.x86_64\n' "$1"; }
install_latest() {  # install_latest EXPECTED_RC [TARGET]
  local rc=0
  kernel_lifecycle_install_latest "${2:-}" > "$tmp/out" 2>&1 || rc=$?
  [[ "$rc" == "$1" ]] || { cat "$tmp/out" >&2; fail "install-latest ${2:-}: expected rc=$1, got $rc"; }
}
installed() { mapfile -t got < <(kernel_lifecycle_installed_releases); printf '%s\n' "${got[*]}"; }
pinned() { python3 -I -c 'import sys,tomllib; d=tomllib.load(open(sys.argv[1],"rb")); print(sorted({c["value"] for p in d.get("packages",[]) for c in p.get("conditions",[]) if c["key"]=="evr"}))' "$lock"; }
REL=400.vanilla.fc45

echo '== 0. DNF retention: room for N, N-1, the Fedora fallback and the new kernel'
kernel_lifecycle_ensure_dnf_retention > "$tmp/out" 2>&1 || { cat "$tmp/out" >&2; fail 'DNF retention not set'; }
[[ "$(kernel_lifecycle_dnf_limit)" == 4 ]] || fail "installonly_limit=$(kernel_lifecycle_dnf_limit), expected 4"

echo '== 1. installation of the newest available stable'
UPSTREAM=7.3.9
publish fedora 7.3.8 "$REL"; publish fedora 7.3.9 "$REL"; refresh
[[ "$(kernel_lifecycle_probe_latest_stable 2>/dev/null)" == "$(R 7.3.9)" ]] || fail 'probe did not select 7.3.9'
install_latest 0
[[ "$(installed)" == "$(R 7.3.9)" ]] || fail "installed: $(installed)"
for name in kernel kernel-core kernel-modules kernel-modules-core kernel-modules-extra perf; do
  rpm -q "$name-$(R 7.3.9)" >/dev/null || fail "$name of the manifest not installed"
done
[[ "$(pinned)" == "['0:7.3.9-$REL']" ]] || fail "versionlock not bound to the target: $(pinned)"
echo '  ok: the exact manifest of 7.3.9 is installed and pinned'

echo '== 2. update to a newer stable (stable repository, fedora dependency kept)'
UPSTREAM=7.3.10
publish stable 7.3.10 "$REL"; refresh
install_latest 0
[[ "$(installed)" == "$(R 7.3.9) $(R 7.3.10)" ]] || fail "N/N-1 after update: $(installed)"
echo '  ok: 7.3.10 installed as N, 7.3.9 kept as N-1'

echo '== 3. COPR behind kernel.org: the newest available is kept, the lag reported'
UPSTREAM=7.3.11
install_latest 0
grep -Fq 'kernel.org stable 7.3.11 is not available yet' "$tmp/out" || { cat "$tmp/out" >&2; fail 'lag not reported'; }
grep -Fq "N=$(R 7.3.10) is already the newest available stable" "$tmp/out" || fail 'no-op not reported'
[[ "$(installed)" == "$(R 7.3.9) $(R 7.3.10)" ]] || fail "lag changed the kernels: $(installed)"
echo '  ok: kernel.org 7.3.11 missing from the COPR does not block, nothing reinstalled'

echo '== 4. new stable series (kernel.org X.Y, RPM X.Y.0); N-1 retention prunes the oldest'
UPSTREAM=7.4
publish stable 7.4.0 "$REL"; refresh
install_latest 0
[[ "$(installed)" == "$(R 7.3.10) $(R 7.4.0)" ]] || fail "series change: $(installed)"
rpm -q "kernel-core-$(R 7.3.9)" >/dev/null 2>&1 && fail 'retention kept a third upstream kernel'
echo '  ok: 7.4.0 installed, N-1=7.3.10, 7.3.9 removed by the retention'

echo '== 5. RC, pre-releases numbered like a final release, and the mainline repository'
UPSTREAM=7.4.1
publish stable 7.4.1 0.rc1.vanilla.fc45                   # Fedora pre-release numbering
publish stable 7.5.0 363.vanilla.fc45                     # ahead of kernel.org
publish mainline 7.4.1 "$REL"                              # excluded repository
refresh
[[ "$(kernel_lifecycle_probe_latest_stable 2>/dev/null)" == "$(R 7.4.0)" ]] || fail 'a pre-release or the mainline repository was selected'
install_latest 0
[[ "$(installed)" == "$(R 7.3.10) $(R 7.4.0)" ]] || fail "pre-release installed: $(installed)"
lock_before="$(pinned)"
install_latest "$EXIT_SECURITY_BLOCK" 7.5.0-363.vanilla.fc45.x86_64           # complete, explicit, above kernel.org
grep -Fq 'newer than kernel.org stable 7.4.1' "$tmp/out" || { cat "$tmp/out" >&2; fail 'explicit target above kernel.org not refused'; }
[[ "$(installed)" == "$(R 7.3.10) $(R 7.4.0)" && "$(pinned)" == "$lock_before" ]] || fail 'explicit target above kernel.org changed the system'
echo '  ok: 7.4.1-0.rc1, 7.5.0 (ahead of kernel.org) and mainline 7.4.1 never selected, 7.5.0 refused as an explicit target'

echo '== 6. incomplete set: the newest complete set is selected'
publish fedora 7.4.1 "$REL" kernel kernel-core kernel-modules kernel-modules-core perf
refresh
kernel_lifecycle_probe_latest_stable > "$tmp/sel" 2> "$tmp/err" || fail 'selection failed'
[[ "$(cat "$tmp/sel")" == "$(R 7.4.0)" ]] || fail 'an incomplete set was selected'
grep -Fq "$(R 7.4.1) is incomplete in @kernel-vanilla/stable (missing: kernel-modules-extra)" "$tmp/err" || { cat "$tmp/err" >&2; fail 'missing package not named'; }
echo '  ok: 7.4.1 without kernel-modules-extra refused, 7.4.0 kept'

echo '== 7. a package disappears after validation'
publish fedora 7.4.1 "$REL" kernel-modules-extra; refresh
target="$(kernel_lifecycle_probe_latest_stable 2>/dev/null)"
[[ "$target" == "$(R 7.4.1)" ]] || fail "complete 7.4.1 not selected: $target"
lock_before="$(pinned)"
withdraw fedora kernel-modules-core 7.4.1 "$REL"; refresh
install_latest "$EXIT_KERNEL_DEFERRED" "$target"
grep -Fq "The validated kernel target $target is no longer complete" "$tmp/out" || { cat "$tmp/out" >&2; fail 'vanished package not reported'; }
[[ "$(installed)" == "$(R 7.3.10) $(R 7.4.0)" && "$(pinned)" == "$lock_before" ]] || fail 'something changed after the refusal'
echo '  ok: the confirmed target is refused, nothing installed, no other kernel selected'

echo '== 8. repositories unavailable: deferred, the kernel is not changed'
sed -i "s|baseurl=file://$srv/|baseurl=file://$tmp/gone/|" "$repo_file"
rc=0; kernel_lifecycle_probe_latest_stable > "$tmp/sel" 2> "$tmp/err" || rc=$?
[[ "$rc" == "$EXIT_KERNEL_DEFERRED" && ! -s "$tmp/sel" ]] || fail "unavailable repositories not deferred (rc=$rc)"
install_latest "$EXIT_KERNEL_DEFERRED"
[[ "$(installed)" == "$(R 7.3.10) $(R 7.4.0)" ]] || fail 'unavailable repositories changed the kernels'
sed -i "s|baseurl=file://$tmp/gone/|baseurl=file://$srv/|" "$repo_file"
echo '  ok: no verifiable repository, no kernel change'

echo '== 9. no automatic downgrade'
rm -f "$srv"/stable/*7.4.0-* "$srv"/stable/*7.4.1-* "$srv"/stable/*7.5.0-* "$srv"/fedora/*7.4.1-*; refresh
UPSTREAM=7.4.1
[[ "$(kernel_lifecycle_probe_latest_stable 2>/dev/null)" == "$(R 7.3.10)" ]] || fail 'withdrawn series still selected'
install_latest 0
grep -Fq 'no reinstall, no downgrade' "$tmp/out" || { cat "$tmp/out" >&2; fail 'downgrade decision not reported'; }
[[ "$(installed)" == "$(R 7.3.10) $(R 7.4.0)" ]] || fail "downgrade or removal happened: $(installed)"
[[ "$(pinned)" == "['0:7.4.0-$REL']" ]] || fail "versionlock moved off the installed N: $(pinned)"
echo '  ok: an older repository target leaves N=7.4.0 installed and pinned'

echo '== 10/11. retention keeps the Fedora fallback and never removes the running kernel'
FALLBACK=7.3.5-9999.fc45.x86_64                               # a signed Fedora kernel stand-in
build 7.3.5 9999.fc45
rpm -i --nodeps --nosignature --oldpackage "$tmp/builds/7.3.5-9999.fc45"/kernel{,-core,-modules,-modules-core,-modules-extra}-7.3.5-9999.fc45.x86_64.rpm
[[ "$(kernel_lifecycle_fedora_fallback)" == "$FALLBACK" ]] || fail 'Fedora fallback not recognised'
UPSTREAM=7.4.2
publish stable 7.4.2 "$REL"; refresh
uname() { if [[ "${1:-}" == -r ]]; then R 7.3.10; else command uname "$@"; fi; }   # N-1 is running
# Fedora's default retention (3) would remove the fallback, the oldest kernel:
# install-latest itself must restore the project retention before installing.
cp -p "$tmp/dnf.conf.orig" /etc/dnf/dnf.conf
[[ "$(kernel_lifecycle_dnf_limit)" != 4 ]] || fail 'fixture dnf.conf already holds the project retention'
install_latest "$EXIT_POSTCHECK_FAILED"
[[ "$(kernel_lifecycle_dnf_limit)" == 4 ]] || fail 'install-latest did not set the DNF retention'
grep -Fq "$(R 7.3.10) is running; it is removed after the next boot" "$tmp/out" || { cat "$tmp/out" >&2; fail 'running kernel protection not reported'; }
[[ "$(installed)" == "$(R 7.3.10) $(R 7.4.0) $(R 7.4.2)" ]] || fail "running kernel removed: $(installed)"
rpm -q "kernel-core-$FALLBACK" >/dev/null || fail 'Fedora fallback removed'
unset -f uname                                                # boot on N, then the retention converges
kernel_lifecycle_prune_old > "$tmp/out" 2>&1 || { cat "$tmp/out" >&2; fail 'retention after booting N failed'; }
[[ "$(installed)" == "$(R 7.4.0) $(R 7.4.2)" ]] || fail "N/N-1 after reboot: $(installed)"
rpm -q "kernel-core-$FALLBACK" >/dev/null || fail 'Fedora fallback removed by the retention'
echo '  ok: N/N-1 plus the Fedora fallback; the running kernel is removed only once another one is booted'

echo '== 12. system update: real DNF5 offline transaction checked against the manifest'
# Only the fixture repositories stay enabled, so the offline transaction holds
# nothing but the kernel set (and perf). Host gates, backup and Steam are stubbed.
dnf5 -q repo list --enabled | awk 'NR > 1 && $1 !~ /^copr:copr.fedorainfracloud.org:group_kernel-vanilla:/ {printf "[%s]\nenabled=0\n", $1}' > "$override_file"
offline=/usr/lib/sysimage/libdnf5/offline/transaction.json
prepare() {  # prepare [HOOK]: real prepare_dnf_offline dnf-only; HOOK runs once the target is pinned
  (
    export XDG_RUNTIME_DIR="$tmp/runtime" RUN_ID="f45-update-$RANDOM"
    mkdir -p "$tmp/runtime" "$tmp/state" "$tmp/reports" "$tmp/logs"
    STATE_ROOT="$tmp/state"; REPORT_ROOT="$tmp/reports"; LOG_DIR="$tmp/logs"; MAIN_LOG="$LOG_DIR/main.log"
    # shellcheck disable=SC1090  # every function of the real entrypoint, without its dispatcher
    source <(sed -e 's/^engine_bootstrap$/engine_load_libraries; config_load/' -e '/^mode="\${1:---check}"$/,$d' \
      -e "s|^REPO_ROOT=.*|REPO_ROOT='$ROOT'|" "$ROOT/scripts/maintenance/update-system.sh")
    UPDATE_STATE_FILE="$tmp/update.status"
    KERNEL_MIN_VERSION=7.3.8
    sudo() { "$@"; }
    update_current_boot_id() { echo 00000000-0000-4000-8000-000000000001; }
    update_steam_repository_flag() { :; }
    kernel_lifecycle_upstream_latest() { printf '%s\n' "$UPSTREAM"; }
    kernel_lifecycle_require_host_gate() { :; }
    kernel_lifecycle_ensure_tooling_and_repo() { kernel_lifecycle_channel_repo_id >/dev/null; }
    if [[ -n "${1:-}" ]]; then
      eval "$(declare -f kernel_lifecycle_pin_target | sed '1s/kernel_lifecycle_pin_target/real_pin_target/')"
      kernel_lifecycle_pin_target() { real_pin_target "$@" && $HOOK; }
    fi
    prepare_dnf_offline dnf-only
  ) > "$tmp/out" 2>&1
}
state() { awk -F= -v k="$1" '$1 == k {print $2}' "$tmp/update.status"; }
staged() { python3 -I -c 'import json,sys; print("\n".join(sorted(r["action"]+" "+r["nevra"] for r in json.load(open(sys.argv[1]))["rpms"])))' "$offline"; }
reset_offline() { dnf5 offline clean >/dev/null 2>&1; rm -f "$tmp/update.status"; }

UPSTREAM=7.4.3
publish fedora 7.4.3 "$REL"; refresh
rpm -q "perf-$(R 7.4.2)" >/dev/null || fail 'perf of N not installed before the update'
prepare || { cat "$tmp/out" >&2; fail 'update with an installed perf failed'; }
staged > "$tmp/staged"
for line in "Install kernel-core-$(R 7.4.3)" "Upgrade perf-$(R 7.4.3)"; do
  grep -Fxq "$line" "$tmp/staged" || { cat "$tmp/staged" >&2; fail "unexpected DNF5 transaction format: no '$line'"; }
done
if grep -Eq ' [a-z0-9-]+-[0-9]+:' "$tmp/staged"; then fail 'DNF5 wrote an epoch for an epoch-0 package'; fi
[[ "$(state kernel_target)" == "$(R 7.4.3)" && "$(state kernel_deferred)" == false ]] || { cat "$tmp/out" >&2; fail 'a complete transaction (perf as Upgrade) was refused'; }
echo '  ok: kernel packages staged as Install/Upgrade, installed perf as Upgrade, no epoch: target kept'

reset_offline
rpm -e --nodeps "perf-$(R 7.4.2)"
prepare || { cat "$tmp/out" >&2; fail 'update without perf failed'; }
staged > "$tmp/staged"
if grep -Fq perf "$tmp/staged"; then fail 'upgrade --offline added a perf that was not installed'; fi
[[ "$(state kernel_target)" == "$(R 7.4.3)" && "$(state kernel_deferred)" == false ]] || { cat "$tmp/out" >&2; fail 'a missing optional perf deferred the kernel'; }
echo '  ok: perf not installed is not required'

reset_offline
HOOK="eval rm -f $srv/fedora/kernel-modules-extra-$(R 7.4.3).rpm; refresh"
prepare hook || { cat "$tmp/out" >&2; fail 'an incomplete staged transaction aborted the other updates'; }
grep -Fq "lacks part of the $(R 7.4.3) kernel set" "$tmp/out" || { cat "$tmp/out" >&2; fail 'incomplete staged transaction not detected'; }
[[ "$(state kernel_target)" == none && "$(state kernel_deferred)" == true ]] || fail 'incomplete staged transaction not deferred'
if [[ -e "$offline" ]] && grep -Fq "$(R 7.4.3)" <(staged); then fail 'part of the kernel set is still staged'; fi
[[ "$(pinned)" == "['0:7.4.2-$REL']" ]] || fail "versionlock not restored to N: $(pinned)"
echo '  ok: package withdrawn after validation: transaction cleaned, kernel deferred, N kept'

reset_offline
publish fedora 7.4.3 "$REL" kernel-modules-extra; refresh
HOOK="eval rm -f $srv/fedora/*-$(R 7.4.3).rpm; refresh"
prepare hook || { cat "$tmp/out" >&2; fail 'a missing staged transaction aborted the update'; }
grep -Fq "is missing or lacks part of the $(R 7.4.3) kernel set" "$tmp/out" || { cat "$tmp/out" >&2; fail 'missing transaction despite a new target not detected'; }
[[ "$(state kernel_target)" == none && "$(state kernel_deferred)" == true ]] || fail 'missing transaction not recorded as a deferred kernel'
[[ "$(pinned)" == "['0:7.4.2-$REL']" ]] || fail "versionlock not restored to N: $(pinned)"
[[ "$(installed)" == "$(R 7.4.0) $(R 7.4.2)" ]] || fail "the update changed the kernels: $(installed)"
echo '  ok: nothing staged although 7.4.3 was selected: never reported as a kernel update, N kept'
reset_offline

echo 'kernel selection F45 behavior: PASS'
