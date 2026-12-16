#!/usr/bin/env bash
# Lot 4C: identity of the certified screen (EDID structure, GPU and connector
# association), mode classification, layout recovery, display doctor and
# watcher behavior. EDIDs and sysfs trees are realistic fixtures; Mutter is
# replaced by recorded GetCurrentState tuples. The real Mutter 51 contract is
# exercised by test_display_recovery_f45_behavior.sh.
# shellcheck disable=SC2016,SC1090,SC1091,SC2015,SC2031  # SC2031: the identity block sources the engine in a subshell
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
fail() { echo "display recovery behavior: FAIL: $*" >&2; exit 1; }

# 1. Python level: EDID, sysfs, Mutter state, plan, verify, snapshot/restore.
python3 -I - "$ROOT" "$tmp/py" <<'PY' || fail 'python behavior'
import copy, hashlib, importlib.util, json, pathlib, sys
sys.dont_write_bytecode = True
root, work = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
spec = importlib.util.spec_from_file_location('display_state', root / 'scripts/gnome/display-state.py')
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)

def checksum(block):
    block[127] = (-sum(block[:127])) % 256
    return bytes(block)

def base_block(vendor='AUS', product=0x27f1, serial=1234, extensions=1, name=b'PG27AQDM'):
    b = bytearray(128)
    b[0:8] = m.EDID_HEADER
    code = 0
    for ch in vendor:
        code = (code << 5) | (ord(ch) - 64)
    b[8:10] = code.to_bytes(2, 'big'); b[10:12] = product.to_bytes(2, 'little')
    b[12:16] = serial.to_bytes(4, 'little'); b[16], b[17] = 1, 34          # week 1, 2024
    b[18], b[19] = 1, 4                                                    # EDID 1.4
    b[20] = 0xb5                                                           # digital, 10 bpc, DisplayPort
    b[21], b[22] = 60, 34
    # Detailed timing 2560x1440 (pixel clock 241.5 MHz), then the monitor name.
    b[54:72] = bytes([0x56, 0x5e, 0x00, 0xa0, 0xa0, 0xa0, 0x29, 0x50, 0x30, 0x20,
                      0x35, 0x00, 0x55, 0x50, 0x21, 0x00, 0x00, 0x1a])
    b[72:90] = bytes([0, 0, 0, 0xfc, 0]) + (name + b'\n').ljust(13, b' ')
    b[126] = extensions
    return checksum(b)

def cta_block(eeodb=None):
    b = bytearray(128); b[0], b[1] = 0x02, 3
    blocks = []
    if eeodb is not None:
        blocks.append(bytes([0xe2, 0x78, eeodb]))                       # HF-EEODB
    blocks.append(bytes([0xe3, 0x06, 0x05, 0x01]))                      # HDR static metadata
    payload = b''.join(blocks)
    b[4:4 + len(payload)] = payload; b[2] = 4 + len(payload)
    return checksum(b)

def plain_ext(tag=0x70):
    b = bytearray(128); b[0] = tag
    return checksum(b)

oled = base_block() + cta_block()
other = base_block(vendor='DEL', product=0xa0f5, serial=99, extensions=0, name=b'U2723QE')
assert m.edid_block_count(oled) == 2 and m.edid_block_count(other) == 1
eeodb = base_block(extensions=1) + cta_block(eeodb=2) + plain_ext()
assert m.edid_block_count(eeodb) == 3, 'HF-EEODB block count ignored'

def refused(data, why, reason):
    # Each refusal must come from its own check, not from a later one.
    try:
        m.edid_block_count(data)
    except ValueError as error:
        assert reason in str(error), f'{why}: refused for another reason: {error}'
        return
    raise AssertionError(f'invalid EDID accepted: {why}')

refused(b'', 'empty', 'not a whole number')
refused(oled[:128], 'truncated: extension announced but missing', 'announces 2 blocks')
refused(oled[:200], 'not a whole number of blocks', 'not a whole number')
refused(oled + plain_ext(), 'more blocks than announced', 'announces 2 blocks')
bad = bytearray(oled); bad[60] ^= 1; refused(bytes(bad), 'base block checksum', 'block 0 checksum')
bad = bytearray(oled); bad[200] ^= 1; refused(bytes(bad), 'extension block checksum', 'block 1 checksum')
bad = bytearray(oled[:128]); bad[0] = 1; refused(checksum(bad) + oled[128:], 'header', 'header')
bad = bytearray(oled[:128]); bad[18] = 2; refused(checksum(bad) + oled[128:], 'EDID version 2', 'version')
refused(bytes(256), 'all zero', 'header')

# A read that changes between the two reads is refused (hotplug during read).
edid_file = work / 'edid'; work.mkdir(parents=True); edid_file.write_bytes(oled)
assert m.read_edid(edid_file) == hashlib.sha256(oled).hexdigest()
reads = iter([oled, other])
original = pathlib.Path.read_bytes
pathlib.Path.read_bytes = lambda self: next(reads)
try:
    m.read_edid(edid_file)
except ValueError as error:
    assert 'changed while it was read' in str(error)
else:
    raise AssertionError('changing EDID accepted')
finally:
    pathlib.Path.read_bytes = original

# sysfs fixtures: Arc B580 plus the Ryzen iGPU, connectors on both.
def gpu(sysfs, bdf, vendor, device, card, connectors):
    dev = sysfs / 'bus/pci/devices' / bdf
    (dev / 'drm' / card).mkdir(parents=True)
    (dev / 'vendor').write_text(f'0x{vendor}\n'); (dev / 'device').write_text(f'0x{device}\n')
    (dev / 'drm/renderD128').mkdir()
    for name, status, edid, modes in connectors:
        c = dev / 'drm' / card / f'{card}-{name}'; c.mkdir()
        (c / 'status').write_text(status + '\n'); (c / 'edid').write_bytes(edid)
        (c / 'modes').write_text(''.join(mode + '\n' for mode in modes))
        (sysfs / 'class/drm').mkdir(parents=True, exist_ok=True)
        (sysfs / 'class/drm' / c.name).symlink_to(c)

oled_hash = hashlib.sha256(oled).hexdigest()
modes_1440 = ['2560x1440', '2560x1440', '1920x1080']
def tree(name, b580, igpu=(), second_b580=False, b580_card='card1', second_card=False):
    sysfs = work / name
    gpu(sysfs, '0000:03:00.0', '8086', 'e20b', b580_card, b580)
    if second_card:
        (sysfs / 'bus/pci/devices/0000:03:00.0/drm/card5').mkdir()
    gpu(sysfs, '0000:0e:00.0', '1002', '164e', 'card0' if b580_card != 'card0' else 'card2', igpu)
    if second_b580:
        gpu(sysfs, '0000:04:00.0', '8086', 'e20b', 'card3', [])
    return sysfs

def found(sysfs, mode='2560x1440'):
    warnings = []
    bdf, card, result = m.gpu_connectors(sysfs, '8086', 'e20b', mode, warn=warnings.append)
    return bdf, card, result, warnings

