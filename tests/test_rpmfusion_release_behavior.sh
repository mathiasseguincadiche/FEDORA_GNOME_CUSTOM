#!/usr/bin/env bash
# Policy of scripts/packages/install-rpmfusion-release.sh around lib/verified_rpm.sh:
# approved URLs only, the exact pins handed to the helper, retry only when nothing
# changed, stop on divergence, and never a URL given to dnf or rpm. The helper itself
# (signature, identity, DNF5 transaction, fallback) runs against real Fedora 45 tools in
# tests/test_verified_rpm_f45_behavior.sh; here it is replaced by a recording stub.
# shellcheck disable=SC2016  # stub bodies are written verbatim, expanded at call time
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
fail() { echo "rpmfusion release behavior: FAIL: $*" >&2; exit 1; }

fx="$tmp/root"
mkdir -p "$fx/scripts/packages" "$fx/lib" "$fx/config/keys" "$tmp/bin"
cp "$ROOT/scripts/packages/install-rpmfusion-release.sh" "$fx/scripts/packages/"
cp "$ROOT/config/keys/RPM-GPG-KEY-rpmfusion-"* "$fx/config/keys/"
# The stub keeps the real return-code constants and answers from $T_RCS, one per call.
{
  sed -n '/^VRPM_RC_[A-Z]*=[0-9]*/p' "$ROOT/lib/verified_rpm.sh"
  cat <<'STUB'
verified_local_rpm_install() {
  printf '%s\n' "$*" >> "$T_LOG"
  local -a rcs; read -r -a rcs <<< "${T_RCS:-0}"
  local n; n="$(wc -l < "$T_LOG")"
  local rc="${rcs[$((n - 1))]:-${rcs[-1]}}"
  [[ "$rc" != 0 ]] || touch "$T_STATE"
  return "$rc"
}
STUB
} > "$fx/lib/verified_rpm.sh"
printf '#!/usr/bin/env bash\necho "dnf $*" >> "$T_FORBIDDEN"; exit 99\n' > "$tmp/bin/dnf"
cp "$tmp/bin/dnf" "$tmp/bin/dnf5"
printf '#!/usr/bin/env bash\n[[ "$*" == "-q rpmfusion-"*"-release" && -e "$T_STATE" ]] && { echo installed; exit 0; }\n[[ "$*" == "-q "* ]] && exit 1\necho "rpm $*" >> "$T_FORBIDDEN"; exit 99\n' > "$tmp/bin/rpm"
chmod +x "$tmp/bin/"*

MIRROR=https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-45.noarch.rpm
ORIGIN=https://download1.rpmfusion.org/free/fedora/rpmfusion-free-release-45.noarch.rpm
run() {  # run EXPECTED_RC RCS CHANNEL URL...
  local expected="$1" rcs="$2" channel="$3"; shift 3
  : > "$tmp/log"; : > "$tmp/forbidden"; rm -f "$tmp/installed"
  local rc=0
  env PATH="$tmp/bin:$PATH" T_LOG="$tmp/log" T_STATE="$tmp/installed" T_FORBIDDEN="$tmp/forbidden" T_RCS="$rcs" \
    bash "$fx/scripts/packages/install-rpmfusion-release.sh" 45 "$channel" "$@" > "$tmp/out" 2>&1 || rc=$?
  [[ "$rc" == "$expected" ]] || fail "expected rc=$expected, got $rc: $(cat "$tmp/out")"
  [[ ! -s "$tmp/forbidden" ]] || fail "dnf or rpm called directly: $(cat "$tmp/forbidden")"
}
calls() { wc -l < "$tmp/log"; }

# 1. Success: the helper receives the exact pins, the URL and both approved URLs.
run 0 0 free "$MIRROR" "$ORIGIN"
[[ "$(calls)" == 1 ]] || fail 'helper not called exactly once'
expected="--url $MIRROR --allowed-url $MIRROR --allowed-url $ORIGIN --name rpmfusion-free-release --version 45 --arch noarch --key $fx/config/keys/RPM-GPG-KEY-rpmfusion-free-fedora-2020 --fingerprint E9A491A3DE247814E7E067EAE06F8ECDD651FF2E --fallback-nodeps-require /usr/share/dnf5/libdnf.conf.d/ --fallback-nodeps-require system-release(45)"
[[ "$(cat "$tmp/log")" == "$expected" ]] || fail "unexpected helper call: $(cat "$tmp/log")"
run 0 0 nonfree "${MIRROR//free/nonfree}"
grep -Fq -- '--fingerprint 79BDB88F9BBF73910FD4095B6A2AF96194843C65' "$tmp/log" || fail 'nonfree pin not used'
grep -Fq -- "--key $fx/config/keys/RPM-GPG-KEY-rpmfusion-nonfree-fedora-2020" "$tmp/log" || fail 'nonfree key not used'

# 2. Nothing changed (download or verification refused): the next approved URL is tried.
run 0 '10 0' free "$MIRROR" "$ORIGIN"; [[ "$(calls)" == 2 ]] || fail 'download failure not retried'
run 0 '11 0' free "$MIRROR" "$ORIGIN"; [[ "$(calls)" == 2 ]] || fail 'refused file not retried on the origin'
run 1 '10 11' free "$MIRROR" "$ORIGIN"; grep -Fq 'every approved URL failed' "$tmp/out" || fail 'final failure not reported'

# 3. A refused transaction stops at once; a divergence keeps its code and is never retried.
run 1 '12 0' free "$MIRROR" "$ORIGIN"; [[ "$(calls)" == 1 ]] || fail 'refused transaction retried'
for rc in 13 14 15; do
  run "$rc" "$rc 0" free "$MIRROR" "$ORIGIN"
  [[ "$(calls)" == 1 ]] || fail "rc=$rc retried"
  grep -Fq 'the system may have changed' "$tmp/out" || fail "rc=$rc not reported as a possible change"
done

# 4. Every URL is validated before the first download.
for bad in "http://download1.rpmfusion.org/free/fedora/rpmfusion-free-release-45.noarch.rpm" \
  "https://example.invalid/free/fedora/rpmfusion-free-release-45.noarch.rpm" \
  "https://download1.rpmfusion.org/nonfree/fedora/rpmfusion-nonfree-release-45.noarch.rpm" \
  "https://download1.rpmfusion.org/free/fedora/rpmfusion-free-release-44.noarch.rpm"; do
  run 1 0 free "$ORIGIN" "$bad"
  [[ "$(calls)" == 0 ]] || fail "helper ran although $bad is not approved"
done
run 2 0 tainted "$ORIGIN"
env PATH="$tmp/bin:$PATH" T_LOG="$tmp/log" T_FORBIDDEN="$tmp/forbidden" bash "$fx/scripts/packages/install-rpmfusion-release.sh" 4x free "$ORIGIN" >/dev/null 2>&1 && fail 'invalid release accepted'

# 5. An installed package is left alone.
: > "$tmp/log"; touch "$tmp/installed"
env PATH="$tmp/bin:$PATH" T_LOG="$tmp/log" T_STATE="$tmp/installed" T_FORBIDDEN="$tmp/forbidden" \
  bash "$fx/scripts/packages/install-rpmfusion-release.sh" 45 free "$ORIGIN" > "$tmp/out"
if ! grep -Fq 'already installed' "$tmp/out" || [[ -s "$tmp/log" ]]; then fail 'installed package was reinstalled'; fi

echo 'rpmfusion release behavior: PASS'
