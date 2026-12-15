#!/usr/bin/env bash
# RUN_ID names logs/<RUN_ID>/, reports and state/preapply-staging/<RUN_ID> (rm -rf):
# lib/run_id.sh must refuse every value that could escape or collapse those paths,
# and every user must validate before building a path.
# shellcheck disable=SC2016  # literal code fragments are matched and run verbatim
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
fail() { echo "run id behavior: FAIL: $*" >&2; exit 1; }
# shellcheck source=lib/run_id.sh
source "$ROOT/lib/run_id.sh"

long64="$(printf 'a%.0s' $(seq 64))"
for bad in '../x' '.' '..' 'a b' '' '/abs/path' "${long64}b" 'a..b' '-x' '.hidden' '_x' 'a/b' $'a\nb' 'a*' 'é'; do
  if run_id_is_valid "$bad"; then fail "accepted $(printf '%q' "$bad")"; fi
done
for good in fixture 'ci-installer-audit' 'a' "$long64" 'v1.2_rc-3' "$(run_id_generate)"; do
  run_id_is_valid "$good" || fail "refused $(printf '%q' "$good")"
done
[[ "$(run_id_generate)" =~ ^[0-9]{8}T[0-9]{15}Z-[0-9]+$ ]] || fail 'generated format changed'

# Unset: a generated value. Explicitly empty or invalid: refused, nothing created.
logging_case() {  # logging_case EXPECTED_RC [RUN_ID value | unset]
  local expected="$1" rc=0 repo="$tmp/repo-$RANDOM"
  mkdir -p "$repo"
  if [[ "$2" == unset ]]; then
    env -u RUN_ID REPO_ROOT="$repo" bash -c 'source "$1/lib/logging.sh"; logging_init && printf "%s" "$RUN_ID" > "$REPO_ROOT/id"' _ "$ROOT" 2>/dev/null || rc=$?
  else
    env RUN_ID="$2" REPO_ROOT="$repo" bash -c 'source "$1/lib/logging.sh"; logging_init' _ "$ROOT" 2>/dev/null || rc=$?
  fi
  [[ "$rc" == "$expected" ]] || fail "logging_init with $(printf '%q' "$2"): rc=$rc, expected $expected"
  if [[ "$expected" != 0 ]]; then
    [[ -z "$(ls -A "$repo")" ]] || fail "logging_init created paths for $(printf '%q' "$2")"
  fi
  LAST_REPO="$repo"
}
for bad in '../x' '.' '..' 'a b' '' '/abs/path' "${long64}b"; do logging_case 1 "$bad"; done
[[ ! -e "$tmp/x" ]] || fail 'a path escaped the repository'
logging_case 0 unset
generated="$(cat "$LAST_REPO/id")"
run_id_is_valid "$generated" || fail 'generated RUN_ID refused'
[[ -d "$LAST_REPO/logs/$generated" ]] || fail 'generated RUN_ID did not create its log directory'
logging_case 0 fixture-ok
[[ -d "$LAST_REPO/logs/fixture-ok" ]] || fail 'valid RUN_ID did not create its log directory'

# engine_bootstrap stops at logging_init even when called in a conditional context.
mkdir -p "$tmp/engine"; ln -s "$ROOT/lib" "$tmp/engine/lib"
if env RUN_ID='../x' REPO_ROOT="$tmp/engine" bash -c 'source "$REPO_ROOT/lib/bootstrap.sh"; if engine_bootstrap; then exit 0; fi; exit 7' 2>/dev/null; then
  fail 'engine_bootstrap accepted an invalid RUN_ID'
fi
[[ ! -e "$tmp/engine/logs" && ! -e "$tmp/engine/state" ]] || fail 'engine_bootstrap created paths before refusing'

# The pre-APPLY staging directory is removed with rm -rf: engine_bootstrap (and thus the
# RUN_ID check) must come before the first path built from RUN_ID.
python3 - "$ROOT/prepare-preapply-backup.sh" <<'PY'
import sys
lines = open(sys.argv[1], encoding="utf-8").read().splitlines()
boot = next(i for i, l in enumerate(lines) if "engine_bootstrap" in l and not l.lstrip().startswith("#"))
uses = [i for i, l in enumerate(lines) if "$RUN_ID" in l]
rm = [i for i, l in enumerate(lines) if "rm -rf" in l]
assert uses and rm, "expected RUN_ID paths and rm -rf"
assert boot < min(uses) and boot < min(rm), (boot, uses, rm)
PY

# APPLY incidents share the rule: begin and close refuse invalid identifiers.
export XDG_STATE_HOME="$tmp/state-home"
STATE_ROOT="$tmp/state"; REPO_ROOT="$tmp/repo-incident"; mkdir -p "$STATE_ROOT" "$REPO_ROOT"
# shellcheck source=lib/evidence.sh
source "$ROOT/lib/evidence.sh"
# shellcheck source=lib/apply_incident.sh
source "$ROOT/lib/apply_incident.sh"
apply_gate_require_backup() { return 0; }
printf 'verdict=PASS\n' > "$STATE_ROOT/preapply-backup.ok"
for bad in '../x' '' '..' "${long64}b"; do
  RUN_ID="$bad"
  rc=0; apply_incident_begin 2>/dev/null || rc=$?
  [[ "$rc" == 50 ]] || fail "apply_incident_begin accepted $(printf '%q' "$bad") (rc=$rc)"
  [[ ! -e "$(apply_incident_active)" ]] || fail 'incident opened with an invalid RUN_ID'
done
RUN_ID=fixture-incident
apply_incident_begin
sed -i 's/^incident_run_id=.*/incident_run_id=..\/escape/' "$(apply_incident_active)"
rc=0; apply_incident_close operator-reviewed 2>/dev/null || rc=$?
[[ "$rc" == 50 ]] || fail 'apply_incident_close accepted a recorded RUN_ID that escapes the history'
[[ ! -e "$XDG_STATE_HOME/fedora-gnome-custom/apply-incidents/escape.marker" ]] || fail 'history written outside'

# The CI audit reader applies the same rule before reading reports/run-<RUN_ID>.json.
rc=0; RUN_ID='../../etc/x' python3 -B "$ROOT/scripts/ci/check-installer-audit.py" >/dev/null 2>&1 || rc=$?
[[ "$rc" == 2 ]] || fail "check-installer-audit.py accepted an invalid RUN_ID (rc=$rc)"

echo 'run id behavior: PASS'
