#!/usr/bin/env bash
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
cleanup() {
  [[ -z "$server_pid" ]] || kill "$server_pid" 2>/dev/null || true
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

echo 'vendor keys F45 behavior: PASS (fixture vendor for refusals; committed official keys checked offline)'
