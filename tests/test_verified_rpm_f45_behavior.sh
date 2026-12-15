#!/usr/bin/env bash
# shellcheck disable=SC2016  # shim bodies below are literal code, expanded by the shims
# Real Fedora 45 tools (rpm 6.1, rpm-sequoia, dnf5 5.4) against lib/verified_rpm.sh.
# Fixture RPMs and keys are generated here: this proves the helper's behaviour, NOT
# the authenticity of any official package. Run as root in a disposable Fedora 45
# container: it installs and removes fixture packages and fixture keys.
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=lib/verified_rpm.sh
source "$ROOT/lib/verified_rpm.sh"

fail() { echo "verified rpm F45 behavior: FAIL: $*" >&2; exit 1; }
(( EUID == 0 )) || fail 'must run as root in a disposable Fedora 45 container'
[[ "$(rpm -E '%fedora')" == 45 ]] || fail 'Fedora 45 is required'
for tool in rpmbuild rpmsign gpg createrepo_c python3 openssl curl dnf5 update-ca-trust cmp; do
  command -v "$tool" >/dev/null || fail "missing test prerequisite: $tool"
done

tmp="$(mktemp -d)"
server_pid=''
cleanup() {
  [[ -z "$server_pid" ]] || kill "$server_pid" 2>/dev/null || true
  rm -f /etc/pki/ca-trust/source/anchors/vrpm-test-ca.pem /etc/yum.repos.d/vrpm-fixture.repo
  update-ca-trust extract >/dev/null 2>&1 || true
  rm -rf -- "$tmp"
}
trap cleanup EXIT
export GNUPGHOME="$tmp/gnupg"
mkdir -m 0700 "$GNUPGHOME" "$tmp/srv" "$tmp/out"

# --- Keys: "pinned" signs good fixtures, "other" plays an unknown or rogue signer.
gen_key() {
  gpg --batch --quiet --passphrase '' --quick-gen-key "$1 <$1@fixture.invalid>" rsa3072 sign never
  gpg --batch --with-colons --list-keys "$1@fixture.invalid" 2>/dev/null | awk -F: '$1=="fpr" && !done { print $10; done=1 }'
}
PINNED_FPR="$(gen_key pinned)"
OTHER_FPR="$(gen_key other)"
gpg --batch --armor --export "$PINNED_FPR" > "$tmp/pinned.asc"
gpg --batch --armor --export "$OTHER_FPR" > "$tmp/other.asc"
gpg --batch --armor --export "$PINNED_FPR" "$OTHER_FPR" > "$tmp/both.asc"
vrpm_fingerprint_ok "$PINNED_FPR" || fail "unexpected fingerprint format $PINNED_FPR"

