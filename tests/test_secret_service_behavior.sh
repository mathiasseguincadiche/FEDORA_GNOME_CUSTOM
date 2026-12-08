#!/usr/bin/env bash
# ADR 0022 run for real with fake rpm, busctl, sudo and systemctl: oo7 is the only Secret
# Service. The shared helpers read packages and the bus owner, the desktop module refuses
# GNOME Keyring at precheck and excludes it from its transaction, and the real
# desktop-integration-doctor reports a legacy package or a foreign bus owner as KO.
# shellcheck disable=SC2016,SC1090,SC1091,SC2015
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
fail() { echo "secret service behavior: FAIL: $*" >&2; exit 1; }

fixture="$tmp/repo"
mkdir -p "$fixture" "$tmp/bin" "$tmp/home"
(cd "$ROOT" && git ls-files -z | xargs -0 cp --parents -t "$fixture")
export HOME="$tmp/home" T_LOG="$tmp/calls"
unset XDG_CONFIG_HOME XDG_STATE_HOME

fake() { printf '#!/usr/bin/env bash\n%s\n' "$2" > "$tmp/bin/$1"; chmod +x "$tmp/bin/$1"; }
# rpm: every queried package is installed, except GNOME Keyring unless listed in T_LEGACY.
fake rpm '[[ "$1" == -q ]] || exit 1; shift
for pkg; do
  case "$pkg" in -*) continue ;; gnome-keyring|gnome-keyring-pam) [[ " ${T_LEGACY:-} " == *" $pkg "* ]] || exit 1 ;; esac
done'
# busctl: T_OWNER is the credential line of the bus-name owner; T_BUS_RC breaks the bus.
fake busctl '[[ "$1" == --user ]] || exit 99
case "$2" in
  introspect) exit "${T_BUS_RC:-0}" ;;
  status) [[ "${T_BUS_RC:-0}" == 0 ]] || exit 1; printf "PID=4242\n%s\n" "${T_OWNER:-Comm=oo7-daemon}" ;;
  *) exit 99 ;;
esac'
fake sudo 'printf "sudo %s\n" "$*" >> "$T_LOG"'
fake systemctl 'if [[ "$1" == --user ]]; then printf "systemctl %s\n" "$*" >> "$T_LOG"; fi; exit 0'
fake dnf ':'
fake locale 'echo fr_FR.utf8'
export PATH="$tmp/bin:$PATH"

cd "$fixture"
REPO_ROOT="$fixture"
source "$fixture/lib/bootstrap.sh"
engine_load_libraries
config_load
log_info() { :; }; log_error() { :; }
# The module sources lib/secret_service.sh, as in production.
source "$fixture/modules/desktop/26_desktop_integration.sh"

# 1. Shared helpers.
[[ -z "$(secret_service_legacy_installed)" ]] || fail 'legacy package reported on a clean oo7 host'
[[ "$(T_LEGACY='gnome-keyring gnome-keyring-pam' secret_service_legacy_installed | paste -sd' ')" == 'gnome-keyring gnome-keyring-pam' ]] \
  || fail 'installed GNOME Keyring packages not reported'
[[ "$(secret_service_legacy_exclude)" == 'gnome-keyring,gnome-keyring-pam' ]] || fail 'dnf exclusion list changed'
secret_service_owner_is_oo7 || fail 'oo7-daemon owner refused'
T_OWNER='Exe=/usr/libexec/oo7-daemon' secret_service_owner_is_oo7 || fail 'oo7-daemon executable refused'
for owner in 'Comm=gnome-keyring-d' 'Exe=/usr/bin/gnome-keyring-daemon' 'Comm=oo7-daemon-login' 'Comm=kwalletd6'; do
  if T_OWNER="$owner" secret_service_owner_is_oo7; then fail "foreign bus owner accepted: $owner"; fi
done
if T_BUS_RC=1 secret_service_owner_is_oo7; then fail 'unreachable Secret Service accepted'; fi

# 2. Module: precheck refuses GNOME Keyring before any change, apply excludes it.
desktop_integration_precheck || fail 'precheck refused a clean oo7 host'
for legacy in gnome-keyring gnome-keyring-pam 'gnome-keyring gnome-keyring-pam'; do
  rc=0; T_LEGACY="$legacy" desktop_integration_precheck || rc=$?
  [[ "$rc" == "$EXIT_PRECHECK_FAILED" ]] || fail "precheck accepted GNOME Keyring beside oo7: $legacy (rc=$rc)"
done
rm -f "$T_LOG"
DRY_RUN=false desktop_integration_apply || fail 'desktop integration apply failed'
grep -Eq '^sudo dnf -y install --exclude=gnome-keyring,gnome-keyring-pam .*oo7-daemon .*pam_oo7 .*oo7-portal' "$T_LOG" \
  || fail "transaction does not exclude GNOME Keyring: $(head -n1 "$T_LOG")"
grep -Eq 'gnome-keyring( |$)' <(sed 's/--exclude=[^ ]*//' "$T_LOG") && fail 'GNOME Keyring requested by the transaction'
grep -Fxq 'systemctl --user enable --now oo7-daemon.service' "$T_LOG" || fail 'oo7-daemon user unit not enabled'
rm -f "$T_LOG"
DRY_RUN=true desktop_integration_apply || fail 'preflight apply failed'
[[ ! -e "$T_LOG" ]] || fail "preflight changed the host: $(paste -sd'|' "$T_LOG")"

# 3. The real doctor: oo7 owner and packages pass; legacy package or foreign owner is KO.
doctor() { env XDG_CURRENT_DESKTOP=GNOME "$@" bash diagnostics/desktop-integration-doctor > "$tmp/out" 2>&1; }
doctor || { cat "$tmp/out" >&2; fail 'doctor refused a host served by oo7'; }
grep -Eq '^\[OK  \] Secret Service runtime +org.freedesktop.secrets owned by oo7-daemon' "$tmp/out" || fail 'doctor did not check the bus owner'
refused() { # refused PATTERN WHY VAR=VALUE...
  local pattern="$1" why="$2" rc=0; shift 2
  doctor "$@" || rc=$?
  (( rc != 0 )) && grep -Eq "^\[KO  \] $pattern" "$tmp/out" || { cat "$tmp/out" >&2; fail "doctor accepted $why (rc=$rc)"; }
}
refused 'Single Secret Service +GNOME Keyring installed beside oo7: gnome-keyring' 'GNOME Keyring beside oo7' T_LEGACY=gnome-keyring
refused 'Single Secret Service .*gnome-keyring-pam' 'the legacy PAM module' T_LEGACY=gnome-keyring-pam
refused 'Secret Service runtime' 'GNOME Keyring owning the bus' 'T_OWNER=Comm=gnome-keyring-d'
refused 'Secret Service runtime' 'an unreachable Secret Service' T_BUS_RC=1

echo 'secret service behavior: PASS'
