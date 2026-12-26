#!/usr/bin/env bash
# Native-only NTFS policy (ADR 0031): the shipped mount helper, installer, module and
# doctor run against fake commands and disposable files. No device, no real mount.
# shellcheck disable=SC2016  # fake command bodies expand when they run
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp="$(mktemp -d)"; trap 'rm -rf "${tmp:?}"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
SRC="$ROOT/scripts/storage/mount-ntfs-native.sh"
RULE=99-fedora-gnome-custom-ntfs-native.rules

# --- 1. Mount helper -------------------------------------------------------------
mkdir -p "$tmp/bin" "$tmp/sys/ntfs"
export T="$tmp"
fake() { printf '#!/usr/bin/env bash\n%s\n' "$2" > "$tmp/bin/$1"; chmod +x "$tmp/bin/$1"; }
fake uname 'echo "$T_RELEASE"'
fake modinfo '[[ -n "$T_MODULE" ]] || exit 1; echo "$T_MODULE"'
fake modprobe 'echo "modprobe $*" >> "$T/log"; exit "$T_MODPROBE_RC"'
fake mount 'echo "mount $*" >> "$T/log"; if (( T_MOUNT_RC )); then echo "driver message"; exit "$T_MOUNT_RC"; fi; : > "$T/mounted"'
fake umount 'echo "umount $*" >> "$T/log"; (( T_UMOUNT_RC == 0 )) || exit "$T_UMOUNT_RC"; rm -f "$T/mounted"'
fake findmnt 'echo "$T_RESULT"'
fake blockdev 'echo "$T_WRITE_PROTECTED"'
fake logger 'echo "logger $*" >> "$T/log"'
# Every NTFS-3G entry point is present, as on Fedora: running one is a failure.
for name in ntfs-3g mount.ntfs-3g mount.ntfs-fuse mount.lowntfs-3g mount.ntfs3; do fake "$name" 'echo "FORBIDDEN $0" >> "$T/log"'; done

# The helper pins its PATH and reads the kernel state: only those locations change here.
instrument() {
  sed -e "s#^export PATH=/usr/bin:/usr/sbin #export PATH=$tmp/bin:/usr/bin:/usr/sbin #" \
    -e "s#/sys/module/ntfs#$tmp/sys/ntfs#" -e "s#/proc/filesystems#$tmp/filesystems#" "$1" > "$2"
  [[ "$(diff "$1" "$2" | grep -c '^>')" == 2 ]] || fail 'helper instrumentation no longer matches the source'
}
instrument "$SRC" "$tmp/helper"

reset() {
  export T_RELEASE=7.3.11-300.fc45.x86_64 T_MODPROBE_RC=0 T_MOUNT_RC=0 T_UMOUNT_RC=0 T_WRITE_PROTECTED=0
  export T_MODULE="/lib/modules/$T_RELEASE/kernel/fs/ntfs/ntfs.ko.xz"
  export T_RESULT='ntfs rw,relatime,errors=remount-ro'
  printf 'nodev\tproc\n\tfuseblk\n\tntfs\n' > "$tmp/filesystems"; mkdir -p "$tmp/sys/ntfs"
  rm -f "$tmp/mounted"; : > "$tmp/log"
}
helper() { rc=0; bash -p "${HELPER:-$tmp/helper}" /dev/fake "/mnt/with space" "$@" > "$tmp/out" 2>&1 || rc=$?; ! grep -q FORBIDDEN "$tmp/log" || fail "a FUSE or ntfs3 helper was run ($*)"; }
accepted() { helper "$@"; [[ "$rc" == 0 && -e "$tmp/mounted" ]] || fail "refused: $* -> $(cat "$tmp/out")"; grep -q 'logger .*MOUNTED device=/dev/fake driver=ntfs' "$tmp/log" || fail 'successful mount not logged'; }
refused() {
  local reason="$1"; shift; helper "$@"
  [[ "$rc" == 32 && ! -e "$tmp/mounted" ]] || fail "not refused with 32 and unmounted: $reason (rc=$rc)"
  grep -Fq "$reason" "$tmp/out" || fail "diagnosis missing: $reason -> $(cat "$tmp/out")"
  grep -Fq 'REFUSED device=/dev/fake reason=' "$tmp/log" || fail "refusal not logged: $reason"
}
never_mounted() { ! grep -q '^mount ' "$tmp/log" || fail "a mount was attempted: $(cat "$tmp/log")"; }

