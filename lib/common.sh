#!/usr/bin/env bash
# REPO_ROOT is intentionally injected by the repository entrypoints before this library is sourced.
# shellcheck disable=SC2153

is_true() {
  case "${1,,}" in true|1|yes|on) return 0 ;; *) return 1 ;; esac
}

command_exists() { command -v "$1" >/dev/null 2>&1; }

# rpm -q writes "package X is not installed" on stdout: never take its output
# as a version. Prints the formatted value of an installed package, fails otherwise.
rpm_installed_query() {
  local format="$1" pkg="$2" value
  value="$(rpm -q --qf "$format" "$pkg" 2>/dev/null)" || return 1
  [[ -n "$value" ]] || return 1
  printf '%s\n' "$value"
}

# Read the complete journal before searching. Failed/empty reads are not health
# proofs; grep never closes a live journalctl pipe early (SIGPIPE).
journal_require_clean() {
  local pattern="$1" journal error_file rc=0
  shift
  error_file="$(mktemp)" || return 2
  if ! journal="$(journalctl --no-pager "$@" 2>"$error_file")" || [[ -z "$journal" || -s "$error_file" ]]; then
    rm -f "$error_file"
    printf 'Journal unavailable or incomplete; refusing a health PASS.\n' >&2
    return 2
  fi
  rm -f "$error_file"
  # A whole-boot read without any records cannot prove health. A bounded
  # --since window may legitimately contain no new records.
  if [[ "$journal" == '-- No entries --' && " $* " != *' --since '* ]]; then
    printf 'Journal has no records; refusing a health PASS.\n' >&2
    return 2
  fi
  grep -Ei -- "$pattern" <<<"$journal" >/dev/null || rc=$?
  case "$rc" in
    1) return 0 ;;
    0) printf 'Critical kernel journal signature detected.\n' >&2; return 1 ;;
    *) printf 'Kernel journal search failed.\n' >&2; return 2 ;;
  esac
}

kernel_journal_require_clean() {
  local pattern="$1"
  shift
  journal_require_clean "$pattern" -k -b "$@"
}

normalize_hex() {
  local value="${1,,}"
  printf '%s\n' "${value#0x}"
}

repo_commit() {
  git -C "$REPO_ROOT" rev-parse HEAD 2>/dev/null || printf 'unknown\n'
}

runtime_virtualization_detect() {
  local virt=''
  if command_exists systemd-detect-virt; then
    virt="$(systemd-detect-virt --container 2>/dev/null || true)"
    if [[ -n "$virt" && "$virt" != none ]]; then
      printf 'container\n'
      return 0
    fi
    virt="$(systemd-detect-virt --vm 2>/dev/null || true)"
    if [[ -n "$virt" && "$virt" != none ]]; then
      printf 'vm\n'
      return 0
    fi
  fi
  if [[ -e /.dockerenv || -e /run/.containerenv ]]; then
    printf 'container\n'
    return 0
  fi
  return 1
}

runtime_baremetal_proven() {
  local rc=0
  command_exists systemd-detect-virt || return 1
  if systemd-detect-virt --quiet >/dev/null 2>&1; then
    return 1
  else
    rc=$?
  fi
  # systemd-detect-virt returns 1 when no virtualization is detected. Any
  # other status is ambiguous and must not be promoted to bare metal.
  ((rc == 1))
}

runtime_environment_detect() {
  local virtualized=''
  if is_true "${GITHUB_ACTIONS:-false}" || is_true "${GITLAB_CI:-false}" || is_true "${CI:-false}"; then
    printf 'ci\n'
    return 0
  fi
  if grep -qiE '(microsoft|wsl)' /proc/sys/kernel/osrelease /proc/version 2>/dev/null; then
    printf 'wsl2\n'
    return 0
  fi
  virtualized="$(runtime_virtualization_detect || true)"
  if [[ -n "$virtualized" ]]; then
    printf '%s\n' "$virtualized"
    return 0
  fi
  if runtime_baremetal_proven; then
    printf 'baremetal\n'
  else
    printf 'unknown\n'
  fi
}

