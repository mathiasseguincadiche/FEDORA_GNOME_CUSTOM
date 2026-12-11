#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
REPO_ROOT="$tmp/repo"
mkdir -p "$REPO_ROOT"
cp -a "$ROOT/config" "$ROOT/manifests" "$ROOT/virtualization" "$ROOT/profiles" "$ROOT/installer" "$REPO_ROOT/"
source "$ROOT/lib/evidence.sh"
before="$(effective_config_sha256)"
printf 'HOST_RELEASE="45"\n' > "$REPO_ROOT/config/local.conf"
after="$(effective_config_sha256)"
[[ "$before" != "$after" ]]
mv "$REPO_ROOT/config/local.conf" "$tmp/local.conf"
ln -s "$tmp/local.conf" "$REPO_ROOT/config/local.conf"
if effective_config_sha256; then echo 'Symlink entered identity' >&2; exit 1; fi
if bash "$ROOT/scripts/config/validate-config.sh" "$REPO_ROOT/config"; then exit 1; fi
rm "$REPO_ROOT/config/local.conf"
ln -s "$tmp/missing" "$REPO_ROOT/config/local.conf"
if effective_config_sha256; then exit 1; fi
rm "$REPO_ROOT/config/local.conf"
mv "$REPO_ROOT/profiles" "$tmp/profiles"
if effective_config_sha256; then exit 1; fi
mv "$tmp/profiles" "$REPO_ROOT/profiles"
(
  sha256sum() { return 37; }
  if effective_config_sha256; then exit 1; fi
)
(
  find() { return 37; }
  if effective_config_sha256; then exit 1; fi
)
[[ "$(effective_config_sha256)" == "$before" ]]
# An ordinary ignored local.conf edit during a phase must block the next phase.
cp -a "$ROOT/lib" "$REPO_ROOT/"
cp "$ROOT/.gitignore" "$REPO_ROOT/"
mkdir -p "$REPO_ROOT/scripts"
cp -a "$ROOT/scripts/config" "$REPO_ROOT/scripts/"
cat > "$REPO_ROOT/fixture.sh" <<'MODULE'
fixture_guard_precheck() { :; }
fixture_guard_plan() { printf 'HOST_RELEASE="45"\n' > "$REPO_ROOT/config/local.conf"; }
fixture_guard_apply() { touch "$MODULE_LOG.unexpected-mutation"; }
fixture_guard_postcheck() { :; }
MODULE
git -C "$REPO_ROOT" init -q
git -C "$REPO_ROOT" add -A
git -C "$REPO_ROOT" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm fixture
export REPO_ROOT
export DRY_RUN=false RUNTIME_ENVIRONMENT=ci LOG_DIR="$tmp" MAIN_LOG="$tmp/main.log" MODULE_LOG="$tmp/modules.log"
FGC_APPLY_CONFIG_SHA256="$(effective_config_sha256)"
FGC_APPLY_COMMIT="$(git -C "$REPO_ROOT" rev-parse HEAD)"
export FGC_APPLY_CONFIG_SHA256 FGC_APPLY_COMMIT
rc=0
bash "$ROOT/scripts/engine/run-module.sh" "$REPO_ROOT/fixture.sh" fixture_guard "$tmp/status" fixture.guard TEST || rc=$?
[[ "$rc" == 50 && ! -e "$MODULE_LOG.unexpected-mutation" ]]
grep -Fq 'KO|apply|50|' "$tmp/status"
echo 'Effective configuration identity and APPLY phase guard: PASS'
