#!/usr/bin/env bash
# shellcheck disable=SC2016  # shim bodies below are literal code, expanded by the shims
# Real Fedora 45 rpm 6.1 and dnf5 against lib/vendor_keys.sh, install-vendor-repo.sh and
# the CI rotation watch (check-vendor-signers.sh). The official key files are checked as
# committed; rotations are simulated with generated keys, packages and a local HTTPS
# repository. Run as root in a disposable Fedora 45 container.
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "vendor keys F45 behavior: FAIL: $*" >&2; exit 1; }
(( EUID == 0 )) || fail 'must run as root in a disposable Fedora 45 container'
[[ "$(rpm -E '%fedora')" == 45 ]] || fail 'Fedora 45 is required'
for tool in rpmbuild rpmsign gpg createrepo_c python3 openssl curl dnf5 update-ca-trust; do
  command -v "$tool" >/dev/null || fail "missing test prerequisite: $tool"
done

tmp="$(mktemp -d)"
server_pid=''
installed_paths=()
fixture_fpr=()
cleanup() {
  local pkg fpr
  [[ -z "$server_pid" ]] || kill "$server_pid" 2>/dev/null || true
  for pkg in fx-tool fx-lib fx-rogue fx-mixed fx-olib fx-gone fx-pick fx-victim fx-uses fx-plaindep; do
    if rpm -q "$pkg" >/dev/null 2>&1; then rpm -e --nodeps "$pkg" >/dev/null 2>&1 || true; fi
  done
  for fpr in "${fixture_fpr[@]}"; do rpmkeys --delete "${fpr,,}" >/dev/null 2>&1 || true; done
  rm -f /etc/pki/ca-trust/source/anchors/vendor-keys-test-ca.pem /etc/yum.repos.d/fx-vendor.repo "${installed_paths[@]}"
  update-ca-trust extract >/dev/null 2>&1 || true
  rm -rf -- "$tmp"
}
trap cleanup EXIT
system_keys() { LC_ALL=C rpmkeys --list 2>/dev/null | LC_ALL=C sort; }

# shellcheck source=lib/vendor_keys.sh
source "$ROOT/lib/vendor_keys.sh"

echo '== committed official keys'
keys_before="$(system_keys)"
for repo in code brave-browser tailscale-stable; do
  vendor_key_check "$ROOT" "$repo" || fail "committed key of $repo refused"
done
[[ "$(system_keys)" == "$keys_before" ]] || fail 'checking a key modified the system keyring'
for repo in code brave-browser tailscale-stable; do
  IFS=$'\t' read -r _ repo_file _ installed _ _ _ <<< "$(vendor_key_entry "$ROOT" "$repo")"
  installed_paths+=("$installed" "/etc/yum.repos.d/$(basename "$repo_file")")
  bash "$ROOT/scripts/packages/install-vendor-repo.sh" "$repo" >/dev/null
  [[ "$(stat -c '%a %U' "$installed")" == '644 root' ]] || fail "$installed mode"
  cmp -s "$ROOT/$repo_file" "/etc/yum.repos.d/$(basename "$repo_file")" || fail "$repo_file not installed verbatim"
  vendor_key_check "$ROOT" "$repo" "$installed" || fail "installed key of $repo refused"
done
[[ "$(system_keys)" == "$keys_before" ]] || fail 'installing a repository imported a key (DNF imports at first use only)'
rm -f "${installed_paths[@]}"
echo '  ok: the three committed keys match their approved fingerprints and install locally'

# --- Generated keys for every refusal.
export GNUPGHOME="$tmp/gnupg"; mkdir -m 0700 "$GNUPGHOME"
gen_key() {
  gpg --batch --quiet --passphrase '' --quick-gen-key "$1 <$1@fixture.invalid>" rsa3072 sign never 2>/dev/null
  gpg --batch --with-colons --list-keys "$1@fixture.invalid" 2>/dev/null | awk -F: '$1=="fpr" && !done { print $10; done=1 }'
}
PINNED="$(gen_key pinned)"; ROTATED="$(gen_key rotated)"
fixture_fpr+=("$PINNED" "$ROTATED")
gpg --batch --armor --export "$PINNED" > "$tmp/pinned.asc"
gpg --batch --armor --export "$ROTATED" > "$tmp/rotated.asc"
gpg --batch --armor --export "$PINNED" "$ROTATED" > "$tmp/both.asc"

