#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
source "$ROOT/lib/mutations.sh"
log_error() { :; }
run_mutating() { printf '%s\n' "$*" >> "$tmp/calls"; return "${test_command_rc:-0}"; }
rc=0
install_manifest_packages TEST "$tmp/missing" || rc=$?
[[ "$rc" == 60 && ! -e "$tmp/calls" ]]
printf '# empty manifest\n\n' > "$tmp/empty"
install_manifest_packages TEST "$tmp/empty"
[[ ! -e "$tmp/calls" ]]
printf '# packages\npython3\njq\n' > "$tmp/packages"
install_manifest_packages TEST "$tmp/packages"
[[ "$(cat "$tmp/calls")" == 'TEST sudo dnf -y install python3 jq' ]]
test_command_rc=43
rc=0
install_manifest_packages TEST "$tmp/packages" || rc=$?
[[ "$rc" == 43 ]]
# Source module: failed/empty inventories are never proof of a clean GPU stack.
source "$ROOT/lib/constants.sh"
source "$ROOT/modules/system/04_package_sources.sh"
is_true() { [[ "$1" == true ]]; }
dnf() { printf '%s\n' "${TEST_REPOS:-}"; return "${TEST_REPOS_RC:-0}"; }
# flatpak remotes: TEST_REMOTES is the system remote inventory (disabled remotes are not listed).
TEST_REMOTES=$'flathub\thttps://dl.flathub.org/repo/\tsystem'
flatpak() { [[ "$*" == 'remotes --system --columns=name,url,options' ]] || return 99; printf '%s\n' "$TEST_REMOTES"; return "${TEST_REMOTES_RC:-0}"; }
DRY_RUN=false
TEST_REPOS='fedora Fedora 45 enabled' system_sources_postcheck
for repo_case in empty failed forbidden; do
  TEST_REPOS='fedora Fedora 45 enabled'
  TEST_REPOS_RC=0
  case "$repo_case" in
    empty) TEST_REPOS='' ;;
    failed) TEST_REPOS_RC=1 ;;
    forbidden) TEST_REPOS='copr:mesa-git enabled' ;;
  esac
  rc=0
  system_sources_postcheck || rc=$?
  [[ "$rc" == "$EXIT_POSTCHECK_FAILED" ]]
done
unset TEST_REPOS TEST_REPOS_RC
DRY_RUN=true TEST_REPOS_RC=1 system_sources_postcheck

# Flathub must be one enabled, official, GPG-verified system remote after APPLY.
for remote_case in missing failed unofficial nogpg duplicate; do
  saved="$TEST_REMOTES"; TEST_REMOTES_RC=0
  case "$remote_case" in
    missing) TEST_REMOTES=$'fedora\toci+https://registry.fedoraproject.org\tsystem' ;;
    failed) TEST_REMOTES_RC=1 ;;
    unofficial) TEST_REMOTES=$'flathub\thttps://mirror.example.org/flathub\tsystem' ;;
    nogpg) TEST_REMOTES=$'flathub\thttps://dl.flathub.org/repo/\tsystem,no-gpg-verify' ;;
    duplicate) TEST_REMOTES="$saved"$'\n'"$saved" ;;
  esac
  rc=0
  TEST_REPOS='fedora Fedora 45 enabled' system_sources_postcheck || rc=$?
  [[ "$rc" == "$EXIT_POSTCHECK_FAILED" ]] || { echo "package sources: Flathub $remote_case accepted (rc=$rc)" >&2; exit 1; }
  TEST_REMOTES="$saved"; TEST_REMOTES_RC=0
done
ENABLE_FLATHUB=false TEST_REMOTES_RC=1 TEST_REPOS='fedora Fedora 45 enabled' system_sources_postcheck

# A failed Flatpak package installation must not proceed to remote-add.
ENABLE_RPMFUSION=false ENABLE_FLATHUB=true
: > "$tmp/calls"
test_command_rc=43
rc=0
system_sources_apply || rc=$?
[[ "$rc" == "$EXIT_APPLY_FAILED" && "$(wc -l < "$tmp/calls")" == 1 ]]
[[ "$(cat "$tmp/calls")" == 'SYSTEM sudo dnf -y install flatpak' ]]
# A remote left disabled by Fedora's first-boot choice is enabled explicitly.
: > "$tmp/calls"
test_command_rc=0
system_sources_apply
[[ "$(paste -sd'|' "$tmp/calls")" == 'SYSTEM sudo dnf -y install flatpak|SYSTEM flatpak remote-add --system --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo|SYSTEM flatpak remote-modify --system --enable flathub' ]] \
  || { echo "package sources: unexpected Flathub apply: $(paste -sd'|' "$tmp/calls")" >&2; exit 1; }
echo 'package manifest behavior: PASS'
