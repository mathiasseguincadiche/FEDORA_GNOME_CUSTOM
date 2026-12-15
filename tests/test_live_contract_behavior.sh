#!/usr/bin/env bash
# Live contract (proof schema 3), on real Git repositories:
#   1. the reviewed exclusion list is closed;
#   2. no included file reads, sources or runs an excluded path (static scan,
#      closed list of the only mentions, each justified);
#   3. ablation: a checkout without the excluded paths runs the real Live
#      entrypoints and the real diagnostic identically, has the same contract,
#      and its proof is accepted by the complete checkout (and the reverse);
#   4. the Live parameter list is exactly the configuration read on the Live
#      path, and every other variable read there is classified;
#   5. APPLY: a Live proof survives an excluded-only commit, never a runtime
#      change, another PC or 7 days; the dry-run keeps its exact commit binding.
# Fixtures stand for the physical world only: hardware identities, the Live
# host identity read by the diagnostic guards, observation commands and the
# operator's answers. The unmodified diagnostic is also run (help, catalog,
# refusal outside a Live session).
# shellcheck disable=SC2016,SC2034,SC2317,SC2329
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
fail() { echo "Live contract behavior: FAIL: $*" >&2; exit 1; }
source "$ROOT/lib/constants.sh"
commit_all() { git -C "$1" add -A && git -C "$1" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm "$2"; }
copy_tracked() { mkdir -p "$2" && (cd "$1" && git ls-files -z | xargs -0 cp --parents -t "$2"); }

# 1. Closed exclusion list: widening it is a reviewed change of this test.
python3 - "$ROOT" <<'PY' || fail 'the Live contract exclusion list differs from the reviewed closed list'
import importlib.util, pathlib, sys
root = pathlib.Path(sys.argv[1])
spec = importlib.util.spec_from_file_location("live_validation", root / "lib/live_validation.py")
live = importlib.util.module_from_spec(spec)
spec.loader.exec_module(live)
reviewed = [".github/", "docs/", "tests/", "CHANGELOG.md", "CONTRIBUTING.md", "LICENSE",
            "README.md", "SECURITY.md"]
actual = live.contract_exclusions((root / "lib/live_contract.exclude").read_text())
assert actual == reviewed, actual
PY

# 2. Static scan. Every mention of an excluded path in an included file is
# listed here with its reason; none of them opens, sources or runs that path.
python3 - "$ROOT" <<'PY' || fail 'an included file mentions an excluded path outside the reviewed list'
import importlib.util, pathlib, re, subprocess, sys
root = pathlib.Path(sys.argv[1])
spec = importlib.util.spec_from_file_location("live_validation", root / "lib/live_validation.py")
live = importlib.util.module_from_spec(spec)
spec.loader.exec_module(live)
exclusions = live.contract_exclusions((root / "lib/live_contract.exclude").read_text())
mention = re.compile(r"(?<![A-Za-z0-9_.-])(?:docs/|tests/|\.github/|README\.md|CHANGELOG\.md|"
                     r"CONTRIBUTING\.md|SECURITY\.md|LICENSE(?![A-Za-z0-9_]))")
# path -> (exact number of mentioning lines, pattern each of them matches, reason)
reviewed = {
    "diagnostics/remote-doctor": (2, r"^emit WARN '.*\(docs/REMOTE_ACCESS\.md\)'$",
                                  "operator message naming a guide"),
    "modules/hardware/10_cpu_memory.sh": (1, r"log_error HARDWARE '.*\(see docs/TROUBLESHOOTING\.md: ",
                                          "operator message naming a guide"),
    "scripts/ci/check-release-gate.py": (8, r'^"\.github/workflows/[a-z0-9-]+\.yml",$',
                                         "workflow names compared with GitHub API data, never opened"),
    "scripts/development/audit-shell-references.py": (1, r'name\.startswith\(\("tests/", "docs/"\)\)',
                                                      "names a developer audit skips"),
    "tools/diagrams/README.md": (8, r".", "documentation of the diagram generator"),
    ".gitleaksignore": (1, r"^[0-9a-f]{40}:tests/[A-Za-z0-9_.]+:[a-z-]+:[0-9]+$",
                        "fingerprint of a reviewed historical secret-scan finding"),
}
tracked = subprocess.run(["git", "-C", str(root), "ls-files", "-z"], check=True,
                         capture_output=True).stdout.decode().split("\0")
