#!/usr/bin/env bash
# CI-only Flathub bootstrap: official HTTPS descriptors, then the descriptor
# distributed in Fedora's signed RPM. No unsigned mirror or fake success.
set -Eeuo pipefail
if (($#)); then echo 'Usage: bash scripts/ci/ensure-flathub.sh' >&2; exit 2; fi
command -v flatpak >/dev/null 2>&1 || { echo 'flatpak missing' >&2; exit 1; }

remote_valid() {
  local inventory
  inventory="$(flatpak remotes --system --columns=name,url,options)" || return 1
  awk '$1=="flathub" && $2 ~ /^https:\/\/(dl[.])?flathub[.]org\/repo\/?$/ &&
       $0 !~ /no-gpg-verify|disabled/ {found++} END {exit found!=1}' <<<"$inventory"
}

urls=(
  https://dl.flathub.org/repo/flathub.flatpakrepo
  https://flathub.org/repo/flathub.flatpakrepo
)
for attempt in 1 2 3 4; do
  url="${urls[$(((attempt - 1) % 2))]}"
  if flatpak remote-add --if-not-exists --system flathub "$url" && remote_valid; then
    echo "Flathub system remote available (official HTTPS, attempt $attempt)"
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
    exit 0
  fi
fi
echo 'ERROR: Flathub unavailable via all approved descriptors; preflight fails closed' >&2
exit 1