# --- Fixture packages.
build() {  # build NAME VERSION [SPEC-LINES...]
  local name="$1" version="$2"; shift 2
  local top="$tmp/rpmbuild-$name-$version"
  mkdir -p "$top/SPECS"
  {
    printf 'Name: %s\nVersion: %s\nRelease: 1\nSummary: fixture\nLicense: MIT\nBuildArch: noarch\n' "$name" "$version"
    printf '%s\n' "$@"
    printf '%%description\nfixture\n%%install\nmkdir -p %%{buildroot}/usr/share/vrpm-fixture\n'
    printf 'echo %s > %%{buildroot}/usr/share/vrpm-fixture/%s.txt\n' "$version" "$name"
    printf '%%files\n/usr/share/vrpm-fixture/%s.txt\n' "$name"
  } > "$top/SPECS/$name.spec"
  rpmbuild --quiet -bb --define "_topdir $top" "$top/SPECS/$name.spec" >/dev/null 2>&1 || fail "rpmbuild $name"
  cp "$top/RPMS/noarch/$name-$version-1.noarch.rpm" "$tmp/out/$name-$version.noarch.rpm"
}
sign() {  # sign FILE FPR
  rpmsign --define "_gpg_name $2" --addsign "$1" >/dev/null 2>&1 || fail "rpmsign $1"
}
publish() {  # publish SOURCE NAME: copy to the HTTPS root
  cp "$1" "$tmp/srv/$2"
}
build fx-target 1.0;  cp "$tmp/out/fx-target-1.0.noarch.rpm" "$tmp/unsigned.rpm"
publish "$tmp/unsigned.rpm" unsigned.rpm
cp "$tmp/unsigned.rpm" "$tmp/other.rpm"; sign "$tmp/other.rpm" "$OTHER_FPR"; publish "$tmp/other.rpm" other.rpm
sign "$tmp/out/fx-target-1.0.noarch.rpm" "$PINNED_FPR"; publish "$tmp/out/fx-target-1.0.noarch.rpm" good.rpm
python3 - "$tmp/out/fx-target-1.0.noarch.rpm" "$tmp/srv/altered.rpm" <<'PY'
import sys
data = bytearray(open(sys.argv[1], "rb").read())
data[-64] ^= 0x01  # one payload bit
open(sys.argv[2], "wb").write(data)
PY
build fx-target 2.0; sign "$tmp/out/fx-target-2.0.noarch.rpm" "$PINNED_FPR"; publish "$tmp/out/fx-target-2.0.noarch.rpm" target2.rpm
build fx-victim 1.0; sign "$tmp/out/fx-victim-1.0.noarch.rpm" "$PINNED_FPR"
build fx-obsoleter 1.0 'Obsoletes: fx-victim'; sign "$tmp/out/fx-obsoleter-1.0.noarch.rpm" "$PINNED_FPR"
publish "$tmp/out/fx-obsoleter-1.0.noarch.rpm" obsoleter.rpm
build fx-dep 1.0; sign "$tmp/out/fx-dep-1.0.noarch.rpm" "$PINNED_FPR"
build fx-needs 1.0 'Requires: fx-dep'; sign "$tmp/out/fx-needs-1.0.noarch.rpm" "$PINNED_FPR"
publish "$tmp/out/fx-needs-1.0.noarch.rpm" needs.rpm
# The real dnf5 failure mode: a directory dependency spelled with a trailing slash.
build fx-fallback 45 'Requires: /usr/share/vrpm-fixture-dir/' 'Requires: system-release(45)'
sign "$tmp/out/fx-fallback-45.noarch.rpm" "$PINNED_FPR"; publish "$tmp/out/fx-fallback-45.noarch.rpm" fallback.rpm
build fx-fallback-other 45 'Requires: /usr/share/vrpm-fixture-dir/' 'Requires: system-release(45)' 'Requires: fx-absent-capability'
sign "$tmp/out/fx-fallback-other-45.noarch.rpm" "$PINNED_FPR"; publish "$tmp/out/fx-fallback-other-45.noarch.rpm" fallback-other.rpm
head -c 300000 /dev/urandom > "$tmp/srv/big.rpm"

# --- Local HTTPS server with a throw-away CA, trusted by the container only.
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj '/CN=vrpm-test-ca' \
  -addext 'subjectAltName=DNS:localhost' -keyout "$tmp/tls.key" -out "$tmp/tls.pem" >/dev/null 2>&1
cp "$tmp/tls.pem" /etc/pki/ca-trust/source/anchors/vrpm-test-ca.pem
update-ca-trust extract
cat > "$tmp/server.py" <<'PY'
import http.server, ssl, sys, threading
root, cert, key, port_file = sys.argv[1:5]
class Plain(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *a, **k): super().__init__(*a, directory=root, **k)
    def log_message(self, *a): pass
# A real cleartext server serving the same files: only --proto-redir may stop the download.
plain = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Plain)
threading.Thread(target=plain.serve_forever, daemon=True).start()
class Handler(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *a, **k): super().__init__(*a, directory=root, **k)
    def log_message(self, *a): pass
    def do_GET(self):
        if self.path == "/redirect-http/good.rpm":
            self.send_response(302); self.send_header("Location", f"http://localhost:{plain.server_port}/good.rpm"); self.end_headers(); return
        if self.path == "/redirect-https/good.rpm":
            self.send_response(302); self.send_header("Location", "/good.rpm"); self.end_headers(); return
        super().do_GET()