# A private copy of the repository, so the table can describe a fixture vendor.
fx="$tmp/root"
mkdir -p "$fx/config/keys" "$fx/config/repos" "$fx/scripts"
cp -r "$ROOT/lib" "$fx/"; cp -r "$ROOT/scripts/packages" "$ROOT/scripts/ci" "$fx/scripts/"
cp "$tmp/pinned.asc" "$fx/config/keys/fx.asc"
serve="$tmp/srv"; mkdir -p "$serve/repo"
cat > "$tmp/server.py" <<'PY'
import functools, http.server, ssl, sys
root, cert, key, port_file = sys.argv[1:5]
class Quiet(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *args):
        pass
handler = functools.partial(Quiet, directory=root)
httpd = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); ctx.load_cert_chain(cert, key)
httpd.socket = ctx.wrap_socket(httpd.socket, server_side=True)
open(port_file, "w").write(str(httpd.server_port))
httpd.serve_forever()
PY
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj '/CN=vendor-keys-test-ca' \
  -addext 'subjectAltName=DNS:localhost' -keyout "$tmp/tls.key" -out "$tmp/tls.pem" >/dev/null 2>&1
cp "$tmp/tls.pem" /etc/pki/ca-trust/source/anchors/vendor-keys-test-ca.pem
update-ca-trust extract
python3 -I "$tmp/server.py" "$serve" "$tmp/tls.pem" "$tmp/tls.key" "$tmp/port" &
server_pid=$!
for _ in $(seq 50); do [[ -s "$tmp/port" ]] && break; sleep 0.1; done
[[ -s "$tmp/port" ]] || fail 'HTTPS test server did not start'
BASE="https://localhost:$(cat "$tmp/port")"
export NO_PROXY=localhost no_proxy=localhost
installed_fx=/etc/pki/rpm-gpg/RPM-GPG-KEY-fgc-fx-vendor
installed_paths+=("$installed_fx")
write_table() {  # write_table APPROVED_FINGERPRINTS
  printf '# fixture\ncode\tconfig/repos/vscode.repo\tconfig/keys/x\t/etc/pki/rpm-gpg/RPM-GPG-KEY-fgc-x\t%s\thttps://x/y\t2026-12-15\n' "$PINNED" > "$fx/config/keys/vendor-keys.tsv"
  printf 'fx-vendor\tconfig/repos/fx-vendor.repo\tconfig/keys/fx.asc\t%s\t%s\t%s/fx.asc\t2026-12-15\n' "$installed_fx" "$1" "$BASE" >> "$fx/config/keys/vendor-keys.tsv"
}
printf '[fx-vendor]\nname=fixture vendor\nbaseurl=%s/repo\nenabled=1\ngpgcheck=1\ngpgkey=file://%s\n' "$BASE" "$installed_fx" > "$fx/config/repos/fx-vendor.repo"
write_table "$PINNED"

refused() {  # refused DESCRIPTION EXPECTED_OBSERVED COMMAND...: rejection names repo, both keys
  local what="$1" observed="$2"; shift 2
  local before; before="$(system_keys)"
  if "$@" > "$tmp/out" 2>&1; then fail "$what accepted"; fi
  grep -Fq 'fx-vendor' "$tmp/out" || { cat "$tmp/out" >&2; fail "$what: repository not named"; }
  grep -Fq "$PINNED" "$tmp/out" || { cat "$tmp/out" >&2; fail "$what: expected fingerprint not shown"; }
  grep -Fq "$observed" "$tmp/out" || { cat "$tmp/out" >&2; fail "$what: observed key not shown"; }
  grep -Fq 're-qualify' "$tmp/out" || fail "$what: re-qualification not requested"
  [[ ! -e "$installed_fx" && ! -e /etc/yum.repos.d/fx-vendor.repo ]] || fail "$what: something was installed"
  [[ "$(system_keys)" == "$before" ]] || fail "$what: system keyring modified"
  echo "  ok: $what refused"
}

