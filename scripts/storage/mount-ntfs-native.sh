#!/usr/bin/bash -p
# Native-only NTFS mount helper (ADR 0031), installed as /usr/bin/mount.ntfs by
# scripts/storage/ntfs-native.sh. libmount runs it for every NTFS mount: UDisks2
# (GNOME Files, automatic or on click), mount(8) and /etc/fstab. It replaces the
# mount.ntfs link of the ntfs-3g package, which would hand the volume to FUSE.
#
# Contract: the volume ends up mounted by the kernel driver "ntfs" (Linux 7.1 or
# later), or not mounted at all. Never ntfs3, never NTFS-3G, no repair, no force.
#
# errors=remount-ro is mandatory: with the driver default (errors=continue), a
# volume left dirty by Windows is mounted read-write and its dirty flag is cleared
# at unmount. With remount-ro the driver falls back to read-only before any write;
# this helper then unmounts the volume and reports the refusal.
set -u -o pipefail
export PATH=/usr/bin:/usr/sbin LC_ALL=C
umask 077

device="${1:-}"; target="${2:-}"
refuse() {
  printf 'mount.ntfs: %s: %s The volume is left unmounted (no ntfs3 or NTFS-3G fallback).\n' "$device" "$1" >&2
  logger -t fgc-ntfs -p daemon.err -- "REFUSED device=$device reason=$1" 2>/dev/null || true
  exit 32
}

(( $# >= 2 )) || { echo 'Usage: mount.ntfs DEVICE DIRECTORY [-sfnv] [-o OPTIONS]' >&2; exit 1; }
shift 2
options='' fake=false
while getopts ':sfnvo:t:N:' flag; do
  case "$flag" in
    o) options="$OPTARG" ;;
    f) fake=true ;;
    s|n|v) ;;
    N) refuse 'Mounting in another namespace is not supported.' ;;
    t) [[ "$OPTARG" == ntfs ]] || refuse "Unsupported filesystem type $OPTARG." ;;
    *) refuse 'Unknown helper argument.' ;;
  esac
done

read_only=false
kept=()
IFS=, read -r -a requested <<< "$options"
for option in "${requested[@]}"; do
  case "$option" in
    ''|errors=remount-ro) ;;
    remount) refuse 'Remounting is not supported: unmount the volume, then mount it again.' ;;
    errors=*) refuse "Option $option would weaken the dirty volume protection." ;;
    ro) read_only=true; kept+=(ro) ;;
    rw) read_only=false; kept+=(rw) ;;
    *) kept+=("$option") ;;
  esac
done
kept+=(errors=remount-ro)
options="$(IFS=,; printf '%s' "${kept[*]}")"

# The name "ntfs" is not enough: before Linux 7.1 it designated the removed
# read-only driver or an alias of ntfs3. Require the in-tree module of this kernel.
release="$(uname -r)"
[[ "$release" =~ ^([0-9]+)\.([0-9]+) ]] || refuse "Unreadable kernel release $release."
(( BASH_REMATCH[1] > 7 || (BASH_REMATCH[1] == 7 && BASH_REMATCH[2] >= 1) )) ||
  refuse "Kernel $release predates the native ntfs driver (Linux 7.1)."
module="$(modinfo -k "$release" -F filename ntfs 2>/dev/null)" || module=''
[[ "$module" =~ ^(/usr)?/lib/modules/"$release"/kernel/fs/ntfs/ntfs\.ko(\.(xz|zst|gz))?$ ]] ||
  refuse "Kernel $release provides no native ntfs module (found: ${module:-none})."
modprobe ntfs 2>/dev/null || refuse "The native ntfs module of kernel $release cannot be loaded."
if [[ ! -d /sys/module/ntfs ]] || ! grep -qE '^[[:space:]]+ntfs$' /proc/filesystems; then
  refuse 'The native ntfs driver is not registered by the kernel.'
fi
$fake && exit 0

# -i: internal mount only, no helper can be involved again.
message="$(mount -i -t ntfs -o "$options" -- "$device" "$target" 2>&1)" ||
  refuse "The native driver refused the volume: $(tr '\n' ' ' <<< "$message")"

undo() {
  umount -i -- "$target" || {
    logger -t fgc-ntfs -p daemon.crit -- "device=$device could not be unmounted after: $1" 2>/dev/null || true
    printf 'mount.ntfs: %s: %s WARNING: it could not be unmounted.\n' "$device" "$1" >&2
    exit 32
  }
  refuse "$1"
}
mounted="$(findmnt -rn -o FSTYPE,FS-OPTIONS --mountpoint "$target" | tail -n1)" || mounted=''
[[ "${mounted%% *}" == ntfs ]] || undo "Unexpected filesystem type after mount: ${mounted:-none}."
if ! $read_only && [[ ",${mounted#* }," == *,ro,* ]]; then
  [[ "$(blockdev --getro "$device" 2>/dev/null)" == 1 ]] ||
    undo 'The native driver only accepts it read-only: hibernated Windows, Fast Startup, dirty volume or filesystem errors. Shut Windows down completely (shutdown /s /f /t 0) or run chkdsk from Windows.'
fi
logger -t fgc-ntfs -p daemon.info -- "MOUNTED device=$device driver=ntfs kernel=$release" 2>/dev/null || true
exit 0