# Valid and complete EDID on the B580; a monitor on the iGPU is ignored.
sysfs = tree('nominal', [('DP-1', 'connected', oled, modes_1440), ('HDMI-A-1', 'disconnected', b'', [])],
             igpu=[('HDMI-A-2', 'connected', other, ['3840x2160', '2560x1440'])])
bdf, card, result, warnings = found(sysfs)
assert (bdf, card) == ('0000:03:00.0', 'card1') and [r[1:] for r in result] == [('card1-DP-1', oled_hash)], result
assert result[0][0].endswith('/class/drm/card1-DP-1') and not warnings
# Same screen after a reboot that renumbered the card and a move to another port.
sysfs = tree('renumbered', [('DP-2', 'connected', oled, modes_1440)], igpu=[], b580_card='card0')
_, card, result, _ = found(sysfs)
assert card == 'card0' and [r[2] for r in result] == [oled_hash], 'certified screen lost after renumbering'
# Unknown screen: listed with its own hash, never the certified one.
sysfs = tree('unknown', [('DP-1', 'connected', base_block(serial=4321) + cta_block(), modes_1440)])
assert [r[2] for r in found(sysfs)[2]] != [oled_hash]
# Two candidate connectors: both reported; the caller refuses the ambiguity.
sysfs = tree('two', [('DP-1', 'connected', oled, modes_1440), ('DP-3', 'connected', other, modes_1440)])
assert len(found(sysfs)[2]) == 2
# Two identical screens (same EDID) on two ports: both reported, same hash.
sysfs = tree('twin', [('DP-1', 'connected', oled, modes_1440), ('DP-3', 'connected', oled, modes_1440)])
assert [r[2] for r in found(sysfs)[2]] == [oled_hash, oled_hash]
# Connected but invalid or empty EDID: skipped with a reason, never hashed.
sysfs = tree('invalid', [('DP-1', 'connected', oled[:128], modes_1440), ('DP-2', 'connected', b'', modes_1440)])
_, _, result, warnings = found(sysfs)
assert result == [] and len(warnings) == 2 and all('skipped' in w for w in warnings), warnings
# A connector without the target resolution is not a candidate.
sysfs = tree('lowres', [('DP-1', 'connected', oled, ['1920x1080'])])
assert found(sysfs)[2] == [] and len(found(sysfs, None)[2]) == 1
# Several identical GPUs or no GPU: refused.
for name, kwargs in (('twogpu', {'second_b580': True}), ('twocard', {'second_card': True})):
    sysfs = tree(name, [('DP-1', 'connected', oled, modes_1440)], **kwargs)
    try:
        found(sysfs)
    except LookupError:
        pass
    else:
        raise AssertionError('ambiguous GPU accepted')
try:
    m.gpu_connectors(work / 'nominal', '8086', 'ffff')
except LookupError:
    pass
else:
    raise AssertionError('missing GPU accepted')

# Mutter state recorded from GetCurrentState (OLED on DP-1, a second LCD).
def mode(mode_id, w, h, r, current=False):
    props = {'is-current': True} if current else {}
    return (mode_id, w, h, r, 1.0, [1.0, 1.25, 1.5, 2.0], props)
oled_modes = [mode('2560x1440@239.970', 2560, 1440, 239.970, True), mode('2560x1440@143.998', 2560, 1440, 143.998),
              mode('2560x1440@59.951', 2560, 1440, 59.951), mode('1920x1080@60.000', 1920, 1080, 60.0)]
lcd_modes = [mode('3840x2160@60.000', 3840, 2160, 60.0, True)]
oled_spec, lcd_spec = ('DP-1', 'AUS', 'PG27AQDM', '1234'), ('HDMI-A-2', 'DEL', 'U2723QE', '99')
state = [7, [(oled_spec, oled_modes, {'rgb-range': 1, 'color-mode': 0, 'display-name': 'ASUS 27"'}),
             (lcd_spec, lcd_modes, {'rgb-range': 2, 'color-mode': 0, 'display-name': 'Dell 27"'})],
         [(0, 0, 1.0, 0, True, [oled_spec], {}), (2560, 0, 1.5, 0, False, [lcd_spec], {})],
         {'layout-mode': 1, 'supports-changing-layout-mode': True}]
status = m.monitor_status(state, 'DP-1')
# RGB of the other screen (full) never counts for the certified one (auto).
assert status['rgb_range'] == 'auto' and m.monitor_status(state, 'HDMI-A-2')['rgb_range'] == 'full'
assert status['current']['id'] == '2560x1440@239.970' and status['primary'] is True and status['monitor_count'] == 2
lines = m.status_lines(status)
assert 'current_refresh=239.970\n' in lines and 'rgb_range=auto\n' in lines and 'primary=yes\n' in lines
try:
    m.monitor_status(state, 'DP-9')
except LookupError:
    pass
else:
    raise AssertionError('unknown connector accepted')
# Mode classification: exact, tolerance, degraded, unavailable.
plan = lambda s, r=240.0, t=1.0, w=2560, h=1440: m.plan_mode(s, w, h, r, t)
assert plan(status)[0] == 'tolerance' and plan(status)[1]['id'] == '2560x1440@239.970'
exact = copy.deepcopy(status); exact['modes'][0]['refresh'] = 240.0
assert plan(exact)[0] == 'exact'
only144 = copy.deepcopy(status); del only144['modes'][0]
kind, best = plan(only144)
assert kind == 'degraded' and best['id'] == '2560x1440@143.998', 'far refresh presented as conforming'
assert plan(status, t=0.01)[0] == 'degraded', 'tolerance not shared with the certification'
assert plan(status, w=3840, h=2160) == ('unavailable', None)
interlaced = copy.deepcopy(only144)
for item in interlaced['modes']:
    item['interlaced'] = True
assert plan(interlaced) == ('unavailable', None)
# An interlaced 240 Hz mode is never chosen over a progressive one.
mixed = copy.deepcopy(status); mixed['modes'].insert(0, dict(mixed['modes'][0], id='2560x1440@240.000i', refresh=240.0, interlaced=True))
assert plan(mixed)[1]['id'] == '2560x1440@239.970', 'interlaced mode selected'
# Post-repair verification reads the state back.
assert m.verify_applied(status, '2560x1440@239.970', 1.0, 'auto', 'default') == []
assert any('RGB range' in p for p in m.verify_applied(status, '2560x1440@239.970', 1.0, 'full', 'default'))
assert any('active mode' in p for p in m.verify_applied(status, '2560x1440@143.998', 1.0, 'auto', 'default'))
assert any('scale' in p for p in m.verify_applied(status, '2560x1440@239.970', 1.25, 'auto', 'default'))
secondary = m.monitor_status([7, state[1], [(0, 0, 1.0, 0, False, [oled_spec], {}), (2560, 0, 1.5, 0, True, [lcd_spec], {})], state[3]], 'DP-1')
assert any('primary' in p for p in m.verify_applied(secondary, '2560x1440@239.970', 1.0, 'auto', 'default'))