httpd = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); ctx.load_cert_chain(cert, key)
httpd.socket = ctx.wrap_socket(httpd.socket, server_side=True)
open(port_file, "w").write(str(httpd.server_port))
httpd.serve_forever()
PY
python3 -I "$tmp/server.py" "$tmp/srv" "$tmp/tls.pem" "$tmp/tls.key" "$tmp/port" &
server_pid=$!
for _ in $(seq 50); do [[ -s "$tmp/port" ]] && break; sleep 0.1; done
[[ -s "$tmp/port" ]] || fail 'HTTPS test server did not start'
BASE="https://localhost:$(cat "$tmp/port")"
export NO_PROXY=localhost no_proxy=localhost

# --- Helpers.
key_in_system() { LC_ALL=C rpmkeys --list 2>/dev/null | grep -i "^${1,,} " >/dev/null; }
reset_system() {
  local pkg fpr
  for pkg in fx-target fx-victim fx-obsoleter fx-dep fx-needs fx-fallback fx-fallback-other; do
    rpm -q "$pkg" >/dev/null 2>&1 && rpm -e --nodeps "$pkg" >/dev/null
  done
  for fpr in "$PINNED_FPR" "$OTHER_FPR"; do
    key_in_system "$fpr" && rpmkeys --delete "${fpr,,}" >/dev/null
  done
  return 0
}
helper() {  # helper EXPECTED_RC PATH [extra options]: run the full helper on $BASE/PATH
  local expected="$1" path="$2"; shift 2
  local rc=0 name="${H_NAME:-fx-target}" version="${H_VERSION:-1.0}"
  verified_local_rpm_install --url "$BASE/$path" --allowed-url "$BASE/$path" \
    --name "$name" --version "$version" --arch noarch \
    --key "${H_KEY:-$tmp/pinned.asc}" --fingerprint "${H_FPR:-$PINNED_FPR}" "$@" > "$tmp/log" 2>&1 || rc=$?
  [[ "$rc" == "$expected" ]] || { cat "$tmp/log" >&2; fail "$path: expected rc=$expected, got $rc"; }
}
refused_clean() {  # refused_clean EXPECTED_RC MESSAGE PATH [options]: refusal leaves no trace
  local expected="$1" message="$2" path="$3"; shift 3
  reset_system
  helper "$expected" "$path" "$@"
  grep -Fq -- "$message" "$tmp/log" || { cat "$tmp/log" >&2; fail "$path: missing message '$message'"; }
  ! rpm -q "${H_NAME:-fx-target}" >/dev/null 2>&1 || fail "$path: package installed despite refusal"
  ! key_in_system "$PINNED_FPR" || fail "$path: system keyring modified despite refusal"
  ! ls /tmp/vrpm.* >/dev/null 2>&1 || fail "$path: work directory left behind"
  echo "  ok: $path refused ($message)"
}

