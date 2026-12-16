#!/usr/bin/env bash
# Local cache of the four qualified GNOME extension archives (Gtk4 DING, Show Desktop
# Button, Vitals, Tiling Assistant; profiles/fedora45/gnome-extensions.lock). Same
# conventions as the RPM cache (lib/gnome_rpm_cache.sh, ADR 0028); nothing is trusted
# because it is in the cache.
#
#   fetch   (operator, explicit): the exact lock URL over strict HTTPS (or, when
#           FGC_EXTENSION_ARTIFACT_CACHE names a directory, its PREFIX.zip: an offline
#           source, verified the same way); stored atomically, only after verification,
#           as state/artifacts/gnome-extensions/<sha256>.zip (directory 0700, files 0600).
#   check   (dry-run, APPLY gate): the same verification, read-only, no network.
#   stage   (installation): a private copy of the cached file, verified again; only
#           that copy is installed.
# Verification: SHA-256 of the lock (the trust anchor), safe ZIP structure, metadata
# (UUID, version, GNOME Shell 51), settings schema; Gtk4 DING also its reviewed manager.
# The caller has validated the profile and sourced the lock (install-pinned-extension.sh).
# Return codes: those of lib/verified_rpm.sh (2 usage, 10 download, 11 verification).
# shellcheck source=lib/verified_rpm.sh
source "$(dirname "${BASH_SOURCE[0]}")/verified_rpm.sh"

gec_log() { printf 'extension-archive: %s\n' "$*" >&2; }
gec_refuse() { local rc="$1"; shift; gec_log "REFUSED: $*"; return "$rc"; }

GEC_PREFIXES=(DING SHOW_DESKTOP_PLUS RESOURCE_MONITOR TILING_ASSISTANT)
GEC_MAX_BYTES=33554432

gec_cache_dir() { printf '%s/state/artifacts/gnome-extensions\n' "$1"; }

# gec_fields PREFIX: sets the e_* variables from the sourced lock.
gec_fields() {
  local p="$1" k
  case "$p" in DING|SHOW_DESKTOP_PLUS|RESOURCE_MONITOR|TILING_ASSISTANT) ;; *) return 1 ;; esac
  k="${p}_UUID"; e_uuid="${!k:-}"; k="${p}_SOURCE_URL"; e_url="${!k:-}"
  k="${p}_SHA256"; e_sha="${!k:-}"; k="${p}_VERSION"; e_version="${!k:-}"
  k="${p}_SHELL_VERSION"; e_shell="${!k:-}"; k="${p}_SCHEMA"; e_schema="${!k:--}"
  [[ "$e_sha" =~ ^[0-9a-f]{64}$ && -n "$e_uuid" && -n "$e_version" && -n "$e_shell" ]] && vrpm_url_shape_ok "$e_url"
}

# gec_verify ROOT PREFIX FILE: FILE is exactly the qualified archive. Returns 0 or 11.
gec_verify() {
  local root="$1" p="$2" file="$3" e_uuid e_url e_sha e_version e_shell e_schema
  gec_fields "$p" || { gec_refuse "$VRPM_RC_USAGE" "$p: invalid lock entry"; return; }
  [[ -f "$file" && ! -L "$file" ]] || { gec_refuse "$VRPM_RC_VERIFY" "$p: $file is not a regular file"; return; }
  python3 -I "$root/scripts/gnome/verify-extension-archive.py" archive "$file" "$e_sha" "$e_uuid" "$e_shell" "$e_version" "$e_schema" ||
    { gec_refuse "$VRPM_RC_VERIFY" "$p: $file is not the qualified archive $e_uuid v$e_version"; return; }
  if [[ "$p" == DING ]]; then
    python3 -I "$root/scripts/gnome/verify-ding-source.py" verify-zip "$file" >/dev/null ||
      { gec_refuse "$VRPM_RC_VERIFY" "$p: the reviewed Gtk4 DING manager is not in $file"; return; }
  fi
}

# gec_cache_dir_ok DIR: absent, or a real directory of the caller with mode 0700.
gec_cache_dir_ok() {
  local dir="$1"
  [[ ! -e "$dir" && ! -L "$dir" ]] && return 0
  [[ -d "$dir" && ! -L "$dir" && -O "$dir" && "$(stat -c '%a' "$dir")" == 700 ]]
}

# gec_cached_file ROOT PREFIX: path of the cache entry (it may not exist).
gec_cached_file() {
  local e_uuid e_url e_sha e_version e_shell e_schema
  gec_fields "$2" || return 1
  printf '%s/%s.zip\n' "$(gec_cache_dir "$1")" "$e_sha"
}

