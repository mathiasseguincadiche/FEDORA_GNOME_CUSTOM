#!/usr/bin/env bash
# GNOME extension archive cache and installer on a real Fedora 45 (lot 4B, ADR 0029):
# real gnome-extensions, glib-compile-schemas, Python zipfile verifier and file
# permissions, as a non-root desktop user. Synthetic archives stand in for the
# official ones (their digests are put in a fixture lock): this proves the
# refusals and the installation contract, not the authenticity of any upstream
# archive, which the fetch from the real lock covers (fedora-package-preflight).
# Requires: Fedora 45, gnome-shell (gnome-extensions), glib2, python3, runuser; root
# to create the throwaway test user.
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "gnome extension cache F45 behavior: FAIL: $*" >&2; exit 1; }
grep -Eq '^VERSION_ID="?45"?$' /etc/os-release || fail 'requires Fedora 45'
for cmd in gnome-extensions glib-compile-schemas python3 runuser useradd; do
  command -v "$cmd" >/dev/null || fail "missing $cmd"
done
(( EUID == 0 )) || fail 'requires root to create the throwaway test user'
user=fgcarchive
id "$user" >/dev/null 2>&1 || useradd --create-home "$user"
home="$(getent passwd "$user" | cut -d: -f6)"
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
chmod 0755 "$tmp"
repo="$tmp/repo"
mkdir -p "$repo/scripts/gnome" "$repo/scripts/development" "$repo/lib" "$repo/profiles/fedora45" "$tmp/src" "$tmp/bin"
cp "$ROOT/scripts/gnome/install-pinned-extension.sh" "$ROOT/scripts/gnome/verify-extension-archive.py" \
  "$ROOT/scripts/gnome/verify-ding-source.py" "$repo/scripts/gnome/"
cp "$ROOT/lib/gnome_extension_cache.sh" "$ROOT/lib/verified_rpm.sh" "$repo/lib/"
cp "$ROOT/profiles/fedora45/gnome-extensions.lock" "$repo/profiles/fedora45/"
# Profile promotion has its own tests; the fixture lock below is taken as reviewed.
printf '#!/usr/bin/env python3\n' > "$repo/scripts/development/fedora-profile.py"
# Any download attempt is recorded: installation and check must never download.
cat > "$tmp/bin/curl" <<SH
#!/usr/bin/env bash
echo "\$*" >> "$tmp/trace/curl.log"
exit 7
SH
chmod 0755 "$tmp/bin/curl"
lock="$repo/profiles/fedora45/gnome-extensions.lock"
# shellcheck source=profiles/fedora45/gnome-extensions.lock
source "$lock"
uuid="$TILING_ASSISTANT_UUID"
schema=org.gnome.shell.extensions.tiling-assistant
ext_dir="$home/.local/share/gnome-shell/extensions/$uuid"
cache="$repo/state/artifacts/gnome-extensions"

# make_zip NAME KIND: a synthetic archive; KIND selects the defect (good: none).
make_zip() {
  python3 -I -W ignore::UserWarning - "$tmp/src/$1.zip" "$2" "$uuid" "$schema" <<'PY'
import json, sys, zipfile
out, kind, uuid, schema = sys.argv[1:]
meta = {'uuid': uuid, 'shell-version': ['51'], 'version': 56, 'settings-schema': schema, 'name': 'fixture'}
if kind == 'wrong-uuid': meta['uuid'] = 'other@example.org'
if kind == 'wrong-version': meta['version'] = 55
if kind == 'wrong-shell': meta['shell-version'] = ['50']
if kind == 'wrong-schema': meta['settings-schema'] = 'org.example.other'
xml = '<schemalist><schema id="%s" path="/org/example/fixture/"><key name="k" type="b"><default>true</default></key></schema></schemalist>' % schema
if kind == 'bad-xml': xml = '<schemalist><schema id='
files = [('metadata.json', json.dumps(meta)), ('extension.js', 'export default class E {}\n'),
         ('schemas/%s.gschema.xml' % schema, xml)]
if kind == 'no-schema': files = files[:2]
with zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED) as z:
    for name, data in files:
        z.writestr(name, data)
    if kind == 'traversal': z.writestr('../evil.js', 'x')
    if kind == 'absolute': z.writestr('/tmp/evil.js', 'x')
    if kind == 'backslash': z.writestr('a\\..\\evil.js', 'x')
    if kind == 'duplicate': z.writestr('extension.js', 'substituted\n')
    if kind == 'symlink':
        info = zipfile.ZipInfo('link.js'); info.external_attr = (0o120777 << 16)
        z.writestr(info, '/etc/passwd')
    if kind == 'file-and-dir': z.writestr('extension.js/inner', 'x')
    if kind == 'big':
        info = zipfile.ZipInfo('big.bin'); info.compress_type = zipfile.ZIP_DEFLATED
        z.writestr(info, b'\0' * (33 * 1024 * 1024))
    if kind == 'many':
        for i in range(4100): z.writestr('many/%d' % i, '')
