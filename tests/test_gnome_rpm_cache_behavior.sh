#!/usr/bin/env bash
# Host-level contract of the GNOME extension RPM cache (lot 4). The real RPM/DNF5
# behaviour is proven on Fedora 45 by test_gnome_rpm_cache_f45_behavior.sh; here:
# the local mode of the stored-transaction reader, the configuration refusal of
# Blur my Shell, the control.sh routes and the installer's repository contract.
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
fail() { echo "GNOME RPM cache behavior: FAIL: $*" >&2; exit 1; }
# shellcheck source=lib/verified_rpm.sh
source "$ROOT/lib/verified_rpm.sh"

echo '== stored transaction: local mode'
tx() {  # tx ENTRY... : ENTRY = NEVRA:ACTION:REASON:REPO
  python3 -I - "$tmp/tx.json" "$@" <<'PY'
import json, sys
rpms = []
for spec in sys.argv[2:]:
    nevra, action, reason, repo = spec.split(":")
    rpms.append({"nevra": nevra, "action": action, "reason": reason,
                 "repo_id": f"@stored_transaction({repo})", "package_path": f"./packages/{nevra}.rpm"})
json.dump({"version": "1.0", "rpms": rpms}, open(sys.argv[1], "w"))
PY
}
accepts() { local n="$1"; shift; tx "$@"; vrpm_list_stored_transaction "$tmp/tx.json" "$n" > "$tmp/out" 2>&1 || { cat "$tmp/out" >&2; fail "refused: $*"; }; }
refuses() { local n="$1"; shift; tx "$@"; if vrpm_list_stored_transaction "$tmp/tx.json" "$n" > "$tmp/out" 2>&1; then fail "accepted (local=$n): $*"; fi; }
accepts 2 a-1-1.noarch:Install:User:@commandline b-1-1.noarch:Install:User:@commandline c-1-1.noarch:Install:Dependency:fedora
grep -Fxq $'a-1-1.noarch\tUser\t@commandline\t./packages/a-1-1.noarch.rpm' "$tmp/out" || fail 'local package not listed with its origin'
refuses 2 a-1-1.noarch:Install:User:@commandline                                  # one asked package missing
refuses 1 a-1-1.noarch:Install:User:updates                                       # asked package not the local file
refuses 1 a-1-1.noarch:Install:User:@commandline c-1-1.noarch:Install:Dependency:@commandline
refuses 1 a-1-1.noarch:Install:User:@commandline c-1-1.noarch:Upgrade:Dependency:updates
refuses 1 a-1-1.noarch:Install:User:@commandline c-1-1.noarch:Install:Weak:fedora
refuses 0 a-1-1.noarch:Install:User:@commandline                                  # lot 2 callers: never a local file
accepts 0 a-1-1.noarch:Install:User:fedora c-1-1.noarch:Install:Dependency:fedora
echo '  ok: local files only for the asked packages; dependencies from repositories; lot 2 mode unchanged'

echo '== Blur my Shell is refused while it has no qualified build'
mkdir -p "$tmp/repo/scripts/config" "$tmp/repo/profiles/fedora45"
cp -r "$ROOT/config" "$tmp/repo/"
cp "$ROOT/scripts/config/validate-config.sh" "$tmp/repo/scripts/config/"
cp "$ROOT/profiles/fedora45/gnome-rpms.json" "$tmp/repo/profiles/fedora45/"
rm -f "$tmp/repo/config/local.conf"
bash "$tmp/repo/scripts/config/validate-config.sh" "$tmp/repo/config" >/dev/null || fail 'default configuration refused'
printf 'ENABLE_BLUR_MY_SHELL="true"\n' > "$tmp/repo/config/local.conf"
rc=0; bash "$tmp/repo/scripts/config/validate-config.sh" "$tmp/repo/config" > "$tmp/out" 2>&1 || rc=$?
[[ "$rc" == 60 ]] || fail "ENABLE_BLUR_MY_SHELL=true accepted by the validator (rc=$rc)"
grep -Fq 'Blur my Shell has no qualified build' "$tmp/out" || fail 'Blur refusal not explained'
printf 'ENABLE_BLUR_MY_SHELL="false"\n' > "$tmp/repo/config/local.conf"
bash "$tmp/repo/scripts/config/validate-config.sh" "$tmp/repo/config" >/dev/null || fail 'explicit false refused'
sed -i 's/ENABLE_BLUR_MY_SHELL="false"/ENABLE_BLUR_MY_SHELL="true"/' "$tmp/repo/config/gnome.conf"
rm -f "$tmp/repo/config/local.conf"
if bash "$tmp/repo/scripts/config/validate-config.sh" "$tmp/repo/config" >/dev/null 2>&1; then fail 'canonical true accepted'; fi
echo '  ok: local and canonical ENABLE_BLUR_MY_SHELL=true refused, false accepted'

