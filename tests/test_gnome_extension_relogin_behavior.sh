#!/usr/bin/env bash
# A Wayland GNOME Shell only discovers extensions at login. An extension
# installed during APPLY must be scheduled for the next login, not fail APPLY;
# the postcheck accepts exactly that state and nothing weaker.
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail() { echo "gnome extension relogin behavior: FAIL: $*" >&2; exit 1; }

REPO_ROOT="$ROOT"; STATE_ROOT="$tmp/state"; HOME="$tmp/home"; XDG_DATA_HOME="$HOME/.local/share"
EXIT_APPLY_FAILED=40
source "$ROOT/lib/common.sh"
source "$ROOT/lib/mutations.sh"
log_info() { :; }; log_warn() { printf 'WARN %s\n' "$*" >> "$tmp/log"; }; log_error() { printf 'ERROR %s\n' "$*" >> "$tmp/log"; }
command_exists() { [[ "$1" == gnome-extensions ]] || command -v "$1" >/dev/null 2>&1; }

# Fake session: KNOWN lists what the running Shell loaded, ACTIVE what runs.
KNOWN=''; ACTIVE=''
printf "@as []\n" > "$tmp/enabled"; printf "['x@y']\n" > "$tmp/disabled"; printf 'false\n' > "$tmp/no-user"
gnome-extensions() {
  case "$1" in
    list) [[ -z "$KNOWN" ]] || printf '%s\n' "$KNOWN" ;;
    info) [[ " $KNOWN " == *" $2 "* ]] || return 2; if [[ " $ACTIVE " == *" $2 "* ]]; then echo '  State: ACTIVE'; else echo '  State: INACTIVE'; fi ;;
    enable) printf 'enable %s\n' "$2" >> "$tmp/log"; ACTIVE="$ACTIVE $2" ;;
  esac
}
gsettings() {
  local key="$3"
  case "$1:$key" in
    get:enabled-extensions) cat "$tmp/enabled" ;;
    get:disabled-extensions) cat "$tmp/disabled" ;;
    get:disable-user-extensions) cat "$tmp/no-user" ;;
    set:enabled-extensions) printf '%s\n' "$4" > "$tmp/enabled" ;;
    set:disabled-extensions) printf '%s\n' "$4" > "$tmp/disabled" ;;
    *) return 1 ;;
  esac
}
uuid='dash-to-dock@micxgx.gmail.com'

# Not installed: still a hard failure.
DRY_RUN=false; rc=0; gnome_extension_enable_checked 'Dash to Dock' "$uuid" || rc=$?
[[ "$rc" == 40 ]] || fail "missing extension accepted (rc=$rc)"

# Installed but unknown to this session: scheduled, APPLY continues.
mkdir -p "$XDG_DATA_HOME/gnome-shell/extensions/$uuid"; echo '{}' > "$XDG_DATA_HOME/gnome-shell/extensions/$uuid/metadata.json"
printf "['x@y', '%s']\n" "$uuid" > "$tmp/disabled"
gnome_extension_enable_checked 'Dash to Dock' "$uuid" || fail 'installed extension unseen by the session failed APPLY'
[[ "$(<"$tmp/enabled")" == "['$uuid']" ]] || fail "not enabled for next login: $(<"$tmp/enabled")"
[[ "$(<"$tmp/disabled")" == "['x@y']" ]] || fail "still listed as disabled: $(<"$tmp/disabled")"
grep -Fxq "$uuid" "$(gnome_extension_pending_marker)" || fail 'pending relogin not recorded'
gnome_extension_active_or_pending "$uuid" || fail 'postcheck rejected an extension scheduled for next login'
gnome_extension_active "$uuid" && fail 'pending extension reported ACTIVE'

# Postcheck stays strict: user extensions disabled, or known but not active.
printf 'true\n' > "$tmp/no-user"
gnome_extension_active_or_pending "$uuid" && fail 'postcheck accepted with user extensions disabled'
printf 'false\n' > "$tmp/no-user"
KNOWN="$uuid"
gnome_extension_active_or_pending "$uuid" && fail 'postcheck accepted a loaded but inactive extension'

# After login the Shell knows it: the normal enable path runs.
gnome_extension_enable_checked 'Dash to Dock' "$uuid" || fail 'enable after login failed'
grep -Fxq "enable $uuid" "$tmp/log" || fail 'gnome-extensions enable not called'
gnome_extension_active_or_pending "$uuid" || fail 'active extension rejected'

# Dry-run never writes settings or the marker.
rm -f "$(gnome_extension_pending_marker)"; printf "@as []\n" > "$tmp/enabled"; KNOWN=''; ACTIVE=''
DRY_RUN=true gnome_extension_schedule_relogin "$uuid" || fail 'dry-run scheduling failed'
[[ "$(<"$tmp/enabled")" == '@as []' && ! -e "$(gnome_extension_pending_marker)" ]] || fail 'dry-run mutated GNOME settings'

# The modules no longer stop APPLY for the expected Wayland relogin.
! grep -rn 'log out/in' "$ROOT/modules" || fail 'a module still fails APPLY until relogin'
echo 'gnome extension relogin behavior: PASS'
