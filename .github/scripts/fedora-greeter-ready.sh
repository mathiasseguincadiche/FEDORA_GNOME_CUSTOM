#!/usr/bin/env bash
# Read-only synchronization for the disposable GNOME lab after normal logout.
# GDM creates a greeter asynchronously; stopping it before logind attaches
# its worker to the scope can fail with Result=resources.
fedora_lab_wait_greeter() {
  local sid uid reason='no logind session listed'
  for _ in {1..90}; do
    while IFS= read -r sid; do
      [[ "$sid" =~ ^[a-zA-Z0-9]+$ ]] || continue
      reason="session $sid: not an active wayland greeter"
      [[ "$(loginctl show-session "$sid" -p Class --value)" == greeter &&
         "$(loginctl show-session "$sid" -p Type --value)" == wayland &&
         "$(loginctl show-session "$sid" -p Active --value)" == yes ]] || continue
      reason="session $sid: session-$sid.scope not active"
      systemctl is-active --quiet "session-$sid.scope" || continue
      uid="$(loginctl show-session "$sid" -p User --value)"
      reason="session $sid: invalid User=$uid"
      [[ "$uid" =~ ^[0-9]+$ ]] || continue
      reason="session $sid: no gnome-shell process for uid $uid"
      pgrep -u "$uid" -x gnome-shell >/dev/null || continue
      reason="session $sid: org.gnome.SettingsDaemon.UsbProtection not owned"
      # Shell readiness precedes settings-daemon's asynchronous bus setup.
      # Stopping in that gap can crash UsbProtection's on_bus_gotten callback.
      # NameHasOwner observes registration without activating or disabling it.
      if ! sudo -u "#$uid" env XDG_RUNTIME_DIR="/run/user/$uid" \
          DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" \
          gdbus call --session --dest org.freedesktop.DBus \
          --object-path /org/freedesktop/DBus \
          --method org.freedesktop.DBus.NameHasOwner \
          org.gnome.SettingsDaemon.UsbProtection 2>/dev/null | grep -Fx '(true,)' >/dev/null; then
        continue
      fi
      reason="session $sid: org.gnome.SettingsDaemon.Power not owned"
      # Owning the Shell/USB names does not prove the Power process has
      # finished startup. Exercise its own main-loop property handler before
      # stopping this newly created greeter. GNOME 51 exports keyboard
      # Brightness here; screen brightness moved to Shell. A reply produced by
      # that handler is required, never a hardware brightness level: a value
      # (-1 in QEMU with upower 1.91.5), or gsd-power's own error for a
      # machine without keyboard backlight (QEMU with upower 1.91.6). The exact
      # message is gsd-power's ("Failed to get property %s on interface %s");
      # a timeout, unknown name, object, interface or property is not a reply
      # from that handler and still blocks.
      if ! sudo -u "#$uid" env XDG_RUNTIME_DIR="/run/user/$uid" \
          DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" \
          gdbus call --session --dest org.freedesktop.DBus \
          --object-path /org/freedesktop/DBus \
          --method org.freedesktop.DBus.NameHasOwner \
          org.gnome.SettingsDaemon.Power 2>/dev/null | grep -Fx '(true,)' >/dev/null; then
        continue
      fi
      reason="session $sid: Power.Keyboard Brightness property read failed"
      fedora_lab_power_handler_replied "$uid" || continue
      reason="session $sid: org.gnome.Shell Peer.Ping failed"
      if sudo -u "#$uid" env XDG_RUNTIME_DIR="/run/user/$uid" \
          DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" \
          gdbus call --session --dest org.gnome.Shell --object-path /org/gnome/Shell \
          --method org.freedesktop.DBus.Peer.Ping >/dev/null 2>&1; then
        printf 'Greeter ready: session=%s scope=active GNOME bus=ready USB protection bus=ready Power property=ready\n' "$sid"
        return 0
      fi
    done < <(loginctl list-sessions --no-legend | awk '{print $1}')
    sleep 1
  done
  echo 'GDM greeter did not become ready after normal logout; refusing a raced stop.' >&2
  echo "Last unmet greeter criterion: $reason" >&2
  fedora_lab_greeter_diagnostics >&2 || true
  return 1
}

