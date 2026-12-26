#!/usr/bin/env bash
# Runs ONLY on an ephemeral GitHub runner, never on the operator's PC.
set -Eeuo pipefail
umask 077
[[ "${GITHUB_ACTIONS:-}" == true && -n "${GITHUB_WORKSPACE:-}" ]] || {
  echo 'This disposable laboratory requires a GitHub Actions runner.' >&2; exit 50;
}
ROOT="$GITHUB_WORKSPACE"
bash -n "$ROOT/.github/scripts/fedora-gnome-guest.sh"
LAB_RELEASE="${FGC_LAB_RELEASE:-45}"
LAB_EXTENSION_MODE="${FGC_LAB_EXTENSION_MODE:-curated}"
case "$LAB_RELEASE:$LAB_EXTENSION_MODE" in 45:native|45:curated) ;; *) echo 'Unsupported lab profile' >&2; exit 50;; esac

LAB="$ROOT/.fedora-gnome-lab"
[[ ! -e "$LAB" ]] || { echo 'Refusing to reuse an existing lab directory.' >&2; exit 50; }
mkdir -p "$LAB/evidence"
REPORT="$LAB/report.json"
REPORTER="$ROOT/.github/scripts/fedora-lab-report.py"
COMMIT="$(git -C "$ROOT" rev-parse HEAD)"
python3 "$REPORTER" "$REPORT" init "$COMMIT" "$LAB_RELEASE:$LAB_EXTENSION_MODE"
# Created only from the verified, independently pinned signed Cloud CHECKSUM.
# shellcheck disable=SC1091
source "$ROOT/.fedora45-preview/fedora45-cloud.lock"
# shellcheck source=lib/backup_runtime.sh
source "$ROOT/lib/backup_runtime.sh"
SSH_KEY="$LAB/id_ed25519"
SSH_PORT=2223
DISK_BYTES=10737418240  # 10 GiB virtual disk; enough for the GNOME-only fixture.
SSH_OPTS=(-i "$SSH_KEY" -p "$SSH_PORT" -o BatchMode=yes -o StrictHostKeyChecking=no
  -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 -o ServerAliveInterval=10 -o ServerAliveCountMax=3)
SCP_OPTS=(-i "$SSH_KEY" -P "$SSH_PORT" -o BatchMode=yes -o StrictHostKeyChecking=no
  -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5)
