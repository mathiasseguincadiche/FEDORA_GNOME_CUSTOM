#!/usr/bin/env bash
# Behavioral test: runs the Ubuntu-grade polish module against a fake GNOME
# (gsettings store, gnome-extensions, systemctl, rpm) and checks real outcomes.
# shellcheck disable=SC2317,SC2034,SC2016,SC2030,SC2031,SC2329
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rc=$?; ((rc == 0)) || cat "$tmp/errors.log" 2>/dev/null >&2; rm -rf "$tmp"' EXIT
fail() { echo "gnome polish behavior: FAIL: $*" >&2; exit 1; }

store="$tmp/gsettings"; mkdir -p "$store" "$tmp/bin" "$tmp/home" "$tmp/repo/scripts/gnome" "$tmp/repo/systemd/user" "$tmp/repo/manifests"
cat > "$tmp/bin/gsettings" <<SH
#!/usr/bin/env bash
op="\$1"; schema="\$2"; key="\$3"
file="$store/\$schema.\$key"
case "\$op" in
  get) if [[ -r "\$file" ]]; then cat "\$file"; elif [[ "\$key" == color-scheme ]]; then echo "'default'"; else echo "'upstream'"; fi ;;
  set)
    value="\$4"
    # Mimic GVariant parsing: a bare word that is not a bool/number is a string.
    if [[ ! "\$value" =~ ^(true|false|[0-9]+|(u?int(32|64)|double)\ [0-9.]+|\'.*\')\$ ]]; then value="'\$value'"; fi
    printf '%s\n' "\$value" > "\$file"; printf '%s %s\n' "\$schema" "\$key" >> "$tmp/set.log" ;;
  *) exit 1 ;;
esac
SH
cat > "$tmp/bin/gnome-extensions" <<SH
#!/usr/bin/env bash
case "\$1" in
  list) echo 'tiling-assistant@leleat-on-github' ;;
  info)
    [[ "\${LC_ALL:-}" == C ]] || exit 91
    if [[ -e "$tmp/enabled" ]]; then
      state="\$(cat "$tmp/extension-state" 2>/dev/null || echo ACTIVE)"
      printf 'Enabled: Yes\nState: %s\n' "\$state"
    else
      printf 'Enabled: No\nState: INACTIVE\n'
    fi ;;
  enable) touch "$tmp/enabled"; echo enable >> "$tmp/extension-enable.log" ;;
esac
SH
printf '#!/usr/bin/env bash\nexit 0\n' > "$tmp/bin/systemctl"
printf '#!/usr/bin/env bash\n[[ "${!#}" == adw-gtk3-theme ]]\n' > "$tmp/bin/rpm"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s/sudo.log"\n' "$tmp" > "$tmp/bin/sudo"
chmod +x "$tmp/bin/"*

# Isolated repository copy: the real installer would download from GitHub.
cp "$ROOT/scripts/gnome/gtk3-theme-follow.sh" "$tmp/repo/scripts/gnome/"
cp "$ROOT/systemd/user/fedora-gnome-gtk3-theme-follow.service" "$tmp/repo/systemd/user/"
cp "$ROOT/manifests/packages-gnome-polish.txt" "$tmp/repo/manifests/"
printf '#!/usr/bin/env bash\necho "$@" > "%s/tiling-install.args"\n' "$tmp" > "$tmp/repo/scripts/gnome/install-tiling-assistant.sh"
# The reviewed archive cache check and the post-install proof are stubbed:
# their real behaviour is covered by test_extension_lock_behavior.sh.
printf '#!/usr/bin/env bash\necho "$@" >> "%s/archive.args"\nexit "${T_ARCHIVE_RC:-0}"\n' "$tmp" > "$tmp/repo/scripts/gnome/install-pinned-extension.sh"

