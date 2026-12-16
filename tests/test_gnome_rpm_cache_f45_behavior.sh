#!/usr/bin/env bash
# Real Fedora 45 rpm 6.1 and dnf5 against lib/gnome_rpm_cache.sh and
# scripts/gnome/install-fedora45-rpm-extensions.sh (--fetch, --cache-check, installation).
# The fedora and updates repositories are redirected (repos.override.d) to local fixture
# repositories; the signed fallback is served over local HTTPS. Fixture keys and packages
# are generated here: this proves the refusals and the exact installation, not the
# authenticity of the official Fedora builds (see the real run in the lot 4 pull request).
# Run as root in a disposable Fedora 45 container.
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "GNOME RPM cache F45 behavior: FAIL: $*" >&2; exit 1; }
(( EUID == 0 )) || fail 'must run as root in a disposable Fedora 45 container'
[[ "$(rpm -E '%fedora')" == 45 ]] || fail 'Fedora 45 is required'
for tool in rpmbuild rpmsign gpg createrepo_c python3 openssl curl dnf5 update-ca-trust; do
  command -v "$tool" >/dev/null || fail "missing test prerequisite: $tool"
done

DASH=gnome-shell-extension-dash-to-dock IND=gnome-shell-extension-appindicator
DASH_UUID=dash-to-dock@micxgx.gmail.com IND_UUID=appindicatorsupport@rgcjonas.gmail.com
KEYFILE=/etc/pki/rpm-gpg/RPM-GPG-KEY-fgc-test-fedora45
OVERRIDE=/etc/dnf/repos.override.d/99-fgc-gnome-rpm-cache-test.repo
tmp="$(mktemp -d)"
server_pid=''
fixture_fpr=()
cleanup() {
  local pkg fpr
  [[ -z "$server_pid" ]] || kill "$server_pid" 2>/dev/null || true
  for pkg in "$DASH" "$IND" fx-ext-common fx-indicator-lib fx-stray; do
    if rpm -q "$pkg" >/dev/null 2>&1; then rpm -e --nodeps "$pkg" >/dev/null 2>&1 || true; fi
  done
  for fpr in "${fixture_fpr[@]}"; do rpmkeys --delete "${fpr,,}" >/dev/null 2>&1 || true; done
  rm -f "$KEYFILE" "$OVERRIDE" /etc/pki/ca-trust/source/anchors/gnome-rpm-cache-test-ca.pem
  update-ca-trust extract >/dev/null 2>&1 || true
  rm -rf -- "$tmp"
}
trap cleanup EXIT
for pkg in "$DASH" "$IND" fx-ext-common fx-indicator-lib; do
  rpm -q "$pkg" >/dev/null 2>&1 && fail "$pkg must not be installed before the test"
done
system_keys() { LC_ALL=C rpmkeys --list 2>/dev/null | LC_ALL=C sort; }
inventory() { LC_ALL=C rpm -qa --qf '%{NEVRA} %{SHA256HEADER}\n' | LC_ALL=C sort; }

# --- Keys: the fixture "Fedora 45" key (pinned) and an unauthorized one.
export GNUPGHOME="$tmp/gnupg"; mkdir -m 0700 "$GNUPGHOME"
gen_key() {
  gpg --batch --quiet --passphrase '' --quick-gen-key "$1 <$1@fixture.invalid>" rsa3072 sign never 2>/dev/null
  gpg --batch --with-colons --list-keys "$1@fixture.invalid" 2>/dev/null | awk -F: '$1=="fpr" && !done { print $10; done=1 }'
}
FEDORA="$(gen_key fedora45)"; ROGUE="$(gen_key rogue)"
fixture_fpr+=("$FEDORA" "$ROGUE")
ROGUE_ID="${ROGUE: -16}"; ROGUE_ID="${ROGUE_ID,,}"
gpg --batch --armor --export "$FEDORA" > "$KEYFILE"
gpg --batch --armor --export "$ROGUE" > "$tmp/rogue.asc"
rpmkeys --import "$KEYFILE"   # like fedora-gpg-keys on a real Fedora 45