# Snapshot/restore against a recording Mutter double.
class FakeMutter:
    def __init__(self, states, keep=True):
        self.states, self.keep, self.applied = list(states), keep, []
    def current(self):
        if not self.states:
            raise ConnectionError('Mutter DisplayConfig unavailable: no owner')
        return self.states[0] if len(self.states) == 1 else self.states.pop(0)
    def apply_temporary(self, serial, logical, properties):
        self.applied.append((serial, logical, properties))
        if self.keep:
            # Mutter applied it: the next state is the saved layout.
            self.states = [restored]
m.boot_id = lambda: 'boot-1'
snap = work / 'snapshot.json'
m.do_snapshot(FakeMutter([state]), snap)
assert json.loads(snap.read_text())['boot_id'] == 'boot-1' and oct(snap.stat().st_mode & 0o777) == '0o600'
# 14. Resume without change: nothing applied.
fake = FakeMutter([state]); m.do_restore(fake, snap)
assert fake.applied == [] and not snap.exists()
# 15. Resume needing restore: the scale and position came back wrong.
drifted = copy.deepcopy(state); drifted[0] = 8
drifted[2] = [(0, 0, 2.0, 0, True, [oled_spec], {}), (1280, 0, 1.5, 0, False, [lcd_spec], {})]
restored = copy.deepcopy(state); restored[0] = 9
m.do_snapshot(FakeMutter([state]), snap)
fake = FakeMutter([drifted]); m.do_restore(fake, snap)
assert len(fake.applied) == 1 and fake.applied[0][0] == 8 and fake.applied[0][1][0][2] == 1.0
# 19. Mutter accepts the call but keeps another layout: failure, no success.
m.do_snapshot(FakeMutter([state]), snap)
try:
    m.do_restore(FakeMutter([drifted], keep=False), snap)
except ValueError as error:
    assert 'did not retain' in str(error)
else:
    raise AssertionError('unverified restore reported as success')
# 16. Topology changed (the LCD was unplugged): refused, nothing applied.
m.do_snapshot(FakeMutter([state]), snap)
unplugged = copy.deepcopy(state); unplugged[1].pop(); unplugged[2].pop()
fake = FakeMutter([unplugged])
try:
    m.do_restore(fake, snap)
except ValueError as error:
    assert 'topology changed' in str(error) and fake.applied == []
else:
    raise AssertionError('changed topology restored')
# 17. Saved mode no longer advertised: refused.
m.do_snapshot(FakeMutter([state]), snap)
gone = copy.deepcopy(state); gone[1][0] = (oled_spec, oled_modes[1:], gone[1][0][2])
try:
    m.do_restore(FakeMutter([gone]), snap)
except ValueError as error:
    assert 'no longer available' in str(error)
else:
    raise AssertionError('unavailable saved mode restored')
# 20. A voluntary change in GNOME Settings before sleep is what gets preserved.
chosen = copy.deepcopy(state); chosen[2] = [(0, 0, 1.25, 0, True, [oled_spec], {}), (2048, 0, 1.5, 0, False, [lcd_spec], {})]
m.do_snapshot(FakeMutter([chosen]), snap)
assert json.loads(snap.read_text())['logical'][0][2] == 1.25
fake = FakeMutter([chosen]); m.do_restore(fake, snap)
assert fake.applied == [], 'the user layout was replaced'
# A snapshot from another boot is never replayed.
m.do_snapshot(FakeMutter([state]), snap)
m.boot_id = lambda: 'boot-2'
fake = FakeMutter([drifted])
try:
    m.do_restore(fake, snap)
except ValueError as error:
    assert 'another boot' in str(error) and fake.applied == [] and not snap.exists()
else:
    raise AssertionError('snapshot of another boot restored')
m.boot_id = lambda: 'boot-1'
# Pre-sleep capture with a deadline: a late read is discarded, never written.
import time
class SlowMutter(FakeMutter):
    def current(self):
        time.sleep(0.3)
        return super().current()
for mutter, deadline in ((FakeMutter([state]), time.time() - 1), (SlowMutter([state]), time.time() + 0.1)):
    snap.write_text('{"old": true}')
    try:
        m.do_snapshot(mutter, snap, deadline)
    except TimeoutError:
        assert not snap.exists(), 'late snapshot kept'
    else:
        raise AssertionError('snapshot accepted after the sleep deadline')
m.do_snapshot(FakeMutter([state]), snap, time.time() + 5)
assert json.loads(snap.read_text())['boot_id'] == 'boot-1', 'nominal bounded snapshot not written'
# 8. Mutter unavailable at resume: error, the snapshot is kept for a later attempt.
m.do_snapshot(FakeMutter([state]), snap)
try:
    m.do_restore(FakeMutter([]), snap)
except ConnectionError:
    assert snap.exists()
else:
    raise AssertionError('restore without Mutter succeeded')
# 9. Transient D-Bus failures are retried a bounded number of times.
class GLibError(Exception):
    def __init__(self, message):
        self.message = message
class Proxy:
    def __init__(self, failures):
        self.failures, self.calls = failures, 0
    def call_sync(self, *args):
        self.calls += 1
        if self.calls <= self.failures:
            raise GLibError('Timeout was reached')
        return type('Reply', (), {'unpack': lambda self: state})()
def adapter(failures):
    live = m.Mutter.__new__(m.Mutter)
    live.Gio = type('Gio', (), {'DBusCallFlags': type('F', (), {'NONE': 0})})
    live.GLib = type('GLib', (), {'Error': GLibError})
    live.attempts, live.delay, live.timeout_ms, live.proxy = 3, 0, 5000, Proxy(failures)
    return live
import inspect
assert inspect.signature(m.Mutter.__init__).parameters['attempts'].default >= 2, 'live adapter does not retry'
assert adapter(2).current() is state
live = adapter(3)
try:
    live.current()
except ConnectionError as error:
    assert 'Timeout' in str(error) and live.proxy.calls == 3
else:
    raise AssertionError('persistent D-Bus failure hidden')

# CLI: connectors output and refusal codes, without D-Bus.
import subprocess
def cli(*args):
    return subprocess.run([sys.executable, '-I', str(root / 'scripts/gnome/display-state.py'), *args],
                          capture_output=True, text=True)
out = cli('connectors', '--sysfs', str(work / 'nominal'), '8086', 'e20b', '2560x1440')
assert out.returncode == 0 and out.stdout.split('\t')[1:] == ['0000:03:00.0', 'card1', 'card1-DP-1', oled_hash + '\n'], out
assert cli('connectors', '--sysfs', str(work / 'twogpu'), '8086', 'e20b').returncode == 3
assert cli('edid', str(edid_file)).stdout.strip() == oled_hash
edid_file.write_bytes(oled[:128]); assert cli('edid', str(edid_file)).returncode != 0
late = work / 'late.json'; late.write_text('{}')
out = cli('snapshot', str(late), str(time.time() - 1))
assert out.returncode == 3 and not late.exists() and 'no snapshot' in out.stderr, out
(work / 'oled.bin').write_bytes(oled); (work / 'other.bin').write_bytes(other)
(work / 'new.bin').write_bytes(base_block(serial=4321) + cta_block())
# Screen C: valid, never confirmed by the user.
tree('third', [('DP-1', 'connected', base_block(serial=5555) + cta_block(), modes_1440)])
print('python level: PASS')
PY

