#!/usr/bin/env bash
# Local cache of the qualified Fedora RPM builds of Dash to Dock and AppIndicator
# (profiles/fedora45/gnome-rpms.json, schema 2). Fedora removes an update from its
# mirrors once a newer build is published: the exact qualified files are kept locally,
# and nothing is trusted because it is in the cache.
#
#   fetch   (operator, explicit): exact NEVRA from fedora/updates (dnf5 download), else
#           the signed HTTPS fallback of the lock; each file must match the lock (file
#           SHA-256, identity, SHA256HEADER, PAYLOADSHA256) and be signed by the pinned
#           Fedora 45 key in an ISOLATED keyring; only then it is stored atomically as
#           state/artifacts/gnome-rpms/<sha256>.rpm (directory 0700, files 0600).
#   check   (dry-run, APPLY gate): the same verification, read-only, no network.
#   install (APPLY, root): private copies of the cached files are verified again; DNF5
#           stores ONE transaction (the verified local files + Fedora dependencies from
#           fedora/updates only); every dependency must be a fresh installation signed by
#           the Fedora 45 key; every artifact is sealed; the transaction is replayed
#           without any repository; the inventory must change by exactly those headers.
# A build already installed with the exact pinned digests is accepted as is; any other
# installed build is refused (requalification, never a silent replacement).
# Return codes: those of lib/verified_rpm.sh (12: refused before any change).
# shellcheck source=lib/verified_rpm.sh
source "$(dirname "${BASH_SOURCE[0]}")/verified_rpm.sh"

GRC_MAX_BYTES=16777216
# Production only reads the stable Fedora repositories: never updates-testing.
GRC_REPOS=(--disablerepo='*' --enablerepo=fedora --enablerepo=updates)

grc_cache_dir() { printf '%s/state/artifacts/gnome-rpms\n' "$1"; }

# grc_manifest ROOT: validated lock, one tab-separated line per package (see the helper).
grc_manifest() { python3 -I "$1/scripts/gnome/fedora45-rpm-extensions.py" --manifest; }

grc_fields() {  # grc_fields LINE: sets the g_* variables of one lock entry.
  IFS=$'\t' read -r g_name g_epoch g_version g_release g_arch g_nevra g_sha g_header g_payload g_fpr g_url g_keyfile <<< "$1"
}

# grc_verify_rpm FILE KEY_FILE KEYRING_DIR LINE: FILE is exactly the pinned build, signed
# by the pinned Fedora key. Returns 0 or 11.
grc_verify_rpm() {
  local file="$1" key="$2" keyring="$3" sha identity
  local g_name g_epoch g_version g_release g_arch g_nevra g_sha g_header g_payload g_fpr g_url g_keyfile
  local f_name f_epoch f_version f_release f_arch f_header f_payload f_algo f_sha
  grc_fields "$4"
  [[ -f "$file" && ! -L "$file" ]] || { vrpm_refuse "$VRPM_RC_VERIFY" "$g_nevra: $file is not a regular file"; return; }
  sha="$(sha256sum -- "$file" | awk '{ print $1 }')"
  [[ "$sha" == "$g_sha" ]] || { vrpm_refuse "$VRPM_RC_VERIFY" "$g_nevra: file SHA-256 $sha differs from the lock ($g_sha)"; return; }
  vrpm_verify_signature "$file" "$key" "$g_fpr" "$keyring" || return
  identity="$(vrpm_read_identity "$file" "$keyring")" || { vrpm_refuse "$VRPM_RC_VERIFY" "$g_nevra: unreadable RPM header"; return; }
  IFS=$'\t' read -r f_name f_epoch f_version f_release f_arch f_header f_payload f_algo f_sha <<< "$identity"
  [[ "$f_name $f_epoch $f_version $f_release $f_arch" == "$g_name $g_epoch $g_version $g_release $g_arch" ]] ||
    { vrpm_refuse "$VRPM_RC_VERIFY" "$g_nevra: file holds $f_name epoch=$f_epoch $f_version-$f_release.$f_arch"; return; }
  [[ "$f_header $f_payload $f_algo" == "$g_header $g_payload 8" ]] ||
    { vrpm_refuse "$VRPM_RC_VERIFY" "$g_nevra: SHA256HEADER/PAYLOADSHA256 differ from the lock"; return; }
}

