#!/usr/bin/env bash
# Verified installation of ONE local RPM fetched from an approved HTTPS URL.
#
# Everything is refused unless proven, in this order:
#   1. single HTTPS download (HTTPS-only redirects, TLS >= 1.2, bounded size and time)
#      into a private 0700 work directory; the URL itself never reaches DNF or rpm;
#   2. the pinned key file is copied once into the work directory and sealed (SHA-256);
#      only that private copy is verified and later imported. The OpenPGP signature is
#      checked against an ISOLATED keyring that holds exactly the pinned key (full
#      fingerprint); digests alone are never taken as authenticity;
#   3. exact identity (name, epoch, version, optional release, arch) and a seal:
#      file SHA-256, SHA256HEADER and PAYLOADSHA256;
#   4. DNF5 transaction stored with --store, without any repository, and validated
#      from its JSON: exactly one Install of the expected NEVRA, nothing else;
#   5. every check that does not change the system runs first (rpm --test for the
#      fallback, RPM inventory, system keyring snapshot, seals of the package and of the
#      key copy); only then the key copy enters the system keyring, and only when a
#      pinned fingerprint is missing there (keys already present are never touched nor
#      removed). The keyring change is accounted for exactly; the stored transaction is
#      replayed (dnf5 replay, localpkg_gpgcheck=1) after re-hashing the sealed file;
#   6. exact before/after RPM inventory diff, installed header/payload digests, and an
#      unchanged system keyring during the execution.
# The rpm -i --nodeps fallback is off unless the caller declares the exact
# dependency list it tolerates, and every one of those dependencies is present.
#
# Return codes (stable, used by callers and tests):
VRPM_RC_USAGE=2          # invalid call or missing prerequisite; nothing changed
VRPM_RC_DOWNLOAD=10      # download failed; nothing changed; another approved URL may be tried
VRPM_RC_VERIFY=11        # authenticity/identity refused; nothing changed
VRPM_RC_TRANSACTION=12   # transaction refused before execution; system keyring untouched
VRPM_RC_EXECUTION=13     # DNF/rpm failed while executing; the system may have changed
VRPM_RC_DIVERGENCE=14    # executed transaction differs from the validated one
VRPM_RC_KEYRING=15       # stopped after the key import: the pinned key was added to the
                         # system keyring (or the import may have changed it); no package
                         # was installed

VRPM_MAX_BYTES_DEFAULT=1048576
VRPM_MAX_BYTES_CEILING=536870912

vrpm_log() { printf 'verified-rpm: %s\n' "$*" >&2; }
vrpm_refuse() { local rc="$1"; shift; vrpm_log "REFUSED: $*"; return "$rc"; }

