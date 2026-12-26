#!/usr/bin/env python3
"""Disposable NTFS image files for the GNOME laboratory. Never opens a block device."""
import pathlib
import struct
import subprocess
import sys

DIRTY = 0x0001


def set_volume_flags(path, flags):
    """Write the $Volume flags in $MFT and $MFTMirr, like an unclean Windows removal."""
    with path.open("r+b") as image:
        boot = image.read(512)
        cluster = struct.unpack_from("<H", boot, 11)[0] * boot[13]
        size = struct.unpack_from("<b", boot, 64)[0]
        size = 1 << -size if size < 0 else size * cluster
        for table in struct.unpack_from("<QQ", boot, 48):
            offset = table * cluster + 3 * size
            image.seek(offset)
            record = image.read(size)
            attribute = struct.unpack_from("<H", record, 20)[0]
            while struct.unpack_from("<I", record, attribute)[0] != 0x70:
                attribute += struct.unpack_from("<I", record, attribute + 4)[0]
            value = attribute + struct.unpack_from("<H", record, attribute + 20)[0]
            image.seek(offset + value + 10)
            image.write(struct.pack("<H", flags))


def build(directory):
    for label in ("CLEAN", "DIRTY", "HIBER"):
        path = directory / f"{label}.img"
        with path.open("xb") as image:
            image.truncate(64 * 1024 * 1024)
        subprocess.run(["mkntfs", "-F", "-Q", "-q", "-L", f"FGC{label}", str(path)], check=True)
    # Header of a hibernated Windows (also written by Fast Startup).
    hibernation = directory / "hiberfil.bin"
    hibernation.write_bytes(b"hibr" + bytes(8188))
    subprocess.run(["ntfscp", "-q", str(directory / "HIBER.img"), str(hibernation), "hiberfil.sys"], check=True)
    set_volume_flags(directory / "DIRTY.img", DIRTY)


if __name__ == "__main__":
    build(pathlib.Path(sys.argv[1]))