runtime_environment() {
  printf '%s\n' "${RUNTIME_ENVIRONMENT:-$(runtime_environment_detect)}"
}

runtime_is_baremetal() { [[ "$(runtime_environment)" == baremetal ]]; }
runtime_is_live() {
  local cmdline
  cmdline="$(cat /proc/cmdline 2>/dev/null || true)"
  [[ "$cmdline" == *rd.live.image* || "$cmdline" == *root=live:* || -d /run/initramfs/live ]]
}

runtime_is_wsl2() { [[ "$(runtime_environment)" == wsl2 ]]; }
runtime_is_vm() { [[ "$(runtime_environment)" == vm ]]; }

runtime_vm_vendor_detect() {
  command_exists systemd-detect-virt || return 1
  local vendor
  vendor="$(systemd-detect-virt --vm 2>/dev/null || true)"
  [[ -n "$vendor" && "$vendor" != none ]] || return 1
  printf '%s\n' "$vendor"
}

runtime_virtualbox_dmi_payload() {
  local path
  for path in /sys/class/dmi/id/product_name /sys/class/dmi/id/sys_vendor /sys/class/dmi/id/board_vendor; do
    [[ -r "$path" ]] && cat "$path"
  done
}

runtime_is_virtualbox() {
  runtime_is_vm || return 1
  [[ "$(runtime_vm_vendor_detect || true)" == oracle ]] || return 1
  runtime_virtualbox_dmi_payload 2>/dev/null | grep -Ei 'VirtualBox|Oracle|innotek' >/dev/null
}

drm_render_node_for_pci_id() {
  local wanted_vendor wanted_device node vendor device
  local drm_root="${DRM_SYSFS_ROOT:-/sys/class/drm}"
  wanted_vendor="$(normalize_hex "$1")"
  wanted_device="$(normalize_hex "$2")"
  for node in "$drm_root"/renderD*; do
    [[ -r "$node/device/vendor" && -r "$node/device/device" ]] || continue
    read -r vendor < "$node/device/vendor"
    read -r device < "$node/device/device"
    if [[ "$(normalize_hex "$vendor")" == "$wanted_vendor" && "$(normalize_hex "$device")" == "$wanted_device" ]]; then
      printf '/dev/dri/%s\n' "$(basename "$node")"
      return 0
    fi
  done
  return 1
}

# GNOME Shell 50 distinguishes enabled preference from ACTIVE runtime state.
# Upstream: gnome-shell/50.0/subprojects/extensions-tool/src/main.c.
gnome_extension_active() {
  local info
  info="$(LC_ALL=C gnome-extensions info "$1" 2>/dev/null)" || return 1
  grep -Eq '^[[:space:]]*State:[[:space:]]+ACTIVE[[:space:]]*$' <<< "$info"
}

# A running Wayland GNOME Shell only scans extension directories at login: an
# extension installed during APPLY stays unknown to this session until the user
# logs out and back in. It is then scheduled through org.gnome.shell
# enabled-extensions (read by the Shell at the next login) instead of failing
# APPLY. Doctors and Gate 3 still require the ACTIVE state after that login.
gnome_extension_known() { gnome-extensions list 2>/dev/null | grep -Fx "$1" >/dev/null; }

gnome_extension_installed_on_disk() {
  local dir
  for dir in "${XDG_DATA_HOME:-$HOME/.local/share}/gnome-shell/extensions" /usr/share/gnome-shell/extensions; do
    [[ -r "$dir/$1/metadata.json" ]] && return 0
  done
  return 1
}

# gsettings_strv_edit ADD|REMOVE CURRENT_VALUE UUID -> new GVariant string array.
gsettings_strv_edit() {
  python3 -c '
import ast, sys
action, current, item = sys.argv[1:4]
text = current.strip()
if text.startswith("@as "):
    text = text[4:]
values = [str(v) for v in ast.literal_eval(text)]
if action == "ADD" and item not in values:
    values.append(item)
if action == "REMOVE":
    values = [v for v in values if v != item]
print("[" + ", ".join("\x27" + v + "\x27" for v in values) + "]")
' "$1" "$2" "$3"
}

