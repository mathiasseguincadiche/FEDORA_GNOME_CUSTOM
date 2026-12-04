#!/usr/bin/env bash
# Behavioral test: the Fedora 45 / GNOME 51 replacements (Show Desktop Button, Vitals, Gtk4 DING)
# are configured and verified through a fake gsettings store; the Fedora 44 identities keep
# selecting the original code paths.
# shellcheck disable=SC2317,SC2034,SC2016,SC2030,SC2031,SC2329
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
fail() { echo "extension variants behavior: FAIL: $*" >&2; exit 1; }

store="$tmp/gsettings"; mkdir -p "$store" "$tmp/bin" "$tmp/home"
cat > "$tmp/bin/gsettings" <<SH
#!/usr/bin/env bash
[[ "\$1" == --schemadir ]] && shift 2
op="\$1"; schema="\$2"; key="\$3"
file="$store/\$schema.\$key"
case "\$op" in
  get) [[ -r "\$file" ]] && cat "\$file" || echo unset ;;
  set) printf '%s\n' "\$4" > "\$file" ;;
  *) exit 1 ;;
esac
SH
printf '#!/usr/bin/env bash\nexit 0\n' > "$tmp/bin/xdg-user-dirs-update"
chmod +x "$tmp/bin/"*

run() {
  (
    PATH="$tmp/bin:$PATH"; HOME="$tmp/home"; XDG_DATA_HOME="$tmp/data"; REPO_ROOT="$ROOT"
    source "$ROOT/lib/constants.sh"
    is_true() { [[ "${1,,}" == true ]]; }
    command_exists() { command -v "$1" >/dev/null 2>&1; }
    run_mutating() { shift; "$@"; }
    log_warn() { :; }; log_error() { :; }
    source "$ROOT/config/gnome.conf"
    source "$ROOT/modules/gnome/24_gnome_extensions.sh"
    source "$ROOT/modules/gnome/24b_resource_monitor.sh"
    "$@"
  )
}
use_lock() { # use_lock FILE -> exports its variables for the next run
  set -a; source "$1"; set +a
}

# --- Fedora 45 reviewed identities -------------------------------------------------------
(
  use_lock "$ROOT/profiles/fedora45/gnome-extensions.lock"
  run gnome_show_desktop_is_button || fail 'Show Desktop Button identity not detected'
  run resource_monitor_is_vitals || fail 'Vitals identity not detected'
  [[ "$(run gnome_show_desktop_label)" == 'Show Desktop Button' ]] || fail 'button label'
  [[ "$(run resource_monitor_label)" == 'Vitals' ]] || fail 'vitals label'

  run gnome_show_desktop_plus_settings_apply || fail 'button settings apply'
  [[ "$(<"$store/org.gnome.shell.extensions.show-desktop-button.indicator-position")" == "'LEFT_END'" ]] || fail 'button position'
  [[ "$(<"$store/org.gnome.shell.extensions.show-desktop-button.show-desktop-shortcut")" == "['<Super>d']" ]] || fail 'button shortcut'
  run gnome_show_desktop_button_settings_check || fail 'button check on applied settings'
  printf "'RIGHT'\n" > "$store/org.gnome.shell.extensions.show-desktop-button.indicator-position"
  if run gnome_show_desktop_button_settings_check; then fail 'button check accepted a moved indicator'; fi

  run resource_monitor_vitals_apply || fail 'vitals apply'
  [[ "$(<"$store/org.gnome.shell.extensions.vitals.update-time")" == 2 ]] || fail 'vitals refresh'
  [[ "$(<"$store/org.gnome.shell.extensions.vitals.position-in-panel")" == 2 ]] || fail 'vitals position'
  expected="['_processor_usage_', '_memory_usage_', '__network-rx_max__', '__network-tx_max__']"
  [[ "$(<"$store/org.gnome.shell.extensions.vitals.hot-sensors")" == "$expected" ]] || fail 'vitals sensors'
  run resource_monitor_vitals_check || fail 'vitals check on applied settings'
  printf '5\n' > "$store/org.gnome.shell.extensions.vitals.update-time"
  if run resource_monitor_vitals_check; then fail 'vitals check accepted a changed refresh'; fi
  # The check verifies what apply wrote from the configuration, not fixed values.
  printf '2\n' > "$store/org.gnome.shell.extensions.vitals.update-time"
  # run() sources config/gnome.conf: the overrides are set after it, through eval.
  run eval 'RESOURCE_MONITOR_NETWORK=false RESOURCE_MONITOR_CPU_TEMPERATURE=false; resource_monitor_vitals_apply && resource_monitor_vitals_check' \
    || fail 'vitals check refused a configuration with network and CPU temperature off'
  [[ "$(<"$store/org.gnome.shell.extensions.vitals.show-network")" == false ]] || fail 'vitals network not turned off'
  if run resource_monitor_vitals_check; then fail 'vitals check accepted network off while the configuration enables it'; fi
  run resource_monitor_vitals_apply
  printf 'true\n' > "$store/org.gnome.shell.extensions.vitals.show-gpu"
  if run resource_monitor_vitals_check; then fail 'vitals check accepted GPU usage on while the configuration disables it'; fi
  run resource_monitor_vitals_apply

  # Gtk4 DING keeps the keys the DING settings code writes.
  run gnome_ding_settings_apply || fail 'gtk4 ding settings'
  [[ "$(<"$store/org.gnome.shell.extensions.gtk4-ding.show-trash")" == true ]] || fail 'ding trash'
  [[ "$(<"$store/org.gnome.shell.extensions.gtk4-ding.show-network-volumes")" == false ]] || fail 'ding network volumes'
)

