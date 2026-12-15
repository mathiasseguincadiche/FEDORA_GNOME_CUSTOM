#!/usr/bin/env bash
# Pinned OpenPGP keys of the third-party RPM repositories (VS Code, Brave, Tailscale).
# config/keys/vendor-keys.tsv is the single source of truth: repository id, repository
# file, versioned key file, installed key path and the exact set of approved full
# fingerprints. A key file whose fingerprint set differs (rotation, substitution, extra
# or missing key) is refused: the key must be re-qualified (supply chain guide).
# shellcheck source=lib/verified_rpm.sh
source "$(dirname "${BASH_SOURCE[0]}")/verified_rpm.sh"

VENDOR_KEYS_TABLE_RELATIVE='config/keys/vendor-keys.tsv'
VENDOR_SCRIPTLET_KEYS_RELATIVE='config/keys/vendor-scriptlet-keys.tsv'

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

# vendor_scriptlet_keys ROOT REPO_ID NAMES_FILE: lower-case fingerprints that packages of
# REPO_ID named in NAMES_FILE are declared to add to the system keyring themselves (for
# example brave-keyring, whose post-install script imports Brave's beta and nightly keys).
vendor_scriptlet_keys() {
  local table="$1/$VENDOR_SCRIPTLET_KEYS_RELATIVE"
  [[ -f "$table" && ! -L "$table" ]] || return 0
  awk -F '\t' -v repo="$2" 'NR == FNR { names[$0] = 1; next }
    $1 !~ /^#/ && NF == 5 && $1 == repo && ($2 in names) {
      n = split($3, f, ","); for (i = 1; i <= n; i++) if (f[i] ~ /^[0-9A-F]{40}$/) print tolower(f[i])
    }' "$3" "$table" | LC_ALL=C sort -u
}

# vendor_repo_ids ROOT: every repository id of the table, one per line.
vendor_repo_ids() {
  awk -F '\t' '$1 !~ /^#/ && NF == 7 { print $1 }' "$1/$VENDOR_KEYS_TABLE_RELATIVE"
}

