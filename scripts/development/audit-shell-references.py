#!/usr/bin/env python3
"""Report possible unused Bash functions; advisory only (dynamic dispatch exists)."""
from collections import defaultdict
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[2]
DEFINITION = re.compile(r"(?m)^[ \t]*(?:function[ \t]+)?([A-Za-z_][A-Za-z0-9_-]*)[ \t]*\([ \t]*\)[ \t]*\{")
WORD = re.compile(r"(?<![A-Za-z0-9_-])[A-Za-z_][A-Za-z0-9_-]*(?![A-Za-z0-9_-])")
tracked = subprocess.check_output(["git", "-C", str(ROOT), "ls-files", "-z"]).decode().split("\0")
definitions = defaultdict(list)
references = defaultdict(int)
for name in tracked:
    if not name or name.startswith(("tests/", "docs/")) or name.endswith((".md", ".svg", ".drawio")):
        continue
    path = ROOT / name
    if not path.is_file():
        continue
    try:
        body = path.read_text(encoding="utf-8")
    except UnicodeDecodeError:
        continue
    if name.endswith(".sh") or body.startswith(("#!/usr/bin/env bash", "#!/bin/bash")):
        for match in DEFINITION.finditer(body):
            definitions[match[1]].append(f"{name}:{body.count(chr(10), 0, match.start()) + 1}")
        body = DEFINITION.sub("", body)
    for word in WORD.findall(body):
        references[word] += 1

print("Advisory shell reference audit (not a proof of dead code):")
candidates = 0
for name, locations in sorted(definitions.items()):
    if references[name] or name.endswith(("_precheck", "_plan", "_apply", "_postcheck")):
        continue
    candidates += 1
    print(f"REVIEW {name}: {', '.join(locations)}")
print(f"{len(definitions)} distinct definitions; {candidates} candidates for manual review.")
