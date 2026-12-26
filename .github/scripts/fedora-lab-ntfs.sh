#!/usr/bin/env bash
# Native-only NTFS policy (ADR 0031) in the disposable GNOME guest. Sourced by
# fedora-gnome-guest.sh, which provides REPO, LAB_USER, as_user and the guest guard.
# GNOME Shell mounts a plugged USB volume by itself; `gio mount -d` then follows the
# same GVfs path as a click in GNOME Files. Only disposable images are plugged.

ntfs_lab_type() { findmnt -rn -o FSTYPE -S "$(readlink -f "/dev/disk/by-label/$1")" || true; }

ntfs_lab_install() {
  local release
  release="$(uname -r)"
  # Precondition of the test: the Fedora helper that would redirect to FUSE exists.
  [[ "$(readlink /usr/bin/mount.ntfs)" == mount.ntfs-3g ]] || { echo 'NTFS-3G helper missing from the fixture' >&2; return 1; }
  modinfo -k "$release" -F filename ntfs
  bash "$REPO/scripts/storage/ntfs-native.sh" install
  [[ -z "$(bash "$REPO/scripts/storage/ntfs-native.sh" install)" ]] || { echo 'NTFS installation is not idempotent' >&2; return 1; }
  # GNOME Shell never mounts on a locked screen; this lab session has no user input.
  as_user gsettings set org.gnome.desktop.session idle-delay 0
  loginctl unlock-sessions
}

# A package transaction must not bring the NTFS-3G redirection back.
ntfs_lab_package_update() {
  bash "$REPO/.github/scripts/dnf-retry.sh" dnf -y reinstall ntfs-3g
  cmp "$REPO/scripts/storage/mount-ntfs-native.sh" /usr/bin/mount.ntfs
  rpm -V ntfs-3g
  bash "$REPO/diagnostics/ntfs-doctor"
  echo 'PASS: ntfs-3g reinstalled, native-only helper kept'
}

ntfs_lab_remove() {
  bash "$REPO/scripts/storage/ntfs-native.sh" remove
  [[ "$(readlink /usr/bin/mount.ntfs)" == mount.ntfs-3g ]]
  rpm -V ntfs-3g
  [[ -z "$(rpm -E '%{?_netsharedpath}')" ]]
  if compgen -G '/etc/*/*fedora-gnome-custom-ntfs-native*' || compgen -G '/etc/udev/rules.d/*ntfs-native*'; then echo 'Managed NTFS file left behind' >&2; return 1; fi
  echo 'PASS: native-only NTFS policy removed, Fedora state restored'
}

ntfs_lab_mounted() {
  local label="FGC$1" device='' options='' target
  for _ in {1..60}; do [[ -n "$(ntfs_lab_type "$label")" ]] && break; sleep 2; done
  device="$(readlink -f "/dev/disk/by-label/$label")"
  [[ "$(ntfs_lab_type "$label")" == ntfs ]] || { echo "Automatic mount of $label: type=$(ntfs_lab_type "$label")" >&2; return 1; }
  options="$(findmnt -rn -o OPTIONS -S "$device")"
  [[ ",$options," == *,rw,* && ",$options," == *,errors=remount-ro,* ]] || { echo "Unexpected options: $options" >&2; return 1; }
  target="$(findmnt -rn -o TARGET -S "$device")"
  [[ "$target" == "/run/media/$LAB_USER/$label" ]]
  as_user cp /etc/os-release "$target/copy.txt"
  cmp /etc/os-release "$target/copy.txt"
  printf 'PASS: GNOME Shell mounted %s automatically, type=ntfs\n' "$label"
  as_user gio mount -u "$target"
  [[ -z "$(ntfs_lab_type "$label")" ]]
  as_user gio mount -d "$device"
  [[ "$(ntfs_lab_type "$label")" == ntfs ]]
  cmp /etc/os-release "$target/copy.txt"
  as_user gio mount -u "$target"
  printf 'PASS: GVfs mounted %s on request, type=ntfs\n' "$label"
  if pgrep -x 'ntfs-3g|mount.ntfs-3g' || [[ -d /sys/module/ntfs3 ]]; then echo 'Forbidden NTFS driver in use' >&2; return 1; fi
}

# Successive images reuse the same device name: only refusals recorded after the
# previous check count.
ntfs_lab_refusals() {
  local seen=0
  [[ ! -s /run/fgc-ntfs-seen ]] || seen="$(cat /run/fgc-ntfs-seen)"
  journalctl -b -t fgc-ntfs -o cat > /run/fgc-ntfs-journal
  tail -n "+$((seen + 1))" /run/fgc-ntfs-journal | awk -v start="REFUSED device=$1 " 'index($0, start) == 1' > /run/fgc-ntfs-refusals
  wc -l < /run/fgc-ntfs-refusals
}

ntfs_lab_refused() {
  local label="FGC$1" device='' refusals=0 automatic
  for _ in {1..60}; do
    device="$(readlink -e "/dev/disk/by-label/$label" || true)"
    [[ -z "$device" ]] || refusals="$(ntfs_lab_refusals "$device")"
    (( refusals == 0 )) || break
    sleep 2
  done
  (( refusals > 0 )) || { echo "No automatic attempt refused for $label" >&2; return 1; }
  cat /run/fgc-ntfs-refusals
  [[ -z "$(ntfs_lab_type "$label")" ]]
  automatic="$refusals"
  if as_user gio mount -d "$device"; then echo "$label was mounted" >&2; return 1; fi
  [[ -z "$(ntfs_lab_type "$label")" ]]
  refusals="$(ntfs_lab_refusals "$device")"
  (( refusals > automatic )) || { echo "The request for $label left no refusal" >&2; return 1; }
  if pgrep -x 'ntfs-3g|mount.ntfs-3g' || [[ -d /sys/module/ntfs3 ]]; then echo 'Forbidden NTFS driver in use' >&2; return 1; fi
  wc -l < /run/fgc-ntfs-journal > /run/fgc-ntfs-seen
  printf 'PASS: %s refused automatically and on request, left unmounted\n' "$label"
}
