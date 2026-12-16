#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
python3 - "$ROOT" <<'PY'
import copy
import importlib.util
import json
import subprocess
import pathlib
import sys
root = pathlib.Path(sys.argv[1])
spec = importlib.util.spec_from_file_location("lab", root / ".github/scripts/fedora-lab-report.py")
lab = importlib.util.module_from_spec(spec)
spec.loader.exec_module(lab)
r = lab.initialize("a" * 40)
r["checks"] = {k: "PASS" for k in lab.REQUIRED}
r["evidence"] = {
    "boot_id": "11111111-1111-1111-1111-111111111111",
    "reboot_id": "22222222-2222-2222-2222-222222222222",
    "restored_boot_id": "33333333-3333-3333-3333-333333333333",
    "rebuilt_boot_id": "44444444-4444-4444-4444-444444444444",
    "files_archive_id": "a" * 64, "cold_archive_id": "b" * 64,
    "disk_sha256": "c" * 64, "nvram_sha256": "d" * 64,
    "recovery_network": "restrict=on", "encryption": "none", "tpm_canary": "PASS",
    "session_shutdown": "gnome-logout",
    "fedora_release": "45", "gnome_major": "51", "extension_mode": "curated", "curated_extensions": "six-active",
}
assert lab.finalize(copy.deepcopy(r))["verdict"] == "PASS"
def rejected(changed):
    try:
        lab.finalize(changed)
    except (ValueError, KeyError):
        return
    raise AssertionError("incomplete or false lab evidence was accepted")
for check in lab.REQUIRED:
    for verdict in ("PENDING", "FAIL", "DEFERRED"):
        changed = copy.deepcopy(r)
        changed["checks"][check] = verdict
        rejected(changed)
for key, value in (("reboot_id", r["evidence"]["boot_id"]),
                   ("restored_boot_id", r["evidence"]["reboot_id"]),
                   ("rebuilt_boot_id", "not-a-boot"),
                   ("cold_archive_id", "latest"),
                   ("encryption", "repokey"),
                   ("recovery_network", "off"),
                   ("tpm_canary", "DEFERRED"),
                   ("session_shutdown", "direct-systemctl")):
    changed = copy.deepcopy(r)
    changed["evidence"][key] = value
    rejected(changed)
preview = copy.deepcopy(r)
preview.update(release=45, gnome_major=51, extension_mode="native")
preview["evidence"].update(fedora_release="45", gnome_major="51", extension_mode="native", curated_extensions="DEFERRED")
assert lab.finalize(copy.deepcopy(preview))["verdict"] == "PASS"
candidate = copy.deepcopy(r)
candidate.update(release=45, gnome_major=51, extension_mode="curated")
candidate["evidence"].update(fedora_release="45", gnome_major="51", extension_mode="curated")
assert lab.finalize(copy.deepcopy(candidate))["verdict"] == "PASS"
candidate["evidence"]["curated_extensions"] = "DEFERRED"
rejected(candidate)
preview["evidence"]["curated_extensions"] = "six-active"
rejected(preview)
for gate in lab.DEFERRED:
    changed = copy.deepcopy(r)
    changed["deferred"][gate] = "PASS"
    rejected(changed)
rejected(lab.initialize("a" * 40))
# The mandatory contracts context must actually wait for the reusable VM job.
tests = (root / ".github/workflows/tests.yml").read_text()
assert "needs: [changes, logic-contracts, installer-audit, borg-fedora, rpm-supply-chain, fedora-gnome-vm, fedora45-gnome-vm, upstream-kernel, rocky-devops-vm]" in tests
assert "if: ${{ always() }}" in tests.split("\n  contracts:\n", 1)[1]
assert ("require-jobs-success.py --docs-only-skippable fedora-gnome-vm,fedora45-gnome-vm,rocky-devops-vm "
        "changes logic-contracts installer-audit borg-fedora rpm-supply-chain fedora-gnome-vm fedora45-gnome-vm upstream-kernel rocky-devops-vm") in tests
# Only the three VM laboratories may be skipped, each gated on the changes job.
for job in ("fedora-gnome-vm", "fedora45-gnome-vm", "rocky-devops-vm"):
    block = tests.split("\n  " + job + ":\n", 1)[1].split("\n\n", 1)[0]
    assert "needs: changes" in block and "if: ${{ needs.changes.outputs.docs_only != 'true' }}" in block, job
for job in ("logic-contracts", "installer-audit", "borg-fedora", "rpm-supply-chain", "upstream-kernel"):
    assert "docs_only" not in tests.split("\n  " + job + ":\n", 1)[1].split("\n\n  ", 1)[0], job