# grc_installed_state LINE: prints "exact", "absent" or "other <installed build>".
grc_installed_state() {
  local g_name g_epoch g_version g_release g_arch g_nevra g_sha g_header g_payload g_fpr g_url g_keyfile installed
  grc_fields "$1"
  if ! installed="$(LC_ALL=C rpm -q --qf '%{EPOCHNUM}:%{VERSION}-%{RELEASE}.%{ARCH} %{SHA256HEADER} %{PAYLOADSHA256}\n' -- "$g_name" 2>/dev/null)"; then
    echo absent
  elif [[ "$installed" == "$g_epoch:$g_version-$g_release.$g_arch $g_header $g_payload" ]]; then
    echo exact
  else
    echo "other ${installed//$'\n'/, }"
  fi
}

grc_cache_dir_ok() {  # the cache directory, when it exists, is a private real directory.
  local dir="$1"
  [[ ! -L "$dir" && ! -L "${dir%/*}" && ! -L "${dir%/*/*}" ]] || return 1
  [[ ! -e "$dir" || ( -d "$dir" && "$(stat -c '%a' "$dir")" == 700 ) ]]
}

# grc_check ROOT: read-only proof that every qualified build is installed exactly or
# present in the cache and verified. No network, no write outside a private temp dir.
grc_check() (
  set -uo pipefail
  local repo="$1" cache manifest line state work n=0 bad=0
  local g_name g_epoch g_version g_release g_arch g_nevra g_sha g_header g_payload g_fpr g_url g_keyfile
  cache="$(grc_cache_dir "$repo")"
  manifest="$(grc_manifest "$repo")" || { vrpm_refuse "$VRPM_RC_USAGE" "invalid profiles/fedora45/gnome-rpms.json"; exit; }
  grc_cache_dir_ok "$cache" || { vrpm_refuse "$VRPM_RC_VERIFY" "$cache must be a real directory with mode 0700"; exit; }
  work="$(vrpm_make_workdir)" || { vrpm_refuse "$VRPM_RC_USAGE" "cannot create a private work directory"; exit; }
  trap 'rm -rf -- "$work"' EXIT
  while IFS= read -r line; do
    n=$((n + 1)); grc_fields "$line"
    state="$(grc_installed_state "$line")"
    case "$state" in
      exact) vrpm_log "$g_nevra is installed with the pinned digests"; continue ;;
      other*) vrpm_log "REFUSED: $g_name installed build ${state#other } is not the qualified $g_nevra; requalify the lock (supply chain guide) instead of replacing it"; bad=1; continue ;;
    esac
    if [[ ! -e "$cache/$g_sha.rpm" ]]; then
      vrpm_log "REFUSED: $g_nevra is not in the local cache $cache"; bad=1; continue
    fi
    if grc_verify_rpm "$cache/$g_sha.rpm" "$g_keyfile" "$work/keyring.$n" "$line"; then
      vrpm_log "$g_nevra: cached copy verified (SHA-256, identity, Fedora 45 signature)"
    else
      bad=1
    fi
  done <<< "$manifest"
  if (( bad )); then
    vrpm_log 'the qualified GNOME extension RPMs are not all available locally: run ./control.sh artifacts fetch (nothing was changed)'
    exit "$VRPM_RC_VERIFY"
  fi
)