# --- Fedora 44 identities keep the original paths -------------------------------------------
(
  use_lock "$ROOT/profiles/fedora44/gnome-extensions.lock"
  if run gnome_show_desktop_is_button; then fail 'Fedora 44 lock selected the Button variant'; fi
  if run resource_monitor_is_vitals; then fail 'Fedora 44 lock selected the Vitals variant'; fi
  [[ "$(run gnome_show_desktop_label)" == 'Show Desktop Plus' ]] || fail 'plus label'
  [[ "$(run resource_monitor_label)" == 'Resource Monitor' ]] || fail 'resource monitor label'
)

# Record actual module calls: Fedora 45 must never install the unversioned
# Dash to Dock/AppIndicator manifest before the reviewed RPM transaction.
(
  REPO_ROOT="$ROOT"
  source "$ROOT/lib/constants.sh"
  source "$ROOT/modules/gnome/24_gnome_extensions.sh"
  is_true() { [[ "${1,,}" == true ]]; }
  run_mutating() {
    printf '%s\n' "$*" >> "$tmp/rpm-calls"
    if [[ "${RPM_INSTALL_FAIL:-0}" == 1 ]]; then return 42; fi
  }
  install_manifest_packages() { printf 'manifest %s\n' "$*" >> "$tmp/rpm-calls"; }
  export ENABLE_DASH_TO_DOCK=true ENABLE_APPINDICATOR=true ENABLE_BLUR_MY_SHELL=false
  : > "$tmp/rpm-calls"
  HOST_RELEASE=45 gnome_extensions_install_rpms
  [[ "$(cat "$tmp/rpm-calls")" == "GNOME sudo bash $ROOT/scripts/gnome/install-fedora45-rpm-extensions.sh" ]] || fail 'Fedora 45 did not install the pinned RPMs directly'
  : > "$tmp/rpm-calls"
  HOST_RELEASE=45 ENABLE_BLUR_MY_SHELL=true gnome_extensions_install_rpms
  mapfile -t rpm_calls < "$tmp/rpm-calls"
  [[ "${#rpm_calls[@]}" == 3 && "${rpm_calls[0]}" == "GNOME sudo bash $ROOT/scripts/gnome/install-fedora45-rpm-extensions.sh" &&
    "${rpm_calls[1]}" == 'GNOME sudo dnf -y --repo=fedora --repo=updates --setopt=gpgcheck=1 install gnome-shell-extension-blur-my-shell' &&
    "${rpm_calls[2]}" == "GNOME python3 $ROOT/scripts/gnome/fedora45-rpm-extensions.py --verify" ]] || fail 'optional Blur RPM not isolated from qualified extensions'
  : > "$tmp/rpm-calls"
  rc=0
  HOST_RELEASE=45 ENABLE_BLUR_MY_SHELL=true RPM_INSTALL_FAIL=1 gnome_extensions_install_rpms || rc=$?
  [[ "$rc" == "$EXIT_APPLY_FAILED" && "$(wc -l < "$tmp/rpm-calls")" == 1 ]] || fail 'failed pinned transaction did not stop the module'
  : > "$tmp/rpm-calls"
  HOST_RELEASE=44 gnome_extensions_install_rpms
  [[ "$(cat "$tmp/rpm-calls")" == "manifest GNOME $ROOT/manifests/packages-gnome-extensions.txt" ]] || fail 'Fedora 44 manifest path changed'
)

python3 -B "$ROOT/tests/test_gnome51_extension_audit.py"
echo 'extension variants behavior: PASS'