# verified_vendor_rpm_install ROOT REPO_ID PACKAGE
# Initial installation of PACKAGE from the vendor repository REPO_ID. DNF verifies
# package signatures against the GLOBAL system keyring: gpgkey= alone does not bind a
# repository to its key (a package signed by any key already trusted is accepted). So:
#   1. the vendor key file is copied, sealed and checked (exact approved set);
#   2. DNF5 resolves the installation and downloads every artifact (--store): nothing is
#      installed and the system keyring is not touched;
#   3. the stored transaction must be fresh installations only, PACKAGE asked from
#      REPO_ID; each artifact must match its entry; each artifact from a vendor
#      repository must come from REPO_ID and be signed by one of REPO_ID's approved
#      keys, checked in an isolated keyring (another trusted key is refused);
#   4. every artifact is sealed; inventory and keyring snapshots; key gate (the key copy
#      is imported only if an approved fingerprint is missing);
#   5. the stored transaction is replayed WITHOUT any repository: exactly the verified
#      files are installed; then the inventory must have gained exactly those headers.
# Already installed: nothing is done (later updates follow the ordinary DNF path).
# Return codes: those of verified_local_rpm_install.
verified_vendor_rpm_install() (
  set -uo pipefail
  (( $# == 3 )) || { vrpm_refuse "$VRPM_RC_USAGE" "usage: verified_vendor_rpm_install ROOT REPO_ID PACKAGE"; exit; }
  local root="$1" repo="$2" package="$3" row _repo _repo_file key _installed approved _url _date
  [[ "$package" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*$ ]] || { vrpm_refuse "$VRPM_RC_USAGE" "invalid package name: $package"; exit; }
  row="$(vendor_key_entry "$root" "$repo")" || { vrpm_refuse "$VRPM_RC_USAGE" "unknown vendor repository: $repo"; exit; }
  IFS=$'\t' read -r _repo _repo_file key _installed approved _url _date <<< "$row"
  (( EUID == 0 )) || { vrpm_refuse "$VRPM_RC_USAGE" "installation requires root"; exit; }
  local tool
  for tool in rpm rpmkeys dnf5 python3 sha256sum; do
    command -v "$tool" >/dev/null 2>&1 || { vrpm_refuse "$VRPM_RC_USAGE" "missing prerequisite: $tool"; exit; }
  done
  if LC_ALL=C rpm -q -- "$package" >/dev/null 2>&1; then
    vrpm_log "$package is already installed; later updates follow the ordinary DNF path"
    exit 0
  fi
  local -a vendor_repos=()
  mapfile -t vendor_repos < <(vendor_repo_ids "$root")

  local work
  work="$(vrpm_make_workdir)" || { vrpm_refuse "$VRPM_RC_USAGE" "cannot create a private work directory"; exit; }
  trap 'rm -rf -- "$work"' EXIT
  local key_copy="$work/key/pinned.asc" key_sha
  key_sha="$(vrpm_stage_key "$root/$key" "$key_copy")" && [[ "$key_sha" =~ ^[0-9a-f]{64}$ ]] ||
    { vrpm_refuse "$VRPM_RC_USAGE" "cannot copy the pinned key file $root/$key"; exit; }
  vendor_key_check "$root" "$repo" "$key_copy" || exit "$VRPM_RC_VERIFY"

  # --- DNF5 resolves and downloads; nothing is installed, the keyring is not touched.
  LC_ALL=C dnf5 -y --no-plugins --setopt=install_weak_deps=False --setopt=allow_vendor_change=False \
      install --store "$work/transaction" -- "$package" ||
    { vrpm_refuse "$VRPM_RC_TRANSACTION" "DNF5 could not resolve the installation of $package"; exit; }
  local listing
  listing="$(vrpm_list_stored_transaction "$work/transaction/transaction.json")" || exit "$VRPM_RC_TRANSACTION"

  # --- Every artifact matches its entry; vendor artifacts are verified against REPO_ID's keys.
  local nevra reason origin path f identity f_name f_epoch f_version f_release f_arch f_header f_payload f_algo f_sha
  local n=0 target='' target_header='' target_payload='' verified=0 other
  local seals="$work/seals" headers="$work/headers.expected"
  mkdir -m 0700 -- "$work/query" || exit "$VRPM_RC_USAGE"
  : > "$seals"; : > "$headers"; : > "$work/names"
  while IFS=$'\t' read -r nevra reason origin path; do
    n=$((n + 1))
    f="$work/transaction/${path#./}"
    [[ -f "$f" && ! -L "$f" ]] || { vrpm_refuse "$VRPM_RC_TRANSACTION" "stored artifact missing for $nevra"; exit; }
    identity="$(vrpm_read_identity "$f" "$work/query")" || { vrpm_refuse "$VRPM_RC_VERIFY" "unreadable RPM header for $nevra"; exit; }
    IFS=$'\t' read -r f_name f_epoch f_version f_release f_arch f_header f_payload f_algo f_sha <<< "$identity"
    [[ "$(vrpm_nevra "$f_name" "$f_epoch" "$f_version" "$f_release" "$f_arch")" == "$nevra" ]] ||
      { vrpm_refuse "$VRPM_RC_VERIFY" "stored artifact $path is $f_name-$f_version-$f_release.$f_arch, not $nevra"; exit; }
    [[ "$f_header" =~ ^[0-9a-f]{64}$ && "$f_sha" =~ ^[0-9a-f]{64}$ ]] ||
      { vrpm_refuse "$VRPM_RC_VERIFY" "missing SHA256HEADER for $nevra"; exit; }
    if [[ "$reason" == User ]]; then
      [[ "$f_name" == "$package" && "$origin" == "$repo" ]] ||
        { vrpm_refuse "$VRPM_RC_TRANSACTION" "DNF selected $nevra from repository $origin, expected $package from $repo"; exit; }
      target="$nevra" target_header="$f_header" target_payload="$f_payload"
    fi
    for other in "${vendor_repos[@]}"; do
      [[ "$origin" == "$other" ]] || continue
      [[ "$origin" == "$repo" ]] ||
        { vrpm_refuse "$VRPM_RC_TRANSACTION" "$nevra would come from another vendor repository ($origin)"; exit; }
      [[ "$f_payload" =~ ^[0-9a-f]{64}$ && "$f_algo" == 8 ]] ||
        { vrpm_refuse "$VRPM_RC_VERIFY" "missing SHA-256 PAYLOADSHA256 for $nevra"; exit; }
      vrpm_verify_signature "$f" "$key_copy" "$approved" "$work/keyring.$n" || exit
      verified=$((verified + 1))
      vrpm_log "verified $nevra from $repo: signed by an approved $repo key"
    done
    printf '%s\t%s\n' "$f" "$f_sha" >> "$seals"
    [[ "$origin" == "$repo" ]] && printf '%s\n' "$f_name" >> "$work/names"
    printf '%s\n' "$f_header" >> "$headers"
  done <<< "$listing"
  [[ -n "$target" ]] || { vrpm_refuse "$VRPM_RC_TRANSACTION" "$package is not in the stored transaction"; exit; }
  LC_ALL=C sort -o "$headers" "$headers"

  # --- Non-mutating checks (code 12), then the key gate (code 15 from there on).
  local before="$work/inventory.before" after="$work/inventory.after"
  local keys_before="$work/keys.before" keys_after="$work/keys.after" keys_final="$work/keys.final"
  vrpm_all_seals_intact() {
    local sf ss
    while IFS=$'\t' read -r sf ss; do vrpm_seal_intact "$sf" "$ss" || return 1; done < "$seals"
  }
  vrpm_inventory > "$before" || { vrpm_refuse "$VRPM_RC_TRANSACTION" "cannot read the RPM inventory; system keyring unchanged"; exit; }
  vrpm_system_keys > "$keys_before" || { vrpm_refuse "$VRPM_RC_TRANSACTION" "cannot read the system keyring; system keyring unchanged"; exit; }
  vrpm_all_seals_intact || { vrpm_refuse "$VRPM_RC_TRANSACTION" "a stored artifact changed after verification; system keyring unchanged"; exit; }
  vrpm_key_gate "$key_copy" "$key_sha" "$approved" "$keys_before" "$keys_after" || exit
  vrpm_all_seals_intact || { vrpm_refuse_after_key "a stored artifact changed after verification"; exit; }

  # --- Replay without any repository: exactly the verified files are installed.
  vrpm_dnf "$work" replay -- "$work/transaction" ||
    { vrpm_refuse "$VRPM_RC_EXECUTION" "dnf5 replay failed for $target"; exit; }
  vrpm_inventory > "$after" || { vrpm_refuse "$VRPM_RC_DIVERGENCE" "cannot read the RPM inventory after installation"; exit; }
  local removed added installed
  removed="$(LC_ALL=C comm -23 "$before" "$after")"
  [[ -z "$removed" ]] || { vrpm_refuse "$VRPM_RC_DIVERGENCE" "packages removed or replaced: ${removed//$'\n'/, }"; exit; }
  added="$(LC_ALL=C comm -13 "$before" "$after" | awk -F '\t' '{ print $2 }' | LC_ALL=C sort)"
  [[ "$added" == "$(< "$headers")" ]] ||
    { vrpm_refuse "$VRPM_RC_DIVERGENCE" "installed headers differ from the verified artifacts"; exit; }
  installed="$(LC_ALL=C rpm -q --qf '%{SHA256HEADER} %{PAYLOADSHA256}\n' -- "$package" 2>/dev/null)" &&
    [[ "$installed" == "$target_header $target_payload" ]] ||
    { vrpm_refuse "$VRPM_RC_DIVERGENCE" "installed $package differs from the verified artifact"; exit; }
  # A vendor package may manage keys itself from its scriptlets: only the additions
  # declared and qualified for that repository and package are tolerated; none may go.
  local keys_lost keys_gained keys_declared keys_unexpected
  vrpm_system_keys > "$keys_final" ||
    { vrpm_refuse "$VRPM_RC_DIVERGENCE" "cannot read the system keyring after the installation of $target"; exit; }
  keys_lost="$(LC_ALL=C comm -23 "$keys_after" "$keys_final")"
  [[ -z "$keys_lost" ]] ||
    { vrpm_refuse "$VRPM_RC_DIVERGENCE" "the system keyring lost [${keys_lost//$'\n'/ }] during the installation of $target"; exit; }
  keys_gained="$(LC_ALL=C comm -13 "$keys_after" "$keys_final")"
  keys_declared="$(vendor_scriptlet_keys "$root" "$repo" "$work/names")"
  keys_unexpected="$(LC_ALL=C comm -23 <(sed '/^$/d' <<< "$keys_gained") <(sed '/^$/d' <<< "$keys_declared"))"
  [[ -z "$keys_unexpected" ]] ||
    { vrpm_refuse "$VRPM_RC_DIVERGENCE" "the system keyring gained [${keys_unexpected//$'\n'/ }] during the installation of $target, not declared for $repo in $VENDOR_SCRIPTLET_KEYS_RELATIVE"; exit; }
  [[ -z "$keys_gained" ]] ||
    vrpm_log "declared key(s) added by the $repo packages themselves: ${keys_gained//$'\n'/ } ($VENDOR_SCRIPTLET_KEYS_RELATIVE)"
  vrpm_log "installed $target from $repo with $((n - 1)) dependencies; $verified vendor artifact(s) verified against the approved $repo keys"
)