echo '== key file refusals (install-vendor-repo.sh)'
cp "$tmp/rotated.asc" "$fx/config/keys/fx.asc"
refused 'replaced key file (unapproved rotation)' "$ROTATED" bash "$fx/scripts/packages/install-vendor-repo.sh" fx-vendor
cp "$tmp/both.asc" "$fx/config/keys/fx.asc"
refused 'key file with an extra key' "$ROTATED" bash "$fx/scripts/packages/install-vendor-repo.sh" fx-vendor
printf 'garbage\n' > "$fx/config/keys/fx.asc"
refused 'unreadable key file' 'unreadable key file' bash "$fx/scripts/packages/install-vendor-repo.sh" fx-vendor
cp "$tmp/pinned.asc" "$fx/config/keys/fx.asc"
write_table "$PINNED,$ROTATED"
if bash "$fx/scripts/packages/install-vendor-repo.sh" fx-vendor > "$tmp/out" 2>&1; then fail 'missing approved key accepted'; fi
grep -Fq "$ROTATED" "$tmp/out" || fail 'missing approved key not reported'
echo '  ok: a key file missing one approved key refused'
write_table "${ROTATED}"
refused 'wrong pinned fingerprint' "$PINNED" bash "$fx/scripts/packages/install-vendor-repo.sh" fx-vendor
write_table "$PINNED"
cp "$fx/config/repos/fx-vendor.repo" "$tmp/repo.bak"
sed -i 's#^gpgkey=.*#gpgkey=https://localhost/key.asc#' "$fx/config/repos/fx-vendor.repo"
bash "$fx/scripts/packages/install-vendor-repo.sh" fx-vendor >/dev/null 2>&1 && fail 'gpgkey=https accepted'
printf 'gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-fgc-other\n' >> "$tmp/repo.bak.2"
cp "$tmp/repo.bak" "$fx/config/repos/fx-vendor.repo"; sed -i 's/^gpgcheck=1$/gpgcheck=0/' "$fx/config/repos/fx-vendor.repo"
bash "$fx/scripts/packages/install-vendor-repo.sh" fx-vendor >/dev/null 2>&1 && fail 'gpgcheck=0 accepted'
cp "$tmp/repo.bak" "$fx/config/repos/fx-vendor.repo"; printf 'gpgkey=file://%s\n' "$installed_fx" >> "$fx/config/repos/fx-vendor.repo"
bash "$fx/scripts/packages/install-vendor-repo.sh" fx-vendor >/dev/null 2>&1 && fail 'two gpgkey lines accepted'
cp "$tmp/repo.bak" "$fx/config/repos/fx-vendor.repo"
[[ ! -e "$installed_fx" ]] || fail 'refused repository file still installed a key'
echo '  ok: gpgkey=https, gpgcheck=0 and duplicated gpgkey lines refused'
# The versioned key file is replaced while it is being checked: the private copy, already
# taken, is what gets installed; the replacement never reaches /etc/pki/rpm-gpg.
mkdir -p "$tmp/shim-keyswap"
printf '#!/usr/bin/env bash\nif [[ " $* " == *" --list"* ]]; then cp %q %q; fi\nexec %q "$@"\n' \
  "$tmp/rotated.asc" "$fx/config/keys/fx.asc" "$(command -v rpmkeys)" > "$tmp/shim-keyswap/rpmkeys"
chmod +x "$tmp/shim-keyswap/rpmkeys"
PATH="$tmp/shim-keyswap:$PATH" bash "$fx/scripts/packages/install-vendor-repo.sh" fx-vendor > "$tmp/out" 2>&1 || { cat "$tmp/out" >&2; fail 'verified key copy not installed'; }
cmp -s "$fx/config/keys/fx.asc" "$tmp/rotated.asc" || fail 'key swap did not happen in the test'
cmp -s "$installed_fx" "$tmp/pinned.asc" || fail 'installed key is not the verified copy'
cp "$tmp/pinned.asc" "$fx/config/keys/fx.asc"; rm -f "$installed_fx" /etc/yum.repos.d/fx-vendor.repo
echo '  ok: the installed key is the verified private copy, not the file as it is afterwards'

