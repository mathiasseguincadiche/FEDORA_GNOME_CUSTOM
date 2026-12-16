#!/usr/bin/env bash
# Stable Fedora repositories in production; testing is an explicit QEMU-only candidate input.
# Production installs the qualified builds from the verified local cache
# (lib/gnome_rpm_cache.sh): --fetch fills it, --cache-check proves it read-only.
set -Eeuo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
helper="$root/scripts/gnome/fedora45-rpm-extensions.py"
load_cache() {
  # shellcheck source=lib/gnome_rpm_cache.sh
  source "$root/lib/gnome_rpm_cache.sh"
}
specs="$(python3 "$helper" --specs)"
mapfile -t packages <<<"$specs"
repos=(--disablerepo='*' --enablerepo=fedora --enablerepo=updates)
case "${1:-}" in
  --stable-check)
    # No installation: promotion proves the pinned RPMs are published in the stable
    # repositories without updates-testing. An empty repoquery is never a proof.
    available="$(dnf5 --releasever=45 "${repos[@]}" --refresh repoquery --qf '%{name}-%{version}-%{release}\n' "${packages[@]}")" || {
      echo 'Cannot read the Fedora 45 fedora/updates repositories to check the pinned extension RPMs.' >&2
      exit 1
    }
    missing=0
    for package in "${packages[@]}"; do
      grep -Fxq "$package" <<<"$available" || { echo "Pinned RPM no longer published in fedora/updates: $package" >&2; missing=1; }
    done
    exit "$missing" ;;
  --fetch)
    # Explicit, separate from the dry-run: the only mode that downloads.
    load_cache; rc=0; grc_fetch "$root" || rc=$?
    exit "$rc" ;;
  --cache-check)
    # Dry-run and APPLY gate: read-only, no network.
    load_cache; rc=0; grc_check "$root" || rc=$?
    exit "$rc" ;;
  --lab-testing)
    [[ "$root" == /opt/fgc-lab/repo && "$(hostname)" == fgc-fedora-ci && -e /etc/fgc-ci-lab ]] || exit 50
    case "$(systemd-detect-virt)" in kvm|qemu) ;; *) exit 50;; esac
    repos+=(--enablerepo=updates-testing)
    [[ "$EUID" == 0 ]] || { echo 'RPM installation requires root.' >&2; exit 50; }
    grep -Eq '^VERSION_ID="?45"?$' /etc/os-release || exit 50
    dnf5 "${repos[@]}" --setopt=gpgcheck=1 -y install "${packages[@]}"
    python3 "$helper" --verify
    exit 0 ;;
  '') python3 "$root/scripts/development/fedora-profile.py" validate "$root" 45 ;;
  *) exit 2 ;;
esac
[[ "$EUID" == 0 ]] || { echo 'RPM installation requires root.' >&2; exit 50; }
grep -Eq '^VERSION_ID="?45"?$' /etc/os-release || exit 50
load_cache; rc=0; grc_install "$root" || rc=$?
(( rc == 0 )) || exit "$rc"
python3 "$helper" --verify
