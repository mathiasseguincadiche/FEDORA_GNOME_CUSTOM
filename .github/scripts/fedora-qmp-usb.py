#!/usr/bin/env python3
"""Plug or unplug one disposable image as a USB disk of the laboratory VM."""
import json
import socket
import sys


def commands(action, name, path=None):
    if action == "plug":
        return [("blockdev-add", {"driver": "raw", "node-name": name, "file": {"driver": "file", "filename": path}}),
                ("device_add", {"driver": "usb-storage", "id": f"usb-{name}", "drive": name, "removable": True})]
    if action == "unplug":
        return [("device_del", {"id": f"usb-{name}"})]
    if action == "release":
        return [("blockdev-del", {"node-name": name})]
    raise ValueError(f"unknown action: {action}")


def run(path, requests):
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
        sock.settimeout(30)
        sock.connect(path)
        with sock.makefile("rb") as stream:
            if "QMP" not in json.loads(stream.readline()):
                raise RuntimeError("invalid QMP greeting")
            for command, arguments in [("qmp_capabilities", {}), *requests]:
                sock.sendall(json.dumps({"execute": command, "arguments": arguments}).encode() + b"\r\n")
                while True:
                    reply = json.loads(stream.readline())
                    if "error" in reply:
                        raise RuntimeError(f"{command}: {reply['error']}")
                    if "return" in reply:
                        break


if __name__ == "__main__":
    run(sys.argv[1], commands(*sys.argv[2:]))