echo '== cryptographic verification'
reset_system
helper 0 good.rpm
rpm -q fx-target-1.0-1.noarch >/dev/null || fail 'good package not installed'
key_in_system "$PINNED_FPR" || fail 'pinned key not imported after a valid verification'
grep -Fq 'inventory diff and digests match' "$tmp/log" || fail 'post-install proof not reported'
grep -Fq '@stored_transaction(@commandline)' "$tmp/log" || fail 'installation did not replay the stored transaction'
echo '  ok: pinned signature installs through the stored DNF5 transaction'
refused_clean 11 'no header signature by the pinned key' unsigned.rpm
refused_clean 11 'NOKEY' other.rpm
rpmkeys --import "$tmp/other.asc"   # the rogue key is trusted SYSTEM-wide...
helper 11 other.rpm                  # ...but never by the isolated keyring
grep -Fq NOKEY "$tmp/log" || fail 'rogue key in the system keyring was used'
rpmkeys --delete "${OTHER_FPR,,}" >/dev/null
echo '  ok: a key present only in the system keyring is ignored'
refused_clean 11 'BAD' altered.rpm
H_FPR="$OTHER_FPR" refused_clean 11 "expected exactly $OTHER_FPR" good.rpm
H_KEY="$tmp/both.asc" refused_clean 11 'expected exactly' good.rpm
printf 'not a key\n' > "$tmp/garbage.asc"
H_KEY="$tmp/garbage.asc" refused_clean 11 'not an OpenPGP key' good.rpm
H_VERSION=2.0 refused_clean 11 'unexpected package identity' good.rpm
H_NAME=fx-other refused_clean 11 'unexpected package identity' good.rpm
refused_clean 11 'unexpected release' good.rpm --release 2
refused_clean 10 'not HTTPS end to end' redirect-http/good.rpm
# A header without PAYLOADSHA256 cannot be produced by rpmbuild 6.1: an rpm shim
# blanks that one field of the identity query to prove the helper refuses it.
mkdir -p "$tmp/shim"
{
  printf '#!/usr/bin/env bash\nreal_rpm=%q\n' "$(command -v rpm)"
  cat <<'SHIM'
if [[ " $* " == *" -qp "* && "$*" == *PAYLOADSHA256ALGO* ]]; then
  "$real_rpm" "$@" | awk -F '\t' -v OFS='\t' '{ $7 = "(none)"; print }'
  exit "${PIPESTATUS[0]}"
fi
exec "$real_rpm" "$@"
SHIM
} > "$tmp/shim/rpm"
chmod +x "$tmp/shim/rpm"
PATH="$tmp/shim:$PATH" refused_clean 11 'missing SHA-256 PAYLOADSHA256' good.rpm
reset_system; helper 0 redirect-https/good.rpm; echo '  ok: HTTPS-to-HTTPS redirect accepted'
refused_clean 10 'download failed' missing.rpm
refused_clean 10 'download failed' big.rpm --max-bytes 200000

echo '== argument validation (nothing is downloaded)'
reset_system
for args in "--url http://localhost/x.rpm --allowed-url http://localhost/x.rpm" \
            "--url $BASE/good.rpm --allowed-url $BASE/other.rpm" \
            "--url $BASE/a/../good.rpm --allowed-url $BASE/a/../good.rpm" \
            "--url https://user@localhost/good.rpm --allowed-url https://user@localhost/good.rpm"; do
  rc=0
  # shellcheck disable=SC2086  # deliberate word splitting of the option list
  verified_local_rpm_install $args --name fx-target --version 1.0 --arch noarch \
    --key "$tmp/pinned.asc" --fingerprint "$PINNED_FPR" > "$tmp/log" 2>&1 || rc=$?
  [[ "$rc" == 2 ]] || fail "invalid call accepted: $args (rc=$rc)"
done
rc=0; verified_local_rpm_install --url "$BASE/good.rpm" --allowed-url "$BASE/good.rpm" --name fx-target \
  --version 1.0 --arch noarch --key "$tmp/pinned.asc" --fingerprint "${PINNED_FPR,,}" >/dev/null 2>&1 || rc=$?
[[ "$rc" == 2 ]] || fail 'lower-case or short fingerprint accepted'
rc=0; verified_local_rpm_install --url "$BASE/good.rpm" --allowed-url "$BASE/good.rpm" --name fx-target \
  --version 1.0 --arch noarch --key "$tmp/pinned.asc" >/dev/null 2>&1 || rc=$?
[[ "$rc" == 2 ]] || fail 'missing fingerprint accepted'
echo '  ok: malformed URLs, unapproved URLs and incomplete pins are refused'