# 2. Shell level: identity in the certification and the hardware fingerprint.
fixture="$tmp/repo"
mkdir -p "$fixture" "$tmp/bin" "$tmp/home"
(cd "$ROOT" && git ls-files -z | xargs -0 cp --parents -t "$fixture")
export HOME="$tmp/home" XDG_STATE_HOME="$tmp/home/.local/state" T_LOG="$tmp/calls"
state="$XDG_STATE_HOME/fedora-gnome-custom"; mkdir -p "$state"
sysfs="$tmp/py/nominal"
cat >> "$fixture/lib/apply_gate.sh" <<SH
runtime_environment_detect() { echo baremetal; }
SH
(
  cd "$fixture"; REPO_ROOT="$fixture"; STATE_ROOT="$tmp/state"; mkdir -p "$STATE_ROOT"
  source "$fixture/lib/bootstrap.sh"; engine_load_libraries
  log_error() { printf 'ERROR %s\n' "$*" >> "$T_LOG"; }
  export HARDWARE_SYSFS_ROOT="$sysfs"
  oled_hash="$(sha256sum "$tmp/py/oled.bin" | awk '{print $1}')"
  [[ "$(hardware_expected_gpu_bdf)" == 0000:03:00.0 ]] || { echo 'B580 not found' >&2; exit 1; }
  ! HARDWARE_SYSFS_ROOT="$tmp/py/twogpu" hardware_expected_gpu_bdf >/dev/null || { echo 'second identical B580 accepted' >&2; exit 1; }
  # Before capture: the single 2560x1440 candidate; after: the certified screen.
  [[ "$(baseline_edid_hashes)" == "edid=$oled_hash" ]] || { echo 'candidate identity missing' >&2; exit 1; }
  hardware_b580_capture_display_profile || { echo 'valid profile refused' >&2; exit 1; }
  grep -Fxq "edid_sha256=$oled_hash" "$STATE_ROOT/hardware/display-profile.env" && grep -Fxq 'connector=DP-1' "$state/display-profile.env" || { echo 'profile content' >&2; exit 1; }
  [[ "$(stat -c %a "$STATE_ROOT/hardware/display-profile.env")" == 600 ]] || { echo 'profile permissions' >&2; exit 1; }
  before="$(baseline_fingerprint_payload)"
  [[ "$(hardware_b580_certified_connector)" == "$sysfs/class/drm/card1-DP-1" ]] || { echo 'certified connector' >&2; exit 1; }
  # Renumbered card and another port: same identity, same fingerprint section.
  [[ "$(HARDWARE_SYSFS_ROOT="$tmp/py/renumbered" baseline_edid_hashes)" == "edid=$oled_hash" ]] || { echo 'renumbering changed the identity' >&2; exit 1; }
  # A second screen on the B580 does not change the fingerprint once certified.
  [[ "$(HARDWARE_SYSFS_ROOT="$tmp/py/two" baseline_edid_hashes)" == "edid=$oled_hash" ]] || { echo 'second screen changed the identity' >&2; exit 1; }
  [[ "$(baseline_fingerprint_payload)" == "$before" ]] || { echo 'fingerprint unstable' >&2; exit 1; }
  # Two connectors show the certified EDID: ambiguous, never resolved to one of them.
  ! HARDWARE_SYSFS_ROOT="$tmp/py/twin" hardware_b580_certified_connector >/dev/null || { echo 'ambiguous certified connector accepted' >&2; exit 1; }
  [[ "$(HARDWARE_SYSFS_ROOT="$tmp/py/twin" baseline_edid_hashes)" == 'edid=unavailable' ]] || { echo 'twin screens accepted' >&2; exit 1; }
  # Certified screen absent or replaced: unavailable, and evidence writers refuse.
  for tree in unknown invalid twogpu; do
    [[ "$(HARDWARE_SYSFS_ROOT="$tmp/py/$tree" baseline_edid_hashes)" == 'edid=unavailable' ]] || { echo "identity accepted for $tree" >&2; exit 1; }
    rm -f "$T_LOG"; rc=0; HARDWARE_SYSFS_ROOT="$tmp/py/$tree" baseline_write_evidence fixture PASS || rc=$?
    [[ "$rc" != 0 && ! -e "$STATE_ROOT/baseline/evidence/fixture.ok" ]] && grep -Fq 'certified display EDID absent' "$T_LOG" || { echo "evidence written for $tree" >&2; exit 1; }
  done
  # Capture refuses no candidate, two candidates and an invalid read.
  rm -rf "$STATE_ROOT/hardware" "$state/display-profile.env"
  for tree in two invalid lowres twogpu; do
    rc=0; HARDWARE_SYSFS_ROOT="$tmp/py/$tree" hardware_b580_capture_display_profile || rc=$?
    [[ "$rc" != 0 && ! -e "$STATE_ROOT/hardware/display-profile.env" ]] || { echo "capture accepted $tree" >&2; exit 1; }
  done
  [[ "$(HARDWARE_SYSFS_ROOT="$tmp/py/two" baseline_edid_hashes)" == 'edid=unavailable' ]] || { echo 'two candidates accepted before capture' >&2; exit 1; }

  # Legitimate replacement of the certified screen (the "unknown" tree holds the new one).
  new_hash="$(sha256sum "$tmp/py/new.bin" | awk '{print $1}')"
  hardware_b580_capture_display_profile && baseline_write_evidence fixture PASS || { echo 'old screen certification' >&2; exit 1; }
  printf 'verdict=PASS\ndisplay_edid_sha256=%s\n' "$oled_hash" > "$(baseline_certification_path)"
  export HARDWARE_SYSFS_ROOT="$tmp/py/unknown"
  ! baseline_write_evidence fixture PASS 2>/dev/null || { echo 'new screen accepted without re-enrollment' >&2; exit 1; }
  kept() { [[ -s "$(baseline_certification_path)" ]] && grep -Fxq "edid_sha256=$oled_hash" "$STATE_ROOT/hardware/display-profile.env" "$state/display-profile.env"; }
  out="$(baseline_reenroll_display 2>&1)" && { echo 'unconfirmed re-enrollment succeeded' >&2; exit 1; }
  [[ "$out" == *"reenroll-display $new_hash"* ]] && kept || { echo "re-enrollment without confirmation changed state: $out" >&2; exit 1; }
  ! baseline_reenroll_display "$oled_hash" >/dev/null 2>&1 && kept || { echo 'wrong confirmation accepted' >&2; exit 1; }
  ! HARDWARE_SYSFS_ROOT="$tmp/py/two" baseline_reenroll_display "$new_hash" >/dev/null 2>&1 && kept || { echo 'ambiguous re-enrollment accepted' >&2; exit 1; }
  ! HARDWARE_SYSFS_ROOT="$tmp/py/invalid" baseline_reenroll_display "$new_hash" >/dev/null 2>&1 && kept || { echo 're-enrollment without a valid EDID accepted' >&2; exit 1; }
  [[ "$(HARDWARE_SYSFS_ROOT="$sysfs" baseline_reenroll_display "$oled_hash")" == *'already the certified display'* ]] && kept || { echo 'certified screen re-enrolled' >&2; exit 1; }
  cp "$(baseline_evidence_dir)/fixture.ok" "$tmp/old-evidence.ok"
  baseline_reenroll_display "$new_hash" >/dev/null || { echo 'confirmed re-enrollment refused' >&2; exit 1; }
  [[ ! -e "$(baseline_certification_path)" && ! -e "$STATE_ROOT/hardware/display-profile.env" && ! -e "$state/display-profile.env" ]] || { echo 'previous certification kept' >&2; exit 1; }
  [[ ! -e "$(baseline_evidence_dir)/fixture.ok" ]] || { echo 'hardware evidence of the previous qualification kept' >&2; exit 1; }
  grep -Fxq "edid_sha256=$new_hash" "$(hardware_display_reenroll_path)" || { echo 'confirmed screen not recorded' >&2; exit 1; }
  # An evidence file from before the re-enrollment, put back, never counts: not with
  # the previous screen A plugged back, not with the confirmed screen B.
  cp "$tmp/old-evidence.ok" "$(baseline_evidence_dir)/fixture.ok"
  ! HARDWARE_SYSFS_ROOT="$sysfs" baseline_evidence_valid fixture && ! baseline_evidence_valid fixture || { echo 'evidence from before the re-enrollment reused' >&2; exit 1; }
  rm "$(baseline_evidence_dir)/fixture.ok"
  # Re-enrolled to B, then A plugged back, or an unconfirmed screen C: no identity,
  # no evidence, no certification.
  for tree in "$sysfs" "$tmp/py/third"; do
    [[ "$(HARDWARE_SYSFS_ROOT="$tree" baseline_edid_hashes)" == 'edid=unavailable' ]] || { echo "unconfirmed screen identity accepted ($tree)" >&2; exit 1; }
    ! HARDWARE_SYSFS_ROOT="$tree" baseline_write_evidence fixture PASS 2>/dev/null || { echo "evidence written for an unconfirmed screen ($tree)" >&2; exit 1; }
    ! HARDWARE_SYSFS_ROOT="$tree" hardware_b580_capture_display_profile && [[ ! -e "$STATE_ROOT/hardware/display-profile.env" ]] || { echo "unconfirmed screen certified ($tree)" >&2; exit 1; }
  done
  # Requalification: new evidence, then the capture of certify binds the new screen in both copies.
  baseline_write_evidence fixture PASS && baseline_evidence_valid fixture || { echo 'requalification blocked' >&2; exit 1; }
  # A publication failure of the user copy leaves no system copy behind.
  mkdir -p "$tmp/blocked"; : > "$tmp/blocked/fedora-gnome-custom"
  ! XDG_STATE_HOME="$tmp/blocked" hardware_b580_capture_display_profile 2>/dev/null && [[ ! -e "$STATE_ROOT/hardware/display-profile.env" ]] || { echo 'half-published display profile' >&2; exit 1; }
  [[ -e "$(hardware_display_reenroll_path)" ]] || { echo 'confirmed screen forgotten after a failed publication' >&2; exit 1; }
  hardware_b580_capture_display_profile && grep -Fxq "edid_sha256=$new_hash" "$STATE_ROOT/hardware/display-profile.env" "$state/display-profile.env" || { echo 'new screen not certified' >&2; exit 1; }
  [[ ! -e "$(hardware_display_reenroll_path)" ]] || { echo 're-enrollment record kept after certification' >&2; exit 1; }
  [[ "$(baseline_edid_hashes)" == "edid=$new_hash" ]] || { echo 'fingerprint does not name the new screen' >&2; exit 1; }
  # The old screen plugged back is not accepted automatically.
  [[ "$(HARDWARE_SYSFS_ROOT="$sysfs" baseline_edid_hashes)" == 'edid=unavailable' ]] || { echo 'previous screen accepted again' >&2; exit 1; }
  unset HARDWARE_SYSFS_ROOT
) || fail 'certification identity'