if kind == 'encrypted':
    # Set the "encrypted" general-purpose flag of extension.js in both headers
    # (zipfile does not write encrypted members).
    data = bytearray(open(out, 'rb').read())
    with zipfile.ZipFile(out) as z:
        info = z.getinfo('extension.js')
    data[info.header_offset + 6] |= 0x1
    cd = data.find(b'PK\x01\x02')
    while cd != -1:
        name_len = int.from_bytes(data[cd + 28:cd + 30], 'little')
        if bytes(data[cd + 46:cd + 46 + name_len]) == b'extension.js':
            data[cd + 8] |= 0x1
        cd = data.find(b'PK\x01\x02', cd + 4)
    open(out, 'wb').write(bytes(data))
if kind == 'crc':
    data = bytearray(open(out, 'rb').read())
    # Flip one compressed byte of extension.js (just after its local header).
    with zipfile.ZipFile(out) as z:
        info = z.getinfo('extension.js')
    data[info.header_offset + 30 + len(info.filename) + 2] ^= 0xFF
    open(out, 'wb').write(bytes(data))
PY
}
# set_lock_sha FILE: the fixture lock trusts exactly FILE (the trust anchor).
set_lock_sha() {
  local sha; sha="$(sha256sum "$1" | cut -d' ' -f1)"
  sed -i "s/^TILING_ASSISTANT_SHA256=.*/TILING_ASSISTANT_SHA256=\"$sha\"/" "$lock"
  printf '%s\n' "$sha"
}
as_user() { runuser -u "$user" -- env -i HOME="$home" PATH="$tmp/bin:/usr/bin:/bin" LANG=C.UTF-8 "$@"; }
pinned="$repo/scripts/gnome/install-pinned-extension.sh"
reset_cache() { python3 -I -c 'import shutil,sys; shutil.rmtree(sys.argv[1], ignore_errors=True)' "$repo/state"; }
fetch_from() {  # fetch_from DIR: offline source; the three other archives are absent there.
  as_user env FGC_EXTENSION_ARTIFACT_CACHE="$1" bash "$pinned" --fetch > "$tmp/fetch.log" 2>&1 || true
}
stored() { [[ -f "$cache/$1.zip" ]]; }
no_partial() { [[ -z "$(find "$cache" -name '.partial.*' 2>/dev/null)" ]]; }
chown -R "$user:$user" "$repo"
# The download trace must be writable by the user, or "never downloads" proves nothing.
install -d -o "$user" -g "$user" -m 0700 "$tmp/trace"
# A previous run of this test may have left its installation or recovery copies.
backups="$home/.local/share/fedora-gnome-custom/extension-backups"
python3 -I -c 'import shutil,sys; [shutil.rmtree(p, ignore_errors=True) for p in sys.argv[1:]]' "$ext_dir" "$backups"
no_backup() { [[ -z "$(find "$backups" -mindepth 1 -maxdepth 1 2>/dev/null)" ]]; }

