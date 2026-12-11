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
echo 'Effective configuration identity: PASS'