VM_PID=''
TPM_PID=''
PHASE=initial
# Fixed lab commands intentionally expand here before being sent over SSH.
# shellcheck disable=SC2029
guest() { ssh "${SSH_OPTS[@]}" lab@127.0.0.1 "$@"; }
# COMMIT is validated by initialize(), and the command is fixed in this file.
guest_action() {
  # shellcheck disable=SC2029
  guest "sudo bash /opt/fgc-lab/repo/.github/scripts/fedora-gnome-guest.sh $1 $COMMIT $LAB_RELEASE $LAB_EXTENSION_MODE"
}
mark() { python3 "$REPORTER" "$REPORT" pass "$1"; printf 'PASS: %s\n' "$1"; }
evidence() { python3 "$REPORTER" "$REPORT" evidence "$1" "$2"; }
collect() {
  # Evidence reads/transfers are mandatory on a successful path.
  # Only cleanup() explicitly tolerates collection failure after a prior error.
  guest 'sudo journalctl --no-pager -b' > "$LAB/evidence/$PHASE-early-journal.log" 2> "$LAB/evidence/$PHASE-early-journal.err"
  guest_action collect
  scp "${SCP_OPTS[@]}" lab@127.0.0.1:/tmp/fgc-evidence.tar.gz \
    "$LAB/evidence/$PHASE.tar.gz"
}
cleanup() {
  local rc=$?
  trap - EXIT
  if (( rc != 0 )); then
    python3 "$REPORTER" "$REPORT" fail || true
    collect || true
  fi
  if [[ -n "$VM_PID" ]]; then kill "$VM_PID" 2>/dev/null || true; wait "$VM_PID" 2>/dev/null || true; fi
  if [[ -n "$TPM_PID" ]]; then kill "$TPM_PID" 2>/dev/null || true; wait "$TPM_PID" 2>/dev/null || true; fi
  # Keys, user-data, VM disks and Borg chunks are never uploaded.
  rm -f "$SSH_KEY" "$SSH_KEY.pub" "$LAB/user-data"
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 143' TERM
trap 'exit 130' INT
# Bounded network waits and an overall limit: a stalled Ubuntu mirror must fail fast.
apt_opts=(-o Acquire::http::Timeout=30 -o Acquire::https::Timeout=30 -o Acquire::Retries=3)
timeout 600 sudo apt-get "${apt_opts[@]}" update
timeout 900 sudo DEBIAN_FRONTEND=noninteractive apt-get "${apt_opts[@]}" install -y --no-install-recommends \
  qemu-system-x86 qemu-utils cloud-image-utils ovmf swtpm swtpm-tools openssh-client \
  curl ca-certificates gnupg borgbackup jq python3 ntfs-3g
cd "$LAB"
curl --fail --location --proto '=https' --proto-redir '=https' --retry 4 \
  -o "$FEDORA_CLOUD_IMAGE" "$FEDORA_CLOUD_URL/$FEDORA_CLOUD_IMAGE"
curl --fail --location --proto '=https' --proto-redir '=https' --retry 4 \
  -o "$FEDORA_CLOUD_CHECKSUM" "$FEDORA_CLOUD_URL/$FEDORA_CLOUD_CHECKSUM"
python3 "$ROOT/.github/scripts/fedora-keyring.py" "$LAB/fedora.pgp"
mkdir -m 700 gnupg
gpg --homedir "$LAB/gnupg" --batch --import fedora.pgp
# Export ONLY the independently pinned selected Fedora key into the verification ring.
gpg --homedir "$LAB/gnupg" --batch --export "$FEDORA_SIGNING_FINGERPRINT" > fedora-lab.gpg
[[ -s fedora-lab.gpg ]]
gpgv --keyring "$LAB/fedora-lab.gpg" --status-fd 2 --output signed-checksums.txt \
  "$FEDORA_CLOUD_CHECKSUM" 2> "$LAB/evidence/signature.log"
grep -Fq "[GNUPG:] VALIDSIG $FEDORA_SIGNING_FINGERPRINT " "$LAB/evidence/signature.log"
python3 - "$FEDORA_CLOUD_IMAGE" "$FEDORA_CLOUD_SHA256" <<'PY'
import pathlib, re, sys
image, sha = sys.argv[1:]
text = pathlib.Path("signed-checksums.txt").read_text()
if not re.search(r"^SHA256 \(" + re.escape(image) + r"\) = " + sha + r"$", text, re.M):
    raise SystemExit("the signed image/hash pair differs from the lock")
PY
printf '%s  %s\n' "$FEDORA_CLOUD_SHA256" "$FEDORA_CLOUD_IMAGE" | sha256sum --check
qemu-img check "$FEDORA_CLOUD_IMAGE"
mark image
evidence fedora_release "$LAB_RELEASE"
evidence gnome_major "$((LAB_RELEASE+6))"
evidence extension_mode "$LAB_EXTENSION_MODE"
if [[ "$LAB_EXTENSION_MODE" == native ]]; then evidence curated_extensions DEFERRED; else evidence curated_extensions six-active; fi
evidence image_sha256 "$FEDORA_CLOUD_SHA256"
# Fetch reviewed bytes on the runner and transfer them to the guest. Both
# sides enforce the lock hashes; guest TLS verification is never disabled.
# shellcheck source=config/gnome-extensions.lock
if [[ "$LAB_RELEASE:$LAB_EXTENSION_MODE" == 45:curated ]]; then
  # Candidate validation is solely for the six-extension QEMU guest. The
  # native GNOME 51 lab must remain independent from curated ZIPs.
  python3 "$ROOT/.github/scripts/fedora45-ci-validate-candidate.py" "$ROOT"
  source "$ROOT/profiles/fedora45/gnome-extensions.lock"
fi
download_reviewed_extension() {
  local label="$1" url="$2" destination="$3" fallback_url="${4:-}" rc
  local -a curl_args=(--fail --location --silent --show-error
    --proto '=https' --proto-redir '=https'
    --retry 5 --retry-delay 5 --retry-max-time 240
    --connect-timeout 20 --max-time 90 --remove-on-error)
  printf 'Fetching GNOME extension %s from %s (at most 6 attempts)\n' "$label" "$url"
  if curl "${curl_args[@]}" --output "$destination" "$url"; then
    return 0
  else
    rc=$?
    rm -f -- "$destination"
  fi
  if [[ -n "$fallback_url" ]]; then
    printf 'GNOME extension %s primary failed (curl exit %s); try official GitHub asset API: %s\n' \
      "$label" "$rc" "$fallback_url"
    if curl "${curl_args[@]}" --header 'Accept: application/octet-stream' \
      --output "$destination" "$fallback_url"; then
      return 0
    else
      rc=$?
      rm -f -- "$destination"
    fi
  fi
  printf 'ERROR: GNOME extension %s download failed (curl exit %s); primary=%s alternate=%s\n' \
    "$label" "$rc" "$url" "${fallback_url:-none}" >&2
  return "$rc"
}
mkdir extensions
if [[ "$LAB_EXTENSION_MODE" == curated ]]; then
for prefix in DING SHOW_DESKTOP_PLUS RESOURCE_MONITOR TILING_ASSISTANT; do
  url_key="${prefix}_SOURCE_URL"
  sha_key="${prefix}_SHA256"
  fallback_url=''
  # Official GitHub release asset ID is tied to the reviewed Fedora 45 lock.
  # Never use it for another Tiling Assistant version or a different SHA-256.
  if [[ "$prefix" == TILING_ASSISTANT &&
        "${!sha_key}" == 961da0c6b8e5960770e68a06d71205765870435dbe8fe0ccc1ec50d4cc78265a ]]; then
    fallback_url='https://api.github.com/repos/ubuntu/Tiling-Assistant/releases/assets/622961643'
  fi
  download_reviewed_extension "$prefix" "${!url_key}" "extensions/$prefix.zip" "$fallback_url"
  printf '%s  %s\n' "${!sha_key}" "extensions/$prefix.zip" | sha256sum --check
done
fi
tar -czf extensions.tar.gz extensions
git -C "$ROOT" archive "$COMMIT" | gzip > repo.tar.gz
ssh-keygen -q -t ed25519 -N '' -f "$SSH_KEY"
PUBKEY="$(cat "$SSH_KEY.pub")"
cat > user-data <<EOF
#cloud-config
users:
  - name: lab
    groups: [wheel]
    sudo: ALL=(ALL) NOPASSWD:ALL
    shell: /bin/bash
    ssh_authorized_keys:
      - $PUBKEY
ssh_pwauth: false
disable_root: true
# On a second fresh Fedora 45 image cloud-init can reset the hostname
# during early boot. Seed the disposable hostname through cloud-init itself,
# so the strict guest identity guard survives native OS reboot and rebuild.
preserve_hostname: false
hostname: fgc-fedora-ci
write_files:
  - path: /etc/fgc-ci-lab
    content: disposable GitHub Actions VM
EOF
cat > meta-data <<'EOF'
instance-id: fgc-fedora-ci
EOF
cloud-localds seed.img user-data meta-data
OVMF_CODE=/usr/share/OVMF/OVMF_CODE_4M.fd
OVMF_VARS=/usr/share/OVMF/OVMF_VARS_4M.fd
[[ -r "$OVMF_CODE" && -r "$OVMF_VARS" ]]
ACCEL=tcg
CPU=max
if [[ -e /dev/kvm ]]; then
  sudo chown "$(id -u):$(id -g)" /dev/kvm
  [[ -r /dev/kvm && -w /dev/kvm ]] && { ACCEL=kvm; CPU=host; }
fi
evidence accelerator "$ACCEL"
evidence session_shutdown gnome-logout
new_bundle() {
  backup_runtime_require_staging_space "$LAB" "$DISK_BYTES" 2147483648
  mkdir -p "$1/tpm"
  cp --sparse=always "$FEDORA_CLOUD_IMAGE" "$1/disk.qcow2"
  qemu-img resize "$1/disk.qcow2" 10G
  cp "$OVMF_VARS" "$1/nvram.fd"
}
start_vm() {
  local bundle="$1" restricted="$2"
  [[ -z "$VM_PID" && -z "$TPM_PID" ]]
  rm -f "$LAB/swtpm.sock" "$LAB/qmp.sock"
  swtpm socket --tpm2 --tpmstate "dir=$bundle/tpm" \
    --ctrl "type=unixio,path=$LAB/swtpm.sock" --flags not-need-init --terminate \
    > "$LAB/evidence/$PHASE-swtpm.log" 2>&1 &
  TPM_PID=$!
  for _ in {1..50}; do [[ -S "$LAB/swtpm.sock" ]] && break; sleep 0.1; done
  [[ -S "$LAB/swtpm.sock" ]]
  qemu-system-x86_64 -name fgc-fedora-ci -machine "q35,accel=$ACCEL" -cpu "$CPU" \
    -smp 2 -m 4096 -device virtio-vga -device qemu-xhci -device usb-tablet \
    -drive "if=pflash,format=raw,readonly=on,file=$OVMF_CODE" \
    -drive "if=pflash,format=raw,file=$bundle/nvram.fd" \
    -drive "file=$bundle/disk.qcow2,format=qcow2,if=virtio" \
    -drive "file=$LAB/seed.img,format=raw,if=virtio,readonly=on" \
    -device virtio-net-pci,netdev=net0 \
    -netdev "user,id=net0,restrict=$restricted,hostfwd=tcp:127.0.0.1:$SSH_PORT-:22" \
    -chardev "socket,id=chrtpm,path=$LAB/swtpm.sock" \
    -tpmdev emulator,id=tpm0,chardev=chrtpm -device tpm-tis,tpmdev=tpm0 \
    -qmp "unix:$LAB/qmp.sock,server=on,wait=off" \
    -display none -serial "file:$LAB/evidence/$PHASE-console.log" \
    > "$LAB/evidence/$PHASE-qemu.log" 2>&1 &
  VM_PID=$!
}
wait_ssh() {
  for _ in {1..180}; do
    kill -0 "$VM_PID" 2>/dev/null || { cat "$LAB/evidence/$PHASE-qemu.log"; return 1; }
    if guest true >/dev/null 2>&1; then return 0; fi
    sleep 5
  done
  return 1
}
wait_session() {
  for _ in {1..90}; do
    if guest_action ready >/dev/null 2>&1; then return 0; fi
    sleep 5
  done
  guest_action ready
  return 1
}
provision() {
  wait_ssh
  guest 'sudo cloud-init status --wait --long'
  # Set the disposable hostname after cloud-init; no hostnamed service is needed.
  guest "sudo python3 -c 'import socket; socket.sethostname(b\"fgc-fedora-ci\")'"
  guest "printf '%s\\n' fgc-fedora-ci | sudo tee /etc/hostname >/dev/null"
  scp "${SCP_OPTS[@]}" repo.tar.gz lab@127.0.0.1:/tmp/
  guest 'sudo mkdir -p /opt/fgc-lab/repo && sudo tar -C /opt/fgc-lab/repo -xzf /tmp/repo.tar.gz'
  # shellcheck disable=SC2029
  guest "printf '%s\n' '$COMMIT' | sudo tee /opt/fgc-lab/repo/CI_COMMIT >/dev/null"
  scp "${SCP_OPTS[@]}" extensions.tar.gz lab@127.0.0.1:/tmp/
  guest 'sudo tar -C /opt/fgc-lab -xzf /tmp/extensions.tar.gz && sudo chown -R lab:lab /opt/fgc-lab/extensions'
  guest_action prepare-base
  local maintenance_boot maintenance_after
  maintenance_boot="$(boot_id)"
  guest 'sudo journalctl --no-pager -b' > "$LAB/evidence/$PHASE-maintenance-journal.log"
  # No graphical session exists yet. Observe a normal QMP reboot, then prove
  # both a new boot identity and the updated Fedora kernel in install().
  # A delayed, detached reboot lets sshd close this command cleanly first;
  # its fatal connection-reset journal was otherwise caught by previous-health.
  python3 "$ROOT/.github/scripts/fedora-qmp-reboot.py" "$LAB/qmp.sock" \
    ssh "${SSH_OPTS[@]}" lab@127.0.0.1 'sudo systemd-run --on-active=5s --unit=fgc-lab-reboot /usr/bin/systemctl reboot'
  wait_ssh
  maintenance_after="$(boot_id)"
  [[ -n "$maintenance_after" && "$maintenance_after" != "$maintenance_boot" ]]
  printf 'PASS: base maintenance reboot %s -> %s\n' "$maintenance_boot" "$maintenance_after"
  guest_action install
  wait_session
}
shutdown_vm() {
  guest_action end-session
  # A direct poweroff can terminate sshd before its reply and log a fatal
  # connection reset. That entry survives in the cold archive and correctly
  # fails previous-health on restoration. Arm a delayed guest poweroff so SSH
  # exits cleanly first; the real VM and TPM exits below remain mandatory.
  guest 'sudo systemd-run --on-active=5s --unit=fgc-lab-poweroff /usr/bin/systemctl poweroff'
  for _ in {1..90}; do
    if ! kill -0 "$VM_PID" 2>/dev/null; then
      wait "$VM_PID"
      VM_PID=''
      # Unix control/data descriptors may not trigger --terminate on their own.
      # Allow automatic exit, otherwise request a graceful TPM shutdown.
      for _ in {1..10}; do
        kill -0 "$TPM_PID" 2>/dev/null || break
        sleep 1
      done
      if kill -0 "$TPM_PID" 2>/dev/null; then
        timeout 10s swtpm_ioctl --unix "$LAB/swtpm.sock" -s
      fi
      for _ in {1..30}; do
        kill -0 "$TPM_PID" 2>/dev/null || break
        sleep 1
      done
      if kill -0 "$TPM_PID" 2>/dev/null; then
        echo "TPM did not stop cleanly; refusing a live state archive." >&2
        return 1
      fi
      wait "$TPM_PID"
      TPM_PID=''
      return 0
    fi
    sleep 2
  done
  echo 'VM did not shut down cleanly; refusing a live disk archive.' >&2
  return 1
}
# Real USB plug events for GNOME Shell and GVfs, on disposable images only (ADR 0031).
external_ntfs() {
  local name
  mkdir "$LAB/ntfs"
  python3 "$ROOT/.github/scripts/ntfs-fixture.py" "$LAB/ntfs" > "$LAB/evidence/ntfs-fixture.log" 2>&1
  (cd "$LAB/ntfs" && sha256sum DIRTY.img HIBER.img) > "$LAB/evidence/ntfs-refused.sha256"
  guest_action ntfs-install
  for name in mounted-CLEAN refused-DIRTY refused-HIBER; do
    python3 "$ROOT/.github/scripts/fedora-qmp-usb.py" "$LAB/qmp.sock" plug "${name#*-}" "$LAB/ntfs/${name#*-}.img"
    guest_action "ntfs-$name"
    python3 "$ROOT/.github/scripts/fedora-qmp-usb.py" "$LAB/qmp.sock" unplug "${name#*-}"
    sleep 3
    python3 "$ROOT/.github/scripts/fedora-qmp-usb.py" "$LAB/qmp.sock" release "${name#*-}"
  done
  guest_action ntfs-remove
  # A refused volume was never written, not even its dirty flag.
  (cd "$LAB/ntfs" && sha256sum --check "$LAB/evidence/ntfs-refused.sha256")
}
boot_id() { guest cat /proc/sys/kernel/random/boot_id; }
reboot_vm() {
  guest_action end-session
  # Subscribe before requesting a normal OS reboot; never poll SSH on shutdown.
  # Schedule the guest reboot after SSH has exited, to avoid an sshd-session
  # fatal connection-reset entry in the previous boot's critical journal.
  # A real guest-originated QMP RESET and a distinct boot ID remain mandatory.
  python3 "$ROOT/.github/scripts/fedora-qmp-reboot.py" "$LAB/qmp.sock" \
    ssh "${SSH_OPTS[@]}" lab@127.0.0.1 'sudo systemd-run --on-active=5s --unit=fgc-lab-reboot /usr/bin/systemctl reboot'
  wait_ssh
}

PHASE=initial
new_bundle "$LAB/original"
start_vm "$LAB/original" off
provision 2>&1 | tee "$LAB/evidence/install.log"
evidence boot_id "$(boot_id)"
mark boot
guest_action session 2>&1 | tee "$LAB/evidence/gnome.log"
guest_action health
mark gnome
guest_action seed 2>&1 | tee "$LAB/evidence/borg-files.log"
evidence files_archive_id "$(guest 'sudo cat /var/lib/fgc-lab/files-archive.txt' | awk '{print $2}')"
scp "${SCP_OPTS[@]}" lab@127.0.0.1:/tmp/fgc-files-recovery.tar.gz files-recovery.tar.gz
mark borg_files
collect

PHASE=reboot
old_boot="$(boot_id)"
reboot_vm
# A guest-originated QMP reset and a changed kernel boot ID are both mandatory.
current="$(boot_id)"
[[ -n "$current" && "$current" != "$old_boot" ]]
wait_session
guest_action previous-health
guest_action persistent 2>&1 | tee "$LAB/evidence/reboot.log"
evidence reboot_id "$current"
guest_action health
collect
mark reboot
shutdown_vm

PHASE=cold-archive
qemu-img check original/disk.qcow2
# All members are offline: qcow2 + UEFI vars + TPM state, with no backing chain.
qemu-img info --output=json original/disk.qcow2 | jq -e '."backing-filename" == null'
find original -type f -print0 | sort -z | xargs -0 sha256sum > "$LAB/evidence/cold-members.sha256"
evidence disk_sha256 "$(sha256sum original/disk.qcow2 | awk '{print $1}')"
evidence nvram_sha256 "$(sha256sum original/nvram.fd | awk '{print $1}')"
# Logical bytes bound the archive and extraction, including sparse members.
required="$(find original -type f -printf '%s\n' | awk '{n+=$1} END {printf "%.0f",n}')"
backup_runtime_require_staging_space "$LAB" "$required" 2147483648
backup_engine_require
backup_engine_env "$LAB/cold-repository"
backup_engine_init
# VM fixture, not a production full-backup certification marker.
identity="$(backup_engine_create full -- original)"
read -r archive aid <<<"$identity"
backup_engine_archive_matches "$archive" "$aid" full
backup_engine_check full "$archive"
evidence cold_archive "$archive"
evidence cold_archive_id "$aid"
evidence encryption none
# Remove only this throwaway CI source after the archive has been verified.
# No original disk/state is then available to accidentally boot or compare.
rm -rf -- "$LAB/original"
backup_runtime_require_staging_space "$LAB" "$required" 2147483648
mkdir recovered
backup_engine_extract "$archive" "$LAB/recovered"
(cd recovered && sha256sum --check "$LAB/evidence/cold-members.sha256")
qemu-img check recovered/original/disk.qcow2
mark cold_archive

PHASE=restored
start_vm "$LAB/recovered/original" on
wait_ssh
wait_session
guest_action previous-health
guest_action recovered 2>&1 | tee "$LAB/evidence/restored.log"
guest_action health
evidence restored_boot_id "$(boot_id)"
evidence recovery_network restrict=on
evidence tpm_canary PASS
collect
mark restored_vm
shutdown_vm
# Boot and TPM/data checks are complete; retain evidence, free disposable images.
rm -rf -- "$LAB/recovered" "$LAB/cold-repository"

PHASE=rebuilt
new_bundle "$LAB/rebuilt"
start_vm "$LAB/rebuilt" off
# A second clean image installs packages independently; no old system disk is used.
provision 2>&1 | tee "$LAB/evidence/rebuild-install.log"
scp "${SCP_OPTS[@]}" files-recovery.tar.gz lab@127.0.0.1:/tmp/fgc-files-recovery.tar.gz
guest_action rebuild 2>&1 | tee "$LAB/evidence/rebuilt.log"
guest_action session
rebuilt_initial="$(boot_id)"
reboot_vm
current="$(boot_id)"
[[ -n "$current" && "$current" != "$rebuilt_initial" ]]
wait_session
guest_action previous-health
guest_action rebuilt-check
guest_action session
guest_action health
evidence rebuilt_boot_id "$(boot_id)"
mark rebuilt_os
external_ntfs 2>&1 | tee "$LAB/evidence/external-ntfs.log"
guest_action health
collect
mark external_ntfs
shutdown_vm
python3 "$REPORTER" "$REPORT" finalize
cat "$REPORT"