# 1. Empty cache: check and installation refuse, name the fetch command, never download.
rc=0; as_user bash "$pinned" --cache-check TILING_ASSISTANT > "$tmp/out" 2>&1 || rc=$?
[[ "$rc" == 11 ]] || fail "empty cache accepted (rc=$rc)"
grep -Fq './control.sh artifacts fetch' "$tmp/out" || fail 'check does not name the fetch command'
rc=0; as_user bash "$pinned" TILING_ASSISTANT > "$tmp/out" 2>&1 || rc=$?
[[ "$rc" != 0 && ! -e "$ext_dir" ]] || fail 'installation without the cache'
[[ ! -e "$repo/state" ]] || fail 'check or installation wrote the cache'

# 2. Dangerous or wrong archives are refused at fetch even when their SHA-256 is the
#    lock's: nothing stored, no usable partial file.
for kind in traversal absolute backslash duplicate symlink file-and-dir big many encrypted crc \
    wrong-uuid wrong-version wrong-shell wrong-schema no-schema bad-xml; do
  make_zip "$kind" "$kind"
  mkdir -p "$tmp/src-$kind"; cp "$tmp/src/$kind.zip" "$tmp/src-$kind/TILING_ASSISTANT.zip"
  sha="$(set_lock_sha "$tmp/src/$kind.zip")"
  reset_cache; fetch_from "$tmp/src-$kind"
  ! stored "$sha" || fail "$kind archive stored in the cache"
  no_partial || fail "$kind left a partial file"
  grep -Fq 'TILING_ASSISTANT: the obtained archive is not the qualified one' "$tmp/fetch.log" || fail "$kind not refused by verification: $(cat "$tmp/fetch.log")"
done

# 3. A good archive whose digest is not the lock's is refused (the trust anchor).
make_zip good good
mkdir -p "$tmp/src-good"; cp "$tmp/src/good.zip" "$tmp/src-good/TILING_ASSISTANT.zip"
sha="$(set_lock_sha "$tmp/src/good.zip")"
sed -i "s/^TILING_ASSISTANT_SHA256=.*/TILING_ASSISTANT_SHA256=\"$(printf '0%.0s' {1..64})\"/" "$lock"
reset_cache; fetch_from "$tmp/src-good"
[[ -z "$(find "$cache" -name '*.zip' 2>/dev/null)" ]] || fail 'archive with another digest stored'
sha="$(set_lock_sha "$tmp/src/good.zip")"

# 4. Fetch stores the verified archive atomically, privately, for the user.
reset_cache; fetch_from "$tmp/src-good"
{ stored "$sha" && no_partial; } || fail "good archive not stored: $(cat "$tmp/fetch.log")"
[[ "$(stat -c '%a %U' "$cache")" == "700 $user" && "$(stat -c '%a %U' "$cache/$sha.zip")" == "600 $user" ]] || fail 'cache not private'
as_user bash "$pinned" --cache-check TILING_ASSISTANT 2>/dev/null || fail 'verified cache refused'
[[ ! -e "$tmp/trace/curl.log" ]] || fail 'the offline source fetch downloaded'

# 5. Cache that is not private, replaced by a link, or corrupted: refused before any
#    change. Restored each time from the verified source.
cp -p "$cache/$sha.zip" "$tmp/good.cached"
chmod 0644 "$cache/$sha.zip"
if as_user bash "$pinned" --cache-check TILING_ASSISTANT 2>/dev/null; then fail 'readable cache file accepted'; fi
chmod 0600 "$cache/$sha.zip"; chmod 0755 "$cache"
if as_user bash "$pinned" --cache-check TILING_ASSISTANT 2>/dev/null; then fail 'open cache directory accepted'; fi
chmod 0700 "$cache"
mv "$cache/$sha.zip" "$cache/real.zip"; ln -s real.zip "$cache/$sha.zip"; chown -h "$user:$user" "$cache/$sha.zip"
if as_user bash "$pinned" --cache-check TILING_ASSISTANT 2>/dev/null; then fail 'linked cache file accepted'; fi
if as_user bash "$pinned" TILING_ASSISTANT 2>/dev/null; then fail 'linked cache file installed'; fi
rm -f "$cache/$sha.zip"; mv "$cache/real.zip" "$cache/$sha.zip"
printf 'X' | dd of="$cache/$sha.zip" bs=1 seek=40 conv=notrunc status=none
if as_user bash "$pinned" --cache-check TILING_ASSISTANT 2>/dev/null; then fail 'corrupted cache accepted'; fi
if as_user bash "$pinned" TILING_ASSISTANT 2>/dev/null; then fail 'corrupted cache installed'; fi
[[ ! -e "$ext_dir" ]] || fail 'a refused archive left an installation'
cp -p "$tmp/good.cached" "$cache/$sha.zip"

