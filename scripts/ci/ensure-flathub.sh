#!/usr/bin/env bash
# CI-only Flathub bootstrap: official HTTPS descriptors, then the descriptor
# distributed in Fedora's signed RPM. Documented university caches can transport
# the same signed Flathub data in CI; never import a mirror key or disable GPG.
# https://mirror.sjtu.edu.cn/docs/flathub
# https://mirrors.ustc.edu.cn/help/flathub.html
set -Eeuo pipefail
export LC_ALL=C
verify_apps=false
case "$#:$*" in
  0:) ;;
  1:--verify-apps) verify_apps=true ;;
  *) echo 'Usage: bash scripts/ci/ensure-flathub.sh [--verify-apps]' >&2; exit 2 ;;
esac
command -v flatpak >/dev/null 2>&1 || { echo 'flatpak missing' >&2; exit 1; }

remote_valid() {
  local inventory expected="${1:-primary}"
  inventory="$(flatpak remotes --system --columns=name,url,options)" || return 1
  awk -v expected="$expected" '$1=="flathub" &&
       ((expected=="primary" && $2 ~ /^https:\/\/(dl[.])?flathub[.]org\/repo\/?$/) ||
        (expected!="primary" && ($2==expected || $2==expected "/"))) &&
       $0 !~ /no-gpg-verify|disabled/ {found++} END {exit found!=1}' <<<"$inventory"
}

# Match transport errors only, never missing refs, certificate failures or
# signature failures. A cache changes the transport, not the trust anchor.
transport_error() {
  local message="$1"
  if grep -Eiq 'signature verification failed|invalid signature|bad signature|GPG|certificate|public key' <<<"$message"; then
    return 1
  fi
  grep -Eq 'While fetching https://.*: \[(6|7|28|47|56)\] |Number of redirects hit maximum amount|Could not resolve hostname' <<<"$message"
}

verify_transport() {
  local error endpoint
  local -a caches=(
    https://mirror.sjtu.edu.cn/flathub
    https://mirrors.ustc.edu.cn/flathub
  )
  if ! $verify_apps; then return 0; fi
  if error="$(flatpak remote-info --system flathub com.bitwarden.desktop 2>&1)"; then
    echo 'Flathub primary transport: real application ref resolved'
    return 0
  fi
  printf '%s\n' "$error" >&2
  transport_error "$error" || { echo 'ERROR: non-transport Flathub failure; refusing cache fallback' >&2; return 1; }

  for endpoint in "${caches[@]}"; do
    echo "::warning::Trying documented Flathub cache $endpoint (CI only, original signing key)" >&2
    if ! error="$(flatpak remote-modify --system --url="$endpoint" flathub 2>&1)"; then
      printf '%s\n' "$error" >&2
      transport_error "$error" || return 1
      continue
    fi
    remote_valid "$endpoint" || { echo 'ERROR: cache remote URL or GPG policy invalid' >&2; return 1; }
    if error="$(flatpak remote-info --system flathub com.bitwarden.desktop 2>&1)"; then
      echo "Flathub cache transport: real application ref resolved via $endpoint"
      return 0
    fi
    printf '%s\n' "$error" >&2
    transport_error "$error" || return 1
  done
  echo 'ERROR: all documented Flathub transports unavailable; preflight fails closed' >&2
  return 1
}

urls=(
  https://dl.flathub.org/repo/flathub.flatpakrepo
  https://flathub.org/repo/flathub.flatpakrepo
)
for attempt in 1 2 3 4; do
  url="${urls[$(((attempt - 1) % 2))]}"
  if flatpak remote-add --if-not-exists --system flathub "$url" && remote_valid; then
    echo "Flathub system remote available (official HTTPS, attempt $attempt)"
    verify_transport
    exit 0
  fi
  if (( attempt < 4 )); then
    echo "::warning::Flathub bootstrap failed ($attempt/4); retrying an official endpoint" >&2
    sleep $((attempt * 5))
  fi
done

# Fedora supplies the repository URL and public signing key in this package.
# Only Fedora repositories may supply it; the descriptor is not fetched from
# the broken CDN. Subsequent remote-info calls still validate real app refs.
echo '::warning::Official online descriptors unavailable; trying signed Fedora package' >&2
if command -v dnf >/dev/null 2>&1 &&
   dnf -y --repo=fedora --repo=updates --setopt=gpgcheck=1 install fedora-flathub-remote; then
  descriptor="$(rpm -ql fedora-flathub-remote | grep -E '/fedora-third-party/conf[.]d/fedora-flathub[.]flatpakrepo$')" || descriptor=''
  if [[ -f "$descriptor" && -r "$descriptor" ]] &&
     grep -Ex 'Url=https://(dl[.])?flathub[.]org/repo/?' "$descriptor" >/dev/null &&
     grep -E '^GPGKey=[A-Za-z0-9+/=]+$' "$descriptor" >/dev/null &&
     flatpak remote-add --if-not-exists --system flathub "$descriptor" &&
     remote_valid; then
    echo 'Flathub system remote available (signed Fedora RPM descriptor)'
    verify_transport
    exit 0
  fi
fi
echo 'ERROR: Flathub unavailable via all approved descriptors; preflight fails closed' >&2
exit 1