assert "uses: ./.github/workflows/fedora-gnome-vm.yml" in tests
assert "uses: ./.github/workflows/fedora45-gnome-vm.yml" in tests
for script in (".github/scripts/fedora45-ci-install-extension.sh", ".github/scripts/fedora45-ci-extension-audit.py", ".github/scripts/fedora45-ci-validate-candidate.py"):
    assert (root / script).is_file()
guest = (root / ".github/scripts/fedora-gnome-guest.sh").read_text()
host = (root / ".github/scripts/fedora-gnome-vm.sh").read_text()
# CDN 504s must be retried without bypassing any pinned extension digest.
for transport_guard in (
    'download_reviewed_extension "$prefix" "${!url_key}" "extensions/$prefix.zip"',
    '--retry 5 --retry-delay 5 --retry-max-time 240',
    '--connect-timeout 20 --max-time 90 --remove-on-error',
    "--proto '=https' --proto-redir '=https'",
    'return "$rc"',
    "--header 'Accept: application/octet-stream'",
    'https://api.github.com/repos/ubuntu/Tiling-Assistant/releases/assets/622961643',
    '961da0c6b8e5960770e68a06d71205765870435dbe8fe0ccc1ec50d4cc78265a',
    'printf \'%s  %s\\n\' "${!sha_key}" "extensions/$prefix.zip" | sha256sum --check',
):
    assert transport_guard in host, f"missing Fedora VM extension guard: {transport_guard}"
# The fourth extension has no dedicated *_SCHEMA identifier. Do not invent one.
candidate_validator = (root / ".github/scripts/fedora45-ci-validate-candidate.py").read_text()
candidate_installer = (root / ".github/scripts/fedora45-ci-install-extension.sh").read_text()
assert 'module.candidate(root, 45)' in candidate_validator
assert 'if key not in canonical:' in (root / 'scripts/development/fedora-profile.py').read_text()
assert 'if [[ -n "${!schema_var:-}" ]]' in candidate_installer
assert 'if [[ "$LAB_RELEASE:$LAB_EXTENSION_MODE" == 45:curated ]]' in host
assert 'if [[ "$LAB_RELEASE:$LAB_EXTENSION_MODE" == 45:curated ]]' in guest
assert "fedora45-ci-extension-audit.py" in guest
# Strict pipefail must not turn a successful gsettings key lookup into SIGPIPE 141.
assert 'gsettings list-keys org.gnome.desktop.peripherals.mouse | grep -Fx -- custom-accel-config >/dev/null' in guest
assert 'grep -Fxq custom-accel-config' not in guest
# The curated lab and production use the same reviewed version lock and
# verifier. Repository testing is explicit and confined to the QEMU branch;
# promotion separately requires these exact RPMs in stable repositories.
curated_step = guest.split("  install)", 1)[1].split("  session)", 1)[0]
assert curated_step.count('bash "$rpm_installer" --lab-testing') == 1
# A promoted profile takes the production path in the lab: fetch into the
# verified cache, then a real installation from it (not an already-installed
# no-op). Candidate qualification (--lab-testing) stays for a pending profile.
assert 'if [[ "$profile_status" == ready ]]; then' in curated_step
production_branch = curated_step.split('if [[ "$profile_status" == ready ]]; then', 1)[1].split('      else', 1)[0]
assert 'bash "$rpm_installer" --fetch' in production_branch
assert 'bash "$rpm_installer" 2>&1 | tee' in production_branch
assert "installed 2 qualified GNOME extension RPM(s)" in production_branch
assert 'if rpm -q "$rpm_name" >/dev/null; then' in production_branch
assert '--lab-testing' not in production_branch
assert '[[ "$LAB_RELEASE:$LAB_EXTENSION_MODE" == 45:curated ]] && extension_rpms=(dnf5-plugins)' in curated_step
preflight = (root / ".github/workflows/fedora-package-preflight.yml").read_text()
step = preflight.split("Install the qualified GNOME extension RPMs from the cache (production path)", 1)[1].split("      - name:", 1)[0]
assert "gnome-shell-extension-dash-to-dock gnome-shell-extension-appindicator; do" in step
assert "install gnome-shell-extension" not in preflight and "blur-my-shell" not in step
# Lot 4B: with a promoted profile the four archives also take the production path
# in the lab: offline source -> verified fetch -> real installation from the cache,
# as the desktop user, with no extension preinstalled. The QEMU-only candidate
# installer stays for a pending profile.
archive_step = guest.split('archive_installer="$REPO/scripts/gnome/install-pinned-extension.sh"', 1)[1].split("    # Use the persistent user bus", 1)[0]
archive_production = archive_step.split('if [[ "${profile_status:-}" == ready ]]; then', 1)[1].split('      else', 1)[0]
assert 'as_user env FGC_EXTENSION_ARTIFACT_CACHE=/opt/fgc-lab/extensions bash "$archive_installer" --fetch' in archive_production
assert 'install -d -o "$LAB_USER" -g "$LAB_USER" -m 0700 "$REPO/state/artifacts/gnome-extensions"' in archive_production
assert 'would bypass the cache path' in archive_production
assert 'Installed reviewed extension: ${!uuid_key}' in archive_production
assert 'Reviewed extension already installed exactly: ${!uuid_key}' in archive_production
assert 'bash "$archive_installer" --verify-installed "$prefix"' in archive_production
assert 'fedora45-ci-install-extension.sh' not in archive_production
assert 'fedora45-ci-install-extension.sh' in archive_step.split('      else', 1)[1]
assert "installed 2 qualified GNOME extension RPM(s)" in step
assert "every qualified GNOME extension RPM is already installed exactly" in step
rpm_installer=(root / "scripts/gnome/install-fedora45-rpm-extensions.sh").read_text()
assert "--disablerepo='*' --enablerepo=fedora --enablerepo=updates" in rpm_installer
assert '--lab-testing)' in rpm_installer and '/opt/fgc-lab/repo' in rpm_installer
assert 'python3 "$helper" --verify' in rpm_installer
expected={'gnome-shell-extension-dash-to-dock':'110-1.fc45',
          'gnome-shell-extension-appindicator':'66-1.fc45'}