# 6. Never as root.
rc=0; HOME=/root bash "$pinned" TILING_ASSISTANT > "$tmp/out" 2>&1 || rc=$?
{ [[ "$rc" == 2 ]] && grep -Fq 'not as root' "$tmp/out"; } || fail "installation as root accepted (rc=$rc)"
[[ ! -e "/root/.local/share/gnome-shell/extensions/$uuid" ]] || fail 'root installation happened'

# 7. Real installation with the real gnome-extensions, as the user; exact tree,
#    compiled schemas, marker; a rerun changes nothing.
as_user bash "$pinned" TILING_ASSISTANT > "$tmp/out" 2>&1 || fail "installation failed: $(cat "$tmp/out")"
grep -Fq "Installed reviewed extension: $uuid v56" "$tmp/out" || fail 'no installation message'
[[ "$(stat -c %U "$ext_dir")" == "$user" && -f "$ext_dir/schemas/gschemas.compiled" ]] || fail 'installed tree incomplete'
grep -Fxq "sha256=$sha" "$ext_dir/.fedora-gnome-custom-source" || fail 'marker'
as_user bash "$pinned" --verify-installed TILING_ASSISTANT >/dev/null || fail 'exact installation not proven'
before="$(find "$ext_dir" -printf '%p %T@\n' | sort)"
as_user bash "$pinned" TILING_ASSISTANT | grep -F 'already installed exactly' >/dev/null || fail 'rerun reinstalled'
[[ "$(find "$ext_dir" -printf '%p %T@\n' | sort)" == "$before" ]] || fail 'rerun changed the tree'

# 8. The marker alone is no proof: a changed or added file is detected, and a new
#    installation restores exactly the archive.
echo '// local change' >> "$ext_dir/extension.js"
if as_user bash "$pinned" --verify-installed TILING_ASSISTANT 2>/dev/null; then fail 'changed file accepted with an intact marker'; fi
as_user bash "$pinned" TILING_ASSISTANT >/dev/null 2>&1 || fail 'reinstallation failed'
as_user bash "$pinned" --verify-installed TILING_ASSISTANT >/dev/null || fail 'reinstallation not exact'
as_user touch "$ext_dir/extra.js"
if as_user bash "$pinned" --verify-installed TILING_ASSISTANT 2>/dev/null; then fail 'extra file accepted'; fi
as_user bash "$pinned" TILING_ASSISTANT >/dev/null 2>&1
[[ ! -e "$ext_dir/extra.js" ]] || fail 'reinstallation kept an extra file'
# Special files and unexpected directories are not part of an exact installation either.
as_user mkfifo "$ext_dir/pipe"
if as_user bash "$pinned" --verify-installed TILING_ASSISTANT 2>/dev/null; then fail 'FIFO accepted'; fi
as_user bash "$pinned" TILING_ASSISTANT >/dev/null 2>&1
[[ ! -e "$ext_dir/pipe" ]] || fail 'reinstallation kept a FIFO'
as_user mkdir "$ext_dir/stray"
if as_user bash "$pinned" --verify-installed TILING_ASSISTANT 2>/dev/null; then fail 'unexpected directory accepted'; fi
as_user bash "$pinned" TILING_ASSISTANT >/dev/null 2>&1
[[ ! -e "$ext_dir/stray" ]] || fail 'reinstallation kept an unexpected directory'
no_backup || fail 'a successful reinstallation left a recovery copy'