# Read-only: true when gsd-power's own Keyboard property handler answered,
# with a value or with its handler error for a missing keyboard backlight.
fedora_lab_power_handler_replied() {
  local uid="$1" reply
  if reply="$(sudo -u "#$uid" env XDG_RUNTIME_DIR="/run/user/$uid" \
      DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" \
      gdbus call --session --timeout=2 --dest org.gnome.SettingsDaemon.Power \
      --object-path /org/gnome/SettingsDaemon/Power \
      --method org.freedesktop.DBus.Properties.Get \
      org.gnome.SettingsDaemon.Power.Keyboard Brightness 2>&1)"; then
    return 0
  fi
  grep -Fx 'Error: GDBus.Error:org.freedesktop.DBus.Error.Failed: Failed to get property Brightness on interface org.gnome.SettingsDaemon.Power.Keyboard' \
    <<<"$reply" >/dev/null
}

# Bounded, read-only snapshot printed once on timeout: it names the unmet
# criterion and the exact D-Bus error. Nothing is started, stopped or reset.
fedora_lab_greeter_diagnostics() {
  local sid uid bus
  echo '--- greeter diagnostics (read-only) ---'
  loginctl list-sessions --no-legend 2>&1 | sed -n '1,10p'
  while IFS= read -r sid; do
    [[ "$sid" =~ ^[a-zA-Z0-9]+$ ]] || continue
    loginctl show-session "$sid" -p Class -p Type -p Active -p State -p User -p Scope 2>&1 | paste -sd' ' - | sed "s/^/session $sid: /"
    [[ "$(loginctl show-session "$sid" -p Class --value 2>/dev/null)" == greeter ]] || continue
    uid="$(loginctl show-session "$sid" -p User --value 2>/dev/null)"
    [[ "$uid" =~ ^[0-9]+$ ]] || continue
    echo "scope session-$sid.scope: $(systemctl is-active "session-$sid.scope" 2>&1)"
    echo "gnome-shell pids for uid $uid: $(pgrep -u "$uid" -x gnome-shell 2>&1 | paste -sd, -)"
    bus=(sudo -u "#$uid" env XDG_RUNTIME_DIR="/run/user/$uid" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus")
    for name in org.gnome.Shell org.gnome.SettingsDaemon.UsbProtection org.gnome.SettingsDaemon.Power; do
      echo "NameHasOwner $name: $("${bus[@]}" gdbus call --session --timeout=2 --dest org.freedesktop.DBus \
        --object-path /org/freedesktop/DBus --method org.freedesktop.DBus.NameHasOwner "$name" 2>&1 | sed -n '1,2p' | paste -sd' ' -)"
    done
    echo "Power.Keyboard Brightness: $("${bus[@]}" gdbus call --session --timeout=2 --dest org.gnome.SettingsDaemon.Power \
      --object-path /org/gnome/SettingsDaemon/Power --method org.freedesktop.DBus.Properties.Get \
      org.gnome.SettingsDaemon.Power.Keyboard Brightness 2>&1 | sed -n '1,2p' | paste -sd' ' -)"
    echo "Power introspection interfaces: $("${bus[@]}" gdbus introspect --session --dest org.gnome.SettingsDaemon.Power \
      --object-path /org/gnome/SettingsDaemon/Power 2>&1 | grep -E '^\s*interface ' | sed -n '1,8p' | paste -sd' ' -)"
    echo "Shell Peer.Ping: $("${bus[@]}" gdbus call --session --timeout=2 --dest org.gnome.Shell --object-path /org/gnome/Shell \
      --method org.freedesktop.DBus.Peer.Ping 2>&1 | sed -n '1,2p' | paste -sd' ' -)"
    echo "greeter user units (settings daemons):"
    "${bus[@]}" systemctl --user --no-pager --plain --no-legend list-units --all 'org.gnome.SettingsDaemon.*' 2>&1 | sed -n '1,30p'
    echo "greeter journal (uid $uid, last 40 lines):"
    journalctl --no-pager -o short-monotonic _UID="$uid" -n 40 2>&1 | cut -c1-300
  done < <(loginctl list-sessions --no-legend 2>/dev/null | awk '{print $1}')
  echo '--- end greeter diagnostics ---'
}