echo '== rotation watch (check-vendor-signers.sh)'
build_signed() {  # build_signed FPR: newest package of the fixture repository
  local top="$tmp/rpmbuild-$RANDOM"
  mkdir -p "$top/SPECS"
  printf 'Name: fx-app\nVersion: %s\nRelease: 1\nSummary: f\nLicense: MIT\n%%description\nf\n%%files\n' "$2" > "$top/SPECS/fx-app.spec"
  rpmbuild --quiet -bb --define "_topdir $top" "$top/SPECS/fx-app.spec" >/dev/null 2>&1 || fail rpmbuild
  cp "$top"/RPMS/x86_64/fx-app-"$2"-1.x86_64.rpm "$serve/repo/"
  rpmsign --define "_gpg_name $1" --addsign "$serve/repo/fx-app-$2-1.x86_64.rpm" >/dev/null 2>&1 || fail rpmsign
  createrepo_c --quiet --update "$serve/repo" >/dev/null
}
build_signed "$PINNED" 1.0
cp "$tmp/pinned.asc" "$serve/fx.asc"
bash "$fx/scripts/packages/install-vendor-repo.sh" fx-vendor >/dev/null
dnf5 -q -y --repo=fx-vendor makecache >/dev/null
bash "$fx/scripts/ci/check-vendor-signers.sh" fx-vendor:fx-app > "$tmp/out" 2>&1 || { cat "$tmp/out" >&2; fail 'approved signer refused'; }
grep -Fq "signed by approved key $PINNED" "$tmp/out" || fail 'approved signer not reported'
echo '  ok: newest package signed by the pinned key'
rm -f "$installed_fx" /etc/yum.repos.d/fx-vendor.repo
cp "$tmp/rotated.asc" "$serve/fx.asc"
refused 'published key rotation' "$ROTATED" bash "$fx/scripts/ci/check-vendor-signers.sh" fx-vendor:fx-app
cp "$tmp/pinned.asc" "$serve/fx.asc"
build_signed "$ROTATED" 2.0
bash "$fx/scripts/packages/install-vendor-repo.sh" fx-vendor >/dev/null
dnf5 -q -y --repo=fx-vendor makecache --refresh >/dev/null
if bash "$fx/scripts/ci/check-vendor-signers.sh" fx-vendor:fx-app > "$tmp/out" 2>&1; then fail 'package signed by a rotated key accepted'; fi
grep -Fq 'fx-app-2.0-1.x86_64.rpm is not signed by an approved key' "$tmp/out" || { cat "$tmp/out" >&2; fail 'rotation not reported'; }
grep -Fqi "key ID ${ROTATED: -16}" "$tmp/out" || { cat "$tmp/out" >&2; fail 'observed key not reported'; }
grep -Fq 're-qualify' "$tmp/out" || fail 're-qualification not requested'
echo '  ok: newest package signed by an unapproved key refused'

