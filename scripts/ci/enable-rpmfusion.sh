#!/usr/bin/env bash
set -Eeuo pipefail

# CI-only RPM Fusion bootstrap for the requested Fedora release. MirrorManager remains the primary
# endpoint; download1.rpmfusion.org is the official direct fallback when a
# selected mirror/CDN is temporarily unreachable.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
release="${RPMFUSION_FEDORA_RELEASE:-45}"
attempts="${RPMFUSION_BOOTSTRAP_ATTEMPTS:-3}"

[[ "$release" =~ ^[0-9]+$ ]] || { echo "Invalid Fedora release: $release" >&2; exit 2; }
[[ "$attempts" =~ ^[1-9][0-9]*$ ]] || { echo "Invalid retry count: $attempts" >&2; exit 2; }

if command -v rpm >/dev/null 2>&1; then
  runtime_release="$(rpm -E '%fedora' 2>/dev/null || true)"
  if [[ "$runtime_release" =~ ^[0-9]+$ && "$runtime_release" != "$release" ]]; then
    echo "RPM Fusion bootstrap release mismatch: runtime Fedora=$runtime_release requested=$release" >&2
    exit 1
  fi
fi

install_release() {
  local channel="$1"
  local package="rpmfusion-${channel}-release"
  local filename="${package}-${release}.noarch.rpm"
  local attempt url rc
  local -a endpoints=(
    "https://mirrors.rpmfusion.org/${channel}/fedora/${filename}"
    "https://download1.rpmfusion.org/${channel}/fedora/${filename}"
  )

  if rpm -q "$package" >/dev/null 2>&1; then
    echo "$package already installed"
    return 0
  fi

  for ((attempt = 1; attempt <= attempts; attempt++)); do
    for url in "${endpoints[@]}"; do
      echo "RPM Fusion ${channel}: cycle ${attempt}/${attempts} via ${url}"
      # Shared with production: verified download, isolated signature check, stored DNF5 transaction.
      rc=0
      timeout 150 bash "$ROOT/scripts/packages/install-rpmfusion-release.sh" "$release" "$channel" "$url" || rc=$?
      case "$rc" in
        0) rpm -q "$package"; return 0 ;;
        # 13/14/15: the installation failed mid-way, diverged or stopped after the key
        # import; never retry over it.
        13|14|15) echo "RPM Fusion ${channel}: installation diverged (rc=$rc); not retrying" >&2; return "$rc" ;;
      esac
    done
    if ((attempt < attempts)); then
      sleep $((attempt * 5))
    fi
  done

  echo "RPM Fusion ${channel}: all official bootstrap endpoints failed" >&2
  return 1
}

# The verified installer validates the stored DNF5 transaction with python3,
# which minimal Fedora containers lack (Workstation ships it). It comes from the
# signed Fedora repositories, before any third-party repository exists.
if ! command -v python3 >/dev/null 2>&1; then
  dnf -y install python3
fi

install_release free
install_release nonfree

rpm -q rpmfusion-free-release rpmfusion-nonfree-release
repos="$(dnf repolist --all)"
grep -Fq 'rpmfusion-free' <<<"$repos"
grep -Fq 'rpmfusion-nonfree' <<<"$repos"

echo 'RPM Fusion bootstrap: PASS'