# 3. Display repair (--reset-certified) with a recording gdctl and helper double.
libexec="$HOME/.local/libexec"; mkdir -p "$libexec"
cp "$fixture/scripts/gnome/display-repair.sh" "$libexec/fedora-gnome-display-repair"
oled_hash="$(sha256sum "$tmp/py/oled.bin" | awk '{print $1}')"
cat > "$libexec/fedora-gnome-display-state.py" <<PY
import os, sys
action = sys.argv[1]
log = open(os.environ['T_LOG'], 'a'); log.write('helper ' + ' '.join(sys.argv[1:]) + '\n')
if action == 'connectors':
    print('$sysfs/class/drm/card1-DP-1\t0000:03:00.0\tcard1\tcard1-DP-1\t$oled_hash')
elif action == 'status':
    print('connector=DP-1'); print('monitor_count=' + os.environ.get('T_MONITORS', '1'))
elif action == 'plan':
    kind = os.environ.get('T_PLAN', 'tolerance')
    rc = {'exact': 0, 'tolerance': 0, 'degraded': 4, 'unavailable': 5}.get(kind, 3)
    print(kind if kind in ('unavailable', 'down') else kind + '\t2560x1440@' + os.environ.get('T_HZ', '239.970') + '\t' + os.environ.get('T_HZ', '239.970'))
    sys.exit(rc)
elif action == 'restore':
    sys.exit(int(os.environ.get('T_RESTORE_RC', '0')))
elif action == 'verify':
    if os.environ.get('T_RGB_UNREPORTED'): print('rgb_range=unverified')
    sys.exit(int(os.environ.get('T_VERIFY', '0')))
PY
cat > "$tmp/bin/gdctl" <<'SH'
#!/usr/bin/env bash
printf 'gdctl %s\n' "$*" >> "$T_LOG"
[[ "$1 $2" != 'set --persistent' || -z "${T_SET_FAIL:-}" ]] || exit 1
[[ "$1 $2" != 'set --verify' || -z "${T_VERIFY_FAIL:-}" ]] || exit 1
exit 0
SH
chmod +x "$tmp/bin/gdctl"
export PATH="$tmp/bin:$PATH" XDG_SESSION_TYPE=wayland
printf 'edid_sha256=%s\n' "$oled_hash" > "$state/display-profile.env"
printf 'DISPLAY_CERT_TOLERANCE_HZ=1.0\n' > "$state/display-policy.env"
marker="$state/display-repair-last.txt"
reset() { rm -f "$T_LOG" "$marker"; rc=0; "$libexec/fedora-gnome-display-repair" --reset-certified > "$tmp/out" 2>&1 || rc=$?; }
reset
[[ "$rc" == 0 ]] && grep -Fxq 'result=verified' "$marker" && grep -Fxq 'mode_class=tolerance' "$marker" && grep -Fxq 'mode=2560x1440@239.970' "$marker" \
  || { cat "$tmp/out" >&2; fail "11: conforming mode not applied and verified (rc=$rc)"; }
