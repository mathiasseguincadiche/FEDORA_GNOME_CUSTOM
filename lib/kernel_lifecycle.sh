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

kernel_channel_release_marker() {
  case "$(kernel_channel)" in
    vanilla) printf 'vanilla\n' ;;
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

kernel_channel_release_matches() {
  [[ "$1" =~ ^[0-9]+[.][0-9]+([.][0-9]+)?-[0-9.]+[.]vanilla[.]fc[0-9]+[.]x86_64$ ]]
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
  first="$(printf '%s\n%s\n' "$minimum" "$version" | sort -V | head -n1)"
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
    [[ "$KERNEL_DNF_RELEASE" == 44 || "$KERNEL_DNF_RELEASE" == 45 ]] || return 1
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

kernel_lifecycle_latest_available() {
  local core
  local -a repo_args=()
  mapfile -t repo_args < <(kernel_lifecycle_repo_args)
  (( ${#repo_args[@]} > 0 )) || return 1
  core="$(kernel_channel_core_package)" || return 1
  kernel_lifecycle_query_dnf --refresh "${repo_args[@]}" repoquery --available \
    --qf $'%{VERSION}-%{RELEASE}.%{ARCH}\n' "$core" 2>/dev/null \
    | grep -E '^[0-9]+[.][0-9]+([.][0-9]+)?-[0-9.]+[.]vanilla[.]fc[0-9]+[.]x86_64$' \
    | sort -V | tail -n1
}

# Select the exact kernel.org stable version among allowed COPR packages. A
# numerically higher RPM version can be a pre-release that Fedora packages
# without an rc marker, so it must never hide an available stable build.
kernel_lifecycle_available_for_upstream() {
  local upstream="$1" core candidate
  local -a repo_args=() matches=()
  mapfile -t repo_args < <(kernel_lifecycle_repo_args)
  (( ${#repo_args[@]} > 0 )) || return 1
  core="$(kernel_channel_core_package)" || return 1
  while IFS= read -r candidate; do
    kernel_channel_release_matches "$candidate" || continue
    kernel_lifecycle_version_matches_upstream "$candidate" "$upstream" || continue
    matches+=("$candidate")
  done < <(
    kernel_lifecycle_query_dnf --refresh "${repo_args[@]}" repoquery --available \
      --qf $'%{VERSION}-%{RELEASE}.%{ARCH}\n' "$core" 2>/dev/null
  )
  (( ${#matches[@]} > 0 )) || return 1
  printf '%s\n' "${matches[@]}" | sort -V | tail -n1
}

# Read-only availability probe used by the dry-run and the APPLY gate: proves
# that the exact kernel.org stable RPM is already published before APPLY starts
# mutating the system. It never enables the COPR or edits DNF configuration:
# when the COPR is not configured yet (first APPLY), its public repositories are
# read through --repofrompath (metadata only, nothing installed).
kernel_lifecycle_probe_copr_base() { printf '%s\n' 'https://download.copr.fedorainfracloud.org/results/@kernel-vanilla'; }

# Prints every available kernel-core VERSION-RELEASE.ARCH. With the COPR already
# configured, its enabled repositories are used; otherwise each public COPR
# repository is queried on its own, so one missing chroot cannot hide the other.
kernel_lifecycle_probe_candidates() {
  local core="$1" release base project
  local -a repo_args=()
  if kernel_lifecycle_channel_repo_id >/dev/null 2>&1; then
    mapfile -t repo_args < <(kernel_lifecycle_repo_args)
    (( ${#repo_args[@]} > 0 )) || return 1
    kernel_lifecycle_query_dnf --refresh "${repo_args[@]}" repoquery --available \
      --qf $'%{VERSION}-%{RELEASE}.%{ARCH}\n' "$core" 2>/dev/null || true
    return 0
  fi
  release="${KERNEL_DNF_RELEASE:-$(rpm -E %fedora 2>/dev/null || true)}"
  [[ "$release" =~ ^[0-9]+$ ]] || return 1
  base="$(kernel_lifecycle_probe_copr_base)"
  for project in stable fedora; do
    kernel_lifecycle_query_dnf --refresh \
      "--repofrompath=fgc-probe-kernel-vanilla-$project,$base/$project/fedora-$release-x86_64/" \
      "--repo=fgc-probe-kernel-vanilla-$project" repoquery --available \
      --qf $'%{VERSION}-%{RELEASE}.%{ARCH}\n' "$core" 2>/dev/null || true
  done
}

kernel_lifecycle_probe_latest_stable() {
  local upstream core candidate candidates
  local -a matches=()
  kernel_channel_require_platform || return $?
  command_exists dnf5 || { ui_error 'dnf5 is required to prove kernel RPM availability'; return "$EXIT_PRECHECK_FAILED"; }
  upstream="$(kernel_lifecycle_upstream_latest)" || {
    ui_error 'Cannot read the kernel.org stable release feed; APPLY would stop at the kernel step. Check the network and retry.'
    return "$EXIT_KERNEL_DEFERRED"
  }
  core="$(kernel_channel_core_package)" || return 1
  candidates="$(kernel_lifecycle_probe_candidates "$core")" || { ui_error 'Cannot build the read-only kernel repository query'; return "$EXIT_PRECHECK_FAILED"; }
  while IFS= read -r candidate; do
    kernel_channel_release_matches "$candidate" || continue
    kernel_lifecycle_version_matches_upstream "$candidate" "$upstream" || continue
    kernel_lifecycle_release_is_stable "$candidate" || continue
    kernel_lifecycle_version_at_least "$candidate" || continue
    matches+=("$candidate")
  done <<< "$candidates"
  (( ${#matches[@]} > 0 )) || {
    ui_error "kernel.org stable=$upstream is not yet published by $(kernel_channel_copr). APPLY would stop at the kernel step: retry the dry-run once the RPM is available (usually within a day)."
    return "$EXIT_KERNEL_DEFERRED"
  }
  printf '%s\n' "${matches[@]}" | sort -V | tail -n1
}

kernel_lifecycle_latest_nevras() {
  local release="$1" pkg found vr
  local -a required=() optional=() repo_args=()
  mapfile -t repo_args < <(kernel_lifecycle_repo_args)
  (( ${#repo_args[@]} > 0 )) || return 1
  mapfile -t required < <(kernel_channel_packages)
  mapfile -t optional < <(kernel_channel_optional_packages)
  vr="${release%.*}"
  for pkg in "${required[@]}"; do
    found="$(kernel_lifecycle_query_dnf "${repo_args[@]}" repoquery --available --qf $'%{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}\n' "$pkg" 2>/dev/null \
      | grep -Fx "$pkg-$release" | head -n1)"
    [[ -n "$found" ]] || { ui_error "Exact upstream NEVRA missing for $pkg release=$release"; return 1; }
    printf '%s\n' "$found"
  done
  for pkg in "${optional[@]}"; do
    kernel_lifecycle_query_dnf "${repo_args[@]}" repoquery --available --qf $'%{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}\n' "$pkg" 2>/dev/null \
      | grep -F -- "-$vr." | sort -V | tail -n1 || true
  done
}

kernel_lifecycle_expected_nevra_count() {
  kernel_channel_packages | wc -l | tr -d '[:space:]'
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
  kernel_lifecycle_installed_releases | grep -Fxq "$release"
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
    | awk -F= '$1 ~ /^[[:space:]]*installonly_limit[[:space:]]*$/ {gsub(/[[:space:]]/, "", $2); print $2; exit}'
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

# RPMs may encode the first final series release as X.Y.0, kernel.org as X.Y.
kernel_lifecycle_version_matches_upstream() {
  local version="${1%%-*}" upstream="$2"
  [[ "$version" == "$upstream" ]] && return 0
  [[ "$upstream" =~ ^[0-9]+[.][0-9]+$ && "$version" == "$upstream.0" ]]
}

kernel_lifecycle_resolve_latest_stable() {
  local available upstream
  kernel_channel_require_platform || return $?
  upstream="$(kernel_lifecycle_upstream_latest)" || {
    ui_error 'Cannot verify the current kernel.org release feed; refusing a stale target.'
    return "$EXIT_KERNEL_DEFERRED"
  }
  available="$(kernel_lifecycle_available_for_upstream "$upstream")" || {
    local highest
    highest="$(kernel_lifecycle_latest_available 2>/dev/null || true)"
    ui_error "kernel.org stable=$upstream; highest RPM candidate=${highest:-none}; exact stable RPM unavailable. Packaging is pending; no other kernel is called latest."
    return "$EXIT_KERNEL_DEFERRED"
  }
  if ! kernel_lifecycle_release_is_stable "$available" ||
     ! kernel_lifecycle_version_at_least "$available" ||
     ! kernel_channel_release_matches "$available" ||
     ! kernel_lifecycle_version_matches_upstream "$available" "$upstream"; then
      ui_error "Refusing unstable, custom or unsupported kernel: $available"
      return "$EXIT_SECURITY_BLOCK"
  fi
  printf '%s\n' "$available"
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
        --qf $'%{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}\n' "$pkg" 2>/dev/null | grep -Fx "$pkg-$target" | head -n1)"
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

kernel_lifecycle_install_latest() {
  kernel_lifecycle_require_install_gate || return $?
  kernel_lifecycle_ensure_tooling_and_repo || return $?
  kernel_lifecycle_ensure_dnf_retention || return $?
  kernel_lifecycle_ensure_fedora_fallback ensure || return $?

  local available installed
  local -a exact_nevras=() install_args=()
  available="$(kernel_lifecycle_resolve_latest_stable)" || return $?
  mapfile -t exact_nevras < <(kernel_lifecycle_latest_nevras "$available")
  (( ${#exact_nevras[@]} >= $(kernel_lifecycle_expected_nevra_count) )) || { ui_error "Incomplete exact $(kernel_channel_label) NEVRA set"; return "$EXIT_POSTCHECK_FAILED"; }
  kernel_lifecycle_pin_target "$available" || return $?
  is_true "${KERNEL_VENDOR_CHANGE_ALLOWED:-true}" && install_args+=(--setopt=allow_vendor_change=1)
  sudo dnf5 -y "${install_args[@]}" install "${exact_nevras[@]}" || return $?

  installed="$(kernel_lifecycle_latest_installed)"
  [[ "$installed" == "$available" ]] || { ui_error "Kernel install mismatch: installed=${installed:-missing} available=$available"; return "$EXIT_POSTCHECK_FAILED"; }
  kernel_lifecycle_set_latest_default || return $?
  kernel_lifecycle_prune_old || return $?
  kernel_lifecycle_write_state initial-install
  ui_check OK "$(kernel_channel_label) rolling" "$installed installed directly; previous kernel retained as N-1"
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
  available="$(kernel_lifecycle_latest_available 2>/dev/null || true)"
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