reset; accepted -o rw,nosuid,uid=1000,windows_names
grep -Fxq 'mount -i -t ntfs -o rw,nosuid,uid=1000,windows_names,errors=remount-ro -- /dev/fake /mnt/with space' "$tmp/log" || fail "unexpected mount call: $(cat "$tmp/log")"
reset; accepted
reset; T_RELEASE=7.4.0-458.vanilla.fc45.x86_64; T_MODULE=/usr/lib/modules/$T_RELEASE/kernel/fs/ntfs/ntfs.ko.xz; accepted
# Read-only is accepted when requested or imposed by the write-protected device, still native.
reset; T_RESULT='ntfs ro,relatime,errors=remount-ro'; accepted -o ro
reset; T_RESULT='ntfs ro,relatime,errors=remount-ro'; T_WRITE_PROTECTED=1; accepted
# libmount "fake" mode checks and changes nothing.
reset; helper -f; [[ "$rc" == 0 ]] || fail 'fake mount refused'; never_mounted

reset; T_MODULE=''; refused 'provides no native ntfs module'; never_mounted
# An ntfs3 alias or a foreign module of the same name is not the native driver.
reset; T_MODULE="/lib/modules/$T_RELEASE/kernel/fs/ntfs3/ntfs3.ko.xz"; refused 'provides no native ntfs module'; never_mounted
reset; T_MODULE="/lib/modules/$T_RELEASE/extra/ntfs.ko.xz"; refused 'provides no native ntfs module'; never_mounted
reset; T_MODULE=/lib/modules/7.2.0/kernel/fs/ntfs/ntfs.ko.xz; refused 'provides no native ntfs module'; never_mounted
for old in 6.8.0-1.fc40.x86_64 7.0.12-300.fc45.x86_64; do
  reset; T_RELEASE=$old; T_MODULE=/lib/modules/$old/kernel/fs/ntfs/ntfs.ko.xz; refused 'predates the native ntfs driver'; never_mounted
done
reset; T_RELEASE=garbage; refused 'Unreadable kernel release'; never_mounted
reset; T_MODPROBE_RC=1; refused 'cannot be loaded'; never_mounted
reset; printf '\tntfs3\n\tfuseblk\n' > "$tmp/filesystems"; refused 'not registered by the kernel'; never_mounted
reset; rmdir "$tmp/sys/ntfs"; refused 'not registered by the kernel'; never_mounted
# The driver itself refuses: no second attempt with anything else.
reset; T_MOUNT_RC=32; refused 'The native driver refused the volume: driver message'
[[ "$(grep -c '^mount ' "$tmp/log")" == 1 ]] || fail 'the mount was retried'
# Real type after the mount: anything but ntfs is unmounted.
for type in 'ntfs3 rw,relatime' 'fuseblk rw,relatime' 'ntfs-3g rw' ''; do
  reset; T_RESULT="$type"; refused 'Unexpected filesystem type after mount'; grep -Fxq 'umount -i -- /mnt/with space' "$tmp/log" || fail 'not unmounted'
done
# Hibernated Windows or dirty volume: the driver falls back to read-only.
reset; T_RESULT='ntfs ro,relatime,errors=remount-ro'; refused 'hibernated Windows, Fast Startup, dirty volume' -o rw; grep -q '^umount' "$tmp/log" || fail 'read-only fallback kept'
reset; T_RESULT='ntfs3 rw'; T_UMOUNT_RC=1; helper; [[ "$rc" == 32 ]] || fail 'failed unmount reported as a success'
grep -q 'could not be unmounted' "$tmp/out" || fail 'failed unmount not reported'
for option in errors=continue errors=panic errors=recover rw,errors=continue remount remount,rw; do reset; refused 'The volume is left unmounted' -o "$option"; never_mounted; done
reset; refused 'Unsupported filesystem type ntfs3' -t ntfs3; never_mounted
reset; refused 'Unsupported filesystem type ntfs-3g' -t ntfs-3g; never_mounted
reset; refused 'another namespace' -N 1; never_mounted
reset; refused 'Unknown helper argument' -x; never_mounted