# gec_check ROOT [PREFIX...]: read-only, offline. Every named archive (default: all
# four) is in the cache and verified. Returns 0, 2 or 11.
gec_check() (
  set -uo pipefail
  local root="$1" cache file p bad=0
  shift
  local -a prefixes=("$@")
  (( ${#prefixes[@]} )) || prefixes=("${GEC_PREFIXES[@]}")
  cache="$(gec_cache_dir "$root")"
  gec_cache_dir_ok "$cache" || { gec_refuse "$VRPM_RC_VERIFY" "$cache must be a real directory of $(id -un) with mode 0700"; exit; }
  for p in "${prefixes[@]}"; do
    file="$(gec_cached_file "$root" "$p")" || { gec_refuse "$VRPM_RC_USAGE" "$p: invalid lock entry"; exit; }
    if [[ ! -e "$file" && ! -L "$file" ]]; then
      gec_log "REFUSED: $p is not in the local cache $cache"; bad=1; continue
    fi
    if [[ -O "$file" && "$(stat -c '%a' "$file")" == 600 ]] && gec_verify "$root" "$p" "$file"; then
      gec_log "$p: cached archive verified (SHA-256, structure, metadata)"
    else
      gec_log "REFUSED: $p: the cached archive is invalid or not private"; bad=1
    fi
  done
  if (( bad )); then
    gec_log 'the qualified GNOME extension archives are not all available locally: run ./control.sh artifacts fetch (nothing was changed)'
    exit "$VRPM_RC_VERIFY"
  fi
)

# gec_fetch ROOT: explicit download of the four archives into the cache. Writes only
# the cache; a verified cached copy is kept, an invalid one is replaced.
gec_fetch() (
  set -uo pipefail
  local root="$1" cache work p file candidate partial source="${FGC_EXTENSION_ARTIFACT_CACHE:-}" bad=0
  local e_uuid e_url e_sha e_version e_shell e_schema
  [[ -z "$source" || ( "$source" == /* && -d "$source" ) ]] ||
    { gec_refuse "$VRPM_RC_USAGE" "FGC_EXTENSION_ARTIFACT_CACHE must be an absolute directory"; exit; }
  cache="$(gec_cache_dir "$root")"
  gec_cache_dir_ok "$cache" || { gec_refuse "$VRPM_RC_USAGE" "$cache must be a real directory of $(id -un) with mode 0700"; exit; }
  if ! (umask 077; mkdir -p -- "$cache") || [[ ! -d "$cache" || -L "$cache" || ! -O "$cache" ]] || ! chmod 0700 -- "$cache"; then
    gec_refuse "$VRPM_RC_USAGE" "cannot create the private cache directory $cache"; exit
  fi
  work="$(vrpm_make_workdir)" || { gec_refuse "$VRPM_RC_USAGE" "cannot create a private work directory"; exit; }
  trap 'rm -rf -- "$work"' EXIT
  for p in "${GEC_PREFIXES[@]}"; do
    gec_fields "$p" || { gec_refuse "$VRPM_RC_USAGE" "$p: invalid lock entry"; exit; }
    file="$cache/$e_sha.zip"
    if [[ -e "$file" || -L "$file" ]]; then
      if [[ -O "$file" ]] && gec_verify "$root" "$p" "$file"; then
        chmod 0600 -- "$file"; gec_log "$p: already cached and verified"; continue
      fi
      gec_log "$p: the cached archive is invalid and is replaced"
      rm -f -- "$file"
    fi
    candidate="$work/$p.zip"
    if [[ -n "$source" ]]; then
      if [[ -f "$source/$p.zip" && ! -L "$source/$p.zip" ]] && cp -- "$source/$p.zip" "$candidate"; then
        gec_log "$p: read from the offline source $source"
      else
        gec_log "REFUSED: $p: $source/$p.zip is missing"; bad=1; continue
      fi
    elif vrpm_download "$e_url" "$candidate" "$GEC_MAX_BYTES"; then
      gec_log "$p: downloaded from $e_url"
    else
      gec_log "REFUSED: $p could not be downloaded from $e_url"; bad=1; continue
    fi
    gec_verify "$root" "$p" "$candidate" || { gec_log "REFUSED: $p: the obtained archive is not the qualified one; nothing stored"; bad=1; continue; }
    # Atomic publication: a partial file never carries the final name.
    partial="$(umask 077; mktemp -p "$cache" .partial.XXXXXXXXXX)" || exit "$VRPM_RC_USAGE"
    if cp -- "$candidate" "$partial" && chmod 0600 -- "$partial" && vrpm_seal_intact "$partial" "$e_sha" &&
        mv -f -T -- "$partial" "$file"; then
      gec_log "$p: verified and stored as $file"
    else
      rm -f -- "$partial"; gec_log "REFUSED: $p could not be stored in the cache"; bad=1
    fi
  done
  (( bad == 0 )) || exit "$VRPM_RC_DOWNLOAD"
)

# gec_stage ROOT PREFIX WORK: copies the cached archive into the private WORK directory,
# verifies that copy and prints its path. Later changes to the cache cannot reach it.
gec_stage() {
  local root="$1" p="$2" work="$3" file copy
  file="$(gec_cached_file "$root" "$p")" || { gec_refuse "$VRPM_RC_USAGE" "$p: invalid lock entry"; return; }
  if ! gec_cache_dir_ok "$(gec_cache_dir "$root")" || [[ ! -f "$file" || -L "$file" || ! -O "$file" ]]; then
    gec_refuse "$VRPM_RC_VERIFY" "$p is not in the local cache: run ./control.sh artifacts fetch; nothing was changed"; return
  fi
  copy="$work/$p.zip"
  if [[ -e "$copy" || -L "$copy" ]] || ! cp -- "$file" "$copy" || ! chmod 0600 -- "$copy"; then
    gec_refuse "$VRPM_RC_USAGE" "$p: cannot copy the cached archive"; return
  fi
  gec_verify "$root" "$p" "$copy" || { gec_log "REFUSED: $p failed verification at consumption; nothing was changed"; return "$VRPM_RC_VERIFY"; }
  printf '%s\n' "$copy"
}
