#!/usr/bin/env python3
"""Display identity and Mutter layout helper for the certified screen.

D-Bus contract: GNOME/mutter data/dbus-interfaces/org.gnome.Mutter.DisplayConfig.xml.
Automatic restore is temporary and requires the same physical monitor identities.
EDID and sysfs checks need no D-Bus; they are shared by the repair, the doctor
and the hardware certification, so all three identify the screen the same way.
"""
import hashlib
import json
import os
import sys
import tempfile
import time
from pathlib import Path

EDID_HEADER = bytes([0, 255, 255, 255, 255, 255, 255, 0])
RGB_RANGES = {1: 'auto', 2: 'full', 3: 'limited'}
COLOR_MODES = {0: 'default', 1: 'bt2100', 2: 'sdr-native'}
# Exit codes shared with the shell callers.
EXIT_UNAVAILABLE = 3   # Mutter, the GPU or the monitor cannot be observed
EXIT_DEGRADED = 4      # the target resolution exists only outside the tolerance
EXIT_NO_MODE = 5       # the target resolution is not advertised at all


def edid_block_count(data):
    """Validate a complete EDID read and return its number of 128-byte blocks."""
    if len(data) < 128 or len(data) % 128:
        raise ValueError(f'EDID size {len(data)} is not a whole number of 128-byte blocks')
    if data[:8] != EDID_HEADER:
        raise ValueError('EDID header is invalid')
    if data[18] != 1:
        raise ValueError('EDID structure version is not 1')
    blocks = 1 + data[126]
    # HDMI Forum EEODB (as read by the kernel): a CTA block 1 can announce more
    # extension blocks than byte 126 of the base block.
    if data[126] and len(data) >= 256:
        cta = data[128:256]
        if (cta[0] == 0x02 and cta[1] >= 3 and cta[2] >= 7
                and cta[4] >> 5 == 7 and cta[4] & 31 >= 2 and cta[5] == 0x78):
            blocks = max(blocks, 1 + cta[6])
    if len(data) != 128 * blocks:
        raise ValueError(f'EDID announces {blocks} blocks but {len(data) // 128} were read')
    for index in range(blocks):
        if sum(data[128 * index:128 * (index + 1)]) % 256:
            raise ValueError(f'EDID block {index} checksum is invalid')
    return blocks


def read_edid(path):
    """Read an EDID twice: a hotplug during the read must not yield a mixed identity."""
    first = Path(path).read_bytes()
    if not first:
        raise ValueError('EDID is empty')
    if Path(path).read_bytes() != first:
        raise ValueError('EDID changed while it was read')
    edid_block_count(first)
    return hashlib.sha256(first).hexdigest()


def _read(path):
    return Path(path).read_text().strip().lower()


def _hex_id(value):
    value = value.lower()
    return value.removeprefix('0x')


def gpu_connectors(sysfs, vendor, device, mode=None, warn=None):
    """Connected connectors of the one expected GPU, with a valid EDID.

    The DRM card is found from the PCI device each time, never pinned: its
    number can change between boots. A missing or repeated GPU is refused.
    """
    vendor, device = _hex_id(vendor), _hex_id(device)
    pci = Path(sysfs) / 'bus/pci/devices'
    gpus = []
    for candidate in sorted(pci.iterdir()) if pci.is_dir() else []:
        try:
            if (_hex_id(_read(candidate / 'vendor')) == vendor
                    and _hex_id(_read(candidate / 'device')) == device):
                gpus.append(candidate)
        except OSError:
            continue
    if len(gpus) != 1:
        raise LookupError(f'expected exactly one GPU {vendor}:{device}; found {len(gpus)}')
    cards = sorted(path for path in (gpus[0] / 'drm').glob('card[0-9]*')
                   if path.name[4:].isdigit())
    if len(cards) != 1:
        raise LookupError(f'expected exactly one DRM card for {gpus[0].name}; found {len(cards)}')
    result = []
    for connector in sorted(cards[0].glob(cards[0].name + '-*')):
        try:
            if _read(connector / 'status') != 'connected':
                continue
            digest = read_edid(connector / 'edid')
        except (OSError, ValueError) as error:
            if warn:
                warn(f'{connector.name}: connected connector skipped: {error}')
            continue
        modes = connector / 'modes'
        if mode is not None and modes.is_file() and mode not in modes.read_text().split():
            continue
        result.append((f'{Path(sysfs)}/class/drm/{connector.name}', connector.name, digest))
    return gpus[0].name, cards[0].name, result