grep -Fq 'helper plan DP-1 2560 1440 240 1.0' "$T_LOG" || fail 'plan did not use the shared tolerance'
grep -Fq 'gdctl set --persistent --logical-monitor --primary --scale 1.0 --monitor DP-1 --mode 2560x1440@239.970 --color-mode default --rgb-range full' "$T_LOG" || fail 'certified settings not requested'
grep -Fq 'helper verify DP-1 2560x1440@239.970 1.0 full default' "$T_LOG" || fail 'state not read back after the repair'
[[ "$(stat -c %a "$marker")" == 600 ]] || fail 'repair marker permissions'
T_PLAN=exact T_HZ=240.000 reset; [[ "$rc" == 0 ]] && grep -Fxq 'mode_class=exact' "$marker" || fail '10: exact 240 Hz mode not applied'
for case in 'degraded:4:Degraded' 'unavailable:5:Unavailable' 'down:3:unavailable for DP-1'; do
  IFS=: read -r plan code text <<<"$case"
  T_PLAN="$plan" T_HZ=143.998 reset
  [[ "$rc" == "$code" && ! -e "$marker" ]] && grep -Fq "$text" "$tmp/out" && ! grep -q '^gdctl set' "$T_LOG" \
    || fail "12/17: $plan mode was not refused without change (rc=$rc)"
done
T_VERIFY=1 reset
[[ "$rc" == 1 && ! -e "$marker" ]] && grep -Fq 'no repair marker written' "$tmp/out" || fail '19: unverified repair left a success marker'
T_SET_FAIL=1 reset
[[ "$rc" == 1 && ! -e "$marker" ]] || fail '19: refused persistent configuration left a marker'
T_VERIFY_FAIL=1 reset
[[ "$rc" == 1 && ! -e "$marker" ]] && grep -Fq 'cannot be verified' "$tmp/out" && ! grep -q '^gdctl set --persistent' "$T_LOG" || fail 'configuration persisted although Mutter rejected it in --verify'
T_RGB_UNREPORTED=1 reset
[[ "$rc" == 0 ]] && grep -Fxq 'rgb_range=unverified' "$marker" && grep -Fq 'not proven' "$tmp/out" || fail 'unreported RGB range presented as proven'
T_MONITORS=2 reset
[[ "$rc" == 1 && ! -e "$marker" ]] && grep -Fq 'refuses a multi-monitor layout' "$tmp/out" && ! grep -q '^gdctl set' "$T_LOG" || fail 'certified mono-screen profile forced on two screens'
# The watcher's pre-sleep deadline reaches the helper.
rm -f "$T_LOG"; DISPLAY_SNAPSHOT_DEADLINE=1797408261.500 "$libexec/fedora-gnome-display-repair" --snapshot >/dev/null 2>&1 || true
grep -Fxq "helper snapshot $state/display-before-suspend.json 1797408261.500" "$T_LOG" || fail 'pre-sleep deadline not passed to the helper'
# Automatic restore markers: bound to this boot and to the consumed snapshot; a failure
# replaces an earlier success, and a manual reset is recorded as such.
restore() { rm -f "$T_LOG"; rc=0; "$libexec/fedora-gnome-display-repair" --restore > "$tmp/out" 2>&1 || rc=$?; }
printf '{}\n' > "$state/display-before-suspend.json"; touch -d '@1000000000' "$state/display-before-suspend.json"
restore
[[ "$rc" == 0 ]] && grep -Fxq action=restore-preserved-layout "$marker" && grep -Fxq result=verified "$marker" \
  && grep -Fxq "boot_id=$(</proc/sys/kernel/random/boot_id)" "$marker" && grep -Fxq snapshot_epoch=1000000000 "$marker" \
  && grep -Eq '^restore_id=[0-9a-f-]{36}$' "$marker" && grep -Eq '^epoch=[0-9]+$' "$marker" && grep -Fxq "edid_sha256=$oled_hash" "$marker" \
  || { cat "$marker" >&2; fail 'automatic restore marker incomplete'; }
first_id="$(awk -F= '$1=="restore_id" {print $2}' "$marker")"
rm -f "$state/display-before-suspend.json"; T_RESTORE_RC=3 restore; grep -Fxq snapshot_epoch=none "$marker" && ! grep -Fxq "restore_id=$first_id" "$marker" || fail 'restore without snapshot reuses the previous proof'
T_RESTORE_RC=3 restore
[[ "$rc" == 3 ]] && grep -Fxq result=failed "$marker" && ! grep -Fxq result=verified "$marker" || fail 'failed restore left a verified marker'
# A restore that stops before reaching Mutter (here: outside the Wayland session)
# does not leave the earlier verified marker behind.
printf '{}\n' > "$state/display-before-suspend.json"; restore; grep -Fxq result=verified "$marker" || fail 'setup: verified restore'
XDG_SESSION_TYPE=x11 restore
[[ "$rc" != 0 && ! -e "$marker" ]] || fail 'restore failing early left an earlier verified marker'
reset
[[ "$rc" == 0 ]] && grep -Fxq action=reset-certified "$marker" && ! grep -q '^action=restore' "$marker" || fail 'manual reset recorded as an automatic restore'
# 18. A recovery already running holds the lock: the manual reset waits, then refuses.
( flock 9; sleep 40 ) 9>"$state/display-repair.lock" & holder=$!
sleep 0.5
start=$SECONDS; reset
kill "$holder" 2>/dev/null || true; wait "$holder" 2>/dev/null || true
[[ "$rc" == 1 && ! -e "$marker" ]] && grep -Fq 'still running' "$tmp/out" && (( SECONDS - start >= 29 )) || fail "concurrent recovery not serialized (rc=$rc)"

# 4. Display doctor: statuses OK, WARN, KO and N/V, and no foreign RGB.
mkdir -p "$fixture/bin2"
cat >> "$fixture/lib/apply_gate.sh" <<SH
hardware_b580_certified_connector() { [[ -z "\${T_NO_SCREEN:-}" ]] || return 1; echo $sysfs/class/drm/card1-DP-1; }
hardware_b580_expected_edid_sha256() { echo $oled_hash; }
kernel_journal_require_clean() { return "\${T_JOURNAL:-0}"; }
hardware_display_state() {
  [[ "\$1" == status ]] || return 3
  [[ -z "\${T_MUTTER_DOWN:-}" ]] || { echo 'Mutter DisplayConfig unavailable: no owner' >&2; return 3; }
  python3 -I - "\$2" <<'PYS'
import importlib.util, sys
spec = importlib.util.spec_from_file_location('d', '$fixture/scripts/gnome/display-state.py')
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
import os
rate = float(os.environ.get('T_RATE', '239.970')); w, h = (int(x) for x in os.environ.get('T_SIZE', '2560x1440').split('x'))
mode = (f'{w}x{h}@{rate:.3f}', w, h, rate, 1.0, [1.0], {'is-current': True})
oled = (('DP-1', 'AUS', 'PG27AQDM', '1234'), [mode], {'rgb-range': int(os.environ.get('T_OLED_RGB', '2')), 'color-mode': 0})
lcd = (('HDMI-A-2', 'DEL', 'U2723QE', '99'), [('3840x2160@60.000', 3840, 2160, 60.0, 1.0, [1.0], {'is-current': True})], {'rgb-range': 2})
state = [1, [oled, lcd], [(0, 0, 1.0, 0, True, [oled[0]], {}), (2560, 0, 1.0, 0, False, [lcd[0]], {})], {}]
print(m.status_lines(m.monitor_status(state, sys.argv[1])), end='')
PYS
}
SH
cat > "$tmp/bin/drm_info" <<'SH'
#!/usr/bin/env bash
echo 'drm fixture'; exit "${T_DRM_RC:-0}"
SH
cat > "$tmp/bin/systemctl" <<'SH'
#!/usr/bin/env bash
exit "${T_WATCH_RC:-0}"
SH
chmod +x "$tmp/bin/drm_info" "$tmp/bin/systemctl"
cp "$tmp/out" "$tmp/last-reset" 2>/dev/null || true
doctor() { rc=0; bash "$fixture/diagnostics/display-doctor" > "$tmp/out" 2>&1 || rc=$?; }
line() { grep -E "^\[$1 *\] +$2" "$tmp/out" >/dev/null; }
T_RGB_UNREPORTED='' reset   # a verified marker exists
doctor
[[ "$rc" == 0 ]] && line OK 'Certified display' && line OK Refresh && line OK 'RGB range' && line OK Repair && line OK 'Repair profile' \
  || { cat "$tmp/out" >&2; fail "nominal certified display not proven (rc=$rc)"; }
