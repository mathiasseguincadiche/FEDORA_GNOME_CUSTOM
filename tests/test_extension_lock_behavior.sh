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
mkdir -p "$tmp/scripts/gnome" "$tmp/scripts/development" "$tmp/bin" "$tmp/data" "$tmp/profiles/fedora45" "$tmp/lib"
cp "$ROOT/profiles/fedora45/gnome-extensions.lock" "$tmp/profiles/fedora45/"
cp "$ROOT/scripts/gnome/"*.sh "$ROOT/scripts/gnome/"*.py "$tmp/scripts/gnome/"
cp "$ROOT/lib/gnome_extension_cache.sh" "$ROOT/lib/verified_rpm.sh" "$tmp/lib/"
# Profile promotion has its own tests: here the reviewed profile is taken as valid.
printf '#!/usr/bin/env python3\n' > "$tmp/scripts/development/fedora-profile.py"
# Tiling Assistant has no source audit beyond its digest, which this test changes.
export FGC_TEST_ZIP="$tmp/fixture.zip" XDG_DATA_HOME="$tmp/data" FGC_TEST_UUID="$TILING_ASSISTANT_UUID"
python3 - <<'PY'
import json,os,zipfile
schema = 'org.gnome.shell.extensions.tiling-assistant'
with zipfile.ZipFile(os.environ['FGC_TEST_ZIP'], 'w') as z:
    z.writestr('metadata.json', json.dumps({'uuid':os.environ['FGC_TEST_UUID'],'shell-version':['51'],
                                            'version':56,'settings-schema':schema}))
    z.writestr('schemas/%s.gschema.xml' % schema, '<schemalist><schema id="%s"/></schemalist>' % schema)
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
out=''; while (( $# )); do [[ "$1" == --output ]] && out="$2"; shift; done
cp "$FGC_TEST_ZIP" "$out"
SH
cat > "$tmp/bin/gnome-extensions" <<'SH'
#!/usr/bin/env bash
set -Eeuo pipefail
[[ -z "${FGC_TEST_GE_FAIL:-}" ]] || exit 1
rm -rf "$XDG_DATA_HOME/gnome-shell/extensions/$FGC_TEST_UUID"
mkdir -p "$XDG_DATA_HOME/gnome-shell/extensions/$FGC_TEST_UUID"
unzip -q "${!#}" -d "$XDG_DATA_HOME/gnome-shell/extensions/$FGC_TEST_UUID"
SH
# These scenarios run as a desktop user, also when the suite itself runs as root.
cat > "$tmp/bin/id" <<'SH'
#!/usr/bin/env bash
if [[ "$*" == -u ]]; then if [[ -n "${FGC_TEST_AS_ROOT:-}" ]]; then echo 0; else echo 1000; fi; exit 0; fi
exec /usr/bin/id "$@"
SH
# Deterministic stand-in for the compiler (the real one runs in the Fedora 45 test).
cat > "$tmp/bin/glib-compile-schemas" <<'SH'
#!/usr/bin/env bash
set -Eeuo pipefail
target="${!#}"
for arg in "$@"; do [[ "$arg" == --targetdir=* ]] && target="${arg#--targetdir=}"; done
[[ -d "${!#}" && -d "$target" ]]
cat "${!#}"/*.gschema.xml | sha256sum > "$target/gschemas.compiled"
SH
chmod +x "$tmp/bin/"*
export PATH="$tmp/bin:$PATH" FGC_TEST_CURL_TRACE="$tmp/curl-called"
installer="$tmp/scripts/gnome/install-tiling-assistant.sh"
pinned="$tmp/scripts/gnome/install-pinned-extension.sh"
marker="$tmp/data/gnome-shell/extensions/$TILING_ASSISTANT_UUID/.fedora-gnome-custom-source"
# Installation never downloads: without the cache it refuses, nothing installed.
if bash "$installer" >/dev/null 2>&1; then exit 1; fi
[[ ! -e "$marker" && ! -e "$FGC_TEST_CURL_TRACE" ]]
# The explicit fetch is the only download; the real common installer then uses the
# lock's changed digest, not a copied pin, from a private copy of the cache.
bash "$pinned" --fetch 2>/dev/null && exit 1   # the three other archives are not this fixture
[[ -e "$FGC_TEST_CURL_TRACE" ]]; rm -f "$FGC_TEST_CURL_TRACE"
bash "$pinned" --cache-check TILING_ASSISTANT 2>/dev/null
# Never as root: root would install into its own home, not the desktop user's.
if FGC_TEST_AS_ROOT=1 bash "$installer" > "$tmp/root.log" 2>&1; then exit 1; fi
grep -Fq 'not as root' "$tmp/root.log"
[[ ! -e "$marker" ]]
bash "$installer"
[[ -s "$marker" && ! -e "$FGC_TEST_CURL_TRACE" ]]
grep -Fxq "sha256=$fixture_sha" "$marker"
bash "$pinned" --verify-installed TILING_ASSISTANT >/dev/null
# A rerun changes nothing.
before="$(find "$tmp/data" -printf '%p %T@\n' | sort)"
bash "$installer" | grep -F 'already installed exactly' >/dev/null
[[ "$(find "$tmp/data" -printf '%p %T@\n' | sort)" == "$before" ]]
# A failed installation restores the previous extension instead of destroying it.
echo 'local change' >> "$tmp/data/gnome-shell/extensions/$TILING_ASSISTANT_UUID/metadata.json"
if FGC_TEST_GE_FAIL=1 bash "$installer" >/dev/null 2>&1; then exit 1; fi
grep -Fq 'local change' "$tmp/data/gnome-shell/extensions/$TILING_ASSISTANT_UUID/metadata.json"
if bash "$pinned" --verify-installed TILING_ASSISTANT >/dev/null 2>&1; then exit 1; fi
bash "$installer" >/dev/null
bash "$pinned" --verify-installed TILING_ASSISTANT >/dev/null
# A tampered cache entry is refused at consumption; nothing is downloaded.
rm -rf "$tmp/data/gnome-shell"
cached="$tmp/state/artifacts/gnome-extensions/$fixture_sha.zip"
printf tampered > "$cached"
if bash "$installer" > "$tmp/tampered.log" 2>&1; then exit 1; fi
grep -Fq 'failed verification at consumption; nothing was changed' "$tmp/tampered.log"
[[ ! -e "$marker" && ! -e "$FGC_TEST_CURL_TRACE" ]]
# The historical artifact directory is only an offline source for fetch, verified alike.
mkdir "$tmp/source"; cp "$FGC_TEST_ZIP" "$tmp/source/TILING_ASSISTANT.zip"
FGC_EXTENSION_ARTIFACT_CACHE="$tmp/source" bash "$pinned" --fetch 2>/dev/null && exit 1
[[ ! -e "$FGC_TEST_CURL_TRACE" ]]
cmp -s "$cached" "$FGC_TEST_ZIP"
for source in relative/path "$tmp/missing"; do
  if FGC_EXTENSION_ARTIFACT_CACHE="$source" bash "$pinned" --fetch >/dev/null 2>&1; then exit 1; fi
done
printf 'corrupted download' > "$tmp/source/TILING_ASSISTANT.zip"; rm -f "$cached"
FGC_EXTENSION_ARTIFACT_CACHE="$tmp/source" bash "$pinned" --fetch >/dev/null 2>&1 && exit 1
[[ ! -e "$cached" && -z "$(find "$tmp/state/artifacts/gnome-extensions" -name '.partial*')" ]]
if bash "$installer" https://invalid.example/payload.zip >/dev/null 2>&1; then exit 1; fi
echo 'extension lock and installer behavior: PASS'
