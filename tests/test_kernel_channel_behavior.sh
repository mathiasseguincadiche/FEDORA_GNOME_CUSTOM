#!/usr/bin/env bash
# Real helper execution: reject obsolete/custom channels, stale RPMs and RCs.
# shellcheck disable=SC2317,SC2034,SC2329
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"
cat > "$tmp/bin/dnf5" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${FAKE_DNF_LOG:-/dev/null}"
if [[ "$*" == *'repo list'* ]]; then
  [[ "${FAKE_NO_COPR:-0}" == 1 ]] && { printf 'repo id repo name\nfedora Fedora\n'; exit 0; }
  printf 'repo id repo name\nfedora Fedora\ncopr:copr.fedorainfracloud.org:group_kernel-vanilla:stable Stable\ncopr:copr.fedorainfracloud.org:group_kernel-vanilla:stable-rc RC\n'
elif [[ "$*" == *repoquery* ]]; then
  [[ "$*" == *fgc-probe-kernel-vanilla-fedora* ]] && exit 1   # missing chroot must not hide the other repo
  [[ "$*" == *'--repofrompath='*'@kernel-vanilla/stable/fedora-44-x86_64/'* || "$*" != *repofrompath* ]] || exit 1
  printf '%s\n' "${FAKE_CANDIDATE:-7.2.9-200.vanilla.fc44.x86_64}"
fi
SH
cat > "$tmp/bin/rpm" <<'SH'
#!/usr/bin/env bash
printf '7.2.8-200.vanilla.fc44.x86_64\n7.2.9-200.vanilla.fc44.x86_64\n'
SH
chmod +x "$tmp/bin/"*
export PATH="$tmp/bin:$PATH"
source "$ROOT/lib/constants.sh"
REPO_ROOT="$ROOT"
source "$ROOT/lib/kernel_lifecycle.sh"
# The fixture kernels are 7.2.x: their own floor, below them, keeps this test
# about the selection logic rather than the configured floor.
KERNEL_MIN_VERSION=7.2.2
command_exists() { command -v "$1" >/dev/null; }
ui_error() { printf '%s\n' "$*" >&2; }
unset KERNEL_CHANNEL
[[ "$(kernel_channel)" == vanilla ]]
for KERNEL_CHANNEL in cachyos mainline stable-rc custom; do
  if kernel_channel >/dev/null; then exit 1; fi
done
KERNEL_CHANNEL=vanilla
KERNEL_VANILLA_COPR=@kernel-vanilla/stable
kernel_channel_require_platform
[[ "$(kernel_lifecycle_channel_repo_id)" == copr:copr.fedorainfracloud.org:group_kernel-vanilla:stable ]]
[[ "$(kernel_lifecycle_expected_nevra_count)" == 5 ]]
[[ "$(kernel_lifecycle_latest_installed)" == 7.2.9-200.vanilla.fc44.x86_64 ]]
[[ "$(kernel_lifecycle_previous_installed)" == 7.2.8-200.vanilla.fc44.x86_64 ]]
kernel_lifecycle_upstream_latest() { printf '7.2.9\n'; }
[[ "$(kernel_lifecycle_resolve_latest_stable)" == 7.2.9-200.vanilla.fc44.x86_64 ]]
# The repo can publish a numerically higher 7.3.0 (pre-release) before
# kernel.org declares 7.3 stable. Select exact stable 7.2.9, not max-version.
export FAKE_CANDIDATE=$'7.3.0-363.vanilla.fc44.x86_64\n7.2.9-201.vanilla.fc44.x86_64\n7.2.9-200.vanilla.fc44.x86_64'
[[ "$(kernel_lifecycle_resolve_latest_stable)" == 7.2.9-201.vanilla.fc44.x86_64 ]]
# If no exact stable RPM is available, defer and preserve fail-closed policy.
export FAKE_CANDIDATE=7.3.0-363.vanilla.fc44.x86_64
kernel_rc=0
kernel_lifecycle_resolve_latest_stable >"$tmp/deferred.out" 2>"$tmp/deferred.err" || kernel_rc=$?
[[ "$kernel_rc" == "$EXIT_KERNEL_DEFERRED" ]]
[[ ! -s "$tmp/deferred.out" ]]
grep -Fq 'exact stable RPM unavailable' "$tmp/deferred.err"
KERNEL_MIN_VERSION=7.2.2
export FAKE_CANDIDATE=7.2.8-200.vanilla.fc44.x86_64
if kernel_lifecycle_resolve_latest_stable; then exit 1; fi
export FAKE_CANDIDATE=7.3.0-0.rc6.vanilla.fc44.x86_64
if kernel_lifecycle_resolve_latest_stable; then exit 1; fi
kernel_lifecycle_upstream_latest() { printf '7.3\n'; }
export FAKE_CANDIDATE=7.3.0-200.vanilla.fc44.x86_64
[[ "$(kernel_lifecycle_resolve_latest_stable)" == "$FAKE_CANDIDATE" ]]
# Read-only probe for the dry-run and the APPLY gate.
kernel_lifecycle_upstream_latest() { printf '7.2.9\n'; }
export FAKE_CANDIDATE=$'7.3.0-363.vanilla.fc44.x86_64\n7.2.9-200.vanilla.fc44.x86_64'
[[ "$(kernel_lifecycle_probe_latest_stable)" == 7.2.9-200.vanilla.fc44.x86_64 ]]
# First APPLY: COPR not configured yet. Public repositories are read through
# --repofrompath; the COPR is never enabled and no install is attempted.
export FAKE_DNF_LOG="$tmp/dnf.log"; : > "$FAKE_DNF_LOG"
[[ "$(FAKE_NO_COPR=1 KERNEL_DNF_RELEASE=44 kernel_lifecycle_probe_latest_stable)" == 7.2.9-200.vanilla.fc44.x86_64 ]]
grep -Fq -- '--repofrompath=fgc-probe-kernel-vanilla-stable,https://download.copr.fedorainfracloud.org/results/@kernel-vanilla/stable/fedora-44-x86_64/' "$FAKE_DNF_LOG"
if grep -Eq 'copr enable|(^| )install( |$)|config-manager' "$FAKE_DNF_LOG"; then exit 1; fi
# kernel.org ahead of the COPR: deferred, explicit message, nothing printed.
export FAKE_CANDIDATE=7.2.8-200.vanilla.fc44.x86_64
probe_rc=0; FAKE_NO_COPR=1 KERNEL_DNF_RELEASE=44 kernel_lifecycle_probe_latest_stable >"$tmp/probe.out" 2>"$tmp/probe.err" || probe_rc=$?
[[ "$probe_rc" == "$EXIT_KERNEL_DEFERRED" && ! -s "$tmp/probe.out" ]]
grep -Fq 'is not yet published' "$tmp/probe.err"
# An unreadable kernel.org feed is never treated as available.
kernel_lifecycle_upstream_latest() { return 1; }
probe_rc=0; kernel_lifecycle_probe_latest_stable >/dev/null 2>&1 || probe_rc=$?
[[ "$probe_rc" == "$EXIT_KERNEL_DEFERRED" ]]
unset FAKE_DNF_LOG
KERNEL_VANILLA_COPR=@kernel-vanilla/mainline
if kernel_channel_require_platform; then exit 1; fi
if kernel_lifecycle_probe_latest_stable 2>/dev/null; then exit 1; fi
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
