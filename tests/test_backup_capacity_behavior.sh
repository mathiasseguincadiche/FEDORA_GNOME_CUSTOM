#!/usr/bin/env bash
# Real execution of the repository capacity estimate used by the pre-APPLY and
# full backups: it skips exactly the rebuildable data Borg skips (Podman
# storage, Steam client and library, Trash), keeps Steam userdata and similarly
# named files, and a rootless Podman entry its owner cannot read does not make
# the estimate fail. Borg's own exclusions are proven by test_borg_roundtrip.sh.
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'chmod -R u+rwx "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT
fail() { echo "backup capacity behavior: FAIL: $*" >&2; exit 1; }
MIB=1048576

home="$tmp/home"
put() { mkdir -p "$(dirname "$home/$1")"; head -c "$(( $2 * MIB ))" /dev/zero > "$home/$1"; }
# Skipped by Borg: 20 MiB.
put '.local/share/containers/storage/overlay/0123/diff/usr/lib/big.so' 8
put '.local/share/Steam/steamapps/common/Jeu/data.pak' 6
put '.local/share/Steam/ubuntu12_32/steam-runtime/lib.so' 2
put '.local/share/Trash/files/ancien.iso' 4
# Kept by Borg: 6 MiB.
put '.local/share/Steam/userdata/123456/remote/save.dat' 2
put '.local/share/Steamworks-notes.txt' 1
put '.local/share/containers-notes.txt' 1
put '.local/share/demo/state' 1
put 'Documents/rapport.odt' 1
# Overlay work directories are created mode 000: unreadable even by their owner.
mkdir -p "$home/.local/share/containers/storage/overlay/0123/work/work"
chmod 000 "$home/.local/share/containers/storage/overlay/0123/work/work"

cat > "$tmp/estimate.sh" <<'SH'
set -Eeuo pipefail
source "$1/lib/backup_runtime.sh"
shift
backup_runtime_source_bytes "$@"
SH
estimate() {
  # As root, du would read the mode-000 directory anyway: run as an ordinary user.
  if [[ "$(id -u)" == 0 ]] && command -v runuser >/dev/null 2>&1; then
    chmod 755 "$tmp"; chown -R nobody "$home" "$tmp/estimate.sh"
    runuser -u nobody -- bash "$tmp/estimate.sh" "$ROOT" "$@"
  else
    bash "$tmp/estimate.sh" "$ROOT" "$@"
  fi
}

bytes="$(estimate "$home/.local/share" "$home/Documents")" || fail 'estimate failed on unreadable Podman storage'
[[ "$bytes" =~ ^[0-9]+$ ]] || fail "estimate is not a byte count: $bytes"
# 6 MiB kept plus directory blocks; nothing of the 20 MiB skipped by Borg.
(( bytes >= 6 * MIB && bytes < 7 * MIB )) || fail "estimate $bytes is not the 6 MiB Borg keeps"

# The same rules apply when the home directory itself is the source.
bytes="$(estimate "$home")" || fail 'estimate failed for the home directory'
(( bytes >= 6 * MIB && bytes < 7 * MIB )) || fail "home estimate $bytes is not the 6 MiB Borg keeps"

# A remote repository is never measured locally; a local one keeps its reserve.
(
  source "$ROOT/lib/backup_runtime.sh"
  backup_runtime_source_bytes() { printf '%s\n' 1024; }
  BACKUP_PREAPPLY_MIN_FREE_GIB=0
  backup_runtime_require_source_capacity "$tmp" "$home" || fail 'small backup refused'
  BACKUP_PREAPPLY_MIN_FREE_GIB=999999
  ! backup_runtime_require_source_capacity "$tmp" "$home" 2>/dev/null || fail 'reserve not enforced'
)
echo 'Backup capacity behavior OK'