echo '== verified vendor installation (install-vendor-package.sh)'
SECOND="$(gen_key second)"; OTHERV="$(gen_key othervendor)"
fixture_fpr+=("$SECOND" "$OTHERV")
gpg --batch --armor --export "$PINNED" "$SECOND" > "$tmp/set.asc"   # two approved keys, like Brave
gpg --batch --armor --export "$OTHERV" > "$tmp/othervendor.asc"
installed_fxo=/etc/pki/rpm-gpg/RPM-GPG-KEY-fgc-fx-other
installed_paths+=("$installed_fxo" /etc/yum.repos.d/fx-other.repo /etc/yum.repos.d/fx-plain.repo)
cp "$tmp/set.asc" "$fx/config/keys/fx.asc"; cp "$tmp/othervendor.asc" "$fx/config/keys/fxo.asc"
{
  printf '# fixture\n'
  printf 'fx-vendor\tconfig/repos/fx-vendor.repo\tconfig/keys/fx.asc\t%s\t%s,%s\t%s/fx.asc\t2026-12-15\n' "$installed_fx" "$PINNED" "$SECOND" "$BASE"
  printf 'fx-other\tconfig/repos/fx-other.repo\tconfig/keys/fxo.asc\t%s\t%s\t%s/fxo.asc\t2026-12-15\n' "$installed_fxo" "$OTHERV" "$BASE"
} > "$fx/config/keys/vendor-keys.tsv"
printf '[fx-vendor]\nname=fixture vendor\nbaseurl=%s/vrepo\nenabled=1\ngpgcheck=1\ngpgkey=file://%s\n' "$BASE" "$installed_fx" > "$fx/config/repos/fx-vendor.repo"
printf '[fx-other]\nname=other fixture vendor\nbaseurl=%s/orepo\nenabled=1\ngpgcheck=1\ngpgkey=file://%s\n' "$BASE" "$installed_fxo" > "$fx/config/repos/fx-other.repo"
build_pkg() {  # build_pkg DIR NAME VERSION SIGNER|- [SPEC-LINES...]
  local dir="$serve/$1" name="$2" version="$3" signer="$4" top="$tmp/rb-$2-$3"; shift 4
  mkdir -p "$top/SPECS" "$dir"
  { printf 'Name: %s\nVersion: %s\nRelease: 1\nSummary: f\nLicense: MIT\nBuildArch: noarch\n' "$name" "$version"
    printf '%s\n' "$@"; printf '%%description\nf\n%%files\n'; } > "$top/SPECS/$name.spec"
  rpmbuild --quiet -bb --define "_topdir $top" "$top/SPECS/$name.spec" >/dev/null 2>&1 || fail "rpmbuild $name"
  cp "$top/RPMS/noarch/$name-$version-1.noarch.rpm" "$dir/"
  [[ "$signer" == - ]] || rpmsign --define "_gpg_name $signer" --addsign "$dir/$name-$version-1.noarch.rpm" >/dev/null 2>&1 || fail "rpmsign $name"
}
build_pkg vrepo fx-lib 1.0 "$PINNED"
build_pkg vrepo fx-tool 1.0 "$SECOND" 'Requires: fx-lib'
build_pkg vrepo fx-rogue 1.0 "$ROTATED"
build_pkg vrepo fx-mixed 1.0 "$PINNED" 'Requires: fx-olib'
build_pkg vrepo fx-gone 1.0 "$PINNED" 'Obsoletes: fx-victim'
build_pkg vrepo fx-pick 1.0 "$PINNED"
build_pkg orepo fx-olib 1.0 "$OTHERV"
build_pkg prepo fx-pick 9.0 -
build_pkg vrepo fx-uses 1.0 "$PINNED" 'Requires: fx-plaindep'
build_pkg prepo fx-plaindep 1.0 "$ROTATED"   # trusted system-wide below, like a Fedora package
build_pkg local fx-victim 1.0 -
# Same NEVRA as the published fx-tool, different content, signed by a key that is not approved.
build_pkg alt fx-tool 1.0 "$ROTATED" 'Requires: fx-lib' 'Provides: fx-tool-alternate'
for d in vrepo orepo prepo; do createrepo_c --quiet "$serve/$d" >/dev/null; done
rm -f "$installed_fx" /etc/yum.repos.d/fx-vendor.repo
bash "$fx/scripts/packages/install-vendor-repo.sh" fx-vendor >/dev/null
bash "$fx/scripts/packages/install-vendor-repo.sh" fx-other >/dev/null
printf '[fx-plain]\nname=plain fixture repository\nbaseurl=%s/prepo\nenabled=1\ngpgcheck=0\n' "$BASE" > /etc/yum.repos.d/fx-plain.repo
dnf5 -q -y makecache --refresh >/dev/null
key_present() { system_keys | grep -i "^${1,,} " >/dev/null; }
drop_fixture_keys() {
  local f; for f in "$PINNED" "$SECOND" "$OTHERV"; do key_present "$f" && rpmkeys --delete "${f,,}" >/dev/null; done; return 0
}
vendor_install() {  # vendor_install EXPECTED_RC PACKAGE
  local rc=0
  bash "$fx/scripts/packages/install-vendor-package.sh" fx-vendor "$2" > "$tmp/out" 2>&1 || rc=$?
  [[ "$rc" == "$1" ]] || { cat "$tmp/out" >&2; fail "$2: expected rc=$1, got $rc"; }
}
vendor_refused() {  # vendor_refused EXPECTED_RC PACKAGE MESSAGE: nothing installed, keyring unchanged
  local before; before="$(system_keys)"
  vendor_install "$1" "$2"
  grep -Fq -- "$3" "$tmp/out" || { cat "$tmp/out" >&2; fail "$2: missing message '$3'"; }
  ! rpm -q "$2" >/dev/null 2>&1 || fail "$2 installed despite refusal"
  [[ "$(system_keys)" == "$before" ]] || fail "$2: system keyring modified despite refusal"
  ! ls /tmp/vrpm.* >/dev/null 2>&1 || fail "$2: work directory left behind"
  echo "  ok: $2 refused ($3)"
}