echo '== transaction control'
reset_system
rpm -i --nodeps --nosignature "$tmp/out/fx-target-1.0.noarch.rpm"
H_VERSION=2.0 helper 12 target2.rpm
grep -Fq 'already installed' "$tmp/log" || fail 'upgrade not refused'
rpm -q fx-target-1.0-1.noarch >/dev/null || fail 'refused upgrade changed the system'
echo '  ok: upgrade of an installed package refused'
reset_system
rpm -i --nosignature "$tmp/out/fx-victim-1.0.noarch.rpm"
H_NAME=fx-obsoleter helper 12 obsoleter.rpm
grep -Fq 'expected exactly one package' "$tmp/log" || { cat "$tmp/log" >&2; fail 'removal through Obsoletes not refused'; }
rpm -q fx-victim >/dev/null || fail 'obsoleted package was removed'
! key_in_system "$PINNED_FPR" || fail 'system keyring modified by a refused transaction'
echo '  ok: a transaction that removes a package is refused before execution'
reset_system
H_NAME=fx-needs helper 12 needs.rpm
grep -Fq 'could not resolve a transaction' "$tmp/log" || fail 'missing dependency not refused'
# Even when an enabled system repository offers the dependency, the helper uses none.
mkdir -p "$tmp/localrepo"; cp "$tmp/out/fx-dep-1.0.noarch.rpm" "$tmp/localrepo/"
createrepo_c --quiet "$tmp/localrepo" >/dev/null
printf '[vrpm-fixture]\nname=fixture\nbaseurl=file://%s/localrepo\nenabled=1\ngpgcheck=0\n' "$tmp" > /etc/yum.repos.d/vrpm-fixture.repo
H_NAME=fx-needs helper 12 needs.rpm
grep -Fq 'could not resolve a transaction' "$tmp/log" || { cat "$tmp/log" >&2; fail 'a system repository took part in the transaction'; }
rm -f /etc/yum.repos.d/vrpm-fixture.repo
rpm -q fx-dep >/dev/null 2>&1 && fail 'dependency installed from a repository'
echo '  ok: a dependency outside the transaction is refused (no repository is ever enabled)'

# Component level: real DNF5 JSON with an extra package, a stale transaction, a substituted file.
reset_system
work="$(vrpm_make_workdir)"
cp "$tmp/out/fx-needs-1.0.noarch.rpm" "$tmp/out/fx-dep-1.0.noarch.rpm" "$work/"
vrpm_dnf "$work" install --store "$work/txn-extra" -- "$work/fx-needs-1.0.noarch.rpm" "$work/fx-dep-1.0.noarch.rpm" >/dev/null
if vrpm_validate_transaction "$work/txn-extra/transaction.json" fx-needs-1.0-1.noarch fx-needs-1.0.noarch.rpm 2>"$tmp/log"; then
  fail 'stored transaction with an extra package accepted'
fi
grep -Fq 'expected exactly one package' "$tmp/log" || fail 'extra package not reported'
echo '  ok: an extra package in the stored DNF5 transaction is refused'
for mutation in action:Upgrade reason:Dependency nevra:fx-target-1.0-2.noarch repo_id:fedora extra-key extra-top; do
  python3 - "$work/txn-extra/transaction.json" "$work/mut.json" "$mutation" <<'PY'
import json, sys
src, dst, mutation = sys.argv[1:4]
data = json.load(open(src))
item = {"nevra": "fx-target-1.0-1.noarch", "action": "Install", "reason": "User",
        "repo_id": "@stored_transaction(@commandline)", "package_path": "./packages/fx-target-1.0.noarch.rpm"}
if ":" in mutation:
    key, value = mutation.split(":", 1); item[key] = value
elif mutation == "extra-key":
    item["comps"] = True
data["rpms"] = [item]
if mutation == "extra-top":
    data["groups"] = []
json.dump(data, open(dst, "w"))
PY
  if vrpm_validate_transaction "$work/mut.json" fx-target-1.0-1.noarch fx-target-1.0.noarch.rpm 2>/dev/null; then
    fail "transaction mutation accepted: $mutation"
  fi
done
echo '  ok: Upgrade, Dependency reason, other NEVRA, other repository and unknown fields are refused'
cp "$tmp/out/fx-target-1.0.noarch.rpm" "$work/fx-target-1.0.noarch.rpm"
vrpm_dnf "$work" install --store "$work/txn" -- "$work/fx-target-1.0.noarch.rpm" >/dev/null
vrpm_validate_transaction "$work/txn/transaction.json" fx-target-1.0-1.noarch fx-target-1.0.noarch.rpm ||
  fail 'valid stored transaction refused'
