#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
for file in "$ROOT"/modules/baseline/*.sh; do
  ! grep -Eq '(run_mutating|dnf[[:space:]].*(install|remove|upgrade)|systemctl[[:space:]].*(enable|disable|start|stop|restart)|sysctl[[:space:]]+-w|grubby)' "$file" || { echo "baseline module contains forbidden mutation command: $file" >&2; exit 1; }
done
grep -Fq 'baseline_certification_valid' "$ROOT/lib/apply_gate.sh"
for evidence in memory-6000 nvme-root nvme-data; do grep -Fq "baseline_evidence_valid $evidence" "$ROOT/lib/baseline.sh" || { echo "missing baseline evidence contract: $evidence" >&2; exit 1; }; done
! grep -Fq 'baseline_evidence_valid memory-5600' "$ROOT/lib/baseline.sh" "$ROOT/modules/baseline/02_memory_baseline.sh" || { echo 'optional SPD test still required' >&2; exit 1; }
grep -Fq 'baseline_evidence_valid memory-6000' "$ROOT/modules/baseline/02_memory_baseline.sh"
grep -Fq 'automated=true' "$ROOT/diagnostics/baseline-doctor"
grep -Fq 'stress-ng' "$ROOT/diagnostics/baseline-doctor"
grep -Fq 'BASELINE_MEMORY_TEST_SECONDS="3600"' "$ROOT/config/performance.conf"
grep -Fq 'BASELINE_MEMORY_TEST_SECONDS:-3600' "$ROOT/diagnostics/baseline-doctor"
grep -Fq 'fio --name=' "$ROOT/diagnostics/baseline-doctor"
grep -Fq 'root and /data must be backed by two distinct physical NVMe devices' "$ROOT/lib/baseline.sh"
grep -Fq 'certified after APPLY/reboot' "$ROOT/diagnostics/baseline-doctor"
# The hardware fingerprint must survive the Fedora -> upstream kernel switch:
# MemTotal differs per kernel build, the installed-memory class must not.
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
(
  source "$ROOT/lib/baseline.sh"
  class() { printf 'MemTotal:       %s kB\n' "$1" > "$tmp/meminfo"; baseline_memory_class_gib "$tmp/meminfo"; }
  # Same 48 GiB kit seen by two kernels and with a 2 GiB iGPU carve-out.
  [[ "$(class 49283072)" == 48 && "$(class 49279876)" == 48 && "$(class 47185920)" == 48 ]] || { echo 'memory class not stable across kernels' >&2; exit 1; }
  # A different kit still changes the hardware identity.
  [[ "$(class 32768000)" == 32 && "$(class 65536000)" == 64 ]] || { echo 'memory class does not track the installed kit' >&2; exit 1; }
  printf 'garbage\n' > "$tmp/meminfo"; [[ "$(baseline_memory_class_gib "$tmp/meminfo")" == unknown ]] || { echo 'unreadable meminfo not reported' >&2; exit 1; }
)
! grep -Eq 'mem_total_kib|/proc/meminfo\)' "$ROOT/lib/baseline.sh" || { echo 'baseline fingerprint still depends on the exact kernel MemTotal' >&2; exit 1; }
echo 'baseline contract: PASS'
