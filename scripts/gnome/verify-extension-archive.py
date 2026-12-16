#!/usr/bin/env python3
"""Verify a qualified GNOME extension archive, and an installed copy of it.

The SHA-256 of the release lock is the trust anchor: it pins the exact bytes the
project qualified. The structural and metadata checks below are defence in depth
for the same bytes (they also catch a bad lock update) and give clear errors.

  archive ZIP SHA256 UUID SHELL VERSION SCHEMA
      ZIP has the pinned SHA-256 and a safe structure (no absolute path, no "..",
      no duplicate, no link or special file, no encryption, bounded size and entry
      count, CRC intact); exactly one metadata.json at the root whose uuid, version
      and shell-version match; its settings schema exists and parses. SCHEMA is the
      lock's schema id, or "-" when the lock declares none (Tiling Assistant).
  installed ZIP DIR UUID SHELL VERSION
      DIR (an installed extension) holds exactly the files of ZIP, byte for byte,
      plus only the files GNOME or this project add (compiled schemas, source
      marker; a qualified archive always ships its schema); no link, special file or
      unexpected directory anywhere; metadata matches. The compiled schemas are
      compared by the installer, against a compilation of the qualified sources.
  extract-schemas ZIP DIR
      Writes the schemas/ files of the (safe) ZIP into the new empty DIR: the
      qualified XML sources the compiled schemas must be built from.
  same-tree A B
      A and B hold the same paths, types, file bytes and link targets (used to
      prove a restored extension equals its recovery copy).
"""
import hashlib
import json
import pathlib
import stat
import sys
import xml.etree.ElementTree as ET
import zipfile

MAX_ENTRIES = 4096
MAX_FILE_BYTES = 32 * 1024 * 1024
MAX_TOTAL_BYTES = 64 * 1024 * 1024
# Files that may exist in an installed extension without being in the archive.
INSTALLED_EXTRAS = {"schemas/gschemas.compiled", ".fedora-gnome-custom-source"}


class Refused(ValueError):
    pass


def safe_members(archive):
    infos = archive.infolist()
    if not 0 < len(infos) <= MAX_ENTRIES:
        raise Refused("unexpected number of archive entries: %d" % len(infos))
    seen, files, total = set(), {}, 0
    for info in infos:
        name = info.filename
        path = pathlib.PurePosixPath(name)
        if (not name or "\\" in name or "\x00" in name or path.is_absolute()
                or any(part in ("..", ".", "") for part in name.rstrip("/").split("/"))):
            raise Refused(f"unsafe archive path: {name!r}")
        key = name.rstrip("/")
        if key in seen:
            raise Refused(f"duplicate archive entry: {name!r}")
        seen.add(key)
        if info.flag_bits & 0x1:
            raise Refused(f"encrypted archive entry: {name!r}")
        kind = stat.S_IFMT(info.external_attr >> 16)
        if info.is_dir():
            if kind not in (0, stat.S_IFDIR):
                raise Refused(f"special directory entry: {name!r}")
            continue
        if kind not in (0, stat.S_IFREG):
            raise Refused(f"link or special file in archive: {name!r}")
        if info.file_size > MAX_FILE_BYTES:
            raise Refused(f"archive entry too large: {name!r}")
        total += info.file_size
        files[key] = info
    if total > MAX_TOTAL_BYTES:
        raise Refused("expanded archive too large: %d bytes" % total)
    # A file may not also be the parent of another entry ("a" and "a/b").
    for key in seen:
        parent = key.rsplit("/", 1)[0] if "/" in key else ""
        while parent:
            if parent in files:
                raise Refused(f"archive entry is both a file and a directory: {parent!r}")
            parent = parent.rsplit("/", 1)[0] if "/" in parent else ""
    bad = archive.testzip()
    if bad is not None:
        raise Refused(f"corrupt archive entry (CRC): {bad!r}")
    return files


def check_metadata(metadata, uuid, shell, version):
    if not isinstance(metadata, dict) or metadata.get("uuid") != uuid:
        raise Refused("extension UUID mismatch")
    versions = metadata.get("shell-version")
    if not isinstance(versions, list) or shell not in versions:
        raise Refused(f"extension does not declare GNOME Shell {shell}")
    if str(metadata.get("version")) != version:
        raise Refused("extension version {!r} is not the qualified {}".format(metadata.get("version"), version))