mkdir "$work/txn/packages"; cp "$work/fx-target-1.0.noarch.rpm" "$work/txn/packages/"
rpmkeys --import "$tmp/pinned.asc"
rpm -i --nosignature "$tmp/out/fx-target-1.0.noarch.rpm"   # state changes after validation
if vrpm_dnf "$work" replay -- "$work/txn" >/dev/null 2>&1; then fail 'stale stored transaction replayed'; fi
echo '  ok: a stored transaction is not replayed once the system changed'
rpm -e fx-target
cp "$tmp/out/fx-dep-1.0.noarch.rpm" "$work/txn/packages/fx-target-1.0.noarch.rpm"  # substitution
sha="$(sha256sum "$work/fx-target-1.0.noarch.rpm" | awk '{print $1}')"
if vrpm_seal_intact "$work/txn/packages/fx-target-1.0.noarch.rpm" "$sha"; then fail 'substituted file passed the seal'; fi
if vrpm_dnf "$work" replay -- "$work/txn" >/dev/null 2>&1; then fail 'dnf5 replay accepted a substituted file'; fi
rpm -q fx-target fx-dep >/dev/null 2>&1 && fail 'substituted file installed'
echo '  ok: substitution after verification is caught by the seal and by dnf5 replay'
cp "$work/fx-target-1.0.noarch.rpm" "$work/txn/packages/fx-target-1.0.noarch.rpm"
vrpm_inventory > "$work/before"
vrpm_dnf "$work" replay -- "$work/txn" >/dev/null
rpm -i --nosignature "$tmp/out/fx-dep-1.0.noarch.rpm"       # divergence outside the transaction
vrpm_inventory > "$work/after"
header="$(rpm -q --qf '%{SHA256HEADER}' fx-target)"; payload="$(rpm -q --qf '%{PAYLOADSHA256}' fx-target)"
rc=0; vrpm_check_post_install "$work/before" "$work/after" fx-target-1.0-1.noarch "$header" "$payload" 2>"$tmp/log" || rc=$?
[[ "$rc" == 14 ]] || fail "post-install divergence not detected (rc=$rc)"
rpm -e fx-dep
vrpm_inventory > "$work/after"
vrpm_check_post_install "$work/before" "$work/after" fx-target-1.0-1.noarch "$header" "$payload" ||
  fail 'exact post-install inventory refused'
# Each divergence is checked alone, so that every branch of the check is exercised.
rc=0; vrpm_check_post_install "$work/before" "$work/after" fx-target-1.0-1.noarch "x${header:1}" "$payload" 2>"$tmp/log" || rc=$?
[[ "$rc" == 14 ]] || fail 'installed header digest mismatch not detected'
rc=0; vrpm_check_post_install "$work/before" "$work/after" fx-target-1.0-1.noarch "$header" "x${payload:1}" 2>"$tmp/log" || rc=$?
{ [[ "$rc" == 14 ]] && grep -Fq 'installed digests differ from the sealed file' "$tmp/log"; } ||
  fail 'installed payload digest mismatch not detected'
{ cat "$work/before"; printf 'fx-gone-1.0-1.noarch\t%064d\n' 0; } | LC_ALL=C sort > "$work/before-gone"
rc=0; vrpm_check_post_install "$work/before-gone" "$work/after" fx-target-1.0-1.noarch "$header" "$payload" 2>"$tmp/log" || rc=$?
{ [[ "$rc" == 14 ]] && grep -Fq 'packages removed or replaced: fx-gone-1.0-1.noarch' "$tmp/log"; } ||
  fail 'package removed during the transaction not detected'
rm -rf -- "$work"
echo '  ok: post-install inventory and digest divergences are reported (rc=14)'

echo '== dependency fallback (rpm -i --nodeps)'
reset_system
mkdir -p /usr/share/vrpm-fixture-dir
H_NAME=fx-fallback H_VERSION=45 helper 12 fallback.rpm
grep -Fq 'could not resolve' "$tmp/log" || fail 'fallback ran without being declared'
reset_system
H_NAME=fx-fallback H_VERSION=45 helper 0 fallback.rpm \
  --fallback-nodeps-require /usr/share/vrpm-fixture-dir/ --fallback-nodeps-require 'system-release(45)'