def _mode_record(mode):
    mode_id, width, height, refresh, _, scales, props = mode
    return {'id': mode_id, 'width': width, 'height': height, 'refresh': refresh,
            'scales': list(scales), 'current': bool(props.get('is-current')),
            'interlaced': bool(props.get('is-interlaced'))}


def monitor_status(state, connector):
    """Structured state of one connector, as Mutter reports it."""
    _, monitors, logical, _ = state
    found = [entry for entry in monitors if entry[0][0] == connector]
    if len(found) != 1:
        raise LookupError(f'Mutter reports {len(found)} monitors on connector {connector}')
    spec, modes, props = found[0]
    records = [_mode_record(mode) for mode in modes]
    current = [record for record in records if record['current']]
    placement = [row for row in logical if any(item[0] == connector for item in row[5])]
    rgb = props.get('rgb-range')
    color = props.get('color-mode')
    return {
        'connector': connector,
        'identity': list(spec),
        'current': current[0] if len(current) == 1 else None,
        'modes': records,
        'rgb_range': RGB_RANGES.get(rgb, str(rgb)) if rgb is not None else None,
        'color_mode': COLOR_MODES.get(color, str(color)) if color is not None else None,
        'scale': placement[0][2] if len(placement) == 1 else None,
        'primary': bool(placement[0][4]) if len(placement) == 1 else None,
        'monitor_count': len(monitors),
    }


def status_lines(status):
    """key=value lines for shell callers; an unknown value is left empty."""
    current = status['current'] or {}

    def text(value):
        if value is None:
            return ''
        if isinstance(value, bool):
            return 'yes' if value else 'no'
        return str(value).replace('\n', ' ')

    values = [
        ('connector', status['connector']),
        ('current_mode', current.get('id')),
        ('current_width', current.get('width')),
        ('current_height', current.get('height')),
        ('current_refresh', None if not current else f"{current['refresh']:.3f}"),
        ('rgb_range', status['rgb_range']),
        ('color_mode', status['color_mode']),
        ('scale', status['scale']),
        ('primary', status['primary']),
        ('monitor_count', status['monitor_count']),
    ]
    return ''.join(f'{key}={text(value)}\n' for key, value in values)


def plan_mode(status, width, height, refresh, tolerance):
    """Classify the best advertised mode for the target resolution and refresh.

    exact: the target refresh itself; tolerance: within the certification
    tolerance; degraded: only farther refresh rates; unavailable: no mode at
    the target resolution. Only exact and tolerance may be applied.
    """
    candidates = [mode for mode in status['modes']
                  if mode['width'] == width and mode['height'] == height and not mode['interlaced']]
    if not candidates:
        return 'unavailable', None
    best = min(candidates, key=lambda mode: (abs(mode['refresh'] - refresh), -mode['refresh']))
    distance = abs(best['refresh'] - refresh)
    if distance < 0.005:
        return 'exact', best
    if distance <= tolerance:
        return 'tolerance', best
    return 'degraded', best


def verify_applied(status, mode_id, scale, rgb_range, color_mode):
    """Problems between the observed state and the requested certified state."""
    problems = []
    current = status['current']
    if current is None or current['id'] != mode_id:
        problems.append(f"active mode is {current['id'] if current else 'unknown'}, expected {mode_id}")
    if status['scale'] is None or abs(status['scale'] - scale) > 1e-6:
        problems.append(f"scale is {status['scale']}, expected {scale}")
    if status['primary'] is not True:
        problems.append('the certified monitor is not primary')
    if status['color_mode'] is not None and status['color_mode'] != color_mode:
        problems.append(f"color mode is {status['color_mode']}, expected {color_mode}")
    if status['rgb_range'] is not None and status['rgb_range'] != rgb_range:
        problems.append(f"RGB range is {status['rgb_range']}, expected {rgb_range}")
    return problems