# 8b. Compiled GSettings schemas: checked against a strict compilation of the qualified
#     XML sources (read-only); absent or corrupted ones are rebuilt in place, without
#     reinstalling the extension; a valid one is left untouched.
compiled="$ext_dir/schemas/gschemas.compiled"
as_user bash "$pinned" --verify-installed TILING_ASSISTANT >/dev/null || fail 'valid compiled schemas refused'
source_times() { find "$ext_dir" -type f ! -path "$compiled" -printf '%p %T@ %i\n' | sort; }
for damage in absent corrupted; do
  if [[ "$damage" == absent ]]; then rm -f "$compiled"; else printf 'GVariant junk' > "$compiled"; chown "$user:$user" "$compiled"; fi
  before="$(source_times)"
  rc=0; as_user bash "$pinned" --verify-installed TILING_ASSISTANT > "$tmp/out" 2>&1 || rc=$?
  { [[ "$rc" == 1 ]] && grep -Fq 'compiled GSettings schemas are missing or differ' "$tmp/out"; } || fail "$damage compiled schemas accepted: $(cat "$tmp/out")"
  if [[ "$damage" == absent ]]; then [[ ! -e "$compiled" ]] || fail 'the check wrote the compiled schemas'; else grep -Fq 'GVariant junk' "$compiled" || fail 'the check rewrote the compiled schemas'; fi
  as_user bash "$pinned" TILING_ASSISTANT > "$tmp/out" 2>&1 || fail "$damage schemas not repaired: $(cat "$tmp/out")"
  grep -Fq "Repaired the compiled GSettings schemas of $uuid v56" "$tmp/out" || fail "$damage: no repair message"
  grep -Fq 'already installed exactly' "$tmp/out" || fail "$damage: the extension was reinstalled"
  [[ "$(source_times)" == "$before" ]] || fail "$damage: repair touched the extension files"
  as_user bash "$pinned" --verify-installed TILING_ASSISTANT >/dev/null || fail "$damage: repaired schemas not proven"
  GSETTINGS_SCHEMA_DIR="$ext_dir/schemas" gsettings list-keys "$schema" >/dev/null || fail "$damage: repaired schemas unreadable by GSettings"
done
before="$(find "$ext_dir" -printf '%p %T@\n' | sort)"
as_user bash "$pinned" TILING_ASSISTANT > "$tmp/out" 2>&1
if grep -Fq 'Repaired' "$tmp/out"; then fail 'valid compiled schemas rebuilt'; fi
[[ "$(find "$ext_dir" -printf '%p %T@\n' | sort)" == "$before" ]] || fail 'nominal rerun changed the tree'

# 9. Substitution after staging cannot reach the installation: the cache file is
#    replaced while gnome-extensions runs; the private verified copy is installed.
make_zip evil wrong-version
real_ge="$(command -v gnome-extensions)"
cat > "$tmp/bin/gnome-extensions" <<SH
#!/usr/bin/env bash
cp "$tmp/src/evil.zip" "$cache/$sha.zip"
exec "$real_ge" "\$@"
SH
chmod 0755 "$tmp/bin/gnome-extensions"; chmod 0644 "$tmp/src/evil.zip"
echo '// drift' >> "$ext_dir/extension.js"
as_user bash "$pinned" TILING_ASSISTANT >/dev/null 2>&1 || fail 'installation from the private copy failed'
grep -Fq "\"version\": 56" "$ext_dir/metadata.json" || fail 'substituted archive installed'
rm -f "$tmp/bin/gnome-extensions"
if as_user bash "$pinned" --cache-check TILING_ASSISTANT 2>/dev/null; then fail 'substituted cache accepted'; fi
cp -p "$tmp/good.cached" "$cache/$sha.zip"

# 10. A failed installation restores the previous extension, not a destroyed one.
echo '// previous local state' >> "$ext_dir/extension.js"
cat > "$tmp/bin/gnome-extensions" <<SH
#!/usr/bin/env bash
rm -rf -- "$ext_dir"; mkdir -p "$ext_dir"; echo broken > "$ext_dir/metadata.json"
exit 1
SH
chmod 0755 "$tmp/bin/gnome-extensions"
if as_user bash "$pinned" TILING_ASSISTANT > "$tmp/out" 2>&1; then fail 'failed installation reported success'; fi
grep -Fq 'previous extension was restored and verified' "$tmp/out" || fail "no restore: $(cat "$tmp/out")"
grep -Fq '// previous local state' "$ext_dir/extension.js" || fail 'previous extension not restored'
no_backup || fail 'a verified restoration left its recovery copy'
rm -f "$tmp/bin/gnome-extensions"