# 13. The other screen is full RGB, the certified one auto: no false positive.
T_OLED_RGB=1 doctor
[[ "$rc" == 0 ]] && line WARN 'RGB range' && grep -Fq 'auto on DP-1; expected full' "$tmp/out" || fail 'RGB range of another screen credited to the certified one'
T_OLED_RGB=0 doctor; line WARN 'RGB range' || fail 'unknown RGB value not flagged'
T_RATE=143.998 doctor; [[ "$rc" == 1 ]] && line KO Refresh || fail '144 Hz certified'
T_SIZE=1920x1080 doctor; [[ "$rc" == 1 ]] && line KO Resolution || fail 'wrong resolution certified'
# 8/9. Mutter unavailable: not verifiable, never a proof.
T_MUTTER_DOWN=1 doctor
[[ "$rc" == 1 ]] && line N/V 'Mutter display state' && ! line OK Refresh && ! line OK Resolution || fail 'unavailable Mutter presented as proof'
T_NO_SCREEN=1 doctor; [[ "$rc" == 1 ]] && line KO 'Certified display' || fail 'missing certified screen passed'
T_JOURNAL=2 doctor; [[ "$rc" == 1 ]] && line N/V 'DRM/xe journal' || fail 'unreadable journal presented as clean'
T_DRM_RC=1 doctor; line WARN 'DRM ' && ! line OK 'DRM ' || fail 'failed drm_info reported as captured'
T_WATCH_RC=3 doctor; line WARN 'Display watcher' || fail 'inactive watcher not reported'
printf 'edid_sha256=%s\n' "$(printf '0%.0s' {1..64})" > "$state/display-profile.env"
doctor; [[ "$rc" == 1 ]] && line KO 'Repair profile' || fail 'repair profile naming another screen accepted'
printf 'edid_sha256=%s\n' "$oled_hash" > "$state/display-profile.env"
printf '2026-12-16T10:00:00Z reason=resume rc=1\n' > "$state/display-repair-watch.log"
doctor; line WARN 'Last resume' && grep -Fq 'rc=1' "$tmp/out" || fail 'failed automatic restore not reported'
printf '2026-12-16T10:05:00Z reason=resume rc=0\n' >> "$state/display-repair-watch.log"
doctor; line OK 'Last resume' || fail 'successful automatic restore not reported'
sed -i '/^result=/d' "$marker"
doctor; line WARN Repair || fail 'unverified repair marker accepted'

# 5. Watcher: sleep delay lock, burst coalescing, failure when a monitor ends, log cap.
cat > "$libexec/fedora-gnome-display-repair" <<'SH'
#!/usr/bin/env bash
printf 'repair %s\n' "$*" >> "$T_LOG"
[[ "$1" != --check ]] || head -c "${T_CHECK_BYTES:-0}" /dev/zero | tr '\0' x
if [[ "$1" == --snapshot ]]; then
  [[ "${DISPLAY_SNAPSHOT_DEADLINE:-}" =~ ^[0-9]+[.][0-9]+$ ]] && printf 'snapshot deadline\n' >> "$T_LOG"
  # A slow Mutter: the layout is written, but only after the sleep deadline.
  printf '{}\n' > "$XDG_STATE_HOME/fedora-gnome-custom/display-before-suspend.json"
  printf 'snapshot %s\n' "$(date +%s.%N)" >> "$T_LOG.times"
  sleep "${T_SNAP_DELAY:-0}"
fi
SH
chmod +x "$libexec/fedora-gnome-display-repair"
cat > "$tmp/bin/systemd-inhibit" <<'SH'
#!/usr/bin/env bash
# T_INHIBIT: ok (held and listed by logind), refused (logind refuses), unlisted (never confirmed).
if [[ "$1" == --list ]]; then
  [[ "${T_INHIBIT:-ok}" != ok || ! -s "$T_INHIBIT_PID" ]] || \
    printf 'Fedora GNOME Custom display watch 1000 user %s sleep sleep Save the display layout before sleep delay\n' "$(<"$T_INHIBIT_PID")"
  exit 0
fi
printf 'inhibit %s\n' "$1 $2" >> "$T_LOG"
[[ "${T_INHIBIT:-ok}" != refused ]] || exit 1
printf '%s\n' "$$" > "$T_INHIBIT_PID"
trap 'printf "inhibit released\n" >> "$T_LOG"; printf "released %s\n" "$(date +%s.%N)" >> "$T_LOG.times"; exit 0' TERM
sleep 30 & wait
SH
cat > "$tmp/bin/busctl" <<'SH'
#!/usr/bin/env bash
printf 't %s\n' "${T_DELAY_US:-5000000}"
SH
chmod +x "$tmp/bin/busctl"; export T_INHIBIT_PID="$tmp/inhibit.pid"
cat > "$tmp/bin/gdbus" <<'SH'
#!/usr/bin/env bash
case "$*" in
  *login1*) sleep 0.5; printf '%s\n' '/org/freedesktop/login1: org.freedesktop.login1.Manager.PrepareForSleep (true,)'
            sleep 0.5; printf '%s\n' '/org/freedesktop/login1: org.freedesktop.login1.Manager.PrepareForSleep (false,)'; sleep 0.5 ;;
  *Mutter*) for i in 1 2 3 4 5; do printf '%s\n' '/org/gnome/Mutter/DisplayConfig: org.gnome.Mutter.DisplayConfig.MonitorsChanged ()'; sleep 0.2; done
            sleep 3; printf '%s\n' '/org/gnome/Mutter/DisplayConfig: org.gnome.Mutter.DisplayConfig.MonitorsChanged ()' ;;
