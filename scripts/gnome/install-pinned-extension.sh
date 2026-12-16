#!/usr/bin/env bash
# Installs one qualified GNOME extension (DING, SHOW_DESKTOP_PLUS, RESOURCE_MONITOR,
# TILING_ASSISTANT) of the release lock, from the verified local archive cache
# (lib/gnome_extension_cache.sh). Installation never downloads.
#   --fetch                     fill the cache with the four archives (the only mode
#                               that downloads; explicit operator step)
#   --cache-check [PREFIX...]   read-only and offline: dry-run, APPLY gate
#   --verify-installed PREFIX   the installed extension is exactly the qualified archive
#   PREFIX [URL UUID SHELL]     install for the current (desktop) user
set -Eeuo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
action=install
case "${1:-}" in --fetch|--cache-check|--verify-installed) action="${1#--}"; shift ;; esac
host_release="${HOST_RELEASE:-45}"
# The child installer must select the same lock as the parent engine.
if [[ -r "$root/config/local.conf" ]]; then
  bash "$root/scripts/config/validate-config.sh" "$root/config" >/dev/null
  configured="$(awk -F= '$1 ~ /^[[:space:]]*HOST_RELEASE$/ {gsub(/"/,"",$2); print $2}' "$root/config/local.conf")"
  [[ -z "$configured" ]] || host_release="$configured"
fi
case "$host_release" in
  45)
    python3 "$root/scripts/development/fedora-profile.py" validate "$root" 45
    # shellcheck source=profiles/fedora45/gnome-extensions.lock
    source "$root/profiles/fedora45/gnome-extensions.lock"
    ;;
  *) echo 'Unsupported Fedora release' >&2; exit 2 ;;