def snapshot(state):
    _, monitors, logical, properties = state
    by_spec = {tuple(spec): (modes, props) for spec, modes, props in monitors}
    result = {'identities': sorted([list(spec) for spec in by_spec]), 'logical': [], 'properties': {}}
    if any(props.get('is-for-lease') for _, props in by_spec.values()):
        raise ValueError('Display leases are not supported by automatic recovery')
    if properties.get('supports-changing-layout-mode'):
        result['properties']['layout-mode'] = properties['layout-mode']
    for x, y, scale, transform, primary, specs, _ in logical:
        outputs = []
        for spec in specs:
            modes, props = by_spec[tuple(spec)]
            current = [mode for mode in modes if mode[6].get('is-current')]
            if len(current) != 1:
                raise ValueError('Cannot determine exactly one current monitor mode')
            settings = {k: props[k] for k in ('color-mode', 'rgb-range') if k in props}
            if 'is-underscanning' in props:
                settings['underscanning'] = props['is-underscanning']
            outputs.append([spec[0], current[0][0], settings])
        result['logical'].append([x, y, scale, transform, primary, outputs])
    if not result['logical']:
        raise ValueError('No active monitor configuration')
    return result


def validate_restore(saved, state):
    _, monitors, _, _ = state
    if saved['identities'] != sorted([list(spec) for spec, _, _ in monitors]):
        raise ValueError('Monitor topology changed; preserve the new layout')
    modes_by_connector = {spec[0]: modes for spec, modes, _ in monitors}
    for logical in saved['logical']:
        for connector, mode_id, _ in logical[5]:
            candidates = [mode for mode in modes_by_connector[connector] if mode[0] == mode_id]
            if len(candidates) != 1 or logical[2] not in candidates[0][5]:
                raise ValueError('Saved mode/scale is no longer available')


class Mutter:
    """Live adapter; every other function is tested without D-Bus."""

    def __init__(self, attempts=3, delay=1.0, timeout_ms=5000):
        from gi.repository import Gio, GLib
        self.Gio, self.GLib = Gio, GLib
        self.attempts, self.delay, self.timeout_ms = attempts, delay, timeout_ms
        flags = (Gio.DBusProxyFlags.DO_NOT_AUTO_START | Gio.DBusProxyFlags.DO_NOT_LOAD_PROPERTIES
                 | Gio.DBusProxyFlags.DO_NOT_CONNECT_SIGNALS)
        try:
            # No property load at creation: every D-Bus wait is bounded by timeout_ms.
            self.proxy = Gio.DBusProxy.new_for_bus_sync(
                Gio.BusType.SESSION, flags, None,
                'org.gnome.Mutter.DisplayConfig', '/org/gnome/Mutter/DisplayConfig',
                'org.gnome.Mutter.DisplayConfig', None)
        except GLib.Error as error:
            raise ConnectionError(f'Mutter DisplayConfig unavailable: {error.message}') from error

    def current(self):
        # Mutter can be briefly absent (GNOME Shell restart): retry, then give up.
        for attempt in range(self.attempts):
            try:
                return self.proxy.call_sync('GetCurrentState', None,
                                            self.Gio.DBusCallFlags.NONE, self.timeout_ms, None).unpack()
            except self.GLib.Error as error:
                if attempt + 1 == self.attempts:
                    raise ConnectionError(f'Mutter DisplayConfig unavailable: {error.message}') from error
                time.sleep(self.delay)
        raise AssertionError('unreachable')

    def apply_temporary(self, serial, logical, properties):
        GLib = self.GLib

        def variants(props):
            return {key: GLib.Variant('b' if isinstance(value, bool) else 'u', value)
                    for key, value in props.items()}

        rows = [(*row[:5], [(c, m, variants(p)) for c, m, p in row[5]]) for row in logical]
        # Method 1 is temporary; it does not replace the user's persistent settings.
        args = GLib.Variant('(uua(iiduba(ssa{sv}))a{sv})', (serial, 1, rows, variants(properties)))
        self.proxy.call_sync('ApplyMonitorsConfig', args, self.Gio.DBusCallFlags.NONE, 5000, None)


def boot_id():
    return Path('/proc/sys/kernel/random/boot_id').read_text().strip()


def write_private(path, text):
    fd, name = tempfile.mkstemp(prefix='.display-state-', dir=path.parent)
    try:
        with os.fdopen(fd, 'w') as handle:
            handle.write(text)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(name, path)
    finally:
        if os.path.exists(name):
            os.unlink(name)