# grc_fetch ROOT: explicit download into the cache. Writes only the cache (and DNF's
# own metadata cache); a verified cached copy is kept, an invalid one is replaced.
grc_fetch() (
  set -uo pipefail
  local repo="$1" cache manifest line work n=0 bad=0 got candidate partial
  local g_name g_epoch g_version g_release g_arch g_nevra g_sha g_header g_payload g_fpr g_url g_keyfile
  cache="$(grc_cache_dir "$repo")"
  manifest="$(grc_manifest "$repo")" || { vrpm_refuse "$VRPM_RC_USAGE" "invalid profiles/fedora45/gnome-rpms.json"; exit; }
  grc_cache_dir_ok "$cache" || { vrpm_refuse "$VRPM_RC_USAGE" "$cache must be a real directory with mode 0700"; exit; }
  if ! (umask 077; mkdir -p -- "$cache") || [[ ! -d "$cache" || -L "$cache" || ! -O "$cache" ]] || ! chmod 0700 -- "$cache"; then
    vrpm_refuse "$VRPM_RC_USAGE" "cannot create the private cache directory $cache"; exit
  fi
  work="$(vrpm_make_workdir)" || { vrpm_refuse "$VRPM_RC_USAGE" "cannot create a private work directory"; exit; }
  trap 'rm -rf -- "$work"' EXIT
  while IFS= read -r line; do
    n=$((n + 1)); grc_fields "$line"; got=''
    if [[ -e "$cache/$g_sha.rpm" || -L "$cache/$g_sha.rpm" ]]; then
      if grc_verify_rpm "$cache/$g_sha.rpm" "$g_keyfile" "$work/keyring.c$n" "$line"; then
        vrpm_log "$g_nevra: already cached and verified"; continue
      fi
      vrpm_log "$g_nevra: the cached copy is invalid and is replaced"
      rm -f -- "$cache/$g_sha.rpm"
    fi
    mkdir -m 0700 -- "$work/dl.$n" || exit "$VRPM_RC_USAGE"
    candidate="$work/dl.$n/$g_name-$g_version-$g_release.$g_arch.rpm"
    if LC_ALL=C dnf5 -q --no-plugins --releasever=45 "${GRC_REPOS[@]}" download --destdir "$work/dl.$n" -- "$g_nevra" >&2 &&
        grc_verify_rpm "$candidate" "$g_keyfile" "$work/keyring.d$n" "$line"; then
      got="$candidate"; vrpm_log "$g_nevra: downloaded from fedora/updates and verified"
    else
      vrpm_log "$g_nevra: not obtained from fedora/updates; trying the signed fallback $g_url"
      candidate="$work/fallback.$n.rpm"
      if vrpm_download "$g_url" "$candidate" "$GRC_MAX_BYTES" &&
          grc_verify_rpm "$candidate" "$g_keyfile" "$work/keyring.f$n" "$line"; then
        got="$candidate"; vrpm_log "$g_nevra: downloaded from the fallback and verified"
      fi
    fi
    if [[ -z "$got" ]]; then
      vrpm_log "REFUSED: $g_nevra could not be obtained and verified from any approved source"; bad=1; continue
    fi
    # Atomic publication: a partial file never carries the final name.
    partial="$(umask 077; mktemp -p "$cache" .partial.XXXXXXXXXX)" || exit "$VRPM_RC_USAGE"
    if cp -- "$got" "$partial" && chmod 0600 -- "$partial" && vrpm_seal_intact "$partial" "$g_sha" &&
        mv -f -T -- "$partial" "$cache/$g_sha.rpm"; then
      vrpm_log "$g_nevra: stored as $cache/$g_sha.rpm"
    else
      rm -f -- "$partial"; vrpm_log "REFUSED: $g_nevra could not be stored in the cache"; bad=1
    fi
  done <<< "$manifest"
  (( bad == 0 )) || exit "$VRPM_RC_DOWNLOAD"
)

