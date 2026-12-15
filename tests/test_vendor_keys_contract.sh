#!/usr/bin/env bash
# Static contract of the pinned vendor keys (F-06). The fingerprints of the committed key
# files are recomputed here with gpg, a tool independent of the rpm keyring used at run
# time; the behaviour (refusals, installation, rotation watch) is proven on a real Fedora
# 45 by tests/test_vendor_keys_f45_behavior.sh.
# shellcheck disable=SC2016  # literal code fragments are matched and run verbatim
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "vendor keys contract: FAIL: $*" >&2; exit 1; }
table="$ROOT/config/keys/vendor-keys.tsv"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
export GNUPGHOME="$tmp/gnupg"; mkdir -m 0700 "$GNUPGHOME"

# 1. No repository file fetches a key over the network; each names one local pinned key.
for repo_file in "$ROOT"/config/repos/*.repo; do
  if grep -Eiq '^[[:space:]]*gpgkey[[:space:]]*=.*(https?|ftp)://' "$repo_file"; then
    fail "$(basename "$repo_file") fetches its key over the network"
  fi
  [[ "$(grep -Ec '^gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-fgc-[a-z0-9-]+$' "$repo_file")" == 1 ]] ||
    fail "$(basename "$repo_file") must declare exactly one local pinned gpgkey"
  grep -Fxq 'gpgcheck=1' "$repo_file" || fail "$(basename "$repo_file") must keep gpgcheck=1"
  if grep -Eq '^(gpgcheck|repo_gpgcheck|pkg_gpgcheck)=0' "$repo_file"; then fail "$(basename "$repo_file") disables a check"; fi
done
grep -Fxq 'repo_gpgcheck=1' "$ROOT/config/repos/tailscale.repo" || fail 'tailscale.repo lost repo_gpgcheck=1'

# 2. One table row per repository file, consistent with it; fingerprints recomputed with gpg.
declare -A seen=()
rows=0
while IFS=$'\t' read -r repo repo_file key installed approved url qualified; do
  [[ -z "$repo" || "$repo" == \#* ]] && continue
  rows=$((rows + 1))
  [[ -n "$qualified" && "$qualified" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || fail "$repo: qualification date missing"
  [[ "$url" =~ ^https://[a-z0-9.-]+/ ]] || fail "$repo: official key URL must be HTTPS"
  [[ -f "$ROOT/$repo_file" && -f "$ROOT/$key" && ! -L "$ROOT/$key" ]] || fail "$repo: missing file"
  grep -Fxq "[$repo]" "$ROOT/$repo_file" || fail "$repo: section [$repo] missing from $repo_file"
  grep -Fxq "gpgkey=file://$installed" "$ROOT/$repo_file" || fail "$repo: $repo_file does not point at $installed"
  seen["$(basename "$repo_file")"]=1
  expected="$(tr ',' '\n' <<< "$approved" | LC_ALL=C sort)"
  while IFS= read -r fpr; do [[ "$fpr" =~ ^[0-9A-F]{40}$ ]] || fail "$repo: malformed fingerprint $fpr"; done <<< "$expected"
  observed="$(gpg --batch --show-keys --with-colons "$ROOT/$key" 2>/dev/null |
    awk -F: '$1 == "pub" { want = 1; next } $1 == "fpr" && want { print $10; want = 0 }' | LC_ALL=C sort)"
  [[ "$observed" == "$expected" ]] || fail "$repo: gpg sees [${observed//$'\n'/ }] in $key, table approves [${expected//$'\n'/ }]"
  grep -Fq "$repo" "$ROOT/docs/SUPPLY_CHAIN.md" || fail "$repo: not documented in docs/SUPPLY_CHAIN.md"
  while IFS= read -r fpr; do
    grep -Fq "$fpr" "$ROOT/docs/SUPPLY_CHAIN.md" || fail "$repo: fingerprint $fpr not documented"
  done <<< "$expected"
done < "$table"
[[ "$rows" == 3 ]] || fail "expected 3 vendor repositories, found $rows"
for repo_file in "$ROOT"/config/repos/*.repo; do
  [[ -n "${seen[$(basename "$repo_file")]:-}" ]] || fail "$(basename "$repo_file") has no pinned key entry"
done
# The Microsoft repository is pinned to the key that signs its packages today (not microsoft-2025).
grep -q $'^code\t.*\tBC528686B50D79E339D3721CEB3E94ADBE1229CF\t' "$table" || fail 'VS Code key pin changed'

# 3. Every installer goes through the verifying script; nothing copies a repository file directly.
if grep -RnE 'install[^|;]*config/repos/' "$ROOT/modules" "$ROOT/scripts" "$ROOT/lib" "$ROOT/.github/workflows" "$ROOT/install.sh" "$ROOT/control.sh"; then
  fail 'a repository file is installed without its key check'
fi
grep -Fq 'install-vendor-repo.sh" code' "$ROOT/modules/applications/41_professional_apps.sh" || fail 'VS Code repository not installed by the verifying script'
grep -Fq 'install-vendor-repo.sh" brave-browser' "$ROOT/modules/applications/41_professional_apps.sh" || fail 'Brave repository not installed by the verifying script'
grep -Fq 'install-vendor-repo.sh" tailscale-stable' "$ROOT/modules/remote/71_remote_network.sh" || fail 'Tailscale repository not installed by the verifying script'
grep -Fq 'vendor_key_check "$REPO_ROOT" code' "$ROOT/modules/applications/41_professional_apps.sh" || fail 'VS Code key not checked in precheck'
grep -Fq 'vendor_key_check "$REPO_ROOT" tailscale-stable' "$ROOT/modules/remote/71_remote_network.sh" || fail 'Tailscale key not checked in precheck'
grep -Fq 'check-vendor-signers.sh code:code brave-browser:brave-browser tailscale-stable:tailscale' \
  "$ROOT/.github/workflows/fedora45-package-preflight.yml" || fail 'weekly rotation watch missing'

# 4. Vendor packages: DNF checks signatures against the GLOBAL keyring, so gpgkey= does not
#    bind a repository to its key. The modules install vendor packages only through the
#    signer-bound path, never with a plain DNF install.
apps="$ROOT/modules/applications/41_professional_apps.sh"; remote="$ROOT/modules/remote/71_remote_network.sh"
grep -Fq 'install-vendor-package.sh" code "${VSCODE_PACKAGE:-code}"' "$apps" || fail 'VS Code not installed through the signer-bound path'
grep -Fq 'install-vendor-package.sh" brave-browser "${BRAVE_PACKAGE:-brave-browser}"' "$apps" || fail 'Brave not installed through the signer-bound path'
grep -Fq 'install-vendor-package.sh" tailscale-stable "$vendor_package"' "$remote" || fail 'Tailscale not installed through the signer-bound path'
if grep -nE 'dnf[^#]*install[^#]*(VSCODE_PACKAGE|BRAVE_PACKAGE|code|brave|tailscale)' "$apps" "$remote"; then
  fail 'a vendor package is installed by a plain DNF command'
fi
if grep -nE 'install_manifest_packages[^#]*packages-remote-vendor' "$remote"; then
  fail 'the vendor manifest is installed by a plain DNF command'
fi
grep -Fq 'install-vendor-package.sh code code' "$ROOT/.github/workflows/fedora45-package-preflight.yml" ||
  fail 'the signer-bound path is not exercised on the official repositories'

# 5. Keys that vendor packages add themselves: a closed, qualified list, one row per
#    (repository, package); each key differs from the repository's approved set.
scriptlet_table="$ROOT/config/keys/vendor-scriptlet-keys.tsv"
[[ -f "$scriptlet_table" && ! -L "$scriptlet_table" ]] || fail 'vendor-scriptlet-keys.tsv missing'
declare -A pair_seen=()
while IFS=$'\t' read -r repo package added url qualified extra; do
  [[ -z "$repo" || "$repo" == \#* ]] && continue
  [[ -z "$extra" && -n "$qualified" && "$qualified" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || fail "scriptlet keys $repo/$package: malformed row"
  [[ "$url" =~ ^https://[a-z0-9.-]+/ ]] || fail "scriptlet keys $repo/$package: official source must be HTTPS"
  [[ "$package" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*$ ]] || fail "scriptlet keys $repo: bad package name"
  [[ -z "${pair_seen[$repo/$package]:-}" ]] || fail "scriptlet keys $repo/$package: duplicate row"
  pair_seen[$repo/$package]=1
  approved="$(awk -F '\t' -v r="$repo" '$1 == r { print $5 }' "$table")"
  [[ -n "$approved" ]] || fail "scriptlet keys: $repo is not a vendor repository"
  IFS=, read -ra fprs <<< "$added"
  (( ${#fprs[@]} > 0 )) || fail "scriptlet keys $repo/$package: no fingerprint"
  for fpr in "${fprs[@]}"; do
    [[ "$fpr" =~ ^[0-9A-F]{40}$ ]] || fail "scriptlet keys $repo/$package: '$fpr' is not a full fingerprint"
    [[ ",$approved," != *",$fpr,"* ]] || fail "scriptlet keys $repo/$package: $fpr is already approved for $repo"
  done
  grep -Fq "$package" "$ROOT/docs/SUPPLY_CHAIN.md" || fail "scriptlet keys $repo/$package: not documented in SUPPLY_CHAIN.md"
done < "$scriptlet_table"
[[ "$(grep -vc '^#' "$scriptlet_table")" == 1 ]] || fail 'vendor-scriptlet-keys.tsv changed: review the list (one reviewed row: brave-browser/brave-keyring)'
grep -Fq 'vendor_scriptlet_keys "$root" "$repo" "$work/names"' "$ROOT/lib/vendor_keys.sh" ||
  fail 'the tolerance is not bound to the packages of the verified transaction'

# 6. RPM Fusion: the URL never reaches DNF or rpm; the verified helper does everything.
rpmfusion="$ROOT/scripts/packages/install-rpmfusion-release.sh"
if grep -nE '\b(dnf5?|rpm)\b[^#]*\$url' "$rpmfusion"; then fail 'an RPM Fusion URL reaches dnf or rpm'; fi
grep -Fq 'verified_local_rpm_install --url "$url"' "$rpmfusion" || fail 'RPM Fusion does not use the verified helper'

echo 'vendor keys contract: PASS'