esac
# shellcheck source=lib/gnome_extension_cache.sh
source "$root/lib/gnome_extension_cache.sh"
valid_prefix() { case "$1" in DING|SHOW_DESKTOP_PLUS|RESOURCE_MONITOR|TILING_ASSISTANT) ;; *) return 1 ;; esac; }
rc=0
case "$action" in
  fetch)
    [[ $# == 0 ]] || exit 2
    gec_fetch "$root" || rc=$?
    exit "$rc" ;;
  cache-check)
    for p in "$@"; do valid_prefix "$p" || exit 2; done
    gec_check "$root" "$@" || rc=$?
    exit "$rc" ;;
esac
prefix="${1:-}"
valid_prefix "$prefix" || exit 2
shift
uuid_key="${prefix}_UUID"; shell_key="${prefix}_SHELL_VERSION"; url_key="${prefix}_SOURCE_URL"
version_key="${prefix}_VERSION"; review_key="${prefix}_REVIEW_ID"; schema_key="${prefix}_SCHEMA"
sha_key="${prefix}_SHA256"
extension_dir="${XDG_DATA_HOME:-$HOME/.local/share}/gnome-shell/extensions/${!uuid_key}"
work="$(vrpm_make_workdir)" || { echo 'Cannot create a private work directory' >&2; exit 2; }
trap 'rm -rf -- "$work"' EXIT
verifier="$root/scripts/gnome/verify-extension-archive.py"
# installed_exactly ZIP: the installed tree is byte for byte the verified archive
# (the compiled schemas are checked separately by schemas_exact).
installed_exactly() {
  python3 -I "$verifier" installed "$1" "$extension_dir" \
    "${!uuid_key}" "${!shell_key}" "${!version_key}" || return 1
  if [[ "$host_release:$prefix" == 45:DING ]]; then
    python3 -I "$root/scripts/gnome/verify-ding-source.py" verify-archive "$1" "$extension_dir" >/dev/null || return 1
  fi
}
# reference_schemas ZIP: compiles the qualified XML sources of ZIP, with the same
# strict compiler GNOME uses, into the private work directory. Sets reference to the
# compiled file, or to nothing when the archive ships no schema. Writes only $work.
reference=''
reference_schemas() {
  python3 -I "$verifier" extract-schemas "$1" "$work/schema-sources" || return 1
  compgen -G "$work/schema-sources/*.gschema.xml" >/dev/null || return 0
  mkdir -m 0700 -- "$work/schema-reference" &&
    glib-compile-schemas --strict --targetdir="$work/schema-reference" "$work/schema-sources" || return 1
  reference="$work/schema-reference/gschemas.compiled"
}
# schemas_exact: the installed compiled schemas are present and identical to the
# reference compilation (read-only).
schemas_exact() {
  [[ -z "$reference" ]] && return 0
  local compiled="$extension_dir/schemas/gschemas.compiled"
  [[ -f "$compiled" && ! -L "$compiled" ]] && cmp -s -- "$reference" "$compiled"
}
# install_schemas: atomically puts the reference compilation in place.
install_schemas() {
  [[ -z "$reference" ]] && return 0
  local compiled="$extension_dir/schemas/gschemas.compiled"
  [[ -d "$extension_dir/schemas" && ! -L "$extension_dir/schemas" ]] || return 1
  [[ ! -L "$compiled" ]] || rm -f -- "$compiled" || return 1
  cp -- "$reference" "$compiled.new" && mv -f -T -- "$compiled.new" "$compiled" && schemas_exact
}
if [[ "$action" == verify-installed ]]; then
  [[ $# == 0 ]] || exit 2
  command -v glib-compile-schemas >/dev/null 2>&1 || { echo 'Missing required command: glib-compile-schemas' >&2; exit 1; }
  zip="$(gec_stage "$root" "$prefix" "$work")" || exit $?
  reference_schemas "$zip" || { echo 'Cannot compile the qualified schema sources' >&2; exit 1; }
  installed_exactly "$zip" || { echo "Installed ${!uuid_key} is not the qualified archive v${!version_key}" >&2; exit 1; }
  schemas_exact || { echo "Installed ${!uuid_key}: compiled GSettings schemas are missing or differ from the qualified sources" >&2; exit 1; }
  printf 'Installed extension is the qualified archive: %s v%s\n' "${!uuid_key}" "${!version_key}"
  exit 0
fi
url="${1:-${!url_key}}"; uuid="${2:-${!uuid_key}}"; shell_version="${3:-${!shell_key}}"
[[ $# -le 3 && "$url" == "${!url_key}" && "$uuid" == "${!uuid_key}" && "$shell_version" == "${!shell_key}" ]] || {
  echo "Extension arguments do not match the reviewed lock: $prefix" >&2; exit 2
}
# GNOME extensions belong to the desktop user: root would install into its own home.
[[ "$(id -u)" != 0 ]] || { echo 'Install GNOME extensions as the desktop user, not as root.' >&2; exit 2; }
for cmd in python3 sha256sum gnome-extensions glib-compile-schemas; do
  command -v "$cmd" >/dev/null 2>&1 || { echo "Missing required command: $cmd" >&2; exit 1; }
done
# Only a verified private copy of the cached archive is installed: a change of the
# cache after this point cannot reach the installation.
zip="$(gec_stage "$root" "$prefix" "$work")" || exit $?
reference_schemas "$zip" || { echo 'Cannot compile the qualified schema sources; nothing was changed' >&2; exit 1; }
marker="$work/source"
{
  printf 'source_url=%s\nshell_version=%s\nsha256=%s\n' "$url" "$shell_version" "${!sha_key}"
  if [[ -n "${!review_key:-}" ]]; then
    printf 'review_id=%s\nsite_version=%s\n' "${!review_key}" "${!version_key}"
  else
    printf 'release=v%s\n' "${!version_key}"
  fi
} > "$marker"
write_marker() {
  cp -- "$marker" "$extension_dir/.fedora-gnome-custom-source.new" &&
    mv -f -T -- "$extension_dir/.fedora-gnome-custom-source.new" "$extension_dir/.fedora-gnome-custom-source"
}
# Recovery copies live outside the extensions directory (GNOME Shell scans it) and
# outside $work (removed on exit): a copy is deleted only once the new extension is
# verified or the restored one is proven identical to it.
backup_root="${XDG_DATA_HOME:-$HOME/.local/share}/fedora-gnome-custom/extension-backups"
for left in "$backup_root/${!uuid_key}".*; do
  if [[ -e "$left" ]]; then echo "Warning: an earlier recovery copy of ${!uuid_key} remains in $left (check it, then delete it)" >&2; fi
done
if [[ -d "$extension_dir" && ! -L "$extension_dir" ]] && installed_exactly "$zip" 2>/dev/null; then
  if ! schemas_exact; then
    # The extension files are exact: only the compiled schemas are rebuilt.
    install_schemas || { echo "Cannot repair the compiled GSettings schemas of $uuid" >&2; exit 1; }
    printf 'Repaired the compiled GSettings schemas of %s v%s\n' "$uuid" "${!version_key}"
  fi
  if ! cmp -s -- "$marker" "$extension_dir/.fedora-gnome-custom-source"; then write_marker; fi
  printf 'Reviewed extension already installed exactly: %s v%s\n' "$uuid" "${!version_key}"
  exit 0
fi
# Keep the current extension until the new one is installed and verified.
backup=''
if [[ -e "$extension_dir" || -L "$extension_dir" ]]; then
  if ! (umask 077; mkdir -p -- "$backup_root") || ! backup="$(mktemp -d -p "$backup_root" "${!uuid_key}.XXXXXXXX")" ||
      ! cp -a -- "$extension_dir" "$backup/previous"; then
    [[ -z "$backup" ]] || rm -rf -- "$backup"
    echo 'Cannot back up the installed extension; nothing was changed' >&2; exit 1
  fi
fi
install_and_verify() {
  gnome-extensions install --force "$zip" || return 1
  installed_exactly "$zip" || return 1
  if [[ -n "${!schema_key:-}" ]]; then
    [[ -r "$extension_dir/schemas/${!schema_key}.gschema.xml" ]] || return 1
  fi
  install_schemas || return 1
  write_marker
}
# recover REASON: puts back exactly the previous state, proves it, and says so.
recover() {
  trap '' INT TERM HUP
  rm -rf -- "$extension_dir" 2>/dev/null || true
  if [[ -z "$backup" ]]; then
    if [[ -e "$extension_dir" || -L "$extension_dir" ]]; then
      echo "Installation of $uuid $1; the partial installation could not be removed from $extension_dir" >&2
    else
      echo "Installation of $uuid $1; nothing is left installed" >&2
    fi
  elif cp -a -- "$backup/previous" "$extension_dir" 2>/dev/null &&
      python3 -I "$verifier" same-tree "$backup/previous" "$extension_dir" 2>/dev/null; then
    rm -rf -- "$backup" || true
    echo "Installation of $uuid $1; the previous extension was restored and verified" >&2
  else
    echo "Installation of $uuid $1; restoring the previous extension FAILED." >&2
    echo "The previous extension is kept in $backup/previous: replace $extension_dir with it (cp -a), then run the installer again." >&2
  fi
}
on_signal() { recover 'was interrupted'; exit 130; }
trap on_signal INT TERM HUP
if ! install_and_verify; then
  recover failed
  exit 1
fi
trap - INT TERM HUP
[[ -z "$backup" ]] || rm -rf -- "$backup"
printf 'Installed reviewed extension: %s v%s\n' "$uuid" "${!version_key}"