echo '== installer and control.sh contract'
installer="$ROOT/scripts/gnome/install-fedora45-rpm-extensions.sh"
lib="$ROOT/lib/gnome_rpm_cache.sh"
[[ "$(grep -v '^[[:space:]]*#' "$installer" | grep -c 'updates-testing')" == 1 ]] || fail 'updates-testing appears outside the QEMU lab branch'
grep -F "repos+=(--enablerepo=updates-testing)" "$installer" >/dev/null || fail 'lab branch changed'
if grep -v '^[[:space:]]*#' "$lib" | grep -E 'testing|gpgcheck=0|--nogpgcheck|--nodeps|skip-unavailable|--allowerasing' >/dev/null; then
  fail 'the cache library weakens a repository or signature control'
fi
grep -F "GRC_REPOS=(--disablerepo='*' --enablerepo=fedora --enablerepo=updates)" "$lib" >/dev/null || fail 'stable repositories not pinned'
# --cache-check is read-only: grc_check calls no network or package tool.
check_body="$(sed -n '/^grc_check() (/,/^)/p' "$lib")"
if grep -E 'dnf5|curl|vrpm_download|mv |cp ' <<<"$check_body" >/dev/null; then fail 'grc_check downloads or writes'; fi
# One preparation path: control.sh artifacts fetch|check runs the RPM step, then the
# archive step (lot 4B), and returns the first failure. Stub installers record calls.
ctl="$tmp/ctl"; mkdir -p "$ctl/scripts/gnome"
cp "$ROOT/control.sh" "$ctl/"; cp -r "$ROOT/lib" "$ROOT/config" "$ctl/"; cp -r "$ROOT/scripts/config" "$ctl/scripts/"
for name in install-fedora45-rpm-extensions install-pinned-extension; do
  # shellcheck disable=SC2016  # the stub expands $* itself
  printf '#!/usr/bin/env bash\necho "%s $*" >> "%s/calls"\nexit "${FGC_STUB_RC_%s:-0}"\n' \
    "$name" "$tmp" "${name//-/_}" > "$ctl/scripts/gnome/$name.sh"
done
for action in fetch check; do
  mode=--fetch; [[ "$action" == fetch ]] || mode=--cache-check
  : > "$tmp/calls"; bash "$ctl/control.sh" artifacts "$action" >/dev/null 2>&1 || fail "artifacts $action failed with succeeding steps"
  [[ "$(cat "$tmp/calls")" == "install-fedora45-rpm-extensions $mode"$'\n'"install-pinned-extension $mode" ]] ||
    fail "control.sh artifacts $action routes: $(cat "$tmp/calls")"
  for failing in install_fedora45_rpm_extensions install_pinned_extension; do
    : > "$tmp/calls"; rc=0
    env "FGC_STUB_RC_$failing=11" bash "$ctl/control.sh" artifacts "$action" >/dev/null 2>&1 || rc=$?
    [[ "$rc" == 11 && "$(wc -l < "$tmp/calls")" == 2 ]] || fail "artifacts $action: failing $failing gave rc=$rc after $(wc -l < "$tmp/calls") steps"
  done
done
rc=0; bash "$ROOT/control.sh" artifacts bogus >/dev/null 2>&1 || rc=$?
(( rc != 0 )) || fail 'unknown artifacts action accepted'
grep -F -- '--cache-check' "$ROOT/lib/apply_gate.sh" >/dev/null || fail 'APPLY gate does not re-check the cache'
grep -F -- '--cache-check' "$ROOT/modules/gnome/24_gnome_extensions.sh" >/dev/null || fail 'dry-run does not check the cache'
if grep -F -- '--stable-check' "$ROOT/lib/apply_gate.sh" "$ROOT/modules/gnome/24_gnome_extensions.sh" >/dev/null; then
  fail 'the dry-run or the gate still depends on the mirrors'
fi
python3 -I "$ROOT/scripts/gnome/fedora45-rpm-extensions.py" --manifest > "$tmp/manifest" || fail 'committed lock refused'
[[ "$(wc -l < "$tmp/manifest")" == 2 ]] || fail 'the lock does not pin exactly two builds'
echo '  ok: stable repositories only, read-only check, explicit fetch, gate and dry-run on the cache'
echo 'GNOME RPM cache behavior: PASS'