run_module() {
  (
    PATH="$tmp/bin:$PATH"; HOME="$tmp/home"; REPO_ROOT="$tmp/repo"
    source "$ROOT/lib/constants.sh"
    source "$ROOT/lib/common.sh"
    is_true() { [[ "${1,,}" == true ]]; }
    command_exists() { command -v "$1" >/dev/null 2>&1; }
    log_info() { :; }; log_warn() { :; }; log_error() { printf '%s\n' "$*" >> "$tmp/errors.log"; }
    source "$ROOT/lib/mutations.sh"
    # shellcheck disable=SC1091
    source "$ROOT/config/gnome-extensions.lock"; source "$ROOT/config/gnome.conf"; source "$ROOT/config/gnome-polish.conf"
    for override in "${@:2}"; do eval "$override"; done
    source "$ROOT/modules/gnome/24c_ubuntu_polish.sh"
    "gnome_polish_$1"
  )
}

# 1. Dry-run never mutates anything.
run_module precheck
run_module apply DRY_RUN=true
[[ ! -e "$tmp/set.log" && ! -e "$tmp/sudo.log" && ! -e "$tmp/tiling-install.args" ]] || fail 'dry-run mutated the system'

grep -Fxq -- '--cache-check TILING_ASSISTANT' "$tmp/archive.args" || fail 'precheck did not check the Tiling Assistant archive cache'
rc=0; T_ARCHIVE_RC=11 run_module precheck || rc=$?
[[ "$rc" -eq 20 ]] || fail "missing Tiling Assistant archive accepted (rc=$rc)"
grep -Fq 'Run ./control.sh artifacts fetch' "$tmp/errors.log" || fail 'archive refusal does not name the fetch command'

# 2. Invalid configuration is refused before any change.
rc=0; run_module precheck POLISH_ACCENT_COLOR=rainbow || rc=$?
[[ "$rc" -eq 60 ]] || fail "invalid accent accepted (rc=$rc)"
rc=0; run_module precheck POLISH_DOCK_ICON_SIZE=500 || rc=$?
[[ "$rc" -eq 60 ]] || fail "absurd icon size accepted (rc=$rc)"

# 3. Real APPLY converges and POSTCHECK proves it.
run_module apply DRY_RUN=false
grep -Fq 'adw-gtk3-theme' "$tmp/sudo.log" || fail 'adw-gtk3-theme not installed'
grep -Fq 'tiling-assistant@leleat-on-github' "$tmp/tiling-install.args" || fail 'Tiling Assistant installer not called'
[[ "$(cat "$store/org.gnome.shell.extensions.dash-to-dock.dock-position")" == "'LEFT'" ]] || fail 'dock not moved left'
[[ "$(cat "$store/org.gnome.shell.extensions.dash-to-dock.disable-overview-on-startup")" == true ]] || fail 'session still opens on overview'
[[ "$(cat "$store/org.gnome.desktop.interface.accent-color")" == "'orange'" ]] || fail 'accent color'
[[ "$(cat "$store/org.gnome.desktop.interface.color-scheme")" == "'prefer-dark'" ]] || fail 'OLED dark default not applied'
[[ "$(cat "$store/org.gnome.desktop.interface.gtk-theme")" == "'adw-gtk3-dark'" ]] || fail 'GTK3 theme not aligned with dark style'
[[ "$(cat "$store/org.gnome.shell.extensions.dash-to-dock.intellihide")" == true ]] || fail 'OLED-safe dock intellihide missing'
[[ "$(cat "$store/org.gnome.desktop.session.idle-delay")" == 'uint32 300' ]] || fail 'OLED idle blank missing'
[[ -x "$tmp/home/.local/libexec/fedora-gnome-gtk3-theme-follow" ]] || fail 'light/dark watcher not installed'
[[ -e "$tmp/enabled" ]] || fail 'Tiling Assistant not enabled'
run_module postcheck DRY_RUN=false || fail 'postcheck rejected a converged desktop'
grep -Fxq -- '--verify-installed TILING_ASSISTANT' "$tmp/archive.args" || fail 'postcheck did not prove the installed Tiling Assistant tree'
rc=0; T_ARCHIVE_RC=1 run_module postcheck DRY_RUN=false || rc=$?
[[ "$rc" -eq 40 ]] || fail "postcheck accepted a Tiling Assistant tree that differs from the archive (rc=$rc)"

