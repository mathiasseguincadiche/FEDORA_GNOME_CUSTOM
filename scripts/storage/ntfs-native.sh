#!/usr/bin/env bash
# Native-only NTFS policy (ADR 0031): installs or removes the four managed files.
# Reversible and idempotent. Never uninstalls a package, never touches a volume.
set -Eeuo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# Tests only: prefix of the system tree. sudo drops this variable.
SYSROOT="${FGC_NTFS_TEST_SYSROOT:-}"

HELPER_SRC="$REPO_ROOT/scripts/storage/mount-ntfs-native.sh"
UDEV_SRC="$REPO_ROOT/systemd/udev/99-fedora-gnome-custom-ntfs-native.rules"
MODPROBE_SRC="$REPO_ROOT/systemd/modprobe.d/fedora-gnome-custom-ntfs-native.conf"
MACRO_SRC="$REPO_ROOT/systemd/rpm/macros.fedora-gnome-custom-ntfs-native"
HELPER="$SYSROOT/usr/bin/mount.ntfs"
UDEV="$SYSROOT/etc/udev/rules.d/${UDEV_SRC##*/}"
MODPROBE="$SYSROOT/etc/modprobe.d/${MODPROBE_SRC##*/}"
MACRO="$SYSROOT/etc/rpm/${MACRO_SRC##*/}"
# Second line kept by every version of the helper: identifies our file.
HELPER_MARK='# Native-only NTFS mount helper (ADR 0031)'

die() { printf 'ntfs-native: %s\n' "$*" >&2; exit 1; }
helper_is_ours() { [[ -f "$HELPER" && ! -L "$HELPER" ]] && [[ "$(sed -n 2p "$HELPER")" == "$HELPER_MARK"* ]]; }
helper_is_ntfs3g() { [[ -L "$HELPER" && "$(readlink "$HELPER")" == mount.ntfs-3g ]]; }

reload() {
  [[ -z "$SYSROOT" ]] || return 0
  udevadm control --reload
  # Refreshes the UDisks2 properties of connected NTFS volumes; mounts nothing.
  udevadm trigger --subsystem-match=block --property-match=ID_FS_TYPE=ntfs --action=change
}

place() {
  local mode="$1" src="$2" dst="$3" tmp
  if [[ -f "$dst" && ! -L "$dst" ]] && cmp -s "$src" "$dst" && [[ "$(stat -c %a "$dst")" == "$mode" ]]; then return 0; fi
  install -d -m 0755 "${dst%/*}"
  tmp="$(mktemp "${dst%/*}/.fgc-ntfs.XXXXXX")"
  if ! { install -m "$mode" "$src" "$tmp" && mv -fT "$tmp" "$dst"; }; then rm -f "$tmp"; die "cannot install $dst"; fi
  if [[ -z "$SYSROOT" ]] && command -v restorecon >/dev/null; then restorecon "$dst"; fi
  echo "installed: $dst"
}

case "${1:-}" in
  install)
    [[ "$EUID" == 0 || -n "$SYSROOT" ]] || die 'root is required'
    # libmount searches /sbin; the policy relies on the merged Fedora 45 layout.
    [[ "$(readlink -f "$SYSROOT/usr/sbin")" == "$(readlink -f "$SYSROOT/usr/bin")" ]] || die '/usr/sbin and /usr/bin are not merged'
    if [[ -e "$HELPER" || -L "$HELPER" ]]; then
      helper_is_ours || helper_is_ntfs3g || die "$HELPER is neither the ntfs-3g link nor the managed helper; not replaced"
    fi
    if [[ ! -e "$MACRO" ]]; then
      shared="$(rpm -E '%{?_netsharedpath}')" || die 'cannot read the RPM configuration'
      [[ -z "$shared" ]] || die "RPM already defines _netsharedpath=$shared; not overridden"
    fi
    # RPM protection first: an ntfs-3g transaction can no longer restore its link.
    place 644 "$MACRO_SRC" "$MACRO"
    place 644 "$MODPROBE_SRC" "$MODPROBE"
    place 755 "$HELPER_SRC" "$HELPER"
    place 644 "$UDEV_SRC" "$UDEV"
    reload
    ;;
  remove)
    [[ "$EUID" == 0 || -n "$SYSROOT" ]] || die 'root is required'
    if helper_is_ours; then
      # Back to the state of the installed packages.
      if [[ -e "$SYSROOT/usr/bin/mount.ntfs-3g" ]]; then
        ln -s mount.ntfs-3g "$HELPER.fgc-restore" && mv -fT "$HELPER.fgc-restore" "$HELPER"
        if [[ -z "$SYSROOT" ]] && command -v restorecon >/dev/null; then restorecon "$HELPER"; fi
      else
        rm -f "$HELPER"
      fi
    fi
    rm -f "$UDEV" "$MODPROBE" "$MACRO"
    reload
    echo 'removed: Fedora default NTFS behavior restored (NTFS-3G/FUSE, then ntfs3)'
    ;;
  *) echo 'Usage: ntfs-native.sh install|remove' >&2; exit 2 ;;
esac
