#!/usr/bin/env bash
# Install one RPM Fusion release package (free or nonfree) from an approved official URL.
#
# The URL never reaches DNF. lib/verified_rpm.sh downloads the file once, verifies its
# signature against the pinned RPM Fusion key in an isolated keyring, checks its identity,
# then installs it through a stored and validated DNF5 transaction, and proves the result
# by an exact RPM inventory diff.
#
# rpmfusion-*-release-45-1 requires "/usr/share/dnf5/libdnf.conf.d/" with a trailing slash,
# which dnf5 5.4.6 cannot resolve. Only for that declared case may the helper fall back to
# rpm -i --nodeps, after checking that the dependencies are exactly that directory and
# system-release(N) and that both are present. Anything else fails.
#
# Exit status: 0 installed or already present; 1 every approved URL failed or a refusal
# that must not be retried; 2 usage. Codes 13/14/15 of the helper (the system may have
# changed: package set, or the pinned key added to the system keyring) stop immediately
# and are returned as is.
set -Eeuo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=lib/verified_rpm.sh
source "$ROOT/lib/verified_rpm.sh"
KEY_DIR="${RPMFUSION_KEY_DIR:-$ROOT/config/keys}"
BROKEN_REQUIRE='/usr/share/dnf5/libdnf.conf.d/'
declare -A FINGERPRINT=(
  [free]=E9A491A3DE247814E7E067EAE06F8ECDD651FF2E
  [nonfree]=79BDB88F9BBF73910FD4095B6A2AF96194843C65
)

usage() { echo 'Usage: install-rpmfusion-release.sh RELEASE free|nonfree URL...' >&2; exit 2; }
fail() { echo "RPM Fusion $channel: $1" >&2; }

[[ $# -ge 3 ]] || usage
release="$1" channel="$2"; shift 2
[[ "$release" =~ ^[0-9]+$ && -n "${FINGERPRINT[$channel]:-}" ]] || usage
package="rpmfusion-${channel}-release"
fingerprint="${FINGERPRINT[$channel]}"
key="$KEY_DIR/RPM-GPG-KEY-rpmfusion-${channel}-fedora-2020"
approved=(
  "https://mirrors.rpmfusion.org/${channel}/fedora/${package}-${release}.noarch.rpm"
  "https://download1.rpmfusion.org/${channel}/fedora/${package}-${release}.noarch.rpm"
)

# Validate every endpoint before anything is downloaded.
for url in "$@"; do
  case "$url" in
    "${approved[0]}"|"${approved[1]}") ;;
    https://*) fail "refusing an unapproved RPM Fusion URL: $url"; exit 1 ;;
    *) fail "refusing a non-HTTPS URL: $url"; exit 1 ;;
  esac
done

if rpm -q "$package" >/dev/null 2>&1; then
  echo "$package already installed"
  exit 0
fi

for url in "$@"; do
  rc=0
  verified_local_rpm_install --url "$url" --allowed-url "${approved[0]}" --allowed-url "${approved[1]}" \
    --name "$package" --version "$release" --arch noarch \
    --key "$key" --fingerprint "$fingerprint" \
    --fallback-nodeps-require "$BROKEN_REQUIRE" --fallback-nodeps-require "system-release($release)" || rc=$?
  case "$rc" in
    0) rpm -q "$package"; exit 0 ;;
    # Nothing changed: another official endpoint may serve a good file.
    "$VRPM_RC_DOWNLOAD"|"$VRPM_RC_VERIFY") fail "attempt failed (rc=$rc) via $url" ;;
    "$VRPM_RC_EXECUTION"|"$VRPM_RC_DIVERGENCE")
      fail "installation diverged or failed mid-way (rc=$rc): the system may have changed; review it before any retry"
      exit "$rc" ;;
    "$VRPM_RC_KEYRING")
      fail "stopped after the key step (rc=$rc): the system may have changed (system keyring); review it before any retry"
      exit "$rc" ;;
    *) fail "refused (rc=$rc); not retrying"; exit 1 ;;
  esac
done
fail 'every approved URL failed'
exit 1