lock=json.loads((root / "profiles/fedora45/gnome-rpms.json").read_text())['packages']
assert {name:row['version_release'] for name,row in lock.items()} == expected
specs=subprocess.check_output([sys.executable,str(root/'scripts/gnome/fedora45-rpm-extensions.py'),'--specs'],text=True).splitlines()
assert set(specs) == {name+'-'+version for name,version in expected.items()}
assert "disable-extension-version-validation true" not in guest
assert "dnf config-manager" not in curated_step
# The restored GNOME 51 session occasionally returns a non-zero list query.
# A bounded retry is allowed only as transport, never as certification.
extension_audit = (root / ".github/scripts/fedora45-ci-extension-audit.py").read_text()
extension_list = (root / ".github/scripts/fedora45-ci-extension-list.py").read_text()
assert 'extension_list.list_extensions("--active")' in extension_audit
assert 'extension_list.list_extensions("--enabled")' in extension_audit
assert 'if completed.returncode == 0:' in extension_list
assert 'if attempt < attempts:' in extension_list
assert 'raise RuntimeError(' in extension_list
assert 'gnome-extensions", "list"' in extension_list
assert "journal_health 0" in guest
# A non-zero gnome-extensions info probe must never abort all of session
# validation before the next bounded attempt or be considered ACTIVE.
assert 'if output="$(as_user timeout --signal=TERM --kill-after=5s 20s gnome-extensions info "$uuid" 2>&1)"; then' in guest
assert "for attempt in {1..60}; do" in guest
assert "as_user timeout --signal=TERM --kill-after=5s 20s gnome-extensions info" in guest
assert "if (( attempt < 60 )); then sleep 2; fi" in guest
assert 'echo "GNOME extension $uuid not confirmed enabled and ACTIVE' in guest
# Upstream-only v148 must use the same immutable manager verifier in every path.
ding_verify = (root / "scripts/gnome/verify-ding-source.py").read_text()
assert 'MANAGER_SHA256 = "4c950afe935cde34e86c83cd4ed12ff30fcbdc19ec454930c0086523f9fd6d21"' in ding_verify
assert 'ARCHIVE_SHA256 = "c695a52a8719209daa2c9e83e510e36618dbe201c357a58d8b2d6d5a5aadfd22"' in ding_verify
assert 'write_bytes' not in ding_verify
assert 'scripts/gnome/verify-ding-source.py" verify-archive' in candidate_installer
assert 'scripts/gnome/verify-ding-source.py" verify-archive' in (root/'scripts/gnome/install-pinned-extension.sh').read_text()
assert 'verify-ding-source.py"), "verify-archive"' in extension_audit
assert 'verify-ding-source.py' in (root/'scripts/validation/gnome51-extension-audit.py').read_text()
assert 'source "$REPO/profiles/fedora45/gnome-extensions.lock"' in guest
assert 'source "$ROOT/profiles/fedora45/gnome-extensions.lock"' in host
# The real GNOME lab must close CI-owned GUI clients before logging out.
# Keep both the actual logout and the strict post-logout journal gate.
guest = (root / ".github/scripts/fedora-gnome-guest.sh").read_text()
logout = guest.split("  end-session)", 1)[1].split("  session)", 1)[0]
assert "fgc-lab-ptyxis.service fgc-lab-nautilus.service" in logout
assert 'as_user systemctl --user stop "$unit"' in logout
assert logout.index('as_user systemctl --user stop "$unit"') < logout.index("gnome-session-quit --logout --no-prompt")
assert "require_session" in logout
assert "journal_health 0" in logout
# A software-rendered QEMU desktop needs bounded time to drain stopped window
# clients; this cannot hide an ABRT or a failed GNOME systemd user unit.
assert "TimeoutStopSec=30s" in guest
assert "org.gnome.Shell@user.service.d" in guest
assert guest.index("90-fgc-lab-shutdown.conf") < guest.index('as_user systemctl --user daemon-reload')
assert 'configure-shell-lifecycle.sh" apply' in guest
assert 'tests/integration/gnome-shell-child-lifecycle.py' in guest
assert '50-fgc-child-lifecycle.conf' in guest
assert logout.index('as_user systemctl --user stop "$unit"') < logout.index("sleep 3")
assert logout.index("sleep 3") < logout.index("gnome-session-quit --logout --no-prompt")
assert "journal_health 0" in logout
# A reboot request must not tear down its own SSH session before it replies.
# Never change to host QMP system_reset or discard previous-health evidence.
host_reboot = (root / ".github/scripts/fedora-gnome-vm.sh").read_text()
scheduled = "sudo systemd-run --on-active=5s --unit=fgc-lab-reboot /usr/bin/systemctl reboot"
assert host_reboot.count(scheduled) == 2
assert "lab@127.0.0.1 'sudo systemctl reboot'" not in host_reboot
assert host_reboot.count('fedora-qmp-reboot.py') == 2
assert "guest_action previous-health" in host_reboot
# Clean shutdown must not kill its own SSH session: a direct poweroff produced
# an sshd-session critical entry in the archived boot, then previous-health
# correctly rejected the otherwise healthy restored guest. Keep the strict
# journal gate and mandatory VM/TPM exits; fix the shutdown ordering instead.
shutdown = host_reboot.split("shutdown_vm() {", 1)[1].split("\nboot_id()", 1)[0]
poweroff = "guest 'sudo systemd-run --on-active=5s --unit=fgc-lab-poweroff /usr/bin/systemctl poweroff'"
assert poweroff in shutdown
assert "guest 'sudo systemctl poweroff'" not in shutdown
assert shutdown.index(poweroff) < shutdown.index('for _ in {1..90}')
assert 'wait "$VM_PID"' in shutdown and 'wait "$TPM_PID"' in shutdown
# The real Docker probe must exercise an actual pulled BusyBox image. Registry
# throttling may switch the source, but missing images can never produce PASS.
workflow = (root / ".github/workflows/tests.yml").read_text()
for registry in ("mirror.gcr.io/library/busybox:1.37.0",
                 "docker.io/library/busybox:1.37.0",
                 "public.ecr.aws/docker/library/busybox:1.37.0"):
    assert registry in workflow
