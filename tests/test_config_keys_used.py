#!/usr/bin/env python3
"""Every key of config/*.conf is read by the code it configures.

A key nothing reads looks like a setting but changes nothing: setting
KVM_ALLOW_VM_INTERNET="false" would not cut the VMs off the Internet. A key
counts as read when a tracked file outside config/, tests/ and the
documentation names it, or when another config value expands it (vm-profiles.conf
inherits KVM_IO_* that way).
"""
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
KEY = re.compile(r"^([A-Z][A-Z0-9_]*)=", re.M)

definitions = {}
for conf in sorted((ROOT / "config").glob("*.conf")):
    for key in KEY.findall(conf.read_text(encoding="utf-8")):
        definitions.setdefault(key, conf.name)

tracked = subprocess.run(["git", "-C", str(ROOT), "ls-files", "-z"], check=True,
                         capture_output=True).stdout.decode().split("\0")
readers = []
for name in tracked:
    path = ROOT / name
    if not name or name.startswith(("tests/", "docs/")) or name.endswith(".md") or not path.is_file():
        continue
    if name.startswith("config/") and not name.endswith(".conf"):
        continue
    try:
        text = path.read_text(encoding="utf-8")
    except UnicodeDecodeError:
        continue
    if name.startswith("config/"):
        # A definition line does not read its own key; its value may read others.
        text = "\n".join(line.split("=", 1)[1] if KEY.match(line) else line for line in text.splitlines())
    readers.append(text)
corpus = "\n".join(readers)

unread = sorted(key for key in definitions
                if not re.search(r"(?<![A-Za-z0-9_])" + re.escape(key) + r"(?![A-Za-z0-9_])", corpus))
if unread:
    for key in unread:
        print(f"config/{definitions[key]}: {key} is read by no code", file=sys.stderr)
    sys.exit(f"config keys used: FAIL: {len(unread)} key(s) without effect; remove them or wire them")
print(f"Config keys used OK ({len(definitions)} keys)")