# --- Fixture packages.
mkdir -p "$tmp/out" "$tmp/srv/fedora" "$tmp/srv/updates" "$tmp/srv/fallback"
build() {  # build NAME VERSION RELEASE SIGNER|- UUID|- SHELL [SPEC-LINES...] -> $tmp/out/<signer>/...
  local name="$1" version="$2" release="$3" signer="$4" uuid="$5" shell="$6" top dir
  shift 6
  top="$tmp/rb-$name-$version-$release-$signer-$shell"; dir="$tmp/out/$signer-$shell"
  mkdir -p "$top/SPECS" "$dir"
  {
    printf 'Name: %s\nVersion: %s\nRelease: %s\nSummary: f\nLicense: MIT\nBuildArch: noarch\n' "$name" "$version" "$release"
    printf '%s\n' "$@"
    printf '%%description\nf\n%%install\n'
    if [[ "$uuid" == - ]]; then
      printf 'mkdir -p %%{buildroot}/usr/share/fx-ext\necho %s > %%{buildroot}/usr/share/fx-ext/%s.txt\n%%files\n/usr/share/fx-ext/%s.txt\n' "$version" "$name" "$name"
    else
      printf 'mkdir -p %%{buildroot}/usr/share/gnome-shell/extensions/%s\n' "$uuid"
      printf "echo '{\"uuid\": \"%s\", \"shell-version\": [\"%s\"]}' > %%{buildroot}/usr/share/gnome-shell/extensions/%s/metadata.json\n" "$uuid" "$shell" "$uuid"
      printf '%%files\n/usr/share/gnome-shell/extensions/%s\n' "$uuid"
    fi
  } > "$top/SPECS/$name.spec"
  rpmbuild --quiet -bb --define "_topdir $top" "$top/SPECS/$name.spec" >/dev/null 2>&1 || fail "rpmbuild $name"
  cp "$top/RPMS/noarch/$name-$version-$release.noarch.rpm" "$dir/"
  [[ "$signer" == - ]] || rpmsign --define "_gpg_name $signer" --addsign "$dir/$name-$version-$release.noarch.rpm" >/dev/null 2>&1 || fail "rpmsign $name"
}
F="$tmp/out/$FEDORA-51" R="$tmp/out/$ROGUE-51"
build "$DASH" 110 1.fc45 "$FEDORA" "$DASH_UUID" 51 'Requires: fx-ext-common'
build "$DASH" 110 2.fc45 "$FEDORA" "$DASH_UUID" 51 'Requires: fx-ext-common'    # newer, never qualified
build "$DASH" 110 1.fc45 "$ROGUE" "$DASH_UUID" 51 'Requires: fx-ext-common'     # same NEVRA, unauthorized key
build "$IND" 66 1.fc45 "$FEDORA" "$IND_UUID" 51 'Requires: fx-indicator-lib >= 1.0'
build "$IND" 66 1.fc45 "$FEDORA" "$IND_UUID" 50 'Requires: fx-indicator-lib >= 1.0'  # GNOME 50 only
build fx-ext-common 1.0 1.fc45 "$FEDORA" - 51
build fx-ext-common 1.0 1.fc45 "$ROGUE" - 51
build fx-indicator-lib 1.0 1.fc45 "$FEDORA" - 51
build fx-indicator-lib 0.9 1.fc45 - - 51
build fx-stray 1.0 1.fc45 - - 51
DASH_RPM="$F/$DASH-110-1.fc45.noarch.rpm" IND_RPM="$F/$IND-66-1.fc45.noarch.rpm"