found = {}
for path in filter(None, tracked):
    # The exclusion list names the excluded paths by design.
    if path == live.CONTRACT_EXCLUDE or live.contract_excluded(path, exclusions) or not (root / path).is_file():
        continue
    data = (root / path).read_bytes()
    if b"\0" in data:
        continue
    for line in data.decode("utf-8", "replace").splitlines():
        stripped = line.strip()
        if stripped.startswith(("#", "//")) or not mention.search(stripped):
            continue
        found.setdefault(path, []).append(stripped)
problems = []
for path, lines in sorted(found.items()):
    if path not in reviewed:
        problems.append(f"{path}: unreviewed mention: {lines[0]}")
        continue
    count, pattern, _ = reviewed[path]
    if len(lines) != count or not all(re.search(pattern, line) for line in lines):
        problems.append(f"{path}: {len(lines)} mention(s) differ from the reviewed {count}")
for path in set(reviewed) - set(found):
    problems.append(f"{path}: reviewed mention disappeared; update the list")
if problems:
    raise SystemExit("\n".join(problems))
PY

# 3. Ablation. Both checkouts run the real Live engine and the real diagnostic
# (diagnostics/live-preflight.sh). Only the boundaries with the physical world
# are substituted, identically in both, before their commit: the host identity
# read by the guards (EUID, /etc/os-release, /proc/cmdline: this test never runs
# on a Live USB), bare metal, the hardware fingerprint, the external observation
# commands and the answers typed on /dev/tty.
full="$tmp/full"; ablated="$tmp/ablated"
copy_tracked "$ROOT" "$full"
copy_tracked "$ROOT" "$ablated"
while IFS= read -r entry; do
  [[ -n "$entry" && "$entry" != \#* ]] || continue
  rm -rf -- "${ablated:?}/${entry%/}"
done < "$ROOT/lib/live_contract.exclude"
[[ ! -e "$ablated/docs" && ! -e "$ablated/tests" && ! -e "$ablated/.github" && ! -e "$ablated/README.md" ]] ||
  fail 'ablation did not remove the excluded paths'
# Observation doubles, outside both checkouts. Data as in tests/test_live_preflight_probe.sh.
mkdir -p "$tmp/bin"
cat > "$tmp/bin/lsblk" <<'SH'
#!/usr/bin/env bash
[[ "$*" == '--json --nodeps -o NAME,TYPE,TRAN,MODEL,SERIAL' ]] || exit 2
printf '%s\n' '{"blockdevices":[{"type":"disk","tran":"nvme","model":"CT1000T705SSD3","serial":"ROOT"},{"type":"disk","tran":"nvme","model":"CT1000T705SSD3","serial":"DATA"}]}'
SH
chmod +x "$tmp/bin/lsblk"
cat > "$tmp/live-doubles.sh" <<'SH'
PATH="$T_TMP/bin:$PATH"
gnome-shell() { [[ "$*" == --version ]] && echo 'GNOME Shell 51.0'; }
systemd-detect-virt() { return 1; }
gdbus() { echo '(true,)'; }
lspci() {
  [[ "$*" == -Dnnk ]] || return 2
  printf '%s\n' '0000:03:00.0 VGA compatible controller [0300]: Intel Corporation Battlemage [Arc B580] [8086:e20b] (rev 05)' \
    '        Kernel driver in use: xe'
}
gdctl() { [[ "$*" == show ]] && printf '%s\n' 'Monitors:' '└──Monitor DP-1 (ASUS)' '    ├──Current mode' '    │   └──2560x1440@239.970'; }
nmcli() { printf '%s\n' 'enp5s0:ethernet:connected' 'wlp6s0:wifi:disconnected'; }
curl() { [[ "$*" == *'--interface enp5s0'* ]]; }
wpctl() { printf '%s\n' 'Audio' ' ├─ Sinks:' ' │ * 40. Speakers [vol: 1.00]' ' ├─ Sources:' ' │ * 41. Microphone [vol: 0.50]' ' └─ Streams:'; }
timeout() { shift; "$@"; }
bluetoothctl() { [[ "$*" == list ]] && echo 'Controller AA:BB:CC:DD:EE:FF Host [default]'; }
lsusb() { echo 'Bus 001 Device 001: ID 1d6b:0002 Linux Foundation root hub'; }
journalctl() { :; }
# Answers typed by the operator; the real live_manual_status maps them.
live_manual_answer() {
  printf '%s\n' "$1" >> "$T_TMP/questions"
  case "$1" in suspend_begin) live_manual_status n ;; *) live_manual_status o ;; esac
}
SH
printf 'NAME="Fedora Linux"\nID=fedora\nVERSION_ID=45\n' > "$tmp/os-release"
substitute() {  # file, old, new: the substituted text must be present
  python3 - "$@" <<'PY' || fail "cannot substitute '$2' in $1"
import sys
path, old, new = sys.argv[1:]
text = open(path).read()
assert text.count(old) >= 1, old
open(path, "w").write(text.replace(old, new))
PY
}
for repo in "$full" "$ablated"; do
  # The unmodified diagnostic: help, catalog and refusal outside a Live session.
  (cd "$repo" && bash diagnostics/live-preflight.sh --catalog && bash diagnostics/live-preflight.sh --help) \
    > "$repo.catalog" 2>&1 || fail "real preflight catalog failed: $repo"
  rc=0; (cd "$repo" && bash diagnostics/live-preflight.sh) > "$repo.refusal" 2>&1 || rc=$?
  if [[ "$rc" != 2 ]] || ! grep -q '^REFUSED: ' "$repo.refusal"; then
    fail "the real diagnostic did not refuse this non-Live host: $repo"
  fi
  substitute "$repo/lib/common.sh" 'cat /proc/cmdline' 'cat "$T_TMP/cmdline"'
  substitute "$repo/diagnostics/live-preflight.sh" 'if (( EUID == 0 ))' 'if (( FIXTURE_EUID == 0 ))'
  substitute "$repo/diagnostics/live-preflight.sh" '/etc/os-release' '"$T_TMP/os-release"'
  substitute "$repo/diagnostics/live-preflight.sh" 'cat /proc/cmdline' 'cat "$T_TMP/cmdline"'
  substitute "$repo/diagnostics/live-preflight.sh" '# Sourceable for captured-command fixtures' \
    'source "$T_TMP/live-doubles.sh"