# Experimental proof (R-02): DNF checks package signatures against the GLOBAL keyring.
# A key trusted for any reason is accepted for a repository whose gpgkey= names another.
rpmkeys --import "$tmp/rotated.asc"      # e.g. a key legitimately trusted for another vendor
if ! dnf5 -q -y --repo=fx-vendor install fx-rogue >/dev/null 2>&1; then
  fail 'plain DNF now refuses a package signed by a trusted key that is not the repository gpgkey: re-assess R-02 and the documentation'
fi
rpm -e fx-rogue
echo '  observed: plain dnf5 installs a fx-vendor package signed by another trusted key (gpgkey= does not bind the signer)'
drop_fixture_keys
rotated_id="${ROTATED: -16}"
vendor_refused 11 fx-rogue "key ID ${rotated_id,,}: NOKEY"
key_present "$ROTATED" || fail 'pre-existing key removed by a refusal'

# Success: two approved keys, a dependency from the same vendor repository.
keys_pre="$(system_keys)"
vendor_install 0 fx-tool
rpm -q fx-tool fx-lib >/dev/null || fail 'fx-tool or its dependency not installed'
grep -Fq '2 vendor artifact(s) verified against the approved fx-vendor keys' "$tmp/out" || { cat "$tmp/out" >&2; fail 'vendor artifacts not all verified'; }
[[ "$(rpm -q --qf '%{SHA256HEADER}' fx-tool)" == "$(rpm -qp --qf '%{SHA256HEADER}' "$serve/vrepo/fx-tool-1.0-1.noarch.rpm" 2>/dev/null)" ]] ||
  fail 'installed fx-tool is not the repository artifact'
{ key_present "$PINNED" && key_present "$SECOND"; } || fail 'approved key set not imported'
key_present "$ROTATED" || fail 'pre-existing unrelated key removed'
[[ "$(comm -13 <(printf '%s\n' "$keys_pre") <(system_keys) | wc -l)" == 2 ]] || fail 'system keyring gained more than the approved set'
echo '  ok: the selected artifacts, signed by approved keys of the set, are the ones installed'
vendor_install 0 fx-tool
grep -Fq 'already installed' "$tmp/out" || fail 'already installed package not reported'
echo '  ok: an installed package is left to the ordinary update path'
rpm -e fx-tool fx-lib

# The repository is changed once the artifacts are verified (same NEVRA, other signer):
# the verified files are installed, never a new selection by DNF.
cp "$serve/vrepo/fx-tool-1.0-1.noarch.rpm" "$tmp/fx-tool.orig.rpm"
mkdir -p "$tmp/shim-repo"
printf '#!/usr/bin/env bash\nif [[ " $* " == *" -qa "* && ! -e %q ]]; then : > %q; cp %q %q; createrepo_c --quiet --update %q >/dev/null; fi\nexec %q "$@"\n' \
  "$tmp/repo.swapped" "$tmp/repo.swapped" "$serve/alt/fx-tool-1.0-1.noarch.rpm" "$serve/vrepo/fx-tool-1.0-1.noarch.rpm" "$serve/vrepo" "$(command -v rpm)" > "$tmp/shim-repo/rpm"