assert "timeout 120 docker pull" in workflow
assert "[[ -n \"$image_ref\" ]] ||" in workflow
assert 'verify-docker-network.sh "$image"' in workflow
# Root must not reopen a lab-user-owned file in /tmp: fs.protected_regular
# rejects that under sticky directories. Package in root-owned private storage
# and publish the complete archive with restrictive permissions for SCP.
collect = guest.split("  collect)", 1)[1].split("  health|previous-health)", 1)[0]
assert "mktemp /var/lib/fgc-lab/.evidence.XXXXXXXX.tar.gz" in collect
assert 'tar -C /tmp/fgc-evidence -czf "$evidence_tmp" .' in collect
assert 'chmod 0600 "$evidence_tmp"' in collect
assert 'mv -f -- "$evidence_tmp" /tmp/fgc-evidence.tar.gz' in collect
assert 'as_user test -r /tmp/fgc-evidence.tar.gz' in collect
assert "tar -C /tmp/fgc-evidence -czf /tmp/fgc-evidence.tar.gz" not in collect
host = (root / ".github/scripts/fedora-gnome-vm.sh").read_text()
assert "preserve_hostname: false" in host
assert "hostname: fgc-fedora-ci" in host
assert "preserve_hostname: true" not in host
# The configured default kernel channel is the upstream vanilla one.
assert 'KERNEL_CHANNEL="vanilla"' in (root / "config/kernel.conf").read_text()
# A skipped required context must not turn a failed dependency into success.
spec = importlib.util.spec_from_file_location("jobs", root / ".github/scripts/require-jobs-success.py")
jobs = importlib.util.module_from_spec(spec)
spec.loader.exec_module(jobs)
required = ["logic-contracts", "installer-audit", "borg-fedora", "fedora-gnome-vm", "fedora45-gnome-vm", "upstream-kernel", "rocky-devops-vm"]
needs = {name: {"result": "success"} for name in required}
assert jobs.successful(needs, required)
for name in required:
    for result in ("skipped", "failure", "cancelled", None):
        broken = copy.deepcopy(needs)
        broken[name]["result"] = result
        assert not jobs.successful(broken, required)