# Sourceable for captured-command fixtures'
  [[ "$(grep -c "T_TMP" "$repo/diagnostics/live-preflight.sh")" == 4 && "$(grep -c "FIXTURE_EUID == 0" "$repo/diagnostics/live-preflight.sh")" == 1 ]] || fail 'unexpected diagnostic substitutions'
  printf 'runtime_environment_detect() { echo baremetal; }\n' >> "$repo/lib/apply_gate.sh"
  printf 'validation_hardware_fingerprint() { printf "%%064d\\n" 3; }\n' >> "$repo/lib/validation_gates.sh"
  git init -q "$repo"
  commit_all "$repo" 'ablation fixture'
done
export FIXTURE_EUID=1000 XDG_SESSION_TYPE=wayland
cmp -s "$full.catalog" "$ablated.catalog" || fail 'the real preflight catalog differs without the excluded paths'
contract() { python3 "$ROOT/lib/live_validation.py" contract --repo "$1"; }
[[ "$(contract "$full")" == "$(contract "$ablated")" ]] || fail 'excluded paths changed the Live contract'
export HOME="$tmp/home" T_TMP="$tmp"
mkdir -p "$HOME"
unset XDG_CONFIG_HOME XDG_STATE_HOME FEDORA_GNOME_CUSTOM_STATE_ROOT FEDORA_OS_RELEASE_FILE \
  HARDWARE_SYSFS_ROOT DRM_SYSFS_ROOT LIVE_PROOF_MAX_AGE_DAYS