chmod +x "$tmp/shim-repo/rpm"
PATH="$tmp/shim-repo:$PATH" vendor_install 0 fx-tool
[[ -e "$tmp/repo.swapped" ]] || fail 'repository swap did not happen in the test'
[[ "$(rpm -q --qf '%{SHA256HEADER}' fx-tool)" == "$(rpm -qp --qf '%{SHA256HEADER}' "$tmp/fx-tool.orig.rpm" 2>/dev/null)" ]] ||
  fail 'installed fx-tool is not the verified artifact'
rpm -e fx-tool fx-lib
cp "$tmp/fx-tool.orig.rpm" "$serve/vrepo/fx-tool-1.0-1.noarch.rpm"; createrepo_c --quiet --update "$serve/vrepo" >/dev/null
dnf5 -q -y makecache --refresh >/dev/null
echo '  ok: a repository changed after verification does not change what is installed'

# Something else is installed during the replay: divergence (code 14).
mkdir -p "$tmp/shim-extra"
printf '#!/usr/bin/env bash\nif [[ " $* " == *" replay "* ]]; then rpm -i --nosignature %q; fi\nexec %q "$@"\n' \
  "$serve/local/fx-victim-1.0-1.noarch.rpm" "$(command -v dnf5)" > "$tmp/shim-extra/dnf5"
chmod +x "$tmp/shim-extra/dnf5"
PATH="$tmp/shim-extra:$PATH" vendor_install 14 fx-tool
grep -Fq 'installed headers differ from the verified artifacts' "$tmp/out" || { cat "$tmp/out" >&2; fail 'extra installation not reported'; }
rpm -e fx-tool fx-lib fx-victim
echo '  ok: an installation that differs from the verified artifacts is a divergence (code 14)'

# Refusals before any change.
vendor_refused 12 fx-mixed 'would come from another vendor repository (fx-other)'
vendor_refused 12 fx-pick 'DNF selected fx-pick-9.0-1.noarch from repository fx-plain, expected fx-pick from fx-vendor'
rpm -i --nosignature "$serve/local/fx-victim-1.0-1.noarch.rpm"
vendor_refused 12 fx-gone 'is not a fresh installation'
rpm -q fx-victim >/dev/null || fail 'obsoleted package removed'
mkdir -p "$tmp/shim-sub"
printf '#!/usr/bin/env bash\nif [[ " $* " == *" -qa "* ]]; then for f in /tmp/vrpm.*/transaction/packages/fx-pick-1.0-1.noarch.rpm; do cp %q "$f"; done; fi\nexec %q "$@"\n' \
  "$serve/vrepo/fx-rogue-1.0-1.noarch.rpm" "$(command -v rpm)" > "$tmp/shim-sub/rpm"
chmod +x "$tmp/shim-sub/rpm"
mv /etc/yum.repos.d/fx-plain.repo "$tmp/fx-plain.repo"
drop_fixture_keys
PATH="$tmp/shim-sub:$PATH" vendor_refused 12 fx-pick 'a stored artifact changed after verification; system keyring unchanged'
mv "$tmp/fx-plain.repo" /etc/yum.repos.d/fx-plain.repo
rc=0; bash "$fx/scripts/packages/install-vendor-package.sh" no-such-repo fx-tool >/dev/null 2>&1 || rc=$?
[[ "$rc" == 2 ]] || fail 'unknown vendor repository accepted'
rpm -e fx-victim >/dev/null
drop_fixture_keys; rpmkeys --delete "${ROTATED,,}" >/dev/null
echo '  ok: other origin, other vendor, removal and substitution refused before any change'

echo '== keys added by the vendor packages themselves (vendor-scriptlet-keys.tsv)'
# brave-keyring imports Brave's beta and nightly keys from its post-install script, in the
# background. The replay shim emulates such a scriptlet: it changes the keyring once the
# packages are in, as the vendor package would.
BETA="$(gen_key beta)"; fixture_fpr+=("$BETA")
gpg --batch --armor --export "$BETA" > "$tmp/beta.asc"
mkdir -p "$tmp/shim-kr"
printf '#!/usr/bin/env bash\nif [[ " $* " == *" replay "* ]]; then %q "$@" || exit; eval "$KR_ACTION"; exit 0; fi\nexec %q "$@"\n' \
  "$(command -v dnf5)" "$(command -v dnf5)" > "$tmp/shim-kr/dnf5"