# Ablation: without its checks after the mount, the helper would accept what is refused above.
sed '/^mounted=/,/^fi$/d' "$SRC" > "$tmp/ablated.src"; instrument "$tmp/ablated.src" "$tmp/ablated"
reset; T_RESULT='fuseblk rw'; HELPER="$tmp/ablated" helper; [[ "$rc" == 0 ]] || fail 'ablation proves nothing'

# --- 2. Installer ----------------------------------------------------------------
fake rpm 'echo "${T_SHARED:-}"'
fake udevadm 'echo "udevadm $*" >> "$T/log"'
export PATH="$tmp/bin:$PATH"
# Each case gets a fresh disposable system tree.
tree() { root="$(mktemp -d "$tmp/root.XXXXXX")"; mkdir -p "$root/usr/bin" "$root/etc"; ln -s bin "$root/usr/sbin"; : > "$root/usr/bin/mount.ntfs-3g"; ln -s mount.ntfs-3g "$root/usr/bin/mount.ntfs"; }
policy() { rc=0; FGC_NTFS_TEST_SYSROOT="$root" bash "$ROOT/scripts/storage/ntfs-native.sh" "$@" > "$tmp/out" 2>&1 || rc=$?; }
state() { (cd "$root" && find . -printf '%p %y %m %l\n' | sort; find . -type f -exec sha256sum {} + | sort); }
files=("etc/udev/rules.d/$RULE" etc/modprobe.d/fedora-gnome-custom-ntfs-native.conf etc/rpm/macros.fedora-gnome-custom-ntfs-native)

tree; policy install; [[ "$rc" == 0 && "$(grep -c '^installed:' "$tmp/out")" == 4 ]] || fail "installation: $(cat "$tmp/out")"
[[ ! -L "$root/usr/bin/mount.ntfs" && -x "$root/usr/bin/mount.ntfs" ]] || fail 'NTFS-3G link not replaced'
cmp -s "$SRC" "$root/usr/bin/mount.ntfs" || fail 'helper content'
# Replacing the link must never write through it.
[[ ! -s "$root/usr/bin/mount.ntfs-3g" ]] || fail 'the ntfs-3g package file was overwritten'
before="$(state)"; policy install; [[ "$rc" == 0 && ! -s "$tmp/out" && "$(state)" == "$before" ]] || fail 'installation is not idempotent'
printf '#!/usr/bin/bash -p\n# Native-only NTFS mount helper (ADR 0031), older\n' > "$root/usr/bin/mount.ntfs"
policy install; [[ "$rc" == 0 ]] || fail 'managed helper refused'; cmp -s "$SRC" "$root/usr/bin/mount.ntfs" || fail 'managed helper not updated'
policy remove; [[ "$rc" == 0 && "$(readlink "$root/usr/bin/mount.ntfs")" == mount.ntfs-3g ]] || fail 'NTFS-3G link not restored'
for file in "${files[@]}"; do [[ ! -e "$root/$file" ]] || fail "left behind: $file"; done
before="$(state)"; policy remove; [[ "$rc" == 0 && "$(state)" == "$before" ]] || fail 'removal is not idempotent'
# Package absent: nothing to restore, no dangling link.
tree; unlink "$root/usr/bin/mount.ntfs"; unlink "$root/usr/bin/mount.ntfs-3g"; policy install; [[ "$rc" == 0 ]] || fail 'installation without ntfs-3g'
policy remove; [[ "$rc" == 0 && ! -L "$root/usr/bin/mount.ntfs" && ! -e "$root/usr/bin/mount.ntfs" ]] || fail 'dangling link after removal'
# Foreign state: refused, untouched.
untouched() { before="$(state)"; policy install; [[ "$rc" == 1 && "$(state)" == "$before" ]] || fail "foreign state modified: $1"; grep -Fq "$1" "$tmp/out" || fail "refusal reason: $1"; }
tree; unlink "$root/usr/bin/mount.ntfs"; echo 'local tool' > "$root/usr/bin/mount.ntfs"; untouched 'neither the ntfs-3g link nor the managed helper'
before="$(state)"; policy remove; [[ "$rc" == 0 && "$(state)" == "$before" ]] || fail 'foreign helper removed'
tree; ln -sfn other "$root/usr/bin/mount.ntfs"; untouched 'neither the ntfs-3g link nor the managed helper'
tree; export T_SHARED=/srv/shared; untouched 'RPM already defines _netsharedpath=/srv/shared'; unset T_SHARED
tree; unlink "$root/usr/sbin"; mkdir "$root/usr/sbin"; untouched 'are not merged'
policy bogus; [[ "$rc" == 2 ]] || fail 'usage error expected'
! grep -q udevadm "$tmp/log" || fail 'the test touched udev'