publish_repos() {  # publish_repos FEDORA_FILES... -- UPDATES_FILES...
  rm -f "$tmp/srv/fedora/"*.rpm "$tmp/srv/updates/"*.rpm
  local dest="$tmp/srv/fedora" f
  for f in "$@"; do
    if [[ "$f" == -- ]]; then dest="$tmp/srv/updates"; continue; fi
    cp "$f" "$dest/"
  done
  createrepo_c --quiet "$tmp/srv/fedora" >/dev/null
  createrepo_c --quiet "$tmp/srv/updates" >/dev/null
}
standard_repos() {  # the qualified builds, their dependencies and a newer unqualified build
  publish_repos "$F/fx-ext-common-1.0-1.fc45.noarch.rpm" "$F/fx-indicator-lib-1.0-1.fc45.noarch.rpm" -- \
    "$DASH_RPM" "$IND_RPM" "$F/$DASH-110-2.fc45.noarch.rpm"
}
standard_repos
printf '[fedora]\nenabled=1\nmetalink=\nmirrorlist=\nbaseurl=file://%s/srv/fedora\nmetadata_expire=0\n' "$tmp" > "$OVERRIDE"
printf '[updates]\nenabled=1\nmetalink=\nmirrorlist=\nbaseurl=file://%s/srv/updates\nmetadata_expire=0\n' "$tmp" >> "$OVERRIDE"

# --- Local HTTPS server for the signed fallback.
cat > "$tmp/server.py" <<'PY'
import functools, http.server, ssl, sys
root, cert, key, port_file = sys.argv[1:5]
class Quiet(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *args):
        pass
httpd = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Quiet, directory=root))
ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); ctx.load_cert_chain(cert, key)
httpd.socket = ctx.wrap_socket(httpd.socket, server_side=True)
open(port_file, "w").write(str(httpd.server_port))
httpd.serve_forever()
PY
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj '/CN=gnome-rpm-cache-test-ca' \
  -addext 'subjectAltName=DNS:localhost' -keyout "$tmp/tls.key" -out "$tmp/tls.pem" >/dev/null 2>&1
cp "$tmp/tls.pem" /etc/pki/ca-trust/source/anchors/gnome-rpm-cache-test-ca.pem
update-ca-trust extract
python3 -I "$tmp/server.py" "$tmp/srv" "$tmp/tls.pem" "$tmp/tls.key" "$tmp/port" &
server_pid=$!
for _ in $(seq 50); do [[ -s "$tmp/port" ]] && break; sleep 0.1; done
[[ -s "$tmp/port" ]] || fail 'HTTPS test server did not start'
BASE="https://localhost:$(cat "$tmp/port")/fallback"
export NO_PROXY=localhost no_proxy=localhost

# --- Private copy of the repository with a fixture lock.
fx="$tmp/root"
mkdir -p "$fx/scripts" "$fx/profiles/fedora45" "$fx/state"
cp -r "$ROOT/lib" "$fx/"; cp -r "$ROOT/scripts/gnome" "$fx/scripts/"
printf '{"signing_fingerprint": "%s"}\n' "$FEDORA" > "$fx/profiles/fedora45/profile.json"
CACHE="$fx/state/artifacts/gnome-rpms"
write_lock() {  # write_lock DASH_FILE IND_FILE [DASH_NEVRA_RELEASE]
  python3 -I - "$fx/profiles/fedora45/gnome-rpms.json" "$KEYFILE" "$FEDORA" "$BASE" "$1" "$2" "${3:-1.fc45}" <<'PY'
import hashlib, json, subprocess, sys
out, keyfile, fpr, base, dash, ind, dash_release = sys.argv[1:8]
def entry(path, name, version, release, uuid):
    header, payload = subprocess.check_output(["rpm", "-qp", "--nosignature", "--qf", "%{SHA256HEADER} %{PAYLOADSHA256}", path], text=True).split()
    nevra = f"{name}-{version}-{release}.noarch"
    return {"version_release": f"{version}-{release}", "uuid": uuid, "epoch": 0, "arch": "noarch", "nevra": nevra,
            "rpm_sha256": hashlib.sha256(open(path, "rb").read()).hexdigest(), "header_sha256": header,
            "payload_sha256": payload, "signing_fingerprint": fpr, "fallback_url": f"{base}/{nevra}.rpm"}
json.dump({"schema": 2, "signing_key_file": keyfile, "packages": {
    "gnome-shell-extension-dash-to-dock": entry(dash, "gnome-shell-extension-dash-to-dock", "110", dash_release, "dash-to-dock@micxgx.gmail.com"),
    "gnome-shell-extension-appindicator": entry(ind, "gnome-shell-extension-appindicator", "66", "1.fc45", "appindicatorsupport@rgcjonas.gmail.com")}},
    open(out, "w"), indent=2)
PY
}
write_lock "$DASH_RPM" "$IND_RPM"
INSTALLER="$fx/scripts/gnome/install-fedora45-rpm-extensions.sh"
DASH_SHA="$(sha256sum "$DASH_RPM" | awk '{print $1}')" IND_SHA="$(sha256sum "$IND_RPM" | awk '{print $1}')"