def do_snapshot(mutter, path, deadline=None):
    """Save the layout; with a deadline (pre-sleep), a late capture is discarded."""
    # Delete an older cycle's snapshot before attempting to capture a new one.
    path.unlink(missing_ok=True)
    saved = snapshot(mutter.current())
    saved['boot_id'] = boot_id()
    if deadline is not None and time.time() > deadline:
        raise TimeoutError('the pre-sleep layout was read after its deadline; no snapshot kept')
    write_private(path, json.dumps(saved))


def do_restore(mutter, path):
    state = mutter.current()
    saved = json.loads(path.read_text())
    # Consume before any write; a MonitorsChanged event cannot replay it.
    path.unlink()
    if saved.pop('boot_id', '') != boot_id():
        raise ValueError('Snapshot belongs to another boot')
    validate_restore(saved, state)
    try:
        before = snapshot(state)
    except ValueError:
        before = None
    if saved == before:
        print('Layout unchanged; no display mutation')
        return
    mutter.apply_temporary(state[0], saved['logical'], saved['properties'])
    # A successful D-Bus reply is not proof: read the layout back.
    if saved != snapshot(mutter.current()):
        raise ValueError('Mutter did not retain the requested restored layout')
    print('Restored the complete pre-suspend layout')


def main(argv):
    if not argv:
        raise SystemExit('Usage: display-state.py snapshot|restore|edid|connectors|status|plan|verify ...')
    action, args = argv[0], argv[1:]
    if action == 'edid' and len(args) == 1:
        print(read_edid(args[0]))
        return 0
    if action == 'connectors':
        sysfs = '/sys'
        if args[:1] == ['--sysfs']:
            sysfs, args = args[1], args[2:]
        if len(args) not in (2, 3):
            raise SystemExit('Usage: display-state.py connectors [--sysfs ROOT] VENDOR DEVICE [WIDTHxHEIGHT]')
        try:
            bdf, card, found = gpu_connectors(sysfs, args[0], args[1], args[2] if len(args) == 3 else None,
                                              warn=lambda text: print(text, file=sys.stderr))
        except LookupError as error:
            print(error, file=sys.stderr)
            return EXIT_UNAVAILABLE
        for path, name, digest in found:
            print(f'{path}\t{bdf}\t{card}\t{name}\t{digest}')
        return 0
    try:
        if action == 'snapshot' and len(args) == 2:
            # Pre-sleep capture: one D-Bus attempt, bounded by the deadline (epoch seconds).
            deadline = float(args[1])
            Path(args[0]).unlink(missing_ok=True)
            remaining = deadline - time.time()
            if remaining <= 0:
                raise TimeoutError('no time left before sleep; no snapshot taken')
            do_snapshot(Mutter(attempts=1, timeout_ms=max(1, int(remaining * 1000))), Path(args[0]), deadline)
            return 0
        mutter = Mutter()
        if action in ('snapshot', 'restore') and len(args) == 1:
            (do_snapshot if action == 'snapshot' else do_restore)(mutter, Path(args[0]))
            return 0
        if action == 'status' and len(args) == 1:
            print(status_lines(monitor_status(mutter.current(), args[0])), end='')
            return 0
        if action == 'plan' and len(args) == 5:
            status = monitor_status(mutter.current(), args[0])
            kind, mode = plan_mode(status, int(args[1]), int(args[2]), float(args[3]), float(args[4]))
            print(kind if mode is None else f"{kind}\t{mode['id']}\t{mode['refresh']:.3f}")
            return {'exact': 0, 'tolerance': 0, 'degraded': EXIT_DEGRADED}.get(kind, EXIT_NO_MODE)
        if action == 'verify' and len(args) == 5:
            status = monitor_status(mutter.current(), args[0])
            problems = verify_applied(status, args[1], float(args[2]), args[3], args[4])
            for problem in problems:
                print(problem, file=sys.stderr)
            if status['rgb_range'] is None:
                print('rgb_range=unverified')
            return 1 if problems else 0
    except (ConnectionError, LookupError, TimeoutError) as error:
        print(error, file=sys.stderr)
        return EXIT_UNAVAILABLE
    raise SystemExit(f'Invalid arguments for {action}')


if __name__ == '__main__':
    try:
        sys.exit(main(sys.argv[1:]))
    except SystemExit:
        raise
    except Exception as error:
        sys.exit(str(error))