# --- 3. Managed files ------------------------------------------------------------
rule="$ROOT/systemd/udev/$RULE"
# Closed by default, opened only when the installed helper is ours.
closed="$(grep -n 'NTFS_DRIVERS}="fgc-ntfs-helper-missing"$' "$rule" | cut -d: -f1)"
opened="$(grep -n '^PROGRAM==.*NTFS_DRIVERS}="ntfs"$' "$rule" | cut -d: -f1)"
[[ -n "$closed" && -n "$opened" && "$closed" -lt "$opened" ]] || fail 'UDisks2 rule is not closed by default'
mark="$(sed -n "s/^PROGRAM==\"\/usr\/bin\/grep -qF '\(.*\)' \/usr\/bin\/mount.ntfs\".*/\1/p" "$rule")"
[[ -n "$mark" && "$(sed -n 2p "$SRC")" == *"$mark"* ]] || fail 'the rule does not recognize the shipped helper'
grep -Fxq 'ENV{ID_FS_TYPE}!="ntfs", GOTO="fgc_ntfs_end"' "$rule" || fail 'the rule is not limited to NTFS volumes'
grep -Fq 'NTFS_DEFAULTS}="uid=$$UID,gid=$$GID,windows_names,errors=remount-ro"' "$rule" || fail 'default options'
grep -v '^#' "$rule" > "$tmp/rule"
if grep -E 'ntfs3|ntfs-3g|errors=continue' "$tmp/rule"; then fail 'the rule offers a forbidden driver or option'; fi
[[ "$(grep -v '^#' "$ROOT/systemd/modprobe.d/fedora-gnome-custom-ntfs-native.conf")" == $'blacklist ntfs3\ninstall ntfs3 /usr/bin/false' ]] || fail 'ntfs3 refusal'
[[ "$(grep -v '^#' "$ROOT/systemd/rpm/macros.fedora-gnome-custom-ntfs-native")" == '%_netsharedpath /usr/bin/mount.ntfs' ]] || fail 'RPM protection is wider than one path'
# No repair, format, force or package removal anywhere in the policy.
grep -hv '^[[:space:]]*#' "$SRC" "$ROOT/scripts/storage/ntfs-native.sh" "$rule" > "$tmp/code"
if grep -nE 'ntfsfix|ntfsck|mkntfs|dnf|rpm +-e|remove_hiberfile|recover|[ ,"]force' "$tmp/code"; then fail 'forbidden operation'; fi
grep -Fxq 'desktop.external_ntfs|DESKTOP|desktop.lifecycle|modules/desktop/29_external_ntfs.sh' "$ROOT/manifests/module-plan.conf" || fail 'module not planned'

# --- 4. Module ---------------------------------------------------------------------
(
  # shellcheck disable=SC2034
  REPO_ROOT="$ROOT" EXIT_APPLY_FAILED=30 EXIT_POSTCHECK_FAILED=40 DRY_RUN=true
  is_true() { [[ "$1" == true ]]; }; command_exists() { command -v "$1" >/dev/null; }
  run_mutating() { echo "run_mutating $*" >> "$tmp/module"; return "${T_APPLY_RC:-0}"; }
  # shellcheck source=modules/desktop/29_external_ntfs.sh
  source "$ROOT/modules/desktop/29_external_ntfs.sh"
  desktop_external_ntfs_precheck || fail 'module precheck'
  desktop_external_ntfs_plan >/dev/null || fail 'module plan'
  desktop_external_ntfs_postcheck || fail 'module dry-run postcheck'
  [[ ! -e "$tmp/module" ]] || fail 'plan or precheck mutates'
  desktop_external_ntfs_apply; [[ "$(cat "$tmp/module")" == "run_mutating DESKTOP sudo bash $ROOT/scripts/storage/ntfs-native.sh install" ]] || fail 'apply route'
  rc=0; T_APPLY_RC=5 desktop_external_ntfs_apply || rc=$?; [[ "$rc" == 30 ]] || fail 'apply failure hidden'
)

