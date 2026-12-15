#!/usr/bin/env bash
# Install one third-party RPM repository (code, brave-browser or tailscale-stable) with
# its pinned signing key. Order: the versioned key must hold exactly the approved
# fingerprints, the repository file must point DNF at the local key only and keep its
# signature checks; then the key and the repository file are installed, and the
# installed key is verified again. The key file is read once, into a private copy: that
# copy is checked and installed, and the installed file must be identical to it. DNF imports the key itself at first use, from that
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

# The key file is read once: the private copy is checked, and that copy is what gets installed.
work="$(vrpm_make_workdir)" || { echo 'cannot create a private work directory' >&2; exit 1; }
trap 'rm -rf -- "$work"' EXIT
key_sha="$(vrpm_stage_key "$key" "$work/key/pinned.asc")" || { echo "cannot copy $key" >&2; exit 1; }
vendor_key_check "$ROOT" "$repo" "$work/key/pinned.asc" || { echo "  (private copy of $key)" >&2; exit 1; }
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

vrpm_seal_intact "$work/key/pinned.asc" "$key_sha" || { echo 'private key copy changed after verification' >&2; exit 1; }
install -D -m 0644 -- "$work/key/pinned.asc" "$installed"
# The installed key must be the verified copy, byte for byte, and still hold the approved set.
if ! vrpm_seal_intact "$installed" "$key_sha" || ! vendor_key_check "$ROOT" "$repo" "$installed"; then
  rm -f -- "$installed"
  echo "installed key $installed differs from the verified copy; removed" >&2
  exit 1
fi
install -m 0644 -- "$repo_file" "/etc/yum.repos.d/$(basename "$repo_file")"
echo "vendor repository $repo installed with its pinned key $installed"
