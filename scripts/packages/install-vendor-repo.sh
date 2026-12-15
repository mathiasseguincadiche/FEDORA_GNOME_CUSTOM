#!/usr/bin/env bash
# Install one third-party RPM repository (code, brave-browser or tailscale-stable) with
# its pinned signing key. Order: the versioned key must hold exactly the approved
# fingerprints, the repository file must point DNF at the local key only and keep its
# signature checks; then the key and the repository file are installed, and the
# installed key is verified again. DNF imports the key itself at first use, from that
# local file only: no key is ever fetched over the network.
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=lib/vendor_keys.sh
source "$ROOT/lib/vendor_keys.sh"

[[ $# -eq 1 ]] || { echo 'Usage: install-vendor-repo.sh REPOSITORY_ID' >&2; exit 2; }
repo="$1"
row="$(vendor_key_entry "$ROOT" "$repo")" || { echo "unknown vendor repository: $repo" >&2; exit 2; }
IFS=$'\t' read -r _ repo_file key installed _ _ _ <<< "$row"
repo_file="$ROOT/$repo_file"; key="$ROOT/$key"

vendor_key_check "$ROOT" "$repo" || exit 1
[[ -f "$repo_file" && ! -L "$repo_file" ]] || { echo "missing repository file $repo_file" >&2; exit 1; }
[[ "$installed" =~ ^/etc/pki/rpm-gpg/RPM-GPG-KEY-fgc-[a-z0-9-]+$ ]] || { echo "unexpected installed key path $installed" >&2; exit 1; }
# The repository file must name this local key and nothing else, and keep gpgcheck=1.
mapfile -t gpgkeys < <(grep -E '^[[:space:]]*gpgkey[[:space:]]*=' "$repo_file" | sed -E 's/^[^=]*=[[:space:]]*//')
[[ ${#gpgkeys[@]} -eq 1 && "${gpgkeys[0]}" == "file://$installed" ]] ||
  { echo "repository file $repo_file must declare exactly gpgkey=file://$installed" >&2; exit 1; }
grep -Eq '^gpgcheck=1$' "$repo_file" || { echo "repository file $repo_file must keep gpgcheck=1" >&2; exit 1; }
if grep -Eq '^(gpgcheck|repo_gpgcheck|pkg_gpgcheck)=0' "$repo_file"; then
  echo "repository file $repo_file disables a signature check" >&2; exit 1
fi
(( EUID == 0 )) || { echo 'install-vendor-repo.sh must run as root' >&2; exit 1; }

install -D -m 0644 -- "$key" "$installed"
vendor_key_check "$ROOT" "$repo" "$installed" || { rm -f -- "$installed"; exit 1; }
install -m 0644 -- "$repo_file" "/etc/yum.repos.d/$(basename "$repo_file")"
echo "vendor repository $repo installed with its pinned key $installed"
