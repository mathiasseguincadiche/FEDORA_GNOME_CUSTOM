#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
REPO_ROOT="$ROOT"
source "$ROOT/lib/config.sh"
config_load
HOST_RELEASE=45; export HOST_RELEASE
fedora_load_profile_extensions
for prefix in DING SHOW_DESKTOP_PLUS RESOURCE_MONITOR TILING_ASSISTANT; do
  sha_key="${prefix}_SHA256"; url_key="${prefix}_SOURCE_URL"; uuid_key="${prefix}_UUID"
  [[ "${!sha_key}" =~ ^[0-9a-f]{64}$ && "${!url_key}" == https://* && -n "${!uuid_key}" ]]
done
cp -a "$ROOT/config" "$tmp/config"
printf 'DING_VERSION="999"\n' > "$tmp/config/local.conf"
rc=0
bash "$ROOT/scripts/config/validate-config.sh" "$tmp/config" >/dev/null 2>&1 || rc=$?
[[ "$rc" == 60 ]]
rm "$tmp/config/local.conf"
mkdir -p "$tmp/scripts/gnome" "$tmp/scripts/development" "$tmp/bin" "$tmp/data" "$tmp/profiles/fedora45"
cp "$ROOT/profiles/fedora45/gnome-extensions.lock" "$tmp/profiles/fedora45/"
cp "$ROOT/scripts/gnome/"*.sh "$ROOT/scripts/gnome/validate-extension-metadata.py" "$tmp/scripts/gnome/"
# Profile promotion has its own tests: here the reviewed profile is taken as valid.
printf '#!/usr/bin/env python3\n' > "$tmp/scripts/development/fedora-profile.py"
# Tiling Assistant has no source audit beyond its digest, which this test changes.
export FGC_TEST_ZIP="$tmp/fixture.zip" XDG_DATA_HOME="$tmp/data" FGC_TEST_UUID="$TILING_ASSISTANT_UUID"
python3 - <<'PY'
import json,os,zipfile
with zipfile.ZipFile(os.environ['FGC_TEST_ZIP'], 'w') as z:
    z.writestr('metadata.json', json.dumps({'uuid':os.environ['FGC_TEST_UUID'],'shell-version':['51']}))
    z.writestr('schemas/org.gnome.shell.extensions.tiling-assistant.gschema.xml','<schemalist/>')
PY
# Changing the lock must invalidate prior configuration-bound evidence.
REPO_ROOT="$tmp"
# Include all required identity roots, preserving the isolated extension lock.
cp -a "$ROOT/manifests" "$ROOT/virtualization" "$ROOT/installer" "$tmp/"
source "$ROOT/lib/evidence.sh"
old_hash="$(effective_config_sha256)"
fixture_sha="$(sha256sum "$FGC_TEST_ZIP" | cut -d' ' -f1)"
sed -i "s/^TILING_ASSISTANT_SHA256=.*/TILING_ASSISTANT_SHA256=\"$fixture_sha\"/" "$tmp/profiles/fedora45/gnome-extensions.lock"
[[ "$(effective_config_sha256)" != "$old_hash" ]]
cat > "$tmp/bin/curl" <<'SH'
#!/usr/bin/env bash
set -Eeuo pipefail
[[ -z "${FGC_TEST_CURL_TRACE:-}" ]] || touch "$FGC_TEST_CURL_TRACE"
cp "$FGC_TEST_ZIP" "${!#}"
SH
cat > "$tmp/bin/gnome-extensions" <<'SH'
#!/usr/bin/env bash
set -Eeuo pipefail
mkdir -p "$XDG_DATA_HOME/gnome-shell/extensions/$FGC_TEST_UUID"
unzip -q "${!#}" -d "$XDG_DATA_HOME/gnome-shell/extensions/$FGC_TEST_UUID"
SH
cat > "$tmp/bin/glib-compile-schemas" <<'SH'
#!/usr/bin/env bash
set -Eeuo pipefail
[[ -d "$1" ]]
SH
chmod +x "$tmp/bin/"*
export PATH="$tmp/bin:$PATH"
# The real common installer must use the lock's changed digest, not a copied pin.
bash "$tmp/scripts/gnome/install-tiling-assistant.sh"
marker="$tmp/data/gnome-shell/extensions/$TILING_ASSISTANT_UUID/.fedora-gnome-custom-source"
[[ -s "$marker" ]]
grep -Fxq "sha256=$fixture_sha" "$marker"
rm -rf "$tmp/data/gnome-shell"
# A cache is accepted only after the exact same pinned digest/metadata checks.
mkdir "$tmp/cache"
cp "$FGC_TEST_ZIP" "$tmp/cache/TILING_ASSISTANT.zip"
export FGC_TEST_CURL_TRACE="$tmp/curl-called"
FGC_EXTENSION_ARTIFACT_CACHE="$tmp/cache" bash "$tmp/scripts/gnome/install-tiling-assistant.sh"
[[ -s "$marker" && ! -e "$FGC_TEST_CURL_TRACE" ]]
grep -Fxq "sha256=$fixture_sha" "$marker"
rm -rf "$tmp/data/gnome-shell"
printf tampered > "$tmp/cache/TILING_ASSISTANT.zip"
if FGC_EXTENSION_ARTIFACT_CACHE="$tmp/cache" bash "$tmp/scripts/gnome/install-tiling-assistant.sh" >/dev/null 2>&1; then exit 1; fi
[[ ! -e "$marker" && ! -e "$FGC_TEST_CURL_TRACE" ]]
for cache in relative/path "$tmp/missing"; do
  if FGC_EXTENSION_ARTIFACT_CACHE="$cache" bash "$tmp/scripts/gnome/install-tiling-assistant.sh" >/dev/null 2>&1; then exit 1; fi
done
printf 'corrupted download' > "$FGC_TEST_ZIP"
if bash "$tmp/scripts/gnome/install-tiling-assistant.sh" >/dev/null 2>&1; then exit 1; fi
[[ ! -e "$marker" ]]
if bash "$tmp/scripts/gnome/install-tiling-assistant.sh" https://invalid.example/payload.zip >/dev/null 2>&1; then exit 1; fi
echo 'extension lock and installer behavior: PASS'