# grc_install ROOT: installs the qualified builds that are absent, from verified private
# copies of the cache, in one exact DNF5 transaction. Root only.
grc_install() (
  set -uo pipefail
  local repo="$1" cache manifest line state work n=0 key_copy='' key_sha='' fpr='' keyfile=''
  local g_name g_epoch g_version g_release g_arch g_nevra g_sha g_header g_payload g_fpr g_url g_keyfile
  local -a files=() lines=()
  (( EUID == 0 )) || { vrpm_refuse "$VRPM_RC_USAGE" "installation requires root"; exit; }
  local tool
  for tool in rpm rpmkeys dnf5 python3 sha256sum; do
    command -v "$tool" >/dev/null 2>&1 || { vrpm_refuse "$VRPM_RC_USAGE" "missing prerequisite: $tool"; exit; }
  done
  cache="$(grc_cache_dir "$repo")"
  manifest="$(grc_manifest "$repo")" || { vrpm_refuse "$VRPM_RC_USAGE" "invalid profiles/fedora45/gnome-rpms.json"; exit; }
  grc_cache_dir_ok "$cache" || { vrpm_refuse "$VRPM_RC_TRANSACTION" "$cache must be a real directory with mode 0700"; exit; }
  work="$(vrpm_make_workdir)" || { vrpm_refuse "$VRPM_RC_USAGE" "cannot create a private work directory"; exit; }
  trap 'rm -rf -- "$work"' EXIT
  mkdir -m 0700 -- "$work/local" || exit "$VRPM_RC_USAGE"
  # One pinned Fedora key for the whole lock: read once, verified and used from a private copy.
  grc_fields "${manifest%%$'\n'*}"
  fpr="$g_fpr" keyfile="$g_keyfile" key_copy="$work/key/fedora.asc"
  key_sha="$(vrpm_stage_key "$keyfile" "$key_copy")" && [[ "$key_sha" =~ ^[0-9a-f]{64}$ ]] ||
    { vrpm_refuse "$VRPM_RC_USAGE" "cannot copy the Fedora key file $keyfile"; exit; }

  # --- Every package: installed exactly, or a verified private copy of the cache.
  while IFS= read -r line; do
    n=$((n + 1)); grc_fields "$line"
    [[ "$fpr" == "$g_fpr" && "$keyfile" == "$g_keyfile" ]] ||
      { vrpm_refuse "$VRPM_RC_USAGE" "the lock pins more than one signing key"; exit; }
    state="$(grc_installed_state "$line")"
    case "$state" in
      exact) vrpm_log "$g_nevra is already installed with the pinned digests"; continue ;;
      other*) vrpm_refuse "$VRPM_RC_TRANSACTION" "$g_name installed build ${state#other } is not the qualified $g_nevra; requalify the lock instead of replacing it; nothing was changed"; exit ;;
    esac
    [[ -f "$cache/$g_sha.rpm" ]] ||
      { vrpm_refuse "$VRPM_RC_TRANSACTION" "$g_nevra is not in the local cache: run ./control.sh artifacts fetch; nothing was changed"; exit; }
    cp -- "$cache/$g_sha.rpm" "$work/local/$g_name-$g_version-$g_release.$g_arch.rpm" ||
      { vrpm_refuse "$VRPM_RC_TRANSACTION" "cannot copy $g_nevra from the cache"; exit; }
    grc_verify_rpm "$work/local/$g_name-$g_version-$g_release.$g_arch.rpm" "$key_copy" "$work/keyring.l$n" "$line" ||
      { vrpm_refuse "$VRPM_RC_TRANSACTION" "the cached $g_nevra failed verification at consumption; nothing was changed"; exit; }
    files+=("$work/local/$g_name-$g_version-$g_release.$g_arch.rpm"); lines+=("$line")
  done <<< "$manifest"
  if (( ${#files[@]} == 0 )); then vrpm_log 'every qualified GNOME extension RPM is already installed exactly'; exit 0; fi

  # --- DNF5 resolves and downloads the dependencies; nothing is installed yet.
  LC_ALL=C dnf5 -y --no-plugins --setopt=install_weak_deps=False --setopt=allow_vendor_change=False \
      --setopt=pkg_gpgcheck=1 --setopt=localpkg_gpgcheck=1 "${GRC_REPOS[@]}" install --store "$work/transaction" -- "${files[@]}" ||
    { vrpm_refuse "$VRPM_RC_TRANSACTION" "DNF5 could not resolve the installation of the qualified extensions (missing dependency or conflict); nothing was changed"; exit; }
  local listing
  listing="$(vrpm_list_stored_transaction "$work/transaction/transaction.json" "${#files[@]}")" ||
    { vrpm_refuse "$VRPM_RC_TRANSACTION" "unexpected transaction (only fresh installations are allowed; update the system first if a dependency needs an upgrade); nothing was changed"; exit; }

  # --- Local files are exactly the verified ones; dependencies are Fedora 45 signed.
  local nevra reason origin path f identity f_name f_epoch f_version f_release f_arch f_header f_payload f_algo f_sha
  local seals="$work/seals" headers="$work/headers.expected" m=0 matched entry
  : > "$seals"; : > "$headers"
  mkdir -m 0700 -- "$work/query" || exit "$VRPM_RC_USAGE"
  while IFS=$'\t' read -r nevra reason origin path; do
    m=$((m + 1))
    f="$work/transaction/${path#./}"
    # DNF5 does not store local files: place the verified private copy under the
    # stored name; its digests are checked against the lock just below.
    if [[ "$origin" == @commandline && ! -e "$f" ]]; then
      if ! { [[ -d "$work/transaction/packages" ]] || mkdir -m 0700 -- "$work/transaction/packages"; } ||
          ! cp -- "$work/local/${path##*/}" "$f"; then
        vrpm_refuse "$VRPM_RC_TRANSACTION" "cannot stage the verified local file for $nevra"; exit
      fi
    fi
    [[ -f "$f" && ! -L "$f" ]] || { vrpm_refuse "$VRPM_RC_TRANSACTION" "stored artifact missing for $nevra"; exit; }
    identity="$(vrpm_read_identity "$f" "$work/query")" || { vrpm_refuse "$VRPM_RC_VERIFY" "unreadable RPM header for $nevra"; exit; }
    IFS=$'\t' read -r f_name f_epoch f_version f_release f_arch f_header f_payload f_algo f_sha <<< "$identity"
    [[ "$(vrpm_nevra "$f_name" "$f_epoch" "$f_version" "$f_release" "$f_arch")" == "$nevra" ]] ||
      { vrpm_refuse "$VRPM_RC_VERIFY" "stored artifact $path is not $nevra"; exit; }
    [[ "$f_header" =~ ^[0-9a-f]{64}$ && "$f_payload" =~ ^[0-9a-f]{64}$ && "$f_algo" == 8 ]] ||
      { vrpm_refuse "$VRPM_RC_VERIFY" "missing SHA-256 digests for $nevra"; exit; }
    if [[ "$origin" == @commandline ]]; then
      matched=''
      for entry in "${lines[@]}"; do
        grc_fields "$entry"
        [[ "$g_nevra" == "$nevra" ]] && matched="$entry"
      done
      [[ -n "$matched" ]] || { vrpm_refuse "$VRPM_RC_TRANSACTION" "unexpected local package $nevra"; exit; }
      grc_fields "$matched"
      [[ "$f_sha $f_header $f_payload" == "$g_sha $g_header $g_payload" ]] ||
        { vrpm_refuse "$VRPM_RC_TRANSACTION" "stored $nevra differs from the verified cached file"; exit; }
    else
      [[ "$reason" == Dependency && ( "$origin" == fedora || "$origin" == updates ) ]] ||
        { vrpm_refuse "$VRPM_RC_TRANSACTION" "$nevra would come from repository $origin, not fedora/updates"; exit; }
      vrpm_verify_signature "$f" "$key_copy" "$fpr" "$work/keyring.t$m" || exit
      vrpm_log "dependency $nevra from $origin: signed by the Fedora 45 key"
    fi
    printf '%s\t%s\n' "$f" "$f_sha" >> "$seals"
    printf '%s\n' "$f_header" >> "$headers"
  done <<< "$listing"
  LC_ALL=C sort -o "$headers" "$headers"

  # --- Non-mutating checks (code 12), then the key gate (code 15 from there on).
  local before="$work/inventory.before" after="$work/inventory.after"
  local keys_before="$work/keys.before" keys_after="$work/keys.after" keys_final="$work/keys.final"
  grc_seals_intact() {
    local sf ss
    while IFS=$'\t' read -r sf ss; do vrpm_seal_intact "$sf" "$ss" || return 1; done < "$seals"
  }
  vrpm_inventory > "$before" || { vrpm_refuse "$VRPM_RC_TRANSACTION" "cannot read the RPM inventory; nothing was changed"; exit; }
  vrpm_system_keys > "$keys_before" || { vrpm_refuse "$VRPM_RC_TRANSACTION" "cannot read the system keyring; nothing was changed"; exit; }
  grc_seals_intact || { vrpm_refuse "$VRPM_RC_TRANSACTION" "a stored artifact changed after verification; nothing was changed"; exit; }
  vrpm_key_gate "$key_copy" "$key_sha" "$fpr" "$keys_before" "$keys_after" || exit
  grc_seals_intact || { vrpm_refuse_after_key "a stored artifact changed after verification"; exit; }

  # --- Replay without any repository: exactly the verified files are installed.
  vrpm_dnf "$work" replay -- "$work/transaction" ||
    { vrpm_refuse "$VRPM_RC_EXECUTION" "dnf5 replay failed for the qualified GNOME extensions"; exit; }
  vrpm_inventory > "$after" || { vrpm_refuse "$VRPM_RC_DIVERGENCE" "cannot read the RPM inventory after installation"; exit; }
  local removed added
  removed="$(LC_ALL=C comm -23 "$before" "$after")"
  [[ -z "$removed" ]] || { vrpm_refuse "$VRPM_RC_DIVERGENCE" "packages removed or replaced: ${removed//$'\n'/, }"; exit; }
  added="$(LC_ALL=C comm -13 "$before" "$after" | awk -F '\t' '{ print $2 }' | LC_ALL=C sort)"
  [[ "$added" == "$(< "$headers")" ]] || { vrpm_refuse "$VRPM_RC_DIVERGENCE" "installed headers differ from the verified artifacts"; exit; }
  for entry in "${lines[@]}"; do
    [[ "$(grc_installed_state "$entry")" == exact ]] ||
      { grc_fields "$entry"; vrpm_refuse "$VRPM_RC_DIVERGENCE" "installed $g_name differs from the verified file"; exit; }
  done
  vrpm_system_keys > "$keys_final" && [[ "$(< "$keys_after")" == "$(< "$keys_final")" ]] ||
    { vrpm_refuse "$VRPM_RC_DIVERGENCE" "the system keyring changed during the installation"; exit; }
  vrpm_log "installed ${#files[@]} qualified GNOME extension RPM(s) and $((m - ${#files[@]})) Fedora 45 dependencies; inventory diff and digests match"
)
