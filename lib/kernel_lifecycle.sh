#!/usr/bin/env bash
# Rolling kernel N / N-1 lifecycle helpers.
# Only official unpatched upstream stable Linux is managed (ADR 0015).
# The stable COPR uses its upstream Fedora dependency; both are version-checked.
# One signed Fedora kernel is kept beside N/N-1 as a boot fallback (ADR 0020):
# it is never the GRUB default and retention never removes it.
# REPO_ROOT, STATE_ROOT and project configuration are loaded by engine_bootstrap.

kernel_lifecycle_state_dir() { printf '%s/kernel' "$STATE_ROOT"; }
kernel_lifecycle_state_path() { printf '%s/rolling.env' "$(kernel_lifecycle_state_dir)"; }
kernel_lifecycle_policy_path() { printf '%s/config/kernel-lifecycle.policy' "$REPO_ROOT"; }
kernel_lifecycle_ensure_dir() { mkdir -p "$(kernel_lifecycle_state_dir)"; }
# KERNEL_BOOT_DIR exists for tests; GRUB entries always live in /boot.
kernel_lifecycle_boot_image() { printf '%s/vmlinuz-%s
' "${KERNEL_BOOT_DIR:-/boot}" "$1"; }

kernel_lifecycle_value() {
  local file="$1" key="$2"
  [[ -r "$file" ]] || return 1
  awk -F= -v wanted="$key" '$1==wanted {sub(/^[^=]*=/, ""); print; exit}' "$file"
}

# --- Channel abstraction ---------------------------------------------------

kernel_channel() {
  local channel="${KERNEL_CHANNEL:-vanilla}"
  case "$channel" in
    vanilla) printf '%s\n' "$channel" ;;
    *) return 1 ;;
  esac
}

kernel_channel_label() {
  case "$(kernel_channel)" in
    vanilla) printf 'Kernel Vanilla stable\n' ;;
    *) return 1 ;;
  esac
}

kernel_channel_copr() {
  case "$(kernel_channel)" in
    vanilla) printf '%s\n' "${KERNEL_VANILLA_COPR:-@kernel-vanilla/stable}" ;;
    *) return 1 ;;
  esac
}

# Match the exact stable channel; RC and linux-next repositories are excluded.
kernel_channel_repo_pattern() {
  printf '%s\n' '(^|:)group_kernel-vanilla:stable$'
}

kernel_channel_core_package() {
  case "$(kernel_channel)" in
    vanilla) printf 'kernel-core\n' ;;
    *) return 1 ;;
  esac
}

kernel_channel_packages() {
  case "$(kernel_channel)" in
    vanilla) printf '%s\n' kernel kernel-core kernel-modules kernel-modules-core kernel-modules-extra ;;
    *) return 1 ;;
  esac
}

kernel_channel_optional_packages() {
  case "$(kernel_channel)" in
    vanilla) printf '%s\n' perf python3-perf ;;
  esac
  return 0
}

# A final vanilla build: numeric release that does not start with 0 (Fedora
# numbers pre-releases 0.rcN..., and linux-next builds 0.0.next...).
kernel_channel_release_matches() {
  [[ "$1" =~ ^[0-9]+[.][0-9]+([.][0-9]+)?-[1-9][0-9]*([.][0-9]+)*[.]vanilla[.]fc[0-9]+[.]x86_64$ ]]
}

# No custom kernel, RC channel or replacement repository is allowed.
kernel_channel_require_platform() {
  [[ "${KERNEL_CHANNEL:-vanilla}" == vanilla &&
     "${KERNEL_VANILLA_COPR:-@kernel-vanilla/stable}" == @kernel-vanilla/stable ]] || {
    ui_error 'Only official unpatched upstream Linux from @kernel-vanilla/stable is accepted.'
    return "$EXIT_CONFIG_FAILED"
  }
}
kernel_lifecycle_upstream_latest() {
  python3 "$REPO_ROOT/scripts/kernel/upstream-release.py"
}

kernel_lifecycle_policy_value() { kernel_lifecycle_value "$(kernel_lifecycle_policy_path)" "$1"; }

kernel_lifecycle_max_installed() {
  local value
  value="$(kernel_lifecycle_policy_value max_installed_kernels 2>/dev/null || true)"
  [[ "$value" =~ ^[2-9][0-9]*$ ]] || value=2
  printf '%s\n' "$value"
}

kernel_lifecycle_keep_fedora_fallback() { [[ "${KERNEL_KEEP_FEDORA_FALLBACK:-true}" == true ]]; }

# Upstream N/N-1, the Fedora fallback and one transient slot while a new N is
# installed. Pruning is done by the project, never by DNF's oldest-first rule,
# which would otherwise drop the lower-versioned Fedora fallback first.
kernel_lifecycle_dnf_installonly_target() {
  local limit
  limit="$(kernel_lifecycle_max_installed)"
  if kernel_lifecycle_keep_fedora_fallback; then limit=$((limit + 1)); fi
  printf '%s\n' "$((limit + 1))"
}

kernel_lifecycle_release_is_stable() {
  local release="${1,,}"
  [[ "$release" =~ ^[0-9]+([.][0-9]+)+-[A-Za-z0-9._+~-]+$ ]] || return 1
  [[ "$release" != *linux-next* && "$release" != *mainline* && ! "$release" =~ (^|[-._])rc[0-9]*($|[-._]) ]]
}

kernel_lifecycle_version_at_least() {
  local release="$1" version minimum="${KERNEL_MIN_VERSION:-7.3.8}" first
  version="${release%%-*}"
  [[ "$version" =~ ^[0-9]+([.][0-9]+){1,3}$ && "$minimum" =~ ^[0-9]+([.][0-9]+){1,3}$ ]] || return 1
  first="$(printf '%s\n%s\n' "$minimum" "$version" | sort -V | sed -n 1p)"
  [[ "$first" == "$minimum" ]]
}

