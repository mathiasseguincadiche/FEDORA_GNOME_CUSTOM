#!/usr/bin/env bash
# Pinned OpenPGP keys of the third-party RPM repositories (VS Code, Brave, Tailscale).
# config/keys/vendor-keys.tsv is the single source of truth: repository id, repository
# file, versioned key file, installed key path and the exact set of approved full
# fingerprints. A key file whose fingerprint set differs (rotation, substitution, extra
# or missing key) is refused: the key must be re-qualified (supply chain guide).
# shellcheck source=lib/verified_rpm.sh
source "$(dirname "${BASH_SOURCE[0]}")/verified_rpm.sh"

VENDOR_KEYS_TABLE_RELATIVE='config/keys/vendor-keys.tsv'

# vendor_key_entry ROOT REPO_ID: prints the 7 tab-separated fields of exactly one row.
vendor_key_entry() {
  local root="$1" repo="$2" table rows
  table="$root/$VENDOR_KEYS_TABLE_RELATIVE"
  [[ -f "$table" && ! -L "$table" ]] || return 1
  rows="$(awk -F '\t' -v id="$repo" '$1 == id && NF == 7' "$table")"
  [[ -n "$rows" && "$rows" != *$'\n'* ]] || return 1
  printf '%s\n' "$rows"
}

# vendor_key_check ROOT REPO_ID [KEY_FILE]: the key file (default: the versioned one)
# must hold exactly the approved fingerprints. Reads only an isolated keyring.
vendor_key_check() {
  local root="$1" repo="$2" key_override="${3:-}" row _repo _repo_file key _installed approved _url _date
  local expected observed work rc=0
  row="$(vendor_key_entry "$root" "$repo")" || {
    printf 'vendor key: repository %s has no single entry in %s\n' "$repo" "$VENDOR_KEYS_TABLE_RELATIVE" >&2; return 1; }
  IFS=$'\t' read -r _repo _repo_file key _installed approved _url _date <<< "$row"
  [[ -n "$key_override" ]] && key="$key_override" || key="$root/$key"
  expected="$(tr ',' '\n' <<< "$approved" | tr 'A-F' 'a-f' | LC_ALL=C sort -u)"
  local fpr
  while IFS= read -r fpr; do
    [[ "$fpr" =~ ^[0-9a-f]{40}$ ]] || { printf 'vendor key: invalid approved fingerprint for %s\n' "$repo" >&2; return 1; }
  done <<< "$expected"
  work="$(vrpm_make_workdir)" || return 1
  observed="$(vrpm_keyring_fingerprints "$key" "$work/keyring")" || rc=$?
  rm -rf -- "$work"
  if (( rc != 0 )) || [[ "$observed" != "$expected" ]]; then
    printf 'vendor key: repository %s: key file %s is not approved.\n' "$repo" "$key" >&2
    printf '  expected fingerprint(s): %s\n' "$(tr '\n' ' ' <<< "${expected^^}")" >&2
    printf '  observed fingerprint(s): %s\n' "$( (( rc == 0 )) && tr '\n' ' ' <<< "${observed^^}" || echo 'unreadable key file')" >&2
    printf '  Unapproved key rotation: re-qualify the key (supply chain guide, « Requalifier une clé éditeur ») before any installation.\n' >&2
    return 1
  fi
}