grep -Fq 'dependency fallback' "$tmp/log" || fail 'fallback not announced'
rpm -q fx-fallback >/dev/null || fail 'legitimate fallback did not install'
echo '  ok: the declared dnf5 trailing-slash case installs through the verified fallback'
H_NAME=fx-fallback-other H_VERSION=45 refused_clean 12 'differ from the declared fallback case' fallback-other.rpm \
  --fallback-nodeps-require /usr/share/vrpm-fixture-dir/ --fallback-nodeps-require 'system-release(45)'
rmdir /usr/share/vrpm-fixture-dir
H_NAME=fx-fallback H_VERSION=45 refused_clean 12 'is not present' fallback.rpm \
  --fallback-nodeps-require /usr/share/vrpm-fixture-dir/ --fallback-nodeps-require 'system-release(45)'
H_NAME=fx-fallback H_VERSION=45 refused_clean 11 'NOKEY' other.rpm \
  --fallback-nodeps-require /usr/share/vrpm-fixture-dir/ --fallback-nodeps-require 'system-release(45)'
reset_system

echo '== key copy, key gate and error classification'
# shim DIR TOOL BODY: a wrapper around the real TOOL; BODY runs first and sees "$@".
shim() {
  local dir="$tmp/shim-$1" real
  real="$(command -v "$2")"
  mkdir -p "$dir"
  { printf '#!/usr/bin/env bash\nreal=%q\ntmp=%q\n' "$real" "$tmp"; printf '%s\n' "$3"; printf 'exec "$real" "$@"\n'; } > "$dir/$2"
  chmod +x "$dir/$2"
  printf '%s\n' "$dir"
}
keys_snapshot() { LC_ALL=C rpmkeys --list | awk 'NF { print tolower($1) }' | LC_ALL=C sort; }

# 1. The original key file is replaced by another key once the private copy is taken
#    (during the download): only that sealed copy is verified and imported, so the other
#    key is neither used for the signature check nor imported.
reset_system
cp "$tmp/pinned.asc" "$tmp/swap.asc"
dir="$(shim swap curl 'cp "$tmp/other.asc" "$tmp/swap.asc"')"
PATH="$dir:$PATH" H_KEY="$tmp/swap.asc" helper 0 good.rpm
cmp -s "$tmp/swap.asc" "$tmp/other.asc" || fail 'key substitution did not happen in the test'
key_in_system "$PINNED_FPR" || fail 'verified key copy not imported'
! key_in_system "$OTHER_FPR" || fail 'substituted key file was imported'
grep -Fq "pinned key imported into the system keyring: ${PINNED_FPR,,}" "$tmp/log" || fail 'key import not reported'
echo '  ok: the key imported is the verified private copy, not the original file'

# 2. The private copy is altered after verification: refused before any keyring change.
dir="$(shim alter dnf5 'if [[ " $* " == *" --store "* ]]; then for c in /tmp/vrpm.*/key/pinned.asc; do cp "$tmp/other.asc" "$c"; done; fi')"
PATH="$dir:$PATH" refused_clean 12 'private copy of the pinned key changed after verification; system keyring unchanged' good.rpm
! key_in_system "$OTHER_FPR" || fail 'altered key copy was imported'

# 3. The RPM simulation of the fallback fails: refused before any keyring change.
mkdir -p /usr/share/vrpm-fixture-dir
dir="$(shim rpmtest rpm 'if [[ " $* " == *" --test "* ]]; then exit 1; fi')"
PATH="$dir:$PATH" H_NAME=fx-fallback H_VERSION=45 refused_clean 12 'rpm --test refused the fallback installation; system keyring unchanged' fallback.rpm \
  --fallback-nodeps-require /usr/share/vrpm-fixture-dir/ --fallback-nodeps-require 'system-release(45)'
rmdir /usr/share/vrpm-fixture-dir

# 4. The RPM inventory cannot be read: refused before any keyring change.
dir="$(shim qa rpm 'if [[ " $* " == *" -qa "* ]]; then exit 1; fi')"
PATH="$dir:$PATH" refused_clean 12 'cannot read the RPM inventory; system keyring unchanged' good.rpm