assert not jobs.successful({}, required)
# Documentation-only exception: the VM labs may be skipped only when `changes`
# succeeded and said docs_only=true; nothing else may be skipped, ever.
vms = ["fedora-gnome-vm", "fedora45-gnome-vm", "rocky-devops-vm"]
full = ["changes"] + required
def with_changes(result="success", docs="true"):
    payload = {name: {"result": "success"} for name in full}
    payload["changes"] = {"result": result, "outputs": {"docs_only": docs}}
    return payload
docs_pr = with_changes()
for name in vms:
    docs_pr[name]["result"] = "skipped"
assert jobs.successful(docs_pr, full, vms)
assert jobs.successful(with_changes(docs="false"), full, vms)
assert not jobs.successful(needs, required, vms)                               # skippable without changes required
code_pr = copy.deepcopy(docs_pr); code_pr["changes"]["outputs"]["docs_only"] = "false"
assert not jobs.successful(code_pr, full, vms)                                 # code change: VMs must run
failed_changes = copy.deepcopy(docs_pr); failed_changes["changes"]["result"] = "failure"
assert not jobs.successful(failed_changes, full, vms)
for name in ("logic-contracts", "installer-audit", "borg-fedora", "upstream-kernel"):
    broken = copy.deepcopy(docs_pr); broken[name]["result"] = "skipped"
    assert not jobs.successful(broken, full, vms), name                        # never skippable
for name in vms:
    broken = copy.deepcopy(docs_pr); broken[name]["result"] = "failure"
    assert not jobs.successful(broken, full, vms), name                        # a failure stays a failure
assert jobs.parse(["x", "--docs-only-skippable", "a,b", "c", "d"]) == (["c", "d"], ["a", "b"])
assert jobs.parse(["x", "c"]) == (["c"], [])
# The classifier: only an all-documentation pull request skips the labs.
spec = importlib.util.spec_from_file_location("changes", root / ".github/scripts/docs-only-change.py")
changes = importlib.util.module_from_spec(spec)
spec.loader.exec_module(changes)
assert changes.docs_only("pull_request", ["README.md", "docs/GNOME.md", "docs/assets/diagrams/x.svg", "CHANGELOG.md"])
for event, paths in (("push", ["README.md"]), ("schedule", ["README.md"]), ("pull_request", []),
                     ("pull_request", ["README.md", "tests/test_docs_integrity.py"]),
                     ("pull_request", [".github/workflows/tests.yml"]),
                     ("pull_request", ["manifests/packages-shell.txt"]),
                     ("pull_request", ["docsx/notes.txt"])):
    assert not changes.docs_only(event, paths), (event, paths)
# Host resets, shutdown and untrusted boolean values are not OS reboot proof.
spec = importlib.util.spec_from_file_location("qmp", root / ".github/scripts/fedora-qmp-reboot.py")
qmp = importlib.util.module_from_spec(spec)
spec.loader.exec_module(qmp)
assert qmp.guest_reset({"event": "RESET", "data": {"guest": True, "reason": "guest-reset"}})
for event in ({}, {"event": "SHUTDOWN", "data": {"guest": True, "reason": "guest-shutdown"}},
              {"event": "RESET", "data": {"guest": False, "reason": "host-qmp-system-reset"}},
              {"event": "RESET", "data": {"guest": "true", "reason": "guest-reset"}},
              {"event": "RESET", "data": {"guest": True, "reason": "guest-panic"}}):
    assert not qmp.guest_reset(event)
print("Fedora lab evidence: PASS (missing exercises, stale boots, archive identity, isolation, encryption, deferred gates)")
PY