# Exact HTTPS URL shape: no user info, no query, no fragment, no whitespace.
vrpm_url_shape_ok() {
  [[ "$1" =~ ^https://[A-Za-z0-9.-]+(:[0-9]{1,5})?/[A-Za-z0-9._~/%+-]+$ && "$1" != *..* ]]
}

vrpm_fingerprint_ok() { [[ "$1" =~ ^[0-9A-F]{40}$ ]]; }

# vrpm_line_in WORD LINES: WORD is exactly one of the newline-separated LINES.
vrpm_line_in() { [[ $'\n'"$2"$'\n' == *$'\n'"$1"$'\n'* ]]; }

# vrpm_make_workdir: private directory owned by the caller, mode 0700, never a link.
vrpm_make_workdir() {
  local dir
  dir="$(umask 077; mktemp -d -p /tmp vrpm.XXXXXXXXXX)" || return 1
  [[ -d "$dir" && ! -L "$dir" && -O "$dir" ]] || return 1
  [[ "$(stat -c '%a' "$dir")" == 700 ]] || return 1
  printf '%s\n' "$dir"
}

# vrpm_download URL DEST MAX_BYTES: one attempt, no retry, no reuse.
vrpm_download() {
  local url="$1" dest="$2" max="$3" size
  [[ ! -e "$dest" && ! -L "$dest" ]] || { vrpm_refuse "$VRPM_RC_USAGE" "download target already exists"; return; }
  # -q first: never read a .curlrc that could weaken TLS or redirects.
  if ! curl -q --fail --silent --show-error --location --max-redirs 5 \
      --proto '=https' --proto-redir '=https' --tlsv1.2 \
      --connect-timeout 20 --max-time 120 --max-filesize "$max" \
      --output "$dest" -- "$url"; then
    rm -f -- "$dest"
    vrpm_refuse "$VRPM_RC_DOWNLOAD" "download failed or was not HTTPS end to end: $url"
    return
  fi
  [[ -f "$dest" && ! -L "$dest" ]] || { vrpm_refuse "$VRPM_RC_DOWNLOAD" "download produced no regular file"; return; }
  size="$(stat -c '%s' "$dest")"
  if (( size == 0 || size > max )); then
    rm -f -- "$dest"
    vrpm_refuse "$VRPM_RC_DOWNLOAD" "download size $size outside 1..$max bytes"
    return
  fi
}

# vrpm_keyring_fingerprints KEYFILE KEYRING_DIR: lower-case fingerprints of every
# certificate in KEYFILE, read through a throw-away rpm keyring (never the system one).
vrpm_keyring_fingerprints() {
  local key="$1" keyring="$2"
  [[ -f "$key" && ! -L "$key" && -r "$key" ]] || return 1
  [[ "$keyring" == /* && ! -e "$keyring" ]] || return 1
  mkdir -m 0700 -- "$keyring" || return 1
  LC_ALL=C rpmkeys --dbpath "$keyring" --import "$key" >/dev/null 2>&1 || return 1
  LC_ALL=C rpmkeys --dbpath "$keyring" --list | awk '{ print tolower($1) }' | LC_ALL=C sort -u
}

# vrpm_fingerprint_set LIST: comma-separated upper-case fingerprints -> sorted lower-case lines.
vrpm_fingerprint_set() { tr ',' '\n' <<< "${1,,}" | LC_ALL=C sort -u; }

# vrpm_verify_signature FILE KEYFILE FINGERPRINTS KEYRING_DIR
# FINGERPRINTS: one fingerprint, or the comma-separated set approved for one vendor.
# The key file must hold exactly that set; the header signer must belong to it.
vrpm_verify_signature() {
  local file="$1" key="$2" fpr="$3" keyring="$4" listed out rc=0 line signer
  local want header_ok=0 hdr_digest=0 payload_digest=0
  want="$(vrpm_fingerprint_set "$fpr")"
  listed="$(vrpm_keyring_fingerprints "$key" "$keyring")" ||
    { vrpm_refuse "$VRPM_RC_VERIFY" "pinned key file $key is unreadable or not an OpenPGP key"; return; }
  [[ "$listed" == "$want" ]] ||
    { vrpm_refuse "$VRPM_RC_VERIFY" "key file $key holds [${listed//$'\n'/ }], expected exactly $fpr"; return; }
  out="$(LC_ALL=C rpmkeys --dbpath "$keyring" --define '_pkgverify_level all' -Kv -- "$file" 2>&1)" || rc=$?
  while IFS= read -r line; do
    if [[ "$line" =~ :\ (BAD|NOKEY|NOTTRUSTED)([[:space:]]|$) ]]; then
      vrpm_refuse "$VRPM_RC_VERIFY" "signature check reported ${BASH_REMATCH[1]}: ${line#"${line%%[![:space:]]*}"}"; return
    fi
    if [[ "$line" =~ key\ fingerprint:\ ([0-9a-f]+): ]]; then
      signer="${BASH_REMATCH[1]}"
      vrpm_line_in "$signer" "$want" || { vrpm_refuse "$VRPM_RC_VERIFY" "package signed by $signer, expected ${fpr,,}"; return; }
    fi
    [[ "$line" =~ ^[[:space:]]+Header\ OpenPGP\ V[0-9]+\ [^[:space:]]+\ signature,\ key\ fingerprint:\ ([0-9a-f]{40}):\ OK$ ]] &&
      vrpm_line_in "${BASH_REMATCH[1]}" "$want" && header_ok=1
    [[ "$line" =~ ^[[:space:]]+Header\ SHA256\ digest:\ OK$ ]] && hdr_digest=1
    [[ "$line" =~ ^[[:space:]]+Payload\ SHA256\ digest:\ OK$ ]] && payload_digest=1
  done <<< "$out"
  (( header_ok )) || { vrpm_refuse "$VRPM_RC_VERIFY" "no header signature by the pinned key $fpr (unsigned package?)"; return; }
  (( hdr_digest && payload_digest )) || { vrpm_refuse "$VRPM_RC_VERIFY" "SHA-256 header or payload digest not verified"; return; }
  (( rc == 0 )) || { vrpm_refuse "$VRPM_RC_VERIFY" "rpmkeys -K failed (rc=$rc)"; return; }
}

# vrpm_read_identity FILE KEYRING_DIR: prints 9 fields, tab separated:
# name epoch version release arch sha256header payloadsha256 payloadalgo file_sha256
vrpm_read_identity() {
  local file="$1" keyring="$2" header digest
  header="$(LC_ALL=C rpm --dbpath "$keyring" -qp \
    --qf '%{NAME}\t%{EPOCHNUM}\t%{VERSION}\t%{RELEASE}\t%{ARCH}\t%{SHA256HEADER}\t%{PAYLOADSHA256}\t%{PAYLOADSHA256ALGO}\n' \
    -- "$file" 2>/dev/null)" || return 1
  [[ "$header" != *$'\n'* ]] || return 1
  digest="$(sha256sum -- "$file" | awk '{ print $1 }')" || return 1
  printf '%s\t%s\n' "$header" "$digest"
}

# vrpm_nevra NAME EPOCH VERSION RELEASE ARCH: DNF spelling (epoch only when non-zero).
vrpm_nevra() {
  if [[ "$2" == 0 ]]; then printf '%s-%s-%s.%s\n' "$1" "$3" "$4" "$5"
  else printf '%s-%s:%s-%s.%s\n' "$1" "$2" "$3" "$4" "$5"; fi
}

# vrpm_requires FILE KEYRING_DIR: sorted requirements, rpmlib() capabilities excluded.
vrpm_requires() {
  LC_ALL=C rpm --dbpath "$2" -qp --requires -- "$1" 2>/dev/null | grep -v '^rpmlib(' | LC_ALL=C sort -u
}

# vrpm_inventory: exact installed package set, one "NEVRA<TAB>SHA256HEADER" line per
# header. OpenPGP keys (gpg-pubkey headers of the rpmdb keyring) are accounted for
# separately by vrpm_system_keys, so that a key import is never mistaken for a package.
vrpm_inventory() {
  LC_ALL=C rpm -qa --qf '%{NAME}\t%{NEVRA}\t%{SHA256HEADER}\n' |
    awk -F '\t' -v OFS='\t' '$1 != "gpg-pubkey" { print $2, $3 }' | LC_ALL=C sort
}

# vrpm_system_keys: sorted lower-case fingerprints of the system keyring.
vrpm_system_keys() {
  local listed
  listed="$(LC_ALL=C rpmkeys --list)" || return 1
  awk 'NF { print tolower($1) }' <<< "$listed" | LC_ALL=C sort -u
}

# vrpm_stage_key SOURCE COPY: private copy of a key file; prints the copy's SHA-256.
# Only this copy is verified and imported: the source may change afterwards.
vrpm_stage_key() {
  local src="$1" copy="$2"
  [[ -f "$src" && ! -L "$src" && -r "$src" ]] || return 1
  mkdir -m 0700 -- "${copy%/*}" || return 1
  (umask 077; cp -- "$src" "$copy") || return 1
  [[ -f "$copy" && ! -L "$copy" ]] || return 1
  sha256sum -- "$copy" | awk '{ print $1 }'
}

# vrpm_key_gate KEY_COPY KEY_SHA FINGERPRINTS KEYS_BEFORE KEYS_AFTER
# The only place where the system keyring may change. KEYS_BEFORE is the snapshot taken
# with the other non-mutating checks. The verified private copy is imported only when a
# pinned fingerprint is missing; keys already present are left alone, none is removed.
# Afterwards the keyring must differ from the snapshot by exactly the missing keys.
# Sets VRPM_KEY_IMPORTED. Returns 0, 12 (nothing changed) or 15 (keyring changed).
VRPM_KEY_IMPORTED=0
vrpm_key_gate() {
  local copy="$1" sha="$2" set="$3" before="$4" after="$5" want missing added removed
  VRPM_KEY_IMPORTED=0
  want="$(vrpm_fingerprint_set "$set")"
  vrpm_seal_intact "$copy" "$sha" ||
    { vrpm_refuse "$VRPM_RC_TRANSACTION" "the private copy of the pinned key changed after verification; system keyring unchanged"; return; }
  missing="$(LC_ALL=C comm -23 <(printf '%s\n' "$want") "$before")"
  if [[ -n "$missing" ]]; then
    VRPM_KEY_IMPORTED=1
    LC_ALL=C rpmkeys --import "$copy" ||
      { vrpm_refuse "$VRPM_RC_KEYRING" "importing the pinned key failed; the system keyring may have changed; no package was installed"; return; }
  fi
  vrpm_system_keys > "$after" ||
    { vrpm_refuse "$VRPM_RC_KEYRING" "cannot read the system keyring after the key step; no package was installed"; return; }
  removed="$(LC_ALL=C comm -23 "$before" "$after")"
  added="$(LC_ALL=C comm -13 "$before" "$after")"
  [[ -z "$removed" ]] ||
    { vrpm_refuse "$VRPM_RC_KEYRING" "system keyring lost [${removed//$'\n'/ }] during the key step; no package was installed"; return; }
  [[ "$added" == "$missing" ]] ||
    { vrpm_refuse "$VRPM_RC_KEYRING" "system keyring gained [${added//$'\n'/ }], expected [${missing//$'\n'/ }]; no package was installed"; return; }
  if (( VRPM_KEY_IMPORTED )); then vrpm_log "pinned key imported into the system keyring: ${missing//$'\n'/ }"; fi
}

# vrpm_refuse_after_key MESSAGE: a refusal after the key gate states what changed.
vrpm_refuse_after_key() {
  if (( VRPM_KEY_IMPORTED )); then
    vrpm_refuse "$VRPM_RC_KEYRING" "$*; the pinned key imported into the system keyring is kept; no package was installed"
  else
    vrpm_refuse "$VRPM_RC_TRANSACTION" "$*; system keyring unchanged; no package was installed"
  fi
}

# vrpm_dnf_base WORK: DNF5 without any repository nor plugin: only the local file
# and the installed system can take part in the transaction.
vrpm_dnf() {
  local work="$1"; shift
  [[ -d "$work/no-repos" ]] || mkdir -m 0700 -- "$work/no-repos" || return 1
  LC_ALL=C dnf5 -y --no-plugins --setopt="reposdir=$work/no-repos" \
    --setopt=install_weak_deps=False --setopt=localpkg_gpgcheck=1 --setopt=pkg_gpgcheck=1 \
    --setopt=allow_vendor_change=False "$@"
}

# vrpm_validate_transaction JSON EXPECTED_NEVRA PACKAGE_BASENAME
# Machine-readable check of the stored DNF5 transaction: one Install, nothing else.
vrpm_validate_transaction() {
  python3 -I - "$1" "$2" "$3" <<'PY'
import json, sys
path, nevra, base = sys.argv[1:4]
def refuse(msg):
    print(f"verified-rpm: REFUSED: stored transaction: {msg}", file=sys.stderr)
    sys.exit(1)
try:
    with open(path, encoding="utf-8") as handle:
        data = json.load(handle)
except (OSError, ValueError) as error:
    refuse(f"unreadable transaction.json ({error})")
if not isinstance(data, dict) or set(data) != {"rpms", "version"}:
    refuse(f"unexpected top-level content {sorted(data) if isinstance(data, dict) else type(data).__name__}")
if not str(data["version"]).startswith("1."):
    refuse(f"unsupported format version {data['version']!r}")
rpms = data["rpms"]
if not isinstance(rpms, list) or len(rpms) != 1:
    found = [f"{r.get('action')} {r.get('nevra')}" for r in rpms] if isinstance(rpms, list) else rpms
    refuse(f"expected exactly one package, found {found}")
item = rpms[0]
expected = {"nevra": nevra, "action": "Install", "reason": "User",
            "repo_id": "@stored_transaction(@commandline)", "package_path": f"./packages/{base}"}
if set(item) != set(expected):
    refuse(f"unexpected package fields {sorted(item)}")
for key, value in expected.items():
    if item[key] != value:
        refuse(f"{key} is {item[key]!r}, expected {value!r}")
PY
}

# vrpm_list_stored_transaction JSON: strict reading of a stored DNF5 transaction that may
# carry dependencies. Only fresh installations are accepted: one package asked by the
# user, the others pulled as dependencies; any removal, upgrade, downgrade, reinstall,
# replacement, weak dependency, group or unknown field is refused. Prints one line per
# package: NEVRA<TAB>REASON<TAB>ORIGIN_REPO<TAB>PACKAGE_PATH.
# With LOCAL_COUNT (> 0): exactly LOCAL_COUNT packages are asked by the user, each from a
# local file the caller verified (@commandline); every dependency still comes from a
# repository. Without it, a local file is always refused.
vrpm_list_stored_transaction() {
  python3 -I - "$1" "${2:-0}" <<'PY'
import json, re, sys
def refuse(msg):
    print(f"verified-rpm: REFUSED: stored transaction: {msg}", file=sys.stderr)
    sys.exit(1)
try:
    with open(sys.argv[1], encoding="utf-8") as handle:
        data = json.load(handle)
except (OSError, ValueError) as error:
    refuse(f"unreadable transaction.json ({error})")
if not isinstance(data, dict) or set(data) != {"rpms", "version"}:
    refuse(f"unexpected top-level content {sorted(data) if isinstance(data, dict) else type(data).__name__}")
if not str(data["version"]).startswith("1."):
    refuse(f"unsupported format version {data['version']!r}")
rpms = data["rpms"]
if not isinstance(rpms, list) or not rpms:
    refuse("no package in the transaction")
fields = {"nevra", "action", "reason", "repo_id", "package_path"}
origin_re = re.compile(r"@stored_transaction\((@commandline|[A-Za-z0-9_.:-]+)\)")
path_re = re.compile(r"\./packages/[A-Za-z0-9._+~^-]+\.rpm")
nevra_re = re.compile(r"[A-Za-z0-9._+~^:-]+")
local_users = int(sys.argv[2])
users, paths, lines = 0, set(), []
for item in rpms:
    if isinstance(item, dict) and item.get("action") != "Install":
        refuse(f"{item.get('action')} {item.get('nevra')} is not a fresh installation")
    if not isinstance(item, dict) or set(item) != fields or not all(isinstance(v, str) for v in item.values()):
        refuse(f"unexpected package entry {item!r}")
    if item["reason"] not in ("User", "Dependency"):
        refuse(f"{item['nevra']} has reason {item['reason']!r}")
    users += item["reason"] == "User"
    origin = origin_re.fullmatch(item["repo_id"])
    if not origin:
        refuse(f"{item['nevra']} does not come from a repository ({item['repo_id']!r})")
    if (origin.group(1) == "@commandline") != (local_users > 0 and item["reason"] == "User"):
        refuse(f"{item['nevra']} ({item['reason']}) has an unexpected origin {item['repo_id']!r}")
    if not path_re.fullmatch(item["package_path"]) or item["package_path"] in paths:
        refuse(f"{item['nevra']} has an unexpected package path {item['package_path']!r}")
    if not nevra_re.fullmatch(item["nevra"]):
        refuse(f"unexpected NEVRA {item['nevra']!r}")
    paths.add(item["package_path"])
    lines.append("\t".join((item["nevra"], item["reason"], origin.group(1), item["package_path"])))
if users != max(local_users, 1):
    refuse(f"expected exactly {max(local_users, 1)} package(s) asked by the user, found {users}")
print("\n".join(lines))
PY
}

# vrpm_check_post_install BEFORE AFTER NEVRA SHA256HEADER PAYLOADSHA256
vrpm_check_post_install() {
  local before="$1" after="$2" nevra="$3" header="$4" payload="$5" removed added installed
  removed="$(LC_ALL=C comm -23 "$before" "$after")"
  added="$(LC_ALL=C comm -13 "$before" "$after")"
  if [[ -n "$removed" ]]; then
    vrpm_refuse "$VRPM_RC_DIVERGENCE" "packages removed or replaced: ${removed//$'\n'/, }"; return
  fi
  if [[ "$added" != "$nevra"$'\t'"$header" ]]; then
    vrpm_refuse "$VRPM_RC_DIVERGENCE" "installed set differs from the validated transaction: ${added//$'\n'/, }"; return
  fi
  installed="$(LC_ALL=C rpm -q --qf '%{SHA256HEADER} %{PAYLOADSHA256}\n' -- "$nevra" 2>/dev/null)" ||
    { vrpm_refuse "$VRPM_RC_DIVERGENCE" "$nevra is not installed"; return; }
  [[ "$installed" == "$header $payload" ]] ||
    { vrpm_refuse "$VRPM_RC_DIVERGENCE" "installed digests differ from the sealed file: $installed"; return; }
}

# vrpm_seal_intact FILE SHA256: re-hash just before execution.
vrpm_seal_intact() {
  local now
  [[ -f "$1" && ! -L "$1" ]] || return 1
  now="$(sha256sum -- "$1" | awk '{ print $1 }')" || return 1
  [[ "$now" == "$2" ]]
}

# vrpm_requirement_present REQ: a path must exist (a trailing slash means a
# directory); any other capability must be provided by an installed package.
vrpm_requirement_present() {
  case "$1" in
    */) [[ -d "$1" && ! -L "${1%/}" ]] ;;
    /*) [[ -e "$1" ]] ;;
    *) LC_ALL=C rpm -q --whatprovides -- "$1" >/dev/null 2>&1 ;;
  esac
}

# verified_local_rpm_install OPTIONS...: see the header. Refuses by default.
verified_local_rpm_install() (
  set -uo pipefail
  local url='' name='' version='' arch='' release='' epoch=0 key='' fpr='' max="$VRPM_MAX_BYTES_DEFAULT"
  local -a allowed=() fallback=()
  while (( $# )); do
    case "$1" in
      --url|--allowed-url|--name|--version|--release|--epoch|--arch|--key|--fingerprint|--max-bytes|--fallback-nodeps-require)
        (( $# >= 2 )) || { vrpm_refuse "$VRPM_RC_USAGE" "$1 needs a value"; exit; } ;;
      *) vrpm_refuse "$VRPM_RC_USAGE" "unknown option $1"; exit ;;
    esac
    case "$1" in
      --url) url="$2" ;;
      --allowed-url) allowed+=("$2") ;;
      --name) name="$2" ;;
      --version) version="$2" ;;
      --release) release="$2" ;;
      --epoch) epoch="$2" ;;
      --arch) arch="$2" ;;
      --key) key="$2" ;;
      --fingerprint) fpr="$2" ;;
      --max-bytes) max="$2" ;;
      --fallback-nodeps-require) fallback+=("$2") ;;
    esac
    shift 2
  done

  # --- Declared expectations: every one is mandatory and strictly shaped.
  [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*$ ]] || { vrpm_refuse "$VRPM_RC_USAGE" "invalid --name"; exit; }
  [[ "$version" =~ ^[A-Za-z0-9._+~^]+$ ]] || { vrpm_refuse "$VRPM_RC_USAGE" "invalid --version"; exit; }
  [[ -z "$release" || "$release" =~ ^[A-Za-z0-9._+~^]+$ ]] || { vrpm_refuse "$VRPM_RC_USAGE" "invalid --release"; exit; }
  [[ "$epoch" =~ ^(0|[1-9][0-9]{0,8})$ ]] || { vrpm_refuse "$VRPM_RC_USAGE" "invalid --epoch"; exit; }
  [[ "$arch" =~ ^(noarch|x86_64|aarch64|i686)$ ]] || { vrpm_refuse "$VRPM_RC_USAGE" "invalid --arch"; exit; }
  vrpm_fingerprint_ok "$fpr" || { vrpm_refuse "$VRPM_RC_USAGE" "--fingerprint must be 40 upper-case hex digits"; exit; }
  [[ -f "$key" && ! -L "$key" ]] || { vrpm_refuse "$VRPM_RC_USAGE" "missing pinned key file: $key"; exit; }
  [[ "$max" =~ ^[1-9][0-9]{0,9}$ ]] || { vrpm_refuse "$VRPM_RC_USAGE" "invalid --max-bytes"; exit; }
  (( max <= VRPM_MAX_BYTES_CEILING )) || { vrpm_refuse "$VRPM_RC_USAGE" "--max-bytes above $VRPM_MAX_BYTES_CEILING"; exit; }
  vrpm_url_shape_ok "$url" || { vrpm_refuse "$VRPM_RC_USAGE" "refusing a non-HTTPS or malformed URL: $url"; exit; }
  local candidate approved=0
  for candidate in "${allowed[@]}"; do [[ "$candidate" == "$url" ]] && approved=1; done
  (( approved )) || { vrpm_refuse "$VRPM_RC_USAGE" "URL is not in the approved list: $url"; exit; }
  local req
  for req in "${fallback[@]}"; do
    [[ -n "$req" && "$req" != *[[:space:]]* && "$req" != rpmlib\(* ]] || { vrpm_refuse "$VRPM_RC_USAGE" "invalid --fallback-nodeps-require"; exit; }
  done
  (( EUID == 0 )) || { vrpm_refuse "$VRPM_RC_USAGE" "installation requires root"; exit; }
  local tool
  for tool in curl rpm rpmkeys dnf5 python3 sha256sum; do
    command -v "$tool" >/dev/null 2>&1 || { vrpm_refuse "$VRPM_RC_USAGE" "missing prerequisite: $tool"; exit; }
  done
  if LC_ALL=C rpm -q -- "$name" >/dev/null 2>&1; then
    vrpm_refuse "$VRPM_RC_TRANSACTION" "$name is already installed; this helper only installs an absent package"; exit
  fi

  # --- Private work area, removed on every exit path.
  local work
  work="$(vrpm_make_workdir)" || { vrpm_refuse "$VRPM_RC_USAGE" "cannot create a private work directory"; exit; }
  trap 'rm -rf -- "$work"' EXIT
  local base="$name-$version.$arch.rpm" file
  file="$work/verified/$base"
  mkdir -m 0700 -- "$work/verified" || exit "$VRPM_RC_USAGE"

  # The pinned key is read once: verified and imported from this sealed private copy.
  local key_copy="$work/key/pinned.asc" key_sha
  key_sha="$(vrpm_stage_key "$key" "$key_copy")" && [[ "$key_sha" =~ ^[0-9a-f]{64}$ ]] ||
    { vrpm_refuse "$VRPM_RC_USAGE" "cannot copy the pinned key file $key"; exit; }

  vrpm_download "$url" "$file" "$max" || exit
  vrpm_verify_signature "$file" "$key_copy" "$fpr" "$work/keyring" || exit

  local identity f_name f_epoch f_version f_release f_arch f_header f_payload f_algo f_sha
  identity="$(vrpm_read_identity "$file" "$work/keyring")" || { vrpm_refuse "$VRPM_RC_VERIFY" "unreadable RPM header"; exit; }
  IFS=$'\t' read -r f_name f_epoch f_version f_release f_arch f_header f_payload f_algo f_sha <<< "$identity"
  [[ "$f_name $f_epoch $f_version $f_arch" == "$name $epoch $version $arch" ]] ||
    { vrpm_refuse "$VRPM_RC_VERIFY" "unexpected package identity: $f_name epoch=$f_epoch $f_version $f_arch (expected $name epoch=$epoch $version $arch)"; exit; }
  [[ -z "$release" || "$f_release" == "$release" ]] ||
    { vrpm_refuse "$VRPM_RC_VERIFY" "unexpected release $f_release (expected $release)"; exit; }
  [[ "$f_release" =~ ^[A-Za-z0-9._+~^]+$ ]] || { vrpm_refuse "$VRPM_RC_VERIFY" "invalid release field"; exit; }
  [[ "$f_header" =~ ^[0-9a-f]{64}$ ]] || { vrpm_refuse "$VRPM_RC_VERIFY" "missing SHA256HEADER"; exit; }
  [[ "$f_payload" =~ ^[0-9a-f]{64}$ && "$f_algo" == 8 ]] || { vrpm_refuse "$VRPM_RC_VERIFY" "missing SHA-256 PAYLOADSHA256"; exit; }
  [[ "$f_sha" =~ ^[0-9a-f]{64}$ ]] || exit "$VRPM_RC_VERIFY"
  local nevra
  nevra="$(vrpm_nevra "$f_name" "$f_epoch" "$f_version" "$f_release" "$f_arch")"
  vrpm_log "verified $nevra signed by $fpr (sha256 $f_sha)"

  # --- Transaction validated before execution, from DNF5's own JSON.
  local before="$work/inventory.before" after="$work/inventory.after" mode=dnf
  if vrpm_dnf "$work" install --store "$work/transaction" -- "$file"; then
    vrpm_validate_transaction "$work/transaction/transaction.json" "$nevra" "$base" || exit "$VRPM_RC_TRANSACTION"
  else
    (( ${#fallback[@]} )) || { vrpm_refuse "$VRPM_RC_TRANSACTION" "DNF5 could not resolve a transaction for $nevra"; exit; }
    local expected actual
    expected="$(printf '%s\n' "${fallback[@]}" | LC_ALL=C sort -u)"
    actual="$(vrpm_requires "$file" "$work/keyring")"
    [[ "$actual" == "$expected" ]] ||
      { vrpm_refuse "$VRPM_RC_TRANSACTION" "dependencies [${actual//$'\n'/, }] differ from the declared fallback case [${expected//$'\n'/, }]"; exit; }
    for req in "${fallback[@]}"; do
      vrpm_requirement_present "$req" || { vrpm_refuse "$VRPM_RC_TRANSACTION" "fallback dependency $req is not present"; exit; }
    done
    mode=rpm
  fi

  # --- Every check that leaves the system unchanged: refusals here are code 12.
  local keys_before="$work/keys.before" keys_after="$work/keys.after" keys_final="$work/keys.final"
  if [[ "$mode" == rpm ]]; then
    # Dependencies and conflicts only: the signature was proven in the isolated keyring,
    # and the pinned key is not in the system keyring yet.
    LC_ALL=C rpm -i --test --nodeps --define '_pkgverify_level digest' -- "$file" ||
      { vrpm_refuse "$VRPM_RC_TRANSACTION" "rpm --test refused the fallback installation; system keyring unchanged"; exit; }
  else
    mkdir -m 0700 -- "$work/transaction/packages" || exit "$VRPM_RC_TRANSACTION"
    cp -- "$file" "$work/transaction/packages/$base" || exit "$VRPM_RC_TRANSACTION"
    file="$work/transaction/packages/$base"
  fi
  vrpm_inventory > "$before" ||
    { vrpm_refuse "$VRPM_RC_TRANSACTION" "cannot read the RPM inventory; system keyring unchanged"; exit; }
  vrpm_system_keys > "$keys_before" ||
    { vrpm_refuse "$VRPM_RC_TRANSACTION" "cannot read the system keyring; system keyring unchanged"; exit; }
  vrpm_seal_intact "$file" "$f_sha" ||
    { vrpm_refuse "$VRPM_RC_TRANSACTION" "sealed file changed after verification; system keyring unchanged"; exit; }

  # --- The system keyring may change here, and only here (code 15 from now on).
  vrpm_key_gate "$key_copy" "$key_sha" "$fpr" "$keys_before" "$keys_after" || exit
  vrpm_seal_intact "$file" "$f_sha" || { vrpm_refuse_after_key "sealed file changed after verification"; exit; }
  if [[ "$mode" == rpm ]]; then
    vrpm_log "dependency fallback: rpm -i --nodeps for the declared case only"
    LC_ALL=C rpm -i --nodeps --define '_pkgverify_level all' -- "$file" ||
      { vrpm_refuse "$VRPM_RC_EXECUTION" "rpm -i failed for $nevra"; exit; }
  else
    vrpm_dnf "$work" replay -- "$work/transaction" ||
      { vrpm_refuse "$VRPM_RC_EXECUTION" "dnf5 replay failed for $nevra"; exit; }
  fi
  vrpm_inventory > "$after" || { vrpm_refuse "$VRPM_RC_DIVERGENCE" "cannot read the RPM inventory after installation"; exit; }
  vrpm_check_post_install "$before" "$after" "$nevra" "$f_header" "$f_payload" || exit
  vrpm_system_keys > "$keys_final" ||
    { vrpm_refuse "$VRPM_RC_DIVERGENCE" "cannot read the system keyring after the installation of $nevra"; exit; }
  [[ "$(< "$keys_after")" == "$(< "$keys_final")" ]] ||
    { vrpm_refuse "$VRPM_RC_DIVERGENCE" "the system keyring changed during the installation of $nevra: lost [$(LC_ALL=C comm -23 "$keys_after" "$keys_final" | tr '\n' ' ')] gained [$(LC_ALL=C comm -13 "$keys_after" "$keys_final" | tr '\n' ' ')]"; exit; }
  vrpm_log "installed $nevra ($mode): inventory diff and digests match the verified file"
)