# --- 5. Doctor -----------------------------------------------------------------------
fake findmnt 'printf "%s" "$T_MOUNTS"'; fake lsblk 'echo "$T_FSTYPE"'
fake journalctl 'echo "date host fgc-ntfs[1]: REFUSED device=/dev/fake reason=dirty volume"'
template="$tmp/fixture"; mkdir "$template"
cp -a "$ROOT"/{lib,config,manifests,scripts,systemd,diagnostics,profiles,VERSION} "$template/"
healthy() {
  reset; export T_SHARED=/usr/bin/mount.ntfs T_MOUNTS='' T_FSTYPE=ntfs
  live="$(mktemp -d "$tmp/live.XXXXXX")"
  mkdir -p "$live/usr/lib/modules/$T_RELEASE" "$live/sys/module" "$live/usr/bin" "$live/etc"/{udev/rules.d,modprobe.d,rpm}
  : > "$live/usr/lib/modules/$T_RELEASE/vmlinuz"
  install -m 755 "$SRC" "$live/usr/bin/mount.ntfs"; cp "$rule" "$live/etc/udev/rules.d/"
  cp "$ROOT/systemd/modprobe.d/fedora-gnome-custom-ntfs-native.conf" "$live/etc/modprobe.d/"; cp "$ROOT/systemd/rpm/"macros.* "$live/etc/rpm/"
  sed -e "s# /usr/bin/mount.ntfs\$# $live/usr/bin/mount.ntfs#; s#-x /usr/bin/mount.ntfs#-x $live/usr/bin/mount.ntfs#" \
    -e "s# /etc/# $live/etc/#g; s#/usr/lib/modules/\*/#$live/usr/lib/modules/*/#; s#/sys/module/ntfs3#$live/sys/module/ntfs3#" \
    "$ROOT/diagnostics/ntfs-doctor" > "$template/diagnostics/ntfs-doctor"
}
doctor() { rc=0; bash "$template/diagnostics/ntfs-doctor" "$@" > "$tmp/out" 2>&1 || rc=$?; }
bad() { doctor --quiet; (( rc != 0 )) || fail "doctor accepts: $1"; grep -Fq "$1" "$tmp/out" || fail "doctor diagnosis: $1 -> $(cat "$tmp/out")"; }
healthy; doctor; [[ "$rc" == 0 ]] || fail "healthy doctor: $(cat "$tmp/out")"; grep -q 'REFUSED device=/dev/fake' "$tmp/out" || fail 'refusals not shown'
healthy; T_MOUNTS=$'ntfs /dev/fake /run/media/x\n'; doctor --quiet; [[ "$rc" == 0 ]] || fail 'native mount refused by the doctor'
healthy; T_MOUNTS=$'fuseblk /dev/fake /run/media/x\n'; bad 'NTFS-3G/FUSE'
healthy; T_MOUNTS=$'fuseblk /dev/fake /run/media/x\n'; T_FSTYPE=exfat; doctor --quiet; [[ "$rc" == 0 ]] || fail 'another FUSE volume was blamed'
healthy; T_MOUNTS=$'ntfs3 /dev/fake /run/media/x\n'; bad 'ntfs3 on /run/media/x'
healthy; mkdir "$live/sys/module/ntfs3"; bad 'module still loaded'
healthy; ln -sfn mount.ntfs-3g "$live/usr/bin/mount.ntfs"; bad 'missing or modified'
healthy; unlink "$live/etc/rpm/macros.fedora-gnome-custom-ntfs-native"; bad 'missing or modified'
healthy; T_MODULE=''; bad 'no native ntfs module'
healthy; T_SHARED=''; bad '_netsharedpath is not effective'
echo 'External NTFS native-only behavior: PASS'