esac
SH
cat > "$tmp/bin/udevadm" <<'SH'
#!/usr/bin/env bash
for i in $(seq "${T_DRM_EVENTS:-4}"); do printf '%s\n' "UDEV  [$i.0] change   /devices/pci0000:00/0000:03:00.0/drm/card1 (drm)"; sleep "${T_DRM_INTERVAL:-0}"; done
SH
chmod +x "$tmp/bin/systemd-inhibit" "$tmp/bin/gdbus" "$tmp/bin/udevadm"
watch() { rm -f "$T_LOG" "$state/display-repair-watch.log"; printf '%s\n' DISPLAY_REPAIR_ENABLED=true "$@" > "$state/display-policy.env"
  rc=0; timeout 60 bash "$fixture/scripts/gnome/display-watch.sh" 2> "$tmp/watch.err" || rc=$?; sleep 0.3; }
watch DISPLAY_REPAIR_ON_RESUME=true
[[ "$rc" == 1 ]] && grep -Fq 'an event monitor ended' "$tmp/watch.err" || fail "ended monitor not reported (rc=$rc)"
[[ "$(grep -E '^(inhibit|repair)' "$T_LOG" | paste -sd'|')" == 'inhibit --what=sleep --mode=delay|repair --snapshot|inhibit released|inhibit --what=sleep --mode=delay|repair --restore|inhibit released' ]] \
  || fail "sleep delay lock not held until the snapshot, then retaken: $(paste -sd'|' "$T_LOG")"
grep -Fxq 'snapshot deadline' "$T_LOG" && grep -Eq ' reason=suspend rc=0$' "$state/display-repair-watch.log" || fail 'nominal pre-sleep capture not bounded or not recorded'
# Pre-sleep capture without guarantee: no snapshot is kept (an older one is removed),
# the sleep delay lock is released, and the restore then fails visibly.
snap="$state/display-before-suspend.json"
presleep() { # presleep WHY REGEX [VAR=VALUE...] : the capture is refused without a snapshot
  local why="$1" text="$2"; shift 2
  printf '{"old": true}\n' > "$snap"
  # shellcheck disable=SC2163
  ( (( $# == 0 )) || export "$@"; watch DISPLAY_REPAIR_ON_RESUME=true )
  [[ ! -e "$snap" ]] && grep -Eq "$text" "$state/display-repair-watch.log" && grep -q '^repair --restore' "$T_LOG" \
    || fail "$why: $(paste -sd'|' "$T_LOG") / $(paste -sd'|' "$state/display-repair-watch.log")"
}
presleep 'inhibitor refused by logind' 'snapshot skipped: no confirmed sleep delay lock' T_INHIBIT=refused
! grep -q '^repair --snapshot' "$T_LOG" || fail 'snapshot taken without a sleep delay lock'
presleep 'inhibitor never confirmed' 'snapshot skipped: no confirmed sleep delay lock' T_INHIBIT=unlisted
! grep -q '^repair --snapshot' "$T_LOG" || fail 'snapshot taken with an unconfirmed sleep delay lock'
presleep 'logind delay too short' 'no confirmed sleep delay lock or time [(]budget -0[.]500s[)]' T_DELAY_US=1000000
# A long logind delay (30 s) still caps the capture at 3 s: the delay lock is
# released about 3 s after the capture started, not after the 8 s Mutter takes.
rm -f "$T_LOG.times"
presleep 'Mutter slower than the sleep deadline' 'reason=suspend rc=(124|137)$' T_SNAP_DELAY=8 T_DELAY_US=30000000
awk '$1 == "snapshot" && !s { s = $2 } $1 == "released" && s && !r { r = $2 } END { exit !(s && r && r - s < 5) }' "$T_LOG.times" \
  || fail "a slow pre-sleep capture held the sleep delay lock: $(paste -sd'|' "$T_LOG.times")"
# Recovery lock held beyond the sleep deadline: no wait past it, the lock is released first.
( flock 9; sleep 6; printf 'holder released\n' >> "$T_LOG" ) 9>"$state/display-repair.lock" & holder=$!
sleep 0.3
presleep 'recovery lock busy past the sleep deadline' 'snapshot skipped: recovery lock busy past the sleep deadline'
wait "$holder" 2>/dev/null || true
[[ "$(awk '/^(inhibit released|holder released)/ && !seen { print; seen = 1 }' "$T_LOG")" == 'inhibit released' ]] || fail "sleep delayed until the recovery lock was free: $(paste -sd'|' "$T_LOG")"
watch DISPLAY_REPAIR_ON_MONITOR_CHANGE=true
[[ "$(grep -c '^repair --check' "$T_LOG")" == 2 ]] || fail "18: burst of MonitorsChanged not coalesced: $(grep -c '^repair' "$T_LOG")"
! grep -Eq '^repair --(restore|snapshot|reset-certified)' "$T_LOG" || fail '20: a monitor change replayed a layout'
T_CHECK_BYTES=200000 T_DRM_EVENTS=4 watch DISPLAY_REPAIR_ON_DRM_HOTPLUG=true
[[ "$(grep -c '^repair --check' "$T_LOG")" == 1 ]] || fail 'DRM hotplug burst not coalesced'
# A manual reset holding the recovery lock delays the watcher's action until it ends.
( flock 9; sleep 3; printf 'holder released\n' >> "$T_LOG" ) 9>"$state/display-repair.lock" & holder=$!
sleep 0.3
T_DRM_EVENTS=1 timeout 60 bash "$fixture/scripts/gnome/display-watch.sh" 2>/dev/null || true
wait "$holder" 2>/dev/null || true
[[ "$(grep -E '^(holder|repair)' "$T_LOG" | tail -n 2 | paste -sd'|')" == 'holder released|repair --check' ]] || fail "watcher acted during a running recovery: $(paste -sd'|' "$T_LOG")"
# An endless burst (an event every second for 13 s) still yields a check within 10 s.
T_DRM_EVENTS=13 T_DRM_INTERVAL=1 watch DISPLAY_REPAIR_ON_DRM_HOTPLUG=true
[[ "$(grep -c '^repair --check' "$T_LOG")" == 2 ]] || fail "continuous events postponed the check: $(grep -c '^repair --check' "$T_LOG")"
# Log cap: each check appends ~200 kB; the log never exceeds 512 KiB plus one entry.
for _ in 1 2 3 4; do
  T_CHECK_BYTES=200000 T_DRM_EVENTS=1 timeout 60 bash "$fixture/scripts/gnome/display-watch.sh" 2>/dev/null || true
done
size="$(stat -c %s "$state/display-repair-watch.log")"
(( size <= 512 * 1024 + 200100 )) && [[ "$(tail -n 1 "$state/display-repair-watch.log")" =~ reason=drm-hotplug\ rc=0$ ]] || fail "watch log not capped ($size bytes)"
unit="$ROOT/systemd/user/fedora-gnome-display-watch.service"
grep -Fxq 'StartLimitBurst=5' "$unit" && grep -Fxq 'StartLimitIntervalSec=300' "$unit" && grep -Fxq 'RestartSec=5' "$unit" && grep -Fxq 'Restart=on-failure' "$unit" \
  || fail 'watcher restarts are not bounded'
echo 'display recovery behavior: PASS'
