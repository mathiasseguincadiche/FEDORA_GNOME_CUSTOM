#!/usr/bin/env bash
# CI check of the pinned vendor keys against what the vendors really publish, for each
# REPOSITORY_ID:PACKAGE argument (e.g. code:code). For each one:
#   1. the official key file (URL in config/keys/vendor-keys.tsv) must hold exactly the
#      approved fingerprints: a published rotation fails here first;
#   2. the newest package of the repository must carry a header signature made by an
#      approved key (first 4 MiB only: the header signature does not cover the payload).
# The repository must already be configured (scripts/packages/install-vendor-repo.sh).
# Any difference fails with the repository, the expected and the observed key, and asks
# for a re-qualification: a rotation is never accepted automatically.
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=lib/vendor_keys.sh
source "$ROOT/lib/vendor_keys.sh"
[[ $# -ge 1 ]] || { echo 'Usage: check-vendor-signers.sh REPOSITORY_ID:PACKAGE...' >&2; exit 2; }

work="$(vrpm_make_workdir)"
trap 'rm -rf -- "$work"' EXIT
status=0
for pair in "$@"; do
  repo="${pair%%:*}" package="${pair#*:}"
  [[ "$repo" != "$pair" && -n "$package" ]] || { echo "invalid argument: $pair" >&2; exit 2; }
  row="$(vendor_key_entry "$ROOT" "$repo")" || { echo "unknown vendor repository: $repo" >&2; exit 2; }
  IFS=$'\t' read -r _ _ key _ approved url _ <<< "$row"
  dir="$work/$repo"; mkdir -m 0700 "$dir"

  curl -q -fsS --proto '=https' --proto-redir '=https' --tlsv1.2 --max-time 60 --max-filesize 1048576 \
    -o "$dir/official.key" -- "$url"
  if ! vendor_key_check "$ROOT" "$repo" "$dir/official.key"; then
    echo "::error::$repo: the key published at $url differs from the pinned key"; status=1; continue
  fi

  location="$(dnf5 -q repoquery --repo="$repo" --latest-limit=1 --arch=x86_64 --location "$package" | sed -n 1p)"
  [[ "$location" =~ ^https://[^[:space:]]+\.rpm$ ]] || { echo "::error::$repo: no HTTPS location for $package"; status=1; continue; }
  curl -q -fsS --proto '=https' --proto-redir '=https' --tlsv1.2 --max-time 120 -r 0-4194303 \
    -o "$dir/head.rpm" -- "$location"
  vrpm_keyring_fingerprints "$ROOT/$key" "$dir/keyring" >/dev/null
  report="$(LC_ALL=C rpmkeys --dbpath "$dir/keyring" -Kv -- "$dir/head.rpm" 2>&1 || true)"
  signer="$(sed -nE 's/^[[:space:]]+Header OpenPGP V[0-9]+ [^ ]+ signature, key fingerprint: ([0-9a-f]{40}): OK$/\1/p' <<< "$report" | sed -n 1p)"
  if [[ -n "$signer" && ",${approved,,}," == *",$signer,"* ]]; then
    echo "$repo: $(basename "$location") signed by approved key ${signer^^}"
  else
    observed="$(grep -oE 'key (fingerprint|ID) [0-9a-f]+' <<< "$report" | sed -n 1p || true)"
    echo "::error::$repo: $(basename "$location") is not signed by an approved key. Expected: ${approved}. Observed: ${observed:-no header signature}. Unapproved key rotation: re-qualify the key (supply chain guide, « Requalifier une clé éditeur ») before any installation."
    status=1
  fi
done
exit "$status"