# 5. The last seal check (after the key gate) fails. Key missing before: it was imported,
#    so the code is 15 and the message says so; the key is kept (no dangerous rollback).
seal_shim="$(shim seal sha256sum 'case "$*" in */transaction/packages/*)
  n=$(( $(cat "$tmp/seal.count" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$tmp/seal.count"
  if (( n == 2 )); then echo "0000000000000000000000000000000000000000000000000000000000000000  ${!#}"; exit 0; fi ;;
esac')"
reset_system; rm -f "$tmp/seal.count"
PATH="$seal_shim:$PATH" helper 15 good.rpm
grep -Fq 'sealed file changed after verification; the pinned key imported into the system keyring is kept; no package was installed' "$tmp/log" ||
  { cat "$tmp/log" >&2; fail 'late seal failure not classified as a keyring change'; }
! rpm -q fx-target >/dev/null 2>&1 || fail 'package installed after a late seal failure'
key_in_system "$PINNED_FPR" || fail 'code 15 reported but the key is not in the system keyring'
! ls /tmp/vrpm.* >/dev/null 2>&1 || fail 'work directory left behind after code 15'
echo '  ok: a refusal after the key import is code 15 and states that the key is kept'
#    Key already present: the same failure changed nothing, so it stays code 12.
rpmkeys --import "$tmp/pinned.asc"; rm -f "$tmp/seal.count"
PATH="$seal_shim:$PATH" helper 12 good.rpm
grep -Fq 'sealed file changed after verification; system keyring unchanged' "$tmp/log" ||
  { cat "$tmp/log" >&2; fail 'late seal failure with a pre-existing key misclassified'; }
key_in_system "$PINNED_FPR" || fail 'pre-existing pinned key removed'
echo '  ok: with the key already trusted, the same refusal is code 12 (nothing changed)'

# 6. The key import itself fails: code 15 (the keyring may have changed).
reset_system
dir="$(shim import rpmkeys 'if [[ " $* " == *" --import "* && " $* " != *" --dbpath "* ]]; then exit 1; fi')"
PATH="$dir:$PATH" helper 15 good.rpm
grep -Fq 'importing the pinned key failed; the system keyring may have changed; no package was installed' "$tmp/log" ||
  fail 'import failure not classified as code 15'
! rpm -q fx-target >/dev/null 2>&1 || fail 'package installed after an import failure'
echo '  ok: a failed key import is code 15'
#    The import adds a key that was not missing: the keyring change is refused (code 15).
reset_system
dir="$(shim extra rpmkeys 'if [[ " $* " == *" --import "* && " $* " != *" --dbpath "* ]]; then "$real" --import "$tmp/other.asc"; fi')"
PATH="$dir:$PATH" helper 15 good.rpm
grep -Fq "system keyring gained" "$tmp/log" || { cat "$tmp/log" >&2; fail 'unexpected keyring gain not refused'; }
! rpm -q fx-target >/dev/null 2>&1 || fail 'package installed after an unexpected keyring change'
echo '  ok: a keyring that gains anything but the missing pinned key is code 15'

# 7. Pre-existing keys (the pinned one and an unrelated one) are kept, and not re-imported.
reset_system
rpmkeys --import "$tmp/pinned.asc"; rpmkeys --import "$tmp/other.asc"
keys_snapshot > "$tmp/keys.pre"
helper 11 altered.rpm
keys_snapshot | cmp -s - "$tmp/keys.pre" || fail 'keyring changed by a refusal'
helper 0 good.rpm
keys_snapshot | cmp -s - "$tmp/keys.pre" || fail 'keyring changed although the pinned key was already present'
! grep -Fq 'pinned key imported' "$tmp/log" || fail 'pre-existing pinned key imported again'
echo '  ok: pre-existing keys are kept and never re-imported'

# 8. The keyring changes during the execution: divergence (code 14).
reset_system
dir="$(shim rogue dnf5 'if [[ " $* " == *" replay "* ]]; then rpmkeys --import "$tmp/other.asc"; fi')"
PATH="$dir:$PATH" helper 14 good.rpm
grep -Fq 'the system keyring changed during the installation' "$tmp/log" || fail 'keyring change during execution not detected'
echo '  ok: a keyring change during the execution is a divergence (code 14)'
reset_system

echo 'verified rpm F45 behavior: PASS (fixture packages only; official packages are not covered here)'
