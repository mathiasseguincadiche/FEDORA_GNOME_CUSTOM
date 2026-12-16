#!/usr/bin/env python3
"""Select and verify the same exact Fedora RPM extensions in lab and production.

profiles/fedora45/gnome-rpms.json (schema 2) pins each qualified build by its exact
identity (epoch, version, release, arch), the SHA-256 of the signed RPM file, its
SHA256HEADER and PAYLOADSHA256, the Fedora 45 signing key and a signed HTTPS fallback.
"""
import json
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
ROLES = {'gnome-shell-extension-dash-to-dock', 'gnome-shell-extension-appindicator'}
FIELDS = {'version_release', 'uuid', 'epoch', 'arch', 'nevra', 'rpm_sha256', 'header_sha256',
          'payload_sha256', 'signing_fingerprint', 'fallback_url'}
SHA256 = re.compile(r'[0-9a-f]{64}')


def nevra(name, epoch, version_release, arch):
    """DNF spelling: the epoch appears only when it is not zero."""
    return f'{name}-{epoch}:{version_release}.{arch}' if epoch else f'{name}-{version_release}.{arch}'


def lock(root=ROOT):
    data = json.loads((root / 'profiles/fedora45/gnome-rpms.json').read_text())
    if set(data) != {'schema', 'signing_key_file', 'packages'} or data['schema'] != 2:
        raise ValueError('Unexpected Fedora RPM lock format (schema 2 expected)')
    if not re.fullmatch(r'/(usr/share|etc)/pki/rpm-gpg/RPM-GPG-KEY-[A-Za-z0-9._-]+', data['signing_key_file']):
        raise ValueError('Invalid Fedora signing key path')
    packages = data['packages']
    if set(packages) != ROLES:
        raise ValueError('Unexpected Fedora RPM roles')
    # The signing key is the one pinned for the whole reviewed Fedora 45 profile.
    profile_fpr = json.loads((root / 'profiles/fedora45/profile.json').read_text()).get('signing_fingerprint')
    for package, record in packages.items():
        if set(record) != FIELDS:
            raise ValueError('Unexpected fields for ' + package)
        if not re.fullmatch(r'[0-9]+-[0-9]+[.]fc45', record['version_release']):
            raise ValueError('Invalid reviewed Fedora RPM version')
        if not re.fullmatch(r'[A-Za-z0-9@.+_-]+', record['uuid']):
            raise ValueError('Invalid Fedora RPM extension UUID')
        if type(record['epoch']) is not int or not 0 <= record['epoch'] < 10**9 or record['arch'] not in ('noarch', 'x86_64'):
            raise ValueError('Invalid epoch or architecture for ' + package)
        if record['nevra'] != nevra(package, record['epoch'], record['version_release'], record['arch']):
            raise ValueError('NEVRA does not match the pinned identity of ' + package)
        if not all(SHA256.fullmatch(record[key]) for key in ('rpm_sha256', 'header_sha256', 'payload_sha256')):
            raise ValueError('Invalid SHA-256 pin for ' + package)
        if not re.fullmatch(r'[0-9A-F]{40}', record['signing_fingerprint']) or record['signing_fingerprint'] != profile_fpr:
            raise ValueError('Signing key of ' + package + ' is not the pinned Fedora 45 key')
        base = f"{package}-{record['version_release']}.{record['arch']}.rpm"
        if not re.fullmatch(r'https://[A-Za-z0-9.-]+(:[0-9]{1,5})?/[A-Za-z0-9._~/%+-]+', record['fallback_url']) \
                or '..' in record['fallback_url'] or not record['fallback_url'].endswith('/' + base):
            raise ValueError('Invalid fallback URL for ' + package)
    return data


def pins(root=ROOT):
    return lock(root)['packages']


def manifest(root=ROOT):
    """One tab-separated line per package, read by lib/gnome_rpm_cache.sh."""
    data = lock(root)
    for name, row in sorted(data['packages'].items()):
        version, release = row['version_release'].split('-', 1)
        print('\t'.join((name, str(row['epoch']), version, release, row['arch'], row['nevra'], row['rpm_sha256'],
                         row['header_sha256'], row['payload_sha256'], row['signing_fingerprint'], row['fallback_url'],
                         data['signing_key_file'])))


def verify():
    for package, record in pins().items():
        installed = subprocess.check_output(
            ['rpm', '-q', '--qf', '%{EPOCHNUM}:%{VERSION}-%{RELEASE}.%{ARCH} %{SHA256HEADER} %{PAYLOADSHA256}\n', package],
            text=True)
        expected = f"{record['epoch']}:{record['version_release']}.{record['arch']} {record['header_sha256']} {record['payload_sha256']}\n"
        if installed != expected:
            raise ValueError('RPM differs from qualified candidate: ' + package)
        metadata = json.loads((Path('/usr/share/gnome-shell/extensions') / record['uuid'] / 'metadata.json').read_text())
        if metadata.get('uuid') != record['uuid'] or '51' not in map(str, metadata.get('shell-version', [])):
            raise ValueError('RPM does not declare GNOME 51 support: ' + package)


if __name__ == '__main__':
    try:
        if sys.argv[1:] == ['--specs']:
            for name, row in pins().items():
                print(name + '-' + row['version_release'])
        elif sys.argv[1:] == ['--manifest']:
            manifest()
        elif sys.argv[1:] == ['--verify']:
            verify()
        else:
            raise ValueError('Usage: fedora45-rpm-extensions.py --specs|--manifest|--verify')
    except (ValueError, KeyError, TypeError, AttributeError, OSError, subprocess.SubprocessError) as error:
        raise SystemExit(str(error))