def verify_archive(path, sha256, uuid, shell, version, schema):
    data = pathlib.Path(path).read_bytes()
    digest = hashlib.sha256(data).hexdigest()
    if digest != sha256:
        raise Refused(f"archive SHA-256 {digest} differs from the lock")
    with zipfile.ZipFile(path) as archive:
        files = safe_members(archive)
        if "metadata.json" not in files:
            raise Refused("metadata.json missing at the archive root")
        try:
            metadata = json.loads(archive.read("metadata.json"))
        except ValueError as error:
            raise Refused(f"unreadable metadata.json: {error}") from error
        check_metadata(metadata, uuid, shell, version)
        declared = metadata.get("settings-schema")
        if schema != "-" and declared != schema:
            raise Refused(f"settings schema {declared!r} is not the qualified {schema}")
        if not isinstance(declared, str) or not declared:
            raise Refused("metadata declares no settings schema")
        name = f"schemas/{declared}.gschema.xml"
        if name not in files:
            raise Refused(f"settings schema file {name} missing")
        try:
            ids = {node.get("id") for node in ET.fromstring(archive.read(name)).iter("schema")}
        except ET.ParseError as error:
            raise Refused(f"invalid schema XML {name}: {error}") from error
        if declared not in ids:
            raise Refused(f"schema {declared} not defined in {name}")


def verify_installed(path, directory, uuid, shell, version):
    root = pathlib.Path(directory)
    if root.is_symlink() or not root.is_dir():
        raise Refused(f"installed extension directory missing or a link: {root}")
    with zipfile.ZipFile(path) as archive:
        files = safe_members(archive)
        directories = {name.rstrip("/") for name in archive.namelist() if name.endswith("/")}
        for name in files:
            parts = name.split("/")[:-1]
            directories.update("/".join(parts[:index]) for index in range(1, len(parts) + 1))
        present = set()
        for item in root.rglob("*"):
            relative = item.relative_to(root).as_posix()
            mode = item.lstat().st_mode
            if stat.S_ISLNK(mode):
                raise Refused(f"link in the installed extension: {relative}")
            if stat.S_ISDIR(mode):
                if relative not in directories:
                    raise Refused(f"unexpected installed directory: {relative}")
            elif stat.S_ISREG(mode):
                present.add(relative)
            else:
                raise Refused(f"special file in the installed extension: {relative}")
        for name, info in files.items():
            target = root / name
            if not target.is_file() or target.read_bytes() != archive.read(info):
                raise Refused(f"installed file differs from the qualified archive: {name}")
        extra = present - set(files) - INSTALLED_EXTRAS
        if extra:
            raise Refused("unexpected installed files: {}".format(", ".join(sorted(extra)[:5])))
    check_metadata(json.loads((root / "metadata.json").read_text(encoding="utf-8")), uuid, shell, version)


def extract_schemas(path, directory):
    target = pathlib.Path(directory)
    target.mkdir(mode=0o700)
    with zipfile.ZipFile(path) as archive:
        for name, info in safe_members(archive).items():
            if name.startswith("schemas/") and "/" not in name[len("schemas/"):]:
                (target / name[len("schemas/"):]).write_bytes(archive.read(info))


def tree(root):
    entries = {}
    for item in pathlib.Path(root).rglob("*"):
        mode = item.lstat().st_mode
        if stat.S_ISLNK(mode):
            entries[item.relative_to(root).as_posix()] = ("link", str(item.readlink()))
        elif stat.S_ISREG(mode):
            entries[item.relative_to(root).as_posix()] = ("file", item.read_bytes())
        else:
            entries[item.relative_to(root).as_posix()] = (stat.S_IFMT(mode), None)
    return entries


def same_tree(first, second):
    for root in (first, second):
        if pathlib.Path(root).is_symlink() or not pathlib.Path(root).is_dir():
            raise Refused(f"not a directory: {root}")
    if tree(first) != tree(second):
        raise Refused(f"{second} differs from {first}")


def main(argv):
    try:
        if len(argv) == 7 and argv[0] == "archive":
            verify_archive(*argv[1:])
        elif len(argv) == 6 and argv[0] == "installed":
            verify_installed(*argv[1:])
        elif len(argv) == 3 and argv[0] == "extract-schemas":
            extract_schemas(*argv[1:])
        elif len(argv) == 3 and argv[0] == "same-tree":
            same_tree(*argv[1:])
        else:
            raise Refused("Usage: verify-extension-archive.py archive ZIP SHA256 UUID SHELL VERSION SCHEMA"
                          " | installed ZIP DIR UUID SHELL VERSION | extract-schemas ZIP DIR | same-tree A B")
    except (Refused, OSError, zipfile.BadZipFile, UnicodeDecodeError, ValueError) as error:
        print(f"Refused extension archive: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