gnome_extension_enabled_setting() {
  local value
  value="$(gsettings get org.gnome.shell enabled-extensions 2>/dev/null)" || return 1
  grep -Fq "'$1'" <<< "$value"
}

gnome_extension_pending_marker() { printf '%s/gnome/extensions-pending-relogin\n' "${STATE_ROOT:-$REPO_ROOT/state}"; }

gnome_extension_schedule_relogin() {
  local uuid="$1" current marker
  current="$(gsettings get org.gnome.shell enabled-extensions 2>/dev/null)" || return 1
  run_mutating GNOME gsettings set org.gnome.shell enabled-extensions "$(gsettings_strv_edit ADD "$current" "$uuid")" || return 1
  current="$(gsettings get org.gnome.shell disabled-extensions 2>/dev/null)" || return 1
  run_mutating GNOME gsettings set org.gnome.shell disabled-extensions "$(gsettings_strv_edit REMOVE "$current" "$uuid")" || return 1
  is_true "${DRY_RUN:-true}" && return 0
  marker="$(gnome_extension_pending_marker)"
  mkdir -p "$(dirname "$marker")" || return 1
  grep -Fxqs "$uuid" "$marker" || printf '%s\n' "$uuid" >> "$marker"
}

# Postcheck form: ACTIVE now, or installed, enabled for the next login, user
# extensions allowed and still unknown to this already running session.
gnome_extension_active_or_pending() {
  local uuid="$1"
  gnome_extension_active "$uuid" && return 0
  gnome_extension_known "$uuid" && return 1
  gnome_extension_installed_on_disk "$uuid" || return 1
  gnome_extension_enabled_setting "$uuid" || return 1
  [[ "$(gsettings get org.gnome.shell disable-user-extensions 2>/dev/null)" == false ]] || return 1
  log_warn GNOME "$uuid is installed and enabled for the next login; log out and back in, then run ./diagnostics/gnome-doctor"
}

# gnome_extension_archive_cached LABEL PREFIX: the qualified archive is in the local
# cache and verified, read-only and offline (lib/gnome_extension_cache.sh). Shared by
# gnome.extensions, gnome.telemetry and gnome.polish; the installer itself never downloads.
gnome_extension_archive_cached() {
  bash "$REPO_ROOT/scripts/gnome/install-pinned-extension.sh" --cache-check "$2" && return 0
  log_error GNOME "The qualified $1 archive (profiles/fedora45/gnome-extensions.lock) is not in the local cache, or the cached copy fails verification. Run ./control.sh artifacts fetch, then the dry-run again."
  return "$EXIT_PRECHECK_FAILED"
}

# gnome_extension_archive_installed PREFIX: the installed extension is exactly the
# qualified archive (every file), not only a matching source marker.
gnome_extension_archive_installed() {
  bash "$REPO_ROOT/scripts/gnome/install-pinned-extension.sh" --verify-installed "$1" >/dev/null
}

gnome_extension_enable_checked() {
  local label="$1" uuid="$2"
  command_exists gnome-extensions || { log_error GNOME 'gnome-extensions command unavailable'; return "$EXIT_APPLY_FAILED"; }
  if ! gnome_extension_known "$uuid"; then
    gnome_extension_installed_on_disk "$uuid" || { log_error GNOME "$label ($uuid) is not installed"; return "$EXIT_APPLY_FAILED"; }
    gnome_extension_schedule_relogin "$uuid" || { log_error GNOME "Cannot schedule $label for the next login"; return "$EXIT_APPLY_FAILED"; }
    log_warn GNOME "$label is installed; this running GNOME session cannot load it. It is enabled for the next login: log out and back in after APPLY"
    return 0
  fi
  if ! gnome_extension_active "$uuid"; then
    run_mutating GNOME gnome-extensions enable "$uuid" || return "$EXIT_APPLY_FAILED"
  fi
}