live_marker() { printf 'BOOT_IMAGE=/images/pxeboot/vmlinuz root=live:CDLABEL=Fedora-WS-Live rd.live.image quiet\n' > "$tmp/cmdline"; }
installed_marker() { printf 'BOOT_IMAGE=/vmlinuz root=UUID=1234 ro rhgb quiet\n' > "$tmp/cmdline"; }
control() { local repo="$1"; shift; (cd "$repo" && bash ./control.sh "$@"); }
identity_dump() {
  (cd "$1" && bash -c 'set -Eeuo pipefail; REPO_ROOT="$PWD"; source lib/bootstrap.sh; engine_bootstrap
    validation_live_identity; printf "plan=%s\n" "$(module_plan_sha256)"; live_check_catalog
    fedora_require_profile 45 && echo profile=PASS')
}
live_marker
for repo in "$full" "$ablated"; do
  control "$repo" validate live plan > "$repo.plan" 2>&1 || fail "Live plan failed: $repo"
  identity_dump "$repo" > "$repo.identity" 2>&1 || fail "Live identities unavailable: $repo"
  control "$repo" validate live run > "$repo.run" 2>&1 || { cat "$repo.run" >&2; fail "Live run failed: $repo"; }
  control "$repo" validate export live "$tmp/export-${repo##*/}" > "$repo.export" 2>&1 || fail "Live export failed: $repo"
done
cmp -s "$full.plan" "$ablated.plan" || fail 'the Live plan differs without the excluded paths'
cmp -s "$full.identity" "$ablated.identity" || fail 'Live identities differ without the excluded paths'
grep -Fxq profile=PASS "$full.identity" || fail 'the Fedora 45 profile was not validated'
for repo in "$full" "$ablated"; do
  sed -E 's#/(full|ablated)/#/REPO/#g; s#live-[0-9a-f]{40}#live-COMMIT#g' "$repo.run" > "$repo.run.normalised"
  cmp -s "$full/state/validation/live-preflight.tsv" "$repo/state/validation/live-preflight.tsv" ||
    fail 'Live reports differ without the excluded paths'
done
cmp -s "$full.run.normalised" "$ablated.run.normalised" || fail 'Live run output differs without the excluded paths'
cmp -s "$full.refusal" "$ablated.refusal" || fail 'the real diagnostic refuses differently without the excluded paths'
# The report comes from the real diagnostic code: its detail texts, the storage
# inventory of lib/live_validation.py, the manual questions and its decision.
report="$ablated/state/validation/live-preflight.tsv"
for row in $'PASS\tsession\t' $'PASS\tgpu\trequirement=required evidence=automatic; Intel Arc B580 (8086:e20b) bound to xe' \
    $'PASS\tstorage\t' $'PASS\tdisplay_mode\t' $'PASS\tdisplay\trequirement=required evidence=manual;' \
    $'PASS\tnetwork\t' $'PASS\tlan\t' $'NOT_TESTED\twifi\t' $'NOT_TESTED\tsuspend_resume\t' \
    $'OPTIONAL_SUMMARY\t' $'DECISION\tGO\tPREINSTALL_ONLY: portable proof ready'; do
  grep -Fq -- "$row" "$report" || { cat "$report" >&2; fail "real diagnostic row missing: ${row//$'\t'/ }"; }
done
[[ "$(sort -u "$tmp/questions" | tr '\n' ' ')" == 'audio_output bluetooth display microphone suspend_begin usb ' ]] ||
  fail "unexpected manual questions: $(sort -u "$tmp/questions" | tr '\n' ' ')"
python3 - "$full/state/validation/outbox" "$ablated/state/validation/outbox" <<'PY' || fail 'Live proofs differ beyond their commit and time'
import json, pathlib, sys
proofs = []
for directory in sys.argv[1:]:
    (path,) = pathlib.Path(directory).glob("live-*.json")
    data = json.loads(path.read_text())
    assert data["schema"] == 3
    proofs.append({k: v for k, v in data.items() if k not in ("project_commit", "created_utc")})
assert proofs[0] == proofs[1]
PY
# Cross import on the installed system: each checkout accepts the other's proof.
installed_marker
for pair in "full ablated" "ablated full"; do
  read -r source target <<< "$pair"
  exported=("$tmp/export-$source"/live-*/live-*.json)
  [[ "${#exported[@]}" == 1 ]] || fail "missing export from $source"
  control "$tmp/$target" validate import "${exported[0]}" > "$tmp/import.log" 2>&1 ||
    { cat "$tmp/import.log" >&2; fail "the $target checkout refused the identical Live contract of $source"; }
done
# A host config/local.conf (ignored by Git) is loaded by the real engine: backup
# settings leave the Live proof valid, a Live parameter does not.
exported=("$tmp/export-full"/live-*/live-*.json)
printf 'BACKUP_REPOSITORY="/run/media/backup"\nBACKUP_KEEP_DAILY="14"\n' > "$full/config/local.conf"
control "$full" validate import "${exported[0]}" > "$tmp/import.log" 2>&1 ||
  { cat "$tmp/import.log" >&2; fail 'a host local.conf with backup settings only invalidated the Live proof'; }
printf 'EXPECTED_NVME_MODEL="CT2000T705SSD3"\n' > "$full/config/local.conf"
if control "$full" validate import "${exported[0]}" > "$tmp/import.log" 2>&1; then
  fail 'a host local.conf changing EXPECTED_NVME_MODEL kept the Live proof valid'
fi
grep -Fq 'Live proof mismatch: live_parameters_sha256' "$tmp/import.log" ||
  { cat "$tmp/import.log" >&2; fail 'the local.conf refusal does not name the Live parameters'; }
rm -f -- "$full/config/local.conf"

# 4. Live parameters: the configuration keys read on the Live path are exactly
# VALIDATION_LIVE_PARAMETERS; every other variable read there is classified.
python3 - "$ROOT" "$tmp/functions" <<'PY' || fail 'the Live parameter list or the variable classification is incomplete'
import pathlib, re, subprocess, sys
root, out = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
out.mkdir()
# Clean environment, and only functions defined by repository files: functions
# exported by the calling shell are not part of the Live path.
subprocess.run(["env", "-i", "PATH=/usr/bin:/bin", "bash", "--norc", "--noprofile", "-c", r'''
  REPO_ROOT="$1"; set +u
  source "$REPO_ROOT/lib/bootstrap.sh"; engine_load_libraries >/dev/null 2>&1
  source "$REPO_ROOT/lib/validation_gates.sh"; source "$REPO_ROOT/lib/install_lock.sh"
  printf '%s\n' "${VALIDATION_LIVE_PARAMETERS[@]}" > "$2/parameters"
  printf '%s\n' "${VALIDATION_LIVE_OVERRIDES[@]}" > "$2/overrides"
  shopt -s extdebug
  for name in $(declare -F | awk "{print \$3}"); do
    read -r _ _ file < <(declare -F "$name")
    [[ "$file" == "$REPO_ROOT"/* ]] && declare -f "$name" > "$2/fn.$name"
  done
''', "bash", str(root), str(out)], check=True)
assert len(list(out.glob("fn.*"))) > 100, "repository functions were not loaded"
functions = {p.name[3:]: p.read_text() for p in out.glob("fn.*")}
token = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
def tokens(text):
    # Library file names in source lines are not calls.
    return token.findall(re.sub(r"lib/[A-Za-z0-9_]+\.sh", "", text))
entry_files = ["scripts/validation/live-usb.sh", "scripts/validation/import-proof.sh",
               "diagnostics/live-preflight.sh", "lib/live_preflight_probe.sh", "lib/live_validation.py"]
texts = [(root / path).read_text() for path in entry_files]
pending = [t for text in texts for t in tokens(text) if t in functions]
pending += ["apply_gate_require_live_proof", "validation_verify_proof", "validation_gate_state"]
reached = set()
while pending:
    name = pending.pop()
    if name not in reached:
        reached.add(name)
        pending += [t for t in tokens(functions[name]) if t in functions]
bodies = texts + [functions[name] for name in reached]
config_keys = set()
for path in (root / "config").glob("*.conf"):
    config_keys |= set(re.findall(r"^([A-Z][A-Z0-9_]*)=", path.read_text(), re.MULTILINE))
read = set()
for body in bodies:
    read |= set(re.findall(r"\$\{?!?([A-Z][A-Z0-9_]+)", body)) | (set(tokens(body)) & config_keys)
parameters = set((out / "parameters").read_text().split())
overrides = set((out / "overrides").read_text().split())
assert read & config_keys == parameters, (sorted(read & config_keys), sorted(parameters))
classified = {
    # Refused while creating or verifying Live evidence (VALIDATION_LIVE_OVERRIDES).
    "override": {"HARDWARE_SYSFS_ROOT", "DRM_SYSFS_ROOT", "FEDORA_OS_RELEASE_FILE"},
    # Shortens the APPLY freshness window only (1 to 7 days).
    "bounded": {"LIVE_PROOF_MAX_AGE_DAYS"},
    # Live observations: os-release of the Live system and the running session.
    "observation": {"ID", "VERSION_ID", "XDG_SESSION_TYPE"},
    # Only able to refuse: CI markers make the runtime "ci", never bare metal;
    # engine_bootstrap replaces RUNTIME_ENVIRONMENT with the detected value.
    "refusal-only": {"CI", "GITHUB_ACTIONS", "GITLAB_CI", "RUNTIME_ENVIRONMENT"},
    # Where state, logs, reports and the lock live; never part of an identity.
    "location": {"HOME", "XDG_RUNTIME_DIR", "XDG_STATE_HOME", "STATE_ROOT", "LOG_DIR", "LOG_ROOT",
                 "MAIN_LOG", "MODULE_LOG", "REPORT_ROOT", "RUN_ID", "REPO_ROOT", "ROOT",
                 "FGC_INSTALL_LOCK_FD", "FGC_INSTALL_LOCK_OWNER"},
    # Constants and Bash internals.
    "internal": {"BASHPID", "BASH_SOURCE", "EXIT_PRECHECK_FAILED", "EXIT_SECURITY_BLOCK", "EXIT_USAGE",
                 "VALIDATION_LIVE_PARAMETERS", "VALIDATION_LIVE_OVERRIDES",
                 "VALIDATION_LIVE_PROOF_MAX_AGE_DAYS",
                 # lib/run_id.sh: fixed RUN_ID shape checked by logging_init (lot 2).
                 "RUN_ID_PATTERN"},
}
unclassified = read - config_keys - set().union(*classified.values())
assert not unclassified, sorted(unclassified)
assert classified["override"] <= overrides, sorted(classified["override"] - overrides)
PY

# 5. APPLY prerequisites on a real Git repository with the real libraries.
(
  REPO_ROOT="$tmp/apply-repo"
  STATE_ROOT="$tmp/apply-state"
  RUN_ID='test'
  mkdir -p "$REPO_ROOT/lib" "$REPO_ROOT/manifests" "$REPO_ROOT/docs"
  cp "$ROOT/lib/live_validation.py" "$ROOT/lib/live_preflight_probe.sh" "$ROOT/lib/live_contract.exclude" "$REPO_ROOT/lib/"
  printf 'fixture.preflight|SYSTEM||modules/preflight.sh\n' > "$REPO_ROOT/manifests/module-plan.conf"
  printf 'guide\n' > "$REPO_ROOT/docs/guide.txt"
  git init -q "$REPO_ROOT"
  commit_all "$REPO_ROOT" 'commit A'
  source "$ROOT/lib/common.sh"
  source "$ROOT/lib/evidence.sh"
  source "$ROOT/lib/validation_gates.sh"
  source "$ROOT/lib/apply_gate.sh"
  FIXTURE_LIVE=true
  FIXTURE_HARDWARE=3333333333333333333333333333333333333333333333333333333333333333
  runtime_environment() { printf 'baremetal\n'; }
  runtime_is_baremetal() { return 0; }
  validation_runtime_is_live() { [[ "$FIXTURE_LIVE" == true ]]; }
  validation_hardware_fingerprint() { printf '%s\n' "$FIXTURE_HARDWARE"; }
  effective_config_sha256() { printf '%064d\n' 7; }
  baseline_fingerprint() { printf 'hw-1\n'; }
  ui_error() { printf 'ERROR: %s\n' "$*" >&2; }
  ok() { "$@" 2>/dev/null || fail "refused: $*"; }
  refused() { if "$@" 2>/dev/null; then fail "accepted: $*"; fi; }
  report="$tmp/apply-live.tsv"
  {
    printf 'SCHEMA\tfgc-live-preflight\t2\nSTATUS\tCHECK\tDETAIL\n'
    while IFS=$'\t' read -r id requirement evidence; do
      if [[ "$requirement" == required ]]; then status=PASS; else status=NOT_TESTED; fi
      printf '%s\t%s\trequirement=%s evidence=%s; fixture\n' "$status" "$id" "$requirement" "$evidence"
    done < <(live_check_catalog)
    printf 'SUMMARY\tFAIL=0\trequired NOT_TESTED=0\nDECISION\tGO\tfixture verdict\n'
  } > "$report"
  mkdir -p "$(validation_root)"
  cp "$report" "$(validation_live_report_path)"
  commit_a="$(repo_commit)"
  ok validation_write_live_proof "$report" "$(validation_live_identity)" >/dev/null
  live_export="$(validation_export_proof 2 "$tmp/apply-export")" || fail 'Live export failed'
  FIXTURE_LIVE=false
  ok validation_import_proof "$live_export" >/dev/null
  # (c) A dry-run made on commit A authorizes commit A only.
  ok apply_gate_write_dryrun_proof
  ok apply_gate_require_dryrun
  # (a) Commit B changes documentation only: the Live proof stays valid, and a
  #     dry-run on B is required and sufficient.
  printf 'more\n' >> "$REPO_ROOT/docs/guide.txt"
  commit_all "$REPO_ROOT" 'commit B: documentation only'
  [[ "$(repo_commit)" != "$commit_a" ]] || fail 'commit B was not created'
  ok apply_gate_require_live_proof
  refused apply_gate_require_dryrun
  ok apply_gate_write_dryrun_proof
  ok apply_gate_require_dryrun
  # (d) Another PC.
  FIXTURE_HARDWARE=4444444444444444444444444444444444444444444444444444444444444444
  refused apply_gate_require_live_proof
  FIXTURE_HARDWARE=3333333333333333333333333333333333333333333333333333333333333333
  ok apply_gate_require_live_proof
  # (e) Freshness: 6 days is accepted, 8 days is refused, even if the
  #     environment asks for more (the transport checksum is renewed each time).
  imported="$(validation_imported_proof_path 2)"
  cp "$imported" "$tmp/imported.original"
  age_proof() {
    python3 - "$tmp/imported.original" "$imported" "$1" <<'PY'
import json, sys
from datetime import datetime, timedelta, timezone
data = json.load(open(sys.argv[1]))
created = datetime.now(timezone.utc) - timedelta(days=int(sys.argv[3]), hours=1)
data["created_utc"] = created.strftime("%Y-%m-%dT%H:%M:%SZ")
open(sys.argv[2], "w").write(json.dumps(data, indent=2))
PY
    printf '%s  %s\n' "$(sha256sum < "$imported" | awk '{print $1}')" "$(basename -- "$imported")" > "$imported.sha256"
  }
  age_proof 6
  ok apply_gate_require_live_proof
  age_proof 8
  refused apply_gate_require_live_proof
  LIVE_PROOF_MAX_AGE_DAYS=30 refused apply_gate_require_live_proof
  age_proof 0
  ok apply_gate_require_live_proof
  # (b) Commit C changes a runtime file: the Live proof is refused, whatever the dry-run.
  printf '# runtime change\n' >> "$REPO_ROOT/lib/live_preflight_probe.sh"
  commit_all "$REPO_ROOT" 'commit C: runtime change'
  ok apply_gate_write_dryrun_proof
  ok apply_gate_require_dryrun
  refused apply_gate_require_live_proof
)

echo 'Live contract: closed exclusions, static scan, ablation, parameter completeness and APPLY binding: PASS'