run() {  # run EXPECTED_RC COMMAND...: output in $tmp/log
  local want="$1" rc=0; shift
  "$@" > "$tmp/log" 2>&1 || rc=$?
  [[ "$rc" == "$want" ]] || { cat "$tmp/log" >&2; fail "expected rc=$want, got $rc: $*"; }
}
expect_log() { grep -Fq -- "$1" "$tmp/log" || { cat "$tmp/log" >&2; fail "missing message: $1"; }; }
install_cached() { (source "$fx/lib/gnome_rpm_cache.sh"; grc_install "$fx"); }
nothing_changed() {  # nothing_changed WHAT INVENTORY KEYS
  [[ "$(inventory)" == "$2" ]] || fail "$1: the RPM inventory changed"
  [[ "$(system_keys)" == "$3" ]] || fail "$1: the system keyring changed"
}
clear_cache() { rm -f "$CACHE"/*.rpm; }
# A PATH shim that records and refuses any network or package tool call.
mkdir -p "$tmp/offline"
for tool in dnf5 dnf curl; do
  printf '#!/usr/bin/env bash\necho "%s $*" >> %q\nexit 99\n' "$tool" "$tmp/offline.log" > "$tmp/offline/$tool"
  chmod +x "$tmp/offline/$tool"
done

echo '== 1. qualified builds available in fedora/updates; E. the newer 110-2 is never selected'
run 0 bash "$INSTALLER" --fetch
expect_log "$DASH-110-1.fc45.noarch: downloaded from fedora/updates and verified"
expect_log "$IND-66-1.fc45.noarch: downloaded from fedora/updates and verified"
[[ "$(stat -c '%a' "$CACHE")" == 700 && "$(stat -c '%a' "$CACHE/$DASH_SHA.rpm")" == 600 ]] || fail 'cache permissions'
cmp -s "$CACHE/$DASH_SHA.rpm" "$DASH_RPM" || fail 'cached Dash to Dock is not the qualified build'
cmp -s "$CACHE/$IND_SHA.rpm" "$IND_RPM" || fail 'cached AppIndicator is not the qualified build'
[[ "$(find "$CACHE" -mindepth 1 | wc -l)" == 2 ]] || fail 'unexpected files in the cache (partial file left?)'
echo '  ok: exact NEVRA downloaded, verified, stored atomically (0700/0600); 110-2 ignored'

echo '== 2 and 14. cached builds: the check is read-only and offline'
inv0="$(inventory)" keys0="$(system_keys)" cache0="$(sha256sum "$CACHE"/*)"
: > "$tmp/offline.log"
PATH="$tmp/offline:$PATH" run 0 bash "$INSTALLER" --cache-check
expect_log 'cached copy verified (SHA-256, identity, Fedora 45 signature)'
[[ ! -s "$tmp/offline.log" ]] || fail "the check called a network or package tool: $(cat "$tmp/offline.log")"
nothing_changed 'cache check' "$inv0" "$keys0"
[[ "$(sha256sum "$CACHE"/*)" == "$cache0" ]] || fail 'the check changed the cache'
PATH="$tmp/offline:$PATH" run 0 bash "$INSTALLER" --fetch
expect_log 'already cached and verified'
[[ ! -s "$tmp/offline.log" ]] || fail 'fetch downloaded although the cache is valid'
echo '  ok: no dnf5/curl call, inventory, keyring and cache unchanged; fetch keeps a valid cache'
chmod 0755 "$CACHE"
run 11 bash "$INSTALLER" --cache-check
expect_log 'must be a real directory with mode 0700'
chmod 0700 "$CACHE"
echo '  ok: a cache directory readable by others is refused'

echo '== 3. removed from the mirrors after qualification: the cache still serves'
publish_repos "$F/fx-ext-common-1.0-1.fc45.noarch.rpm" "$F/fx-indicator-lib-1.0-1.fc45.noarch.rpm" -- "$F/$DASH-110-2.fc45.noarch.rpm"
run 0 bash "$INSTALLER" --cache-check
echo '  ok: dry-run proof holds once Fedora replaced the build'

echo '== 5. no cache and the build is gone everywhere'
clear_cache
run 10 bash "$INSTALLER" --fetch
expect_log 'trying the signed fallback'
expect_log "REFUSED: $DASH-110-1.fc45.noarch could not be obtained and verified from any approved source"
run 11 bash "$INSTALLER" --cache-check
expect_log 'run ./control.sh artifacts fetch'
inv0="$(inventory)" keys0="$(system_keys)"
run 12 install_cached
expect_log 'is not in the local cache: run ./control.sh artifacts fetch; nothing was changed'
nothing_changed 'install without cache' "$inv0" "$keys0"
echo '  ok: fetch, check and installation refuse; nothing installed'

echo '== signed HTTPS fallback (the build is gone from the mirrors)'
cp "$DASH_RPM" "$IND_RPM" "$tmp/srv/fallback/"
run 0 bash "$INSTALLER" --fetch
expect_log "$DASH-110-1.fc45.noarch: downloaded from the fallback and verified"
run 0 bash "$INSTALLER" --cache-check
echo '  ok: the fallback restores the exact verified files'

echo '== APPLY gate: the real check before the confirmation, then again after it'
gate_check() { (REPO_ROOT="$fx" ENABLE_GNOME_EXTENSIONS=true; is_true() { [[ "$1" == true ]]; }
  source "$fx/lib/apply_gate.sh"; apply_gate_require_extension_rpms); }
run 0 gate_check
cp -p "$CACHE/$IND_SHA.rpm" "$tmp/ind.keep"
rm -f "$CACHE/$IND_SHA.rpm"            # vanished while the confirmation waited
run 11 gate_check
cp -p "$tmp/ind.keep" "$CACHE/$IND_SHA.rpm"
run 0 gate_check
echo '  ok: a cached RPM removed after the first check fails the second (install.sh order: test_dryrun_lifecycle_behavior.sh)'

echo '== 6. corrupt cached file'
printf 'x' >> "$CACHE/$DASH_SHA.rpm"
run 11 gate_check                      # altered while the confirmation waited
run 11 bash "$INSTALLER" --cache-check
expect_log 'file SHA-256'
run 12 install_cached
expect_log 'failed verification at consumption; nothing was changed'
nothing_changed 'corrupt cache' "$inv0" "$keys0"
run 0 bash "$INSTALLER" --fetch
expect_log 'the cached copy is invalid and is replaced'
cmp -s "$CACHE/$DASH_SHA.rpm" "$DASH_RPM" || fail 'corrupt copy not replaced'
echo '  ok: refused by the check and the installation, replaced by fetch'

echo '== 7. build signed by an unauthorized key (even trusted system-wide)'
rpmkeys --import "$tmp/rogue.asc"
inv0="$(inventory)" keys0="$(system_keys)"
write_lock "$R/$DASH-110-1.fc45.noarch.rpm" "$IND_RPM"   # even with its own SHA-256 pinned
cp "$R/$DASH-110-1.fc45.noarch.rpm" "$CACHE/$(sha256sum "$R/$DASH-110-1.fc45.noarch.rpm" | awk '{print $1}').rpm"
run 11 bash "$INSTALLER" --cache-check
expect_log "key ID $ROGUE_ID: NOKEY"
run 12 install_cached
nothing_changed 'unauthorized signer' "$inv0" "$keys0"
write_lock "$DASH_RPM" "$IND_RPM"
rm -f "$CACHE/$(sha256sum "$R/$DASH-110-1.fc45.noarch.rpm" | awk '{print $1}').rpm"
# The mirrors serve the substituted build under the qualified NEVRA, no fallback.
publish_repos "$F/fx-ext-common-1.0-1.fc45.noarch.rpm" "$F/fx-indicator-lib-1.0-1.fc45.noarch.rpm" -- \
  "$R/$DASH-110-1.fc45.noarch.rpm" "$IND_RPM"
rm -f "$CACHE/$DASH_SHA.rpm" "$tmp/srv/fallback/"*.rpm
run 10 bash "$INSTALLER" --fetch
[[ ! -e "$CACHE/$DASH_SHA.rpm" ]] || fail 'a substituted build was stored in the cache'
cp "$DASH_RPM" "$CACHE/$DASH_SHA.rpm"
standard_repos
echo '  ok: refused by the isolated keyring, whatever the system keyring trusts; never stored by fetch'

echo '== 8. wrong version/release: a pinned SHA-256 cannot stand for another identity'
write_lock "$F/$DASH-110-2.fc45.noarch.rpm" "$IND_RPM"
python3 -I - "$fx/profiles/fedora45/gnome-rpms.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1])); row = data["packages"]["gnome-shell-extension-dash-to-dock"]
row["version_release"] = "110-1.fc45"; row["nevra"] = "gnome-shell-extension-dash-to-dock-110-1.fc45.noarch"
row["fallback_url"] = row["fallback_url"].replace("110-2", "110-1")
json.dump(data, open(sys.argv[1], "w"))
PY
cp "$F/$DASH-110-2.fc45.noarch.rpm" "$CACHE/$(sha256sum "$F/$DASH-110-2.fc45.noarch.rpm" | awk '{print $1}').rpm"
run 11 bash "$INSTALLER" --cache-check
expect_log 'file holds gnome-shell-extension-dash-to-dock epoch=0 110-2.fc45.noarch'
rm -f "$CACHE/$(sha256sum "$F/$DASH-110-2.fc45.noarch.rpm" | awk '{print $1}').rpm"
write_lock "$DASH_RPM" "$IND_RPM"
# The file and the identity match, the pinned header digest does not.
python3 -I -c "import json,sys; d=json.load(open(sys.argv[1])); d['packages']['$DASH']['header_sha256']=sys.argv[2]; json.dump(d, open(sys.argv[1],'w'))" \
  "$fx/profiles/fedora45/gnome-rpms.json" "$(rpm -qp --nosignature --qf '%{SHA256HEADER}' "$F/$DASH-110-2.fc45.noarch.rpm")"
run 11 bash "$INSTALLER" --cache-check
expect_log 'SHA256HEADER/PAYLOADSHA256 differ from the lock'
write_lock "$DASH_RPM" "$IND_RPM"
echo '  ok: identity and header digest mismatches refused'

echo '== lock validation (helper)'
lock_mutation() {  # lock_mutation PYTHON-EXPR: the helper must refuse the mutated lock
  cp "$fx/profiles/fedora45/gnome-rpms.json" "$tmp/lock.bak"
  python3 -I -c "import json,sys; d=json.load(open(sys.argv[1])); r=d['packages']['$DASH']; $1; json.dump(d, open(sys.argv[1],'w'))" "$fx/profiles/fedora45/gnome-rpms.json"
  if python3 "$fx/scripts/gnome/fedora45-rpm-extensions.py" --manifest >/dev/null 2>&1; then fail "lock mutation accepted: $1"; fi
  cp "$tmp/lock.bak" "$fx/profiles/fedora45/gnome-rpms.json"
}
lock_mutation "r['nevra']='$DASH-110-2.fc45.noarch'"
lock_mutation "r['signing_fingerprint']='$ROGUE'"
lock_mutation "r['fallback_url']=r['fallback_url'].replace('https://','http://')"
lock_mutation "r['fallback_url']=r['fallback_url'].replace('110-1','110-2')"
lock_mutation "r['rpm_sha256']='0'*63"
lock_mutation "r['uuid']='bad uuid'"
lock_mutation "r['epoch']='0'"
lock_mutation "d['schema']=1"
lock_mutation "d['packages']['gnome-shell-extension-blur-my-shell']=r"
lock_mutation "d['signing_key_file']='/tmp/key.asc'"
echo '  ok: identity, key, fallback, digests, UUID, schema, roles and key path are validated'

echo '== 9. substitution after validation'
run 0 bash "$INSTALLER" --cache-check
cp "$R/$DASH-110-1.fc45.noarch.rpm" "$CACHE/$DASH_SHA.rpm"   # swapped after the dry-run
run 12 install_cached
expect_log 'failed verification at consumption'
nothing_changed 'cache swap' "$inv0" "$keys0"
cp "$DASH_RPM" "$CACHE/$DASH_SHA.rpm"
# A stored dependency replaced after DNF5 resolved the transaction.
mkdir -p "$tmp/shim-swap"
cat > "$tmp/shim-swap/dnf5" <<'SH'
#!/usr/bin/env bash
rc=0; "$T_REAL_DNF5" "$@" || rc=$?
prev=''
for arg in "$@"; do
  [[ "$prev" == --store ]] && cp "$T_SWAP" "$arg/packages/fx-ext-common-1.0-1.fc45.noarch.rpm"
  prev="$arg"
done
exit "$rc"
SH
T_REAL_DNF5="$(command -v dnf5)" T_SWAP="$R/fx-ext-common-1.0-1.fc45.noarch.rpm"
export T_REAL_DNF5 T_SWAP
chmod +x "$tmp/shim-swap/dnf5"
standard_repos
PATH="$tmp/shim-swap:$PATH" run 11 install_cached
expect_log "key ID $ROGUE_ID: NOKEY"
nothing_changed 'stored dependency swap' "$inv0" "$keys0"
echo '  ok: a swapped cache file or stored dependency is refused before any change'

echo '== 10. partial cache'
rm -f "$CACHE/$DASH_SHA.rpm"
run 11 bash "$INSTALLER" --cache-check
expect_log "REFUSED: $DASH-110-1.fc45.noarch is not in the local cache"
run 12 install_cached
nothing_changed 'partial cache' "$inv0" "$keys0"
rpm -q "$IND" >/dev/null 2>&1 && fail 'the cached half was installed alone'
cp "$DASH_RPM" "$CACHE/$DASH_SHA.rpm"
echo '  ok: nothing is installed from a partial cache'

echo '== 11. missing dependency and unexpected transactions'
publish_repos "$F/fx-indicator-lib-1.0-1.fc45.noarch.rpm" --
run 12 install_cached
expect_log 'DNF5 could not resolve the installation'
nothing_changed 'missing dependency' "$inv0" "$keys0"
publish_repos "$R/fx-ext-common-1.0-1.fc45.noarch.rpm" "$F/fx-indicator-lib-1.0-1.fc45.noarch.rpm" --
run 11 install_cached
expect_log "key ID $ROGUE_ID: NOKEY"
nothing_changed 'dependency signed by another trusted key' "$inv0" "$keys0"
standard_repos
rpm -i --nosignature "$tmp/out/--51/fx-indicator-lib-0.9-1.fc45.noarch.rpm"
inv1="$(inventory)"
run 12 install_cached
expect_log 'is not a fresh installation'
nothing_changed 'dependency upgrade' "$inv1" "$keys0"
rpm -e fx-indicator-lib
echo '  ok: unresolvable, foreign-signed and upgrading transactions are refused'

echo '== divergence: a package outside the validated transaction appears during the replay'
mkdir -p "$tmp/shim-stray"
cat > "$tmp/shim-stray/dnf5" <<'SH'
#!/usr/bin/env bash
rc=0; "$T_REAL_DNF5" "$@" || rc=$?
[[ " $* " == *" replay "* ]] && rpm -i --nosignature "$T_STRAY"
exit "$rc"
SH
chmod +x "$tmp/shim-stray/dnf5"
export T_STRAY="$tmp/out/--51/fx-stray-1.0-1.fc45.noarch.rpm"
PATH="$tmp/shim-stray:$PATH" run 14 install_cached
expect_log 'installed headers differ from the verified artifacts'
rpm -e "$DASH" "$IND" fx-ext-common fx-indicator-lib fx-stray
[[ "$(inventory)" == "$inv0" ]] || fail 'divergence scenario not cleaned up'
echo '  ok: the inventory after the replay must hold exactly the verified headers (code 14)'

echo '== 13. exact installation'
run 0 install_cached
expect_log 'installed 2 qualified GNOME extension RPM(s) and 2 Fedora 45 dependencies'
diff <(LC_ALL=C comm -13 <(printf '%s\n' "$inv0") <(inventory) | awk '{print $1}') \
  <(printf '%s\n' fx-ext-common-1.0-1.fc45.noarch fx-indicator-lib-1.0-1.fc45.noarch "$IND-66-1.fc45.noarch" "$DASH-110-1.fc45.noarch" | LC_ALL=C sort) ||
  fail 'installed set differs from the expected transaction'
[[ "$(rpm -q --qf '%{SHA256HEADER}' "$DASH")" == "$(rpm -qp --nosignature --qf '%{SHA256HEADER}' "$DASH_RPM")" ]] || fail 'installed header differs'
[[ "$(system_keys)" == "$keys0" ]] || fail 'the installation changed the keyring'
(cd "$fx" && python3 scripts/gnome/fedora45-rpm-extensions.py --verify) || fail 'helper --verify refused the exact installation'
run 0 install_cached
expect_log 'already installed exactly'
run 0 bash "$INSTALLER" --cache-check
echo '  ok: exact NEVRA and digests installed, keyring unchanged, rerun is a no-op'

echo '== installed build other than the qualified one'
rpm -e "$DASH"
rpm -i --nosignature "$F/$DASH-110-2.fc45.noarch.rpm"
inv2="$(inventory)"
run 11 bash "$INSTALLER" --cache-check
expect_log "installed build 0:110-2.fc45.noarch"
run 12 install_cached
expect_log 'requalify the lock instead of replacing it; nothing was changed'
nothing_changed 'other installed build' "$inv2" "$keys0"
if (cd "$fx" && python3 scripts/gnome/fedora45-rpm-extensions.py --verify) 2>/dev/null; then fail 'helper accepted another build'; fi
rpm -e "$DASH" "$IND" fx-ext-common fx-indicator-lib
echo '  ok: no silent downgrade or replacement'

echo '== 12. UUID and GNOME 51 compatibility'
write_lock "$DASH_RPM" "$tmp/out/$FEDORA-50/$IND-66-1.fc45.noarch.rpm"
clear_cache
cp "$tmp/out/$FEDORA-50/$IND-66-1.fc45.noarch.rpm" "$tmp/srv/fallback/"
publish_repos "$F/fx-ext-common-1.0-1.fc45.noarch.rpm" "$F/fx-indicator-lib-1.0-1.fc45.noarch.rpm" -- "$DASH_RPM"
run 0 bash "$INSTALLER" --fetch
run 0 install_cached
if (cd "$fx" && python3 scripts/gnome/fedora45-rpm-extensions.py --verify) > "$tmp/log" 2>&1; then fail 'GNOME 50-only build accepted'; fi
expect_log "RPM does not declare GNOME 51 support: $IND"
rpm -e "$DASH" "$IND" fx-ext-common fx-indicator-lib
echo '  ok: a build without GNOME 51 in metadata.json is refused after installation'

echo 'GNOME RPM cache F45 behavior: PASS'