# 10b. The restoration itself fails: the recovery copy is kept and named, and no
#      success is claimed.
parent="$(dirname "$ext_dir")"
cat > "$tmp/bin/gnome-extensions" <<SH
#!/usr/bin/env bash
rm -rf -- "$ext_dir"; chmod 0555 "$parent"
exit 1
SH
chmod 0755 "$tmp/bin/gnome-extensions"
if as_user bash "$pinned" TILING_ASSISTANT > "$tmp/out" 2>&1; then fail 'failed installation reported success'; fi
chmod 0755 "$parent"
grep -Fq 'restoring the previous extension FAILED' "$tmp/out" || fail "restore failure not reported: $(cat "$tmp/out")"
if grep -Fq 'restored and verified' "$tmp/out"; then fail 'an unverified restoration was reported as successful'; fi
kept="$(find "$backups" -mindepth 1 -maxdepth 1)"
{ [[ -n "$kept" ]] && grep -Fq "kept in $kept/previous" "$tmp/out"; } || fail "recovery copy not kept or not named: $(cat "$tmp/out")"
grep -Fq '// previous local state' "$kept/previous/extension.js" || fail 'the recovery copy is not the previous extension'
rm -f "$tmp/bin/gnome-extensions"
as_user cp -a "$kept/previous" "$ext_dir"
as_user bash "$pinned" TILING_ASSISTANT > "$tmp/out" 2>&1 || fail "installation after a kept recovery copy failed: $(cat "$tmp/out")"
grep -Fq "an earlier recovery copy of $uuid remains in $kept" "$tmp/out" || fail 'the remaining recovery copy is not reported'
python3 -I -c 'import shutil,sys; shutil.rmtree(sys.argv[1])' "$kept"

# 10c. Interrupted during the replacement (SIGTERM while gnome-extensions runs): the
#      previous extension is restored and verified before the installer exits.
echo '// state before interruption' >> "$ext_dir/extension.js"
cat > "$tmp/bin/gnome-extensions" <<SH
#!/usr/bin/env bash
rm -rf -- "$ext_dir"; mkdir -p "$ext_dir"; echo partial > "$ext_dir/metadata.json"
kill -TERM "\$PPID"
exit 0
SH
chmod 0755 "$tmp/bin/gnome-extensions"
rc=0; as_user bash "$pinned" TILING_ASSISTANT > "$tmp/out" 2>&1 || rc=$?
[[ "$rc" == 130 ]] || fail "interruption not reported (rc=$rc): $(cat "$tmp/out")"
grep -Fq 'was interrupted; the previous extension was restored and verified' "$tmp/out" || fail "interrupted replacement not recovered: $(cat "$tmp/out")"
grep -Fq '// state before interruption' "$ext_dir/extension.js" || fail 'previous extension lost on interruption'
no_backup || fail 'a verified recovery after interruption left its copy'
rm -f "$tmp/bin/gnome-extensions"
as_user bash "$pinned" TILING_ASSISTANT >/dev/null 2>&1 || fail 'installation after recovery failed'
as_user bash "$pinned" --verify-installed TILING_ASSISTANT >/dev/null || fail 'installation after recovery not exact'

# 11. No step ever downloaded; the fetch from the lock URL is the only download path.
[[ ! -e "$tmp/trace/curl.log" ]] || fail "a check or an installation downloaded: $(cat "$tmp/trace/curl.log")"
reset_cache
as_user bash "$pinned" --fetch > "$tmp/fetch.log" 2>&1 || true
grep -Fq -- "$TILING_ASSISTANT_SOURCE_URL" "$tmp/trace/curl.log" || fail "fetch did not use the exact lock URL: $(cat "$tmp/fetch.log")"
grep -Fq -- "--proto =https" "$tmp/trace/curl.log" || fail 'fetch is not strict HTTPS'
no_partial || fail 'a failed download left a partial file'
echo 'gnome extension cache F45 behavior: PASS (dangerous archives, trust anchor, private cache, user-only real install, exact proof, compiled schemas, substitution, verified restore, kept recovery copy, interruption, no hidden download)'