chmod +x "$tmp/shim-kr/dnf5"
scriptlet_table() {  # scriptlet_table PACKAGE FINGERPRINTS
  printf '# fixture\nfx-vendor\t%s\t%s\thttps://fixture.invalid/keys\t2026-12-15\n' "$1" "$2" > "$fx/config/keys/vendor-scriptlet-keys.tsv"
}
kr_install() {  # kr_install EXPECTED_RC ACTION
  KR_ACTION="$2" PATH="$tmp/shim-kr:$PATH" vendor_install "$1" fx-tool
}
kr_reset() { rpm -e fx-tool fx-lib >/dev/null 2>&1 || true; drop_fixture_keys; ! key_present "$BETA" || rpmkeys --delete "${BETA,,}" >/dev/null; }

scriptlet_table fx-lib "$BETA"
kr_install 0 "rpmkeys --import $tmp/beta.asc"
key_present "$BETA" || fail 'declared scriptlet key not imported by the shim'
grep -Fq "declared key(s) added by the fx-vendor packages themselves: ${BETA,,}" "$tmp/out" || { cat "$tmp/out" >&2; fail 'declared scriptlet key not logged'; }
echo '  ok: a key declared for a package of the transaction is tolerated and logged'
kr_reset

scriptlet_table fx-absent "$BETA"
printf 'fx-other\tfx-lib\t%s\thttps://fixture.invalid/keys\t2026-12-15\n' "$BETA" >> "$fx/config/keys/vendor-scriptlet-keys.tsv"
kr_install 14 "rpmkeys --import $tmp/beta.asc"
grep -Fq "the system keyring gained [${BETA,,}] during the installation of fx-tool" "$tmp/out" || { cat "$tmp/out" >&2; fail 'key declared for another package or repository tolerated'; }
echo '  ok: a key declared for a package outside the transaction, or for another repository, is a divergence (code 14)'
kr_reset

# The declaration names a package of the vendor repository, not a homonym pulled from elsewhere.
scriptlet_table fx-plaindep "$BETA"
rpmkeys --import "$tmp/rotated.asc"
KR_ACTION="rpmkeys --import $tmp/beta.asc" PATH="$tmp/shim-kr:$PATH" vendor_install 14 fx-uses
grep -Fq "the system keyring gained [${BETA,,}] during the installation of fx-uses" "$tmp/out" || { cat "$tmp/out" >&2; fail 'key declared for a package of another repository tolerated'; }
rpm -e fx-uses fx-plaindep >/dev/null; rpmkeys --delete "${ROTATED,,}" >/dev/null
echo '  ok: a declared package name only counts when it comes from the vendor repository'
kr_reset

scriptlet_table fx-lib "$BETA"
kr_install 14 "rpmkeys --import $tmp/beta.asc; rpmkeys --import $tmp/othervendor.asc"
grep -Fq "the system keyring gained [${OTHERV,,}]" "$tmp/out" || { cat "$tmp/out" >&2; fail 'undeclared key tolerated'; }
rpmkeys --delete "${OTHERV,,}" >/dev/null
echo '  ok: a key that is not declared is a divergence (code 14), even next to a declared one'
kr_reset

rpmkeys --import "$tmp/rotated.asc"
kr_install 14 "rpmkeys --delete ${ROTATED,,}"
grep -Fq "the system keyring lost [${ROTATED,,}]" "$tmp/out" || { cat "$tmp/out" >&2; fail 'removed key not reported'; }
echo '  ok: a key removed during the installation is a divergence (code 14)'
kr_reset
rm -f "$fx/config/keys/vendor-scriptlet-keys.tsv"
kr_install 14 "rpmkeys --import $tmp/beta.asc"
grep -Fq 'not declared for fx-vendor in config/keys/vendor-scriptlet-keys.tsv' "$tmp/out" || { cat "$tmp/out" >&2; fail 'missing table tolerated a key'; }
kr_reset
echo '  ok: without the table, no key change is tolerated'

echo 'vendor keys F45 behavior: PASS (fixture vendor for refusals; committed official keys checked offline)'