kernel_lifecycle_channel_repo_id() {
  local pattern
  local -a repos=()
  command_exists dnf5 || return 1
  pattern="$(kernel_channel_repo_pattern)" || return 1
  mapfile -t repos < <(
    dnf5 -q repo list --enabled 2>/dev/null \
      | awk '{print $1}' \
      | grep -Ei -- "$pattern" \
      | sort -u
  )
  (( ${#repos[@]} == 1 )) || return 1
  printf '%s\n' "${repos[0]}"
}

# The stable COPR may serve packages through its kernel-vanilla/fedora dependency.
# Enumerate only these two upstream repositories, never ordinary patched Fedora.
kernel_lifecycle_query_dnf() {
  local -a args=()
  if [[ -n "${KERNEL_DNF_RELEASE:-}" ]]; then
    [[ "$KERNEL_DNF_RELEASE" == 45 ]] || return 1
    args+=("--releasever=$KERNEL_DNF_RELEASE")
  fi
  dnf5 -q "${args[@]}" "$@"
}
kernel_lifecycle_repo_ids() {
  kernel_lifecycle_channel_repo_id >/dev/null || return 1
  dnf5 -q repo list --enabled 2>/dev/null \
    | awk '{print $1}' \
    | grep -E '(^|:)group_kernel-vanilla:(stable|fedora)$' | sort -u
}
kernel_lifecycle_repo_args() {
  local repo
  while IFS= read -r repo; do printf '%s\n' "--repo=$repo"; done < <(kernel_lifecycle_repo_ids)
}

# Backward-compatible name used by older call sites and documentation.
kernel_lifecycle_vanilla_repo_id() { KERNEL_CHANNEL=vanilla kernel_lifecycle_channel_repo_id; }

# --- Target selection (ADR 0027) ---------------------------------------------
# The target is the newest release of the authorized repositories that is final,
# complete and not ahead of kernel.org. kernel.org is a ceiling, not an exact
# requirement: when the COPR lags (kernel.org X.Y.10, COPR X.Y.9), X.Y.9 is
# installed and X.Y.10 is reported as not available yet. The ceiling is what
# rejects a pre-release that the repositories number like a final release.

# Every available VERSION-RELEASE.ARCH of kernel-core, newest last.
kernel_lifecycle_latest_available() {
  local core
  core="$(kernel_channel_core_package)" || return 1
  kernel_lifecycle_candidate_inventory | awk -F'\t' -v core="$core" '$1 == core { print $2 }' | sort -Vu | tail -n1
}

kernel_lifecycle_probe_copr_base() { printf '%s\n' 'https://download.copr.fedorainfracloud.org/results/@kernel-vanilla'; }

# Read-only "NAME<TAB>VERSION-RELEASE.ARCH" lines of every required package in the
# two authorized repositories. With the COPR configured, its enabled repositories
# are used; otherwise (first APPLY) each public repository is read on its own
# through --repofrompath: metadata only, the COPR is never enabled here, and one
# missing chroot cannot hide the other repository.
kernel_lifecycle_candidate_inventory() {
  local release base project
  local -a repo_args=() packages=()
  mapfile -t packages < <(kernel_channel_packages)
  (( ${#packages[@]} > 0 )) || return 1
  if kernel_lifecycle_channel_repo_id >/dev/null 2>&1; then
    mapfile -t repo_args < <(kernel_lifecycle_repo_args)
    (( ${#repo_args[@]} > 0 )) || return 1
    kernel_lifecycle_query_dnf --refresh "${repo_args[@]}" repoquery --available \
      --qf $'%{NAME}\t%{VERSION}-%{RELEASE}.%{ARCH}\n' "${packages[@]}" 2>/dev/null || true
    return 0
  fi
  release="${KERNEL_DNF_RELEASE:-$(rpm -E %fedora 2>/dev/null || true)}"
  [[ "$release" =~ ^[0-9]+$ ]] || return 1
  base="$(kernel_lifecycle_probe_copr_base)"
  for project in stable fedora; do
    kernel_lifecycle_query_dnf --refresh \
      "--repofrompath=fgc-probe-kernel-vanilla-$project,$base/$project/fedora-$release-x86_64/" \
      "--repo=fgc-probe-kernel-vanilla-$project" repoquery --available \
      --qf $'%{NAME}\t%{VERSION}-%{RELEASE}.%{ARCH}\n' "${packages[@]}" 2>/dev/null || true
  done
}

# RPMs may encode the first final series release as X.Y.0, kernel.org as X.Y.
kernel_lifecycle_normalized_version() {
  local version="${1%%-*}"
  [[ "$version" =~ ^[0-9]+[.][0-9]+$ ]] && version="$version.0"
  printf '%s\n' "$version"
}

kernel_lifecycle_version_matches_upstream() {
  [[ "$(kernel_lifecycle_normalized_version "$1")" == "$(kernel_lifecycle_normalized_version "$2")" ]]
}

# True when the release is not newer than kernel.org's latest stable.
kernel_lifecycle_version_not_above_upstream() {
  local version upstream
  version="$(kernel_lifecycle_normalized_version "$1")"
  upstream="$(kernel_lifecycle_normalized_version "$2")"
  [[ "$version" =~ ^[0-9]+([.][0-9]+){2}$ && "$upstream" =~ ^[0-9]+([.][0-9]+){2}$ ]] || return 1
  [[ "$(printf '%s\n%s\n' "$version" "$upstream" | sort -V | tail -n1)" == "$upstream" ]]
}

# A candidate is final (numeric release not starting with 0, the Fedora mark of a
# pre-release), of the vanilla channel, at or above the floor and not ahead of
# kernel.org.
kernel_lifecycle_candidate_acceptable() {
  local release="$1" upstream="$2"
  kernel_channel_release_matches "$release" &&
    kernel_lifecycle_release_is_stable "$release" &&
    kernel_lifecycle_version_at_least "$release" &&
    kernel_lifecycle_version_not_above_upstream "$release" "$upstream"
}

# kernel_lifecycle_select_target UPSTREAM INVENTORY: prints the newest acceptable
# release whose required packages are all present, each under its own name with
# the exact same VERSION-RELEASE.ARCH. A package count is never a proof. Notes
# for the operator go to stderr.
kernel_lifecycle_select_target() {
  local upstream="$1" inventory="$2" release pkg newest=''
  local -a releases=() required=() missing=()
  mapfile -t required < <(kernel_channel_packages)
  mapfile -t releases < <(awk -F'\t' -v core="$(kernel_channel_core_package)" '$1 == core { print $2 }' <<<"$inventory" | sort -Vru)
  for release in "${releases[@]}"; do
    [[ -n "$release" ]] || continue
    kernel_lifecycle_candidate_acceptable "$release" "$upstream" || continue
    [[ -n "$newest" ]] || newest="$release"
    missing=()
    for pkg in "${required[@]}"; do
      grep -Fxq -- "$pkg"$'\t'"$release" <<<"$inventory" || missing+=("$pkg")
    done
    if (( ${#missing[@]} > 0 )); then
      ui_check WARN 'Kernel target' "$release is incomplete in $(kernel_channel_copr) (missing: ${missing[*]}); looking for the newest complete stable set" >&2
      continue
    fi
    if kernel_lifecycle_version_matches_upstream "$release" "$upstream"; then
      ui_check OK 'Kernel target' "$release = kernel.org stable $upstream" >&2
    else
      ui_check WARN 'Kernel target' "kernel.org stable $upstream is not available yet in $(kernel_channel_copr); newest available stable: $release. The next update selects $upstream once it is published." >&2
    fi
    printf '%s\n' "$release"
    return 0
  done
  ui_error "No complete stable $(kernel_channel_label) set at or below kernel.org $upstream (and at or above ${KERNEL_MIN_VERSION:-7.3.8}) in $(kernel_channel_copr)${newest:+; newest candidate $newest is incomplete}. The kernel is not changed."
  return "$EXIT_KERNEL_DEFERRED"
}

# Single selection used by the dry-run, the APPLY gate, install-latest and the
# system update. Read-only: it never enables the COPR nor edits DNF configuration.
kernel_lifecycle_probe_latest_stable() {
  local upstream inventory
  kernel_channel_require_platform || return $?
  command_exists dnf5 || { ui_error 'dnf5 is required to prove kernel RPM availability'; return "$EXIT_PRECHECK_FAILED"; }
  upstream="$(kernel_lifecycle_upstream_latest)" || {
    ui_error 'Cannot read the kernel.org stable release feed: the kernel target cannot be verified, so the kernel is not changed. Check the network and retry.'
    return "$EXIT_KERNEL_DEFERRED"
  }
  inventory="$(kernel_lifecycle_candidate_inventory)" || { ui_error 'Cannot build the read-only kernel repository query'; return "$EXIT_PRECHECK_FAILED"; }
  kernel_lifecycle_select_target "$upstream" "$inventory"
}
kernel_lifecycle_resolve_latest_stable() { kernel_lifecycle_probe_latest_stable; }

# kernel_lifecycle_target_still_available RELEASE: the exact validated target is
# still final and complete in the authorized repositories. Never selects another.
kernel_lifecycle_target_still_available() {
  local release="$1" inventory pkg upstream
  local -a missing=()
  if ! kernel_channel_release_matches "$release" || ! kernel_lifecycle_release_is_stable "$release" ||
     ! kernel_lifecycle_version_at_least "$release"; then
    ui_error "Refusing unstable, custom or unsupported kernel target: $release"
    return "$EXIT_SECURITY_BLOCK"
  fi
  # Same kernel.org ceiling as the selection: an explicit target cannot bypass it.
  upstream="$(kernel_lifecycle_upstream_latest)" || {
    ui_error 'Cannot read the kernel.org stable release feed: the kernel target cannot be verified, so the kernel is not changed. Check the network and retry.'
    return "$EXIT_KERNEL_DEFERRED"
  }
  kernel_lifecycle_version_not_above_upstream "$release" "$upstream" || {
    ui_error "Refusing kernel target $release: newer than kernel.org stable $upstream"
    return "$EXIT_SECURITY_BLOCK"
  }
  inventory="$(kernel_lifecycle_candidate_inventory)" || { ui_error 'Cannot build the read-only kernel repository query'; return "$EXIT_PRECHECK_FAILED"; }
  while IFS= read -r pkg; do
    grep -Fxq -- "$pkg"$'\t'"$release" <<<"$inventory" || missing+=("$pkg")
  done < <(kernel_channel_packages)
  (( ${#missing[@]} == 0 )) || {
    ui_error "The validated kernel target $release is no longer complete in $(kernel_channel_copr) (missing: ${missing[*]}). Nothing was installed and no other kernel is selected; retry later."
    return "$EXIT_KERNEL_DEFERRED"
  }
}

# kernel_lifecycle_is_upgrade RELEASE: strictly newer than the installed N (no
# automatic downgrade, no reinstall).
kernel_lifecycle_is_upgrade() {
  local latest
  latest="$(kernel_lifecycle_latest_installed)"
  [[ -z "$latest" ]] && return 0
  [[ "$1" != "$latest" && "$(printf '%s\n%s\n' "$1" "$latest" | sort -V | tail -n1)" == "$1" ]]
}

# Canonical manifest of the target: one exact NEVRA per required package, then the
# optional packages published with exactly the same release. Fails if any
# required package is missing or ambiguous.
kernel_lifecycle_latest_nevras() {
  local release="$1" pkg found
  local -a repo_args=() matches=()
  mapfile -t repo_args < <(kernel_lifecycle_repo_args)
  (( ${#repo_args[@]} > 0 )) || return 1
  while IFS= read -r pkg; do
    mapfile -t matches < <(kernel_lifecycle_query_dnf "${repo_args[@]}" repoquery --available \
      --qf $'%{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}\n' "$pkg" 2>/dev/null | grep -Fx -- "$pkg-$release" | sort -u)
    (( ${#matches[@]} == 1 )) || { ui_error "Exact upstream NEVRA missing for $pkg release=$release"; return 1; }
    printf '%s\n' "${matches[0]}"
  done < <(kernel_channel_packages)
  while IFS= read -r pkg; do
    found="$(kernel_lifecycle_query_dnf "${repo_args[@]}" repoquery --available \
      --qf $'%{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}\n' "$pkg" 2>/dev/null | grep -Fx -- "$pkg-$release" | sed -n 1p)" || true
    [[ -z "$found" ]] || printf '%s\n' "$found"
  done < <(kernel_channel_optional_packages)
}

kernel_lifecycle_expected_nevra_count() {
  kernel_channel_packages | wc -l | tr -d '[:space:]'
}

# kernel_lifecycle_manifest_complete RELEASE NEVRA...: exactly one NEVRA per
# required package, all of RELEASE; optional packages of RELEASE only.
kernel_lifecycle_manifest_complete() {
  local release="$1" pkg nevra allowed
  shift
  while IFS= read -r pkg; do
    [[ "$(printf '%s\n' "$@" | grep -Fxc -- "$pkg-$release")" == 1 ]] || return 1
  done < <(kernel_channel_packages)
  allowed="$( { kernel_channel_packages; kernel_channel_optional_packages; } | sed "s/\$/-$release/")"
  for nevra in "$@"; do grep -Fxq -- "$nevra" <<<"$allowed" || return 1; done
}

kernel_lifecycle_installed_all_releases() {
  # Always succeeds: an empty result means "no kernel-core installed".
  local core output
  core="$(kernel_channel_core_package)" || return 1
  output="$(rpm -q --qf '%{VERSION}-%{RELEASE}.%{ARCH}\n' "$core" 2>/dev/null || true)"
  printf '%s\n' "$output" \
    | grep -v -e 'is not installed' -e '^[[:space:]]*$' \
    | sort -Vu \
    || true
}

# Upstream channel only: N and N-1 are computed without the Fedora fallback.
kernel_lifecycle_installed_releases() {
  local release
  while IFS= read -r release; do
    if kernel_channel_release_matches "$release"; then printf '%s\n' "$release"; fi
  done < <(kernel_lifecycle_installed_all_releases)
  return 0
}

kernel_lifecycle_fedora_release_matches() {
  [[ "$1" =~ ^[0-9]+[.][0-9]+([.][0-9]+)?-[0-9]+([.][0-9]+)*[.]fc[0-9]+[.]x86_64$ ]]
}

kernel_lifecycle_fedora_installed_releases() {
  local release
  while IFS= read -r release; do
    if kernel_lifecycle_fedora_release_matches "$release"; then printf '%s\n' "$release"; fi
  done < <(kernel_lifecycle_installed_all_releases)
  return 0
}

# The retained fallback is the newest installed Fedora kernel.
kernel_lifecycle_fedora_fallback() {
  kernel_lifecycle_fedora_installed_releases | tail -n1
}

kernel_lifecycle_installed_count() {
  local -a releases=()
  mapfile -t releases < <(kernel_lifecycle_installed_releases)
  printf '%s\n' "${#releases[@]}"
}

kernel_lifecycle_latest_installed() {
  kernel_lifecycle_installed_releases | tail -n1
}

kernel_lifecycle_previous_installed() {
  local -a releases=()
  mapfile -t releases < <(kernel_lifecycle_installed_releases)
  (( ${#releases[@]} >= 2 )) || return 0
  printf '%s\n' "${releases[${#releases[@]}-2]}"
}

kernel_lifecycle_release_installed() {
  local release="$1"
  kernel_lifecycle_installed_releases | grep -Fx "$release" >/dev/null
}

kernel_lifecycle_default_release() {
  local kernel
  kernel="$(grubby --default-kernel 2>/dev/null || true)"
  kernel="${kernel##*/vmlinuz-}"
  printf '%s\n' "${kernel:-unknown}"
}

kernel_lifecycle_secure_boot_state() {
  local output file value
  if command_exists mokutil; then
    output="$(mokutil --sb-state 2>/dev/null || true)"
    if grep -Eqi 'SecureBoot enabled|Secure Boot enabled' <<<"$output"; then printf 'enabled\n'; return 0; fi
    if grep -Eqi 'SecureBoot disabled|Secure Boot disabled' <<<"$output"; then printf 'disabled\n'; return 0; fi
  fi
  for file in /sys/firmware/efi/efivars/SecureBoot-*; do
    [[ -r "$file" ]] || continue
    value="$(od -An -t u1 -j 4 -N 1 "$file" 2>/dev/null | tr -d '[:space:]')"
    case "$value" in 1) printf 'enabled\n'; return 0 ;; 0) printf 'disabled\n'; return 0 ;; esac
  done
  printf 'unknown\n'
}

kernel_lifecycle_require_host_gate() {
  runtime_is_baremetal || { ui_error 'Kernel mutations are bare-metal only'; return "$EXIT_SECURITY_BLOCK"; }
  case "$(kernel_lifecycle_secure_boot_state)" in
    disabled) ;;
    enabled) ui_error "Secure Boot is enabled; $(kernel_channel_label) is blocked by Golden HOST policy"; return "$EXIT_SECURITY_BLOCK" ;;
    *) ui_error "Secure Boot state is unknown; $(kernel_channel_label) mutation is blocked fail-closed"; return "$EXIT_SECURITY_BLOCK" ;;
  esac
  kernel_channel_require_platform || return $?
}

# Selecting a signed Fedora kernel is the remedy when the unsigned upstream
# kernels cannot boot, for instance with Secure Boot enabled: recovery towards
# Fedora needs bare metal and the official channel, whatever the Secure Boot state.
kernel_lifecycle_require_recovery_gate() {
  runtime_is_baremetal || { ui_error 'Kernel mutations are bare-metal only'; return "$EXIT_SECURITY_BLOCK"; }
  kernel_channel_require_platform || return $?
}

kernel_lifecycle_require_install_gate() {
  kernel_lifecycle_require_host_gate || return $?
  apply_gate_require_clean_git || { ui_error 'Kernel installation requires a clean Git worktree'; return "$EXIT_SECURITY_BLOCK"; }
  apply_gate_require_baseline || { ui_error "Valid hardware baseline required before $(kernel_channel_label) installation"; return "$EXIT_PRECHECK_FAILED"; }
  apply_gate_require_backup || { ui_error "Fresh current-identity pre-APPLY backup required before $(kernel_channel_label) installation"; return "$EXIT_PRECHECK_FAILED"; }
}

kernel_lifecycle_dnf_limit() {
  dnf5 --dump-main-config 2>/dev/null \
    | awk -F= '$1 ~ /^[[:space:]]*installonly_limit[[:space:]]*$/ && !done {gsub(/[[:space:]]/, "", $2); print $2; done=1}'
}

kernel_lifecycle_ensure_tooling_and_repo() {
  kernel_channel_require_platform || return $?
  command_exists dnf5 || { ui_error 'dnf5 is required'; return "$EXIT_PRECHECK_FAILED"; }
  sudo dnf5 -y install dnf5-plugins mokutil grubby grub2-tools-minimal || return $?
  sudo dnf5 -y copr enable @kernel-vanilla/stable || return $?
  kernel_lifecycle_channel_repo_id >/dev/null || {
    ui_error 'Exactly one upstream stable repository must be enabled.'
    return "$EXIT_POSTCHECK_FAILED"
  }
}

kernel_lifecycle_ensure_dnf_retention() {
  local limit dnf_limit current
  limit="$(kernel_lifecycle_max_installed)"
  (( limit == 2 )) || { ui_error "Golden N/N-1 policy requires max_installed_kernels=2, got $limit"; return "$EXIT_CONFIG_FAILED"; }
  dnf_limit="$(kernel_lifecycle_dnf_installonly_target)"
  sudo dnf5 config-manager setopt "installonly_limit=$dnf_limit" || return $?
  current="$(kernel_lifecycle_dnf_limit)"
  [[ "$current" == "$dnf_limit" ]] || { ui_error "DNF installonly_limit mismatch: expected=$dnf_limit actual=${current:-unknown}"; return "$EXIT_POSTCHECK_FAILED"; }
  ui_check OK 'Kernel retention' "DNF installonly_limit=$dnf_limit (upstream N/N-1 + Fedora fallback + install slot)"
}

kernel_lifecycle_prepare_rolling_update() {
  kernel_lifecycle_require_host_gate >&2 || return $?
  kernel_lifecycle_ensure_tooling_and_repo >&2 || return $?
  kernel_lifecycle_ensure_dnf_retention >&2 || return $?
  kernel_lifecycle_resolve_latest_stable
}

# Installonly kernel packages of one exact release; kernel-headers/tools are excluded.
kernel_lifecycle_release_nevras() {
  local release="$1"
  rpm -qa --qf '%{NAME}\t%{VERSION}-%{RELEASE}.%{ARCH}\n' 'kernel*' 2>/dev/null \
    | awk -F'\t' -v wanted="$release" \
        '$2==wanted && $1 ~ /^kernel(-core|-modules(-core|-extra|-internal)?|-devel(-matched)?|-uki-virt)?$/ {print $1 "-" $2}'
}

# Keep upstream N/N-1 and the newest Fedora kernel; never remove the running kernel.
# DNF's --oldinstallonly is not used: it removes the lowest version first, which
# would be the Fedora fallback.
kernel_lifecycle_prune_old() {
  local limit count keep running release fallback
  local -a track=() fedora=() remove=() nevras=()
  limit="$(kernel_lifecycle_max_installed)"
  running="$(uname -r)"
  keep=0
  if kernel_lifecycle_keep_fedora_fallback; then keep=1; fi
  mapfile -t track < <(kernel_lifecycle_installed_releases)
  mapfile -t fedora < <(kernel_lifecycle_fedora_installed_releases)
  if (( ${#track[@]} > limit )); then remove+=("${track[@]:0:${#track[@]}-limit}"); fi
  if (( ${#fedora[@]} > keep )); then remove+=("${fedora[@]:0:${#fedora[@]}-keep}"); fi
  for release in "${remove[@]}"; do
    if [[ "$release" == "$running" ]]; then
      ui_check WARN 'Kernel retention' "$release is running; it is removed after the next boot"
      continue
    fi
    mapfile -t -O "${#nevras[@]}" nevras < <(kernel_lifecycle_release_nevras "$release")
  done
  if (( ${#nevras[@]} > 0 )); then
    sudo dnf5 -y remove "${nevras[@]}" || return $?
  fi
  count="$(kernel_lifecycle_installed_count)"
  (( count <= limit )) || {
    ui_error "Kernel retention still exceeds policy after prune: installed=$count max=$limit. Boot the newest kernel and retry."
    return "$EXIT_POSTCHECK_FAILED"
  }
  fallback="$(kernel_lifecycle_fedora_fallback)"
  if (( keep == 1 )) && [[ -z "$fallback" ]]; then
    ui_check WARN 'Fedora fallback' 'missing; run ./control.sh kernel refresh-fallback'
  fi
  ui_check OK 'Kernel retention' "$count upstream $(kernel_channel_core_package) version(s); max=$limit; Fedora fallback=${fallback:-none}"
}

kernel_lifecycle_fedora_latest_available() {
  local release
  while IFS= read -r release; do
    if kernel_lifecycle_fedora_release_matches "$release"; then printf '%s\n' "$release"; fi
  done < <(kernel_lifecycle_query_dnf --refresh --repo=fedora --repo=updates repoquery --available \
             --qf $'%{VERSION}-%{RELEASE}.%{ARCH}\n' kernel-core 2>/dev/null) | sort -V | tail -n1
}

# The upstream versionlock admits only the vanilla EVR, so it is lifted for the
# exact Fedora transaction and restored to the installed upstream N afterwards.
kernel_lifecycle_restore_pin() {
  local latest
  latest="$(kernel_lifecycle_latest_installed)"
  [[ -n "$latest" ]] || return 0
  kernel_lifecycle_pin_target "$latest"
}

# ensure: install a Fedora kernel only when none is present.
# refresh: replace the fallback with the newest signed Fedora kernel.
kernel_lifecycle_ensure_fedora_fallback() {
  local mode="${1:-ensure}" current target pkg found rc=0
  local -a nevras=()
  kernel_lifecycle_keep_fedora_fallback || return 0
  current="$(kernel_lifecycle_fedora_fallback)"
  if [[ -n "$current" && "$mode" != refresh ]]; then
    ui_check OK 'Fedora fallback' "$current retained (not default)"
    return 0
  fi
  sudo python3 "$REPO_ROOT/scripts/kernel/pin-upstream-target.py" --clear || return $?
  target="$(kernel_lifecycle_fedora_latest_available)"
  if [[ -z "$target" ]]; then
    ui_error 'No signed Fedora kernel is available from the fedora/updates repositories'
    kernel_lifecycle_restore_pin
    return "$EXIT_POSTCHECK_FAILED"
  fi
  if [[ "$target" != "$current" ]]; then
    for pkg in kernel kernel-core kernel-modules kernel-modules-core kernel-modules-extra; do
      found="$(kernel_lifecycle_query_dnf --repo=fedora --repo=updates repoquery --available \
        --qf $'%{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}\n' "$pkg" 2>/dev/null | grep -Fx "$pkg-$target" | sed -n 1p)"
      [[ -n "$found" ]] || { ui_error "Exact Fedora NEVRA missing for $pkg release=$target"; rc="$EXIT_POSTCHECK_FAILED"; break; }
      nevras+=("$found")
    done
    if (( rc == 0 )); then
      sudo dnf5 -y --repo=fedora --repo=updates install "${nevras[@]}" || rc=$?
    fi
  fi
  kernel_lifecycle_restore_pin || return $?
  (( rc == 0 )) || return "$rc"
  # Fedora's kernel-install makes a new kernel the default; upstream N stays the default.
  if [[ -n "$(kernel_lifecycle_latest_installed)" ]]; then
    kernel_lifecycle_set_latest_default || return $?
  fi
  # A refresh leaves the previous Fedora kernel; keep only the new fallback.
  if [[ "$mode" == refresh ]]; then
    kernel_lifecycle_prune_old || return $?
  fi
  ui_check OK 'Fedora fallback' "$target installed beside upstream N/N-1 (not default)"
}

# Non-destructive escape hatch when both upstream kernels misbehave.
kernel_lifecycle_select_fallback() {
  kernel_lifecycle_require_recovery_gate || return $?
  command_exists grubby || { ui_error 'grubby is required to select the Fedora fallback'; return "$EXIT_PRECHECK_FAILED"; }
  local fallback
  fallback="$(kernel_lifecycle_fedora_fallback)"
  [[ -n "$fallback" ]] || { ui_error 'No Fedora fallback kernel is installed; use ./control.sh kernel rollback-fedora'; return "$EXIT_PRECHECK_FAILED"; }
  [[ -e "$(kernel_lifecycle_boot_image "$fallback")" ]] || { ui_error "Boot image missing for Fedora fallback: $fallback"; return "$EXIT_POSTCHECK_FAILED"; }
  sudo grubby --set-default "$(kernel_lifecycle_boot_image "$fallback")"
  [[ "$(kernel_lifecycle_default_release)" == "$fallback" ]] || { ui_error "Unable to set Fedora fallback as GRUB default: $fallback"; return "$EXIT_POSTCHECK_FAILED"; }
  kernel_lifecycle_write_state fallback-selected
  ui_check OK 'Kernel fallback' "Fedora $fallback is now GRUB default; upstream kernels remain installed. Return with ./control.sh kernel install-latest"
}

kernel_lifecycle_set_latest_default() {
  local latest
  latest="$(kernel_lifecycle_latest_installed)"
  [[ -n "$latest" && -e "$(kernel_lifecycle_boot_image "$latest")" ]] || { ui_error 'Latest installed kernel boot image is missing'; return "$EXIT_POSTCHECK_FAILED"; }
  sudo grubby --set-default "$(kernel_lifecycle_boot_image "$latest")"
  [[ "$(kernel_lifecycle_default_release)" == "$latest" ]] || { ui_error "GRUB default does not match latest installed kernel $latest"; return "$EXIT_POSTCHECK_FAILED"; }
  ui_check OK 'GRUB default' "$latest"
}

kernel_lifecycle_rescue_entries() {
  local inventory
  inventory="$(grubby --info=ALL 2>/dev/null)" || return 1
  printf '%s\n' "$inventory" \
    | awk -F= '$1=="kernel" {gsub(/"/, "", $2); if ($2 ~ /\/vmlinuz-0-rescue-/) print $2}' \
    | sort -u
}

# --apply removes Fedora's rescue image and its GRUB entries; both modes then
# require the N/N-1 surface plus the Fedora fallback and nothing else.
kernel_lifecycle_enforce_grub_surface() {
  local mode="$1" limit kernel count core fallback inventory
  local -a rescue=()
  command_exists rpm || { ui_error 'rpm is required'; return "$EXIT_PRECHECK_FAILED"; }
  command_exists grubby || { ui_error 'grubby is required'; return "$EXIT_PRECHECK_FAILED"; }
  limit="$(kernel_lifecycle_max_installed)"
  [[ "$limit" == 2 ]] || { ui_error "Golden policy requires exactly two normal kernel entries; max=$limit"; return "$EXIT_CONFIG_FAILED"; }

  # Do not remove any recovery entry until the retained kernel policy is valid.
  count="$(kernel_lifecycle_installed_count)"
  core="$(kernel_channel_core_package)" || { ui_error "Unsupported KERNEL_CHANNEL=${KERNEL_CHANNEL:-}"; return "$EXIT_CONFIG_FAILED"; }
  (( count <= 2 )) || { ui_error "More than two $core versions are installed: $count"; return "$EXIT_POSTCHECK_FAILED"; }
  fallback="$(kernel_lifecycle_fedora_fallback)"
  if kernel_lifecycle_keep_fedora_fallback; then
    [[ -n "$fallback" && -e "$(kernel_lifecycle_boot_image "$fallback")" ]] || { ui_error 'Fedora fallback kernel is missing; run ./control.sh kernel refresh-fallback'; return "$EXIT_POSTCHECK_FAILED"; }
  fi
  (( count >= 1 )) || { ui_error 'No upstream kernel is installed; refusing rescue removal'; return "$EXIT_POSTCHECK_FAILED"; }
  inventory="$(kernel_lifecycle_rescue_entries)" || { ui_error 'GRUB inventory unavailable; refusing rescue removal'; return "$EXIT_POSTCHECK_FAILED"; }
  if [[ -n "$inventory" ]]; then mapfile -t rescue <<<"$inventory"; fi

  if [[ "$mode" == --apply ]]; then
    if rpm -q dracut-config-rescue >/dev/null 2>&1; then
      command_exists dnf5 || { ui_error 'dnf5 is required to disable future rescue-image generation'; return "$EXIT_PRECHECK_FAILED"; }
      sudo dnf5 -y remove dracut-config-rescue || return $?
    fi
    for kernel in "${rescue[@]}"; do
      sudo grubby --remove-kernel="$kernel" || return $?
    done
  fi

  if rpm -q dracut-config-rescue >/dev/null 2>&1; then
    ui_error 'dracut-config-rescue is installed; Fedora may regenerate a third rescue boot entry'
    return "$EXIT_POSTCHECK_FAILED"
  fi
  inventory="$(kernel_lifecycle_rescue_entries)" || { ui_error 'GRUB inventory unavailable after enforcement'; return "$EXIT_POSTCHECK_FAILED"; }
  rescue=()
  if [[ -n "$inventory" ]]; then mapfile -t rescue <<<"$inventory"; fi
  ((${#rescue[@]} == 0)) || { ui_error "Rescue GRUB entry still present: ${rescue[*]}"; return "$EXIT_POSTCHECK_FAILED"; }

  count="$(kernel_lifecycle_installed_count)"
  core="$(kernel_channel_core_package)" || { ui_error "Unsupported KERNEL_CHANNEL=${KERNEL_CHANNEL:-}"; return "$EXIT_CONFIG_FAILED"; }
  (( count <= 2 )) || { ui_error "More than two $core versions are installed: $count"; return "$EXIT_POSTCHECK_FAILED"; }
  fallback="$(kernel_lifecycle_fedora_fallback)"
  if kernel_lifecycle_keep_fedora_fallback; then
    [[ -n "$fallback" && -e "$(kernel_lifecycle_boot_image "$fallback")" ]] || { ui_error 'Fedora fallback kernel is missing; run ./control.sh kernel refresh-fallback'; return "$EXIT_POSTCHECK_FAILED"; }
  fi
  ui_check OK 'GRUB N/N-1 surface' "rescue image disabled; managed $core versions=$count max=2; Fedora fallback=${fallback:-none}"
}

kernel_lifecycle_write_state() {
  local source="${1:-runtime}" latest previous default count
  kernel_lifecycle_ensure_dir
  latest="$(kernel_lifecycle_latest_installed)"
  previous="$(kernel_lifecycle_previous_installed)"
  default="$(kernel_lifecycle_default_release)"
  count="$(kernel_lifecycle_installed_count)"
  {
    printf 'schema=2\n'
    printf 'mode=rolling-n-nminus1\n'
    printf 'channel=%s\n' "$(kernel_channel 2>/dev/null || echo invalid)"
    printf 'utc=%s\n' "$(date -u +%FT%TZ)"
    printf 'project_commit=%s\n' "$(repo_commit)"
    printf 'effective_config_sha256=%s\n' "$(effective_config_sha256)"
    printf 'source=%s\n' "$source"
    printf 'running=%s\n' "$(uname -r)"
    printf 'latest_installed=%s\n' "${latest:-none}"
    printf 'previous_installed=%s\n' "${previous:-none}"
    printf 'default=%s\n' "${default:-unknown}"
    printf 'installed_count=%s\n' "$count"
    printf 'max_installed=%s\n' "$(kernel_lifecycle_max_installed)"
    printf 'fedora_fallback=%s\n' "$(kernel_lifecycle_fedora_fallback)"
  } | evidence_atomic_write "$(kernel_lifecycle_state_path)" 0600
}

# kernel_lifecycle_install_latest [TARGET]: without TARGET, select the newest
# available stable kernel now. With TARGET (the release validated by the APPLY
# gate after the operator's confirmation), install exactly that release or
# nothing: no other kernel is ever selected silently.
kernel_lifecycle_install_latest() {
  local target="${1:-}" available installed nevra
  local -a exact_nevras=() install_args=()
  kernel_lifecycle_require_install_gate || return $?
  # Read-only check before any mutation (COPR, DNF retention, Fedora fallback).
  if [[ -n "$target" ]]; then
    kernel_lifecycle_target_still_available "$target" || return $?
    available="$target"
  else
    available="$(kernel_lifecycle_probe_latest_stable)" || return $?
  fi
  kernel_lifecycle_ensure_tooling_and_repo || return $?
  kernel_lifecycle_ensure_dnf_retention || return $?
  kernel_lifecycle_ensure_fedora_fallback ensure || return $?

  if kernel_lifecycle_is_upgrade "$available"; then
    mapfile -t exact_nevras < <(kernel_lifecycle_latest_nevras "$available")
    kernel_lifecycle_manifest_complete "$available" "${exact_nevras[@]}" || {
      ui_error "The kernel target $available is no longer complete in $(kernel_channel_copr). Nothing was installed and no other kernel is selected; retry later."
      return "$EXIT_KERNEL_DEFERRED"
    }
    kernel_lifecycle_pin_target "$available" || return $?
    is_true "${KERNEL_VENDOR_CHANGE_ALLOWED:-true}" && install_args+=(--setopt=allow_vendor_change=1)
    sudo dnf5 -y "${install_args[@]}" install "${exact_nevras[@]}" || return $?
    for nevra in "${exact_nevras[@]}"; do
      rpm -q "$nevra" >/dev/null 2>&1 || { ui_error "Kernel package not installed after the transaction: $nevra"; return "$EXIT_POSTCHECK_FAILED"; }
    done
    installed="$(kernel_lifecycle_latest_installed)"
    [[ "$installed" == "$available" ]] || { ui_error "Kernel install mismatch: installed=${installed:-missing} available=$available"; return "$EXIT_POSTCHECK_FAILED"; }
  else
    installed="$(kernel_lifecycle_latest_installed)"
    ui_check OK 'Kernel target' "installed N=$installed is already the newest available stable ($available); no reinstall, no downgrade"
    kernel_lifecycle_pin_target "$installed" || return $?
  fi
  kernel_lifecycle_set_latest_default || return $?
  kernel_lifecycle_prune_old || return $?
  kernel_lifecycle_write_state initial-install
  ui_check OK "$(kernel_channel_label) rolling" "N=$installed is the GRUB default; previous kernel retained as N-1"
}

kernel_lifecycle_finalize_update() {
  local target="$1" latest running
  [[ -n "$target" && "$target" != none ]] || return 0
  kernel_lifecycle_require_host_gate || return $?
  kernel_lifecycle_ensure_dnf_retention || return $?
  kernel_lifecycle_release_installed "$target" || { ui_error "Expected updated kernel is not installed: $target"; return "$EXIT_POSTCHECK_FAILED"; }

  latest="$(kernel_lifecycle_latest_installed)"
  [[ "$latest" == "$target" ]] || { ui_error "Latest installed kernel mismatch: expected=$target actual=${latest:-missing}"; return "$EXIT_POSTCHECK_FAILED"; }
  kernel_lifecycle_set_latest_default || return $?

  running="$(uname -r)"
  if [[ "$running" != "$target" ]]; then
    ui_error "Updated kernel $target is installed and set as GRUB default, but running=$running. Reboot once into $target, then rerun ./control.sh update finalize."
    return "$EXIT_PRECHECK_FAILED"
  fi

  kernel_lifecycle_ensure_fedora_fallback ensure || return $?
  kernel_lifecycle_prune_old || return $?
  kernel_lifecycle_write_state system-update
  ui_check OK 'Kernel N/N-1' "running N=$target; rollback N-1=$(kernel_lifecycle_previous_installed)"
}

kernel_lifecycle_rollback() {
  kernel_lifecycle_require_host_gate || return $?
  command_exists grubby || { ui_error 'grubby is required for kernel rollback'; return "$EXIT_PRECHECK_FAILED"; }
  local previous latest
  latest="$(kernel_lifecycle_latest_installed)"
  previous="$(kernel_lifecycle_previous_installed)"
  [[ -n "$previous" && "$previous" != "$latest" ]] || { ui_error 'No N-1 kernel is installed for rollback; use ./control.sh kernel fallback for the Fedora kernel'; return "$EXIT_PRECHECK_FAILED"; }
  [[ -e "$(kernel_lifecycle_boot_image "$previous")" ]] || { ui_error "Boot image missing for N-1 kernel: $previous"; return "$EXIT_POSTCHECK_FAILED"; }
  sudo grubby --set-default "$(kernel_lifecycle_boot_image "$previous")"
  [[ "$(kernel_lifecycle_default_release)" == "$previous" ]] || { ui_error "Unable to set N-1 kernel as GRUB default: $previous"; return "$EXIT_POSTCHECK_FAILED"; }
  kernel_lifecycle_write_state rollback-selected
  ui_check OK 'Kernel rollback' "N-1=$previous is now GRUB default; N=$latest remains installed"
}

kernel_lifecycle_status() {
  local running latest previous available default count limit dnf_limit
  running="$(uname -r)"
  latest="$(kernel_lifecycle_latest_installed)"
  previous="$(kernel_lifecycle_previous_installed)"
  available="$(kernel_lifecycle_probe_latest_stable 2>/dev/null || true)"
  default="$(kernel_lifecycle_default_release)"
  count="$(kernel_lifecycle_installed_count)"
  limit="$(kernel_lifecycle_max_installed)"
  dnf_limit="$(kernel_lifecycle_dnf_limit 2>/dev/null || true)"
  printf 'mode=rolling-n-nminus1\n'
  printf 'channel=%s\n' "$(kernel_channel 2>/dev/null || echo invalid)"
  printf 'running=%s\n' "$running"
  printf 'latest_installed=%s\n' "${latest:-none}"
  printf 'previous_installed=%s\n' "${previous:-none}"
  printf 'fedora_fallback=%s\n' "$(kernel_lifecycle_fedora_fallback)"
  printf 'grub_default=%s\n' "${default:-unknown}"
  printf 'upstream_latest=%s\n' "$(kernel_lifecycle_upstream_latest 2>/dev/null || echo unresolved)"
  printf 'latest_available=%s\n' "${available:-unresolved}"
  printf 'installed_count=%s\n' "$count"
  printf 'max_installed=%s\n' "$limit"
  printf 'dnf_installonly_limit=%s\n' "${dnf_limit:-unknown}"
}

# Comma-separated kernel packages managed by the project (dnf --exclude list).
kernel_lifecycle_managed_packages_csv() {
  kernel_channel_packages | paste -sd, -
}

kernel_lifecycle_pin_target() {
  kernel_channel_release_matches "$1" || return "$EXIT_CONFIG_FAILED"
  sudo python3 "$REPO_ROOT/scripts/kernel/pin-upstream-target.py" "$1"
}
kernel_lifecycle_lock_hash() {
  sudo sha256sum /etc/dnf/versionlock.toml | awk '{print $1}'
}
