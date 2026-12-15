#!/usr/bin/env bash
# Initial installation of one package from a pinned vendor repository (code,
# brave-browser, tailscale-stable): the exact artifacts selected by DNF are verified
# against the approved keys of that repository, then exactly those files are installed.
# See verified_vendor_rpm_install in lib/vendor_keys.sh. The repository must already be
# installed by install-vendor-repo.sh. Return codes: lib/verified_rpm.sh.
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=lib/vendor_keys.sh
source "$ROOT/lib/vendor_keys.sh"

[[ $# -eq 2 ]] || { echo 'Usage: install-vendor-package.sh REPOSITORY_ID PACKAGE' >&2; exit 2; }
rc=0
verified_vendor_rpm_install "$ROOT" "$1" "$2" || rc=$?
exit "$rc"