# GNOME 51 ACTIVE is already converged: APPLY must not re-enable the extension.
enable_count="$(wc -l < "$tmp/extension-enable.log")"
run_module apply DRY_RUN=false
[[ "$(wc -l < "$tmp/extension-enable.log")" == "$enable_count" ]] || fail 'ACTIVE extension was enabled again'

# Run the actual doctor with an isolated bootstrap, not the host engine/session.
mkdir -p "$tmp/repo/diagnostics" "$tmp/repo/lib" "$tmp/repo/modules/gnome"
cp "$ROOT/diagnostics/polish-doctor" "$tmp/repo/diagnostics/"
cp "$ROOT/modules/gnome/24c_ubuntu_polish.sh" "$tmp/repo/modules/gnome/"
cat > "$tmp/repo/lib/bootstrap.sh" <<SH
source "$ROOT/lib/constants.sh"
source "$ROOT/lib/common.sh"
engine_bootstrap() {
  source "$ROOT/config/gnome-extensions.lock"
  source "$ROOT/config/gnome.conf"
  source "$ROOT/config/gnome-polish.conf"
}
SH
source_dir="$tmp/data/gnome-shell/extensions/tiling-assistant@leleat-on-github"
mkdir -p "$source_dir"
source "$ROOT/config/gnome-extensions.lock"
printf 'sha256=%s\n' "$TILING_ASSISTANT_SHA256" > "$source_dir/.fedora-gnome-custom-source"
run_doctor() {
  PATH="$tmp/bin:$PATH" HOME="$tmp/home" XDG_DATA_HOME="$tmp/data" XDG_CURRENT_DESKTOP=GNOME \
    bash "$tmp/repo/diagnostics/polish-doctor" --quiet
}
run_doctor || fail 'doctor rejected GNOME 51 ACTIVE extension'
for state in INACTIVE ERROR 'OUT OF DATE'; do
  printf '%s\n' "$state" > "$tmp/extension-state"
  rc=0; run_module postcheck DRY_RUN=false || rc=$?
  [[ "$rc" -eq 40 ]] || fail "postcheck accepted $state extension (rc=$rc)"
  if run_doctor; then fail "doctor accepted $state extension"; fi
done
rm "$tmp/extension-state"

# 4. The user switches to light in GNOME Settings: GTK3 follows, it is NOT drift,
#    and a later APPLY does not force dark mode back.
echo "'default'" > "$store/org.gnome.desktop.interface.color-scheme"
PATH="$tmp/bin:$PATH" bash "$tmp/home/.local/libexec/fedora-gnome-gtk3-theme-follow" once
[[ "$(cat "$store/org.gnome.desktop.interface.gtk-theme")" == "'adw-gtk3'" ]] || fail 'light style not mirrored'
run_module postcheck DRY_RUN=false || fail 'postcheck treated the user light/dark choice as drift'
run_module apply DRY_RUN=false
[[ "$(cat "$store/org.gnome.desktop.interface.color-scheme")" == "'default'" ]] || fail 'APPLY overwrote the user light/dark choice'

# 5. Drift is detected.
echo "'BOTTOM'" > "$store/org.gnome.shell.extensions.dash-to-dock.dock-position"
rc=0; run_module postcheck DRY_RUN=false || rc=$?
[[ "$rc" -eq 40 ]] || fail "dock drift not detected (rc=$rc)"
grep -Fq 'dock-position' "$tmp/errors.log" || fail 'drift message does not name the key'

echo 'gnome polish behavior: PASS'
