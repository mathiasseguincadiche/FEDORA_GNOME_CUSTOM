#!/usr/bin/env python3
"""Portable observations from a native Live USB; never an installed-system certificate."""
import argparse
from datetime import datetime, timedelta, timezone
import hashlib
import json
from pathlib import Path
import re
import subprocess


def catalog_items(text):
    result = {}
    for line in text.splitlines():
        identifier, requirement, evidence = line.split("\t")
        if identifier in result or requirement not in ("required", "optional"):
            raise ValueError("Invalid Live check catalog")
        result[identifier] = (requirement, evidence)
    if not result:
        raise ValueError("Empty Live check catalog")
    return result


def checked_results(checks, catalog):
    seen = set()
    for item in checks:
        if not isinstance(item, dict) or set(item) != {"id", "status", "detail"}:
            raise ValueError("Invalid Live check result")
        identifier, status = item["id"], item["status"]
        if identifier not in catalog or identifier in seen:
            raise ValueError("Unknown or duplicated Live check")
        if status not in ("PASS", "FAIL", "NOT_TESTED") or not isinstance(item["detail"], str):
            raise ValueError("Invalid Live result status")
        seen.add(identifier)
        if status == "FAIL" or (catalog[identifier][0] == "required" and status != "PASS"):
            raise ValueError(f"Live check is not ready: {identifier}={status}")
    if seen != set(catalog):
        raise ValueError("Live report is incomplete")
    return checks


def parse_report(text, catalog):
    checks = []
    header = False
    schema_seen = False
    for line in text.splitlines():
        fields = line.split("\t", 2)
        if fields == ["STATUS", "CHECK", "DETAIL"]:
            header = True
        elif fields[0] == "SCHEMA":
            if fields != ["SCHEMA", "fgc-live-preflight", "2"]:
                raise ValueError("Unsupported Live report schema")
            schema_seen = True
        elif fields[0] in ("SUMMARY", "OPTIONAL_SUMMARY", "DECISION"):
            continue
        elif len(fields) == 3:
            status, identifier, detail = fields
            checks.append({"id": identifier, "status": status, "detail": detail})
        else:
            raise ValueError("Malformed Live TSV report")
    if not header or not schema_seen:
        raise ValueError("Live report header or schema is missing")
    return checked_results(checks, catalog)


def read_text(path):
    return path.read_text().strip()


def read_disks():
    return json.loads(subprocess.check_output(
        ["lsblk", "--json", "--nodeps", "-o", "NAME,TYPE,TRAN,MODEL,SERIAL"], text=True))["blockdevices"]


def storage_observation(disks, model="CT1000T705SSD3", count=2):
    nvme = sorted(({"model": str(d.get("model") or "").strip(),
                    "serial": str(d.get("serial") or "").strip()}
                   for d in disks if d.get("type") == "disk" and d.get("tran") == "nvme"),
                  key=lambda d: d["serial"])
    if len(nvme) != count:
        return "FAIL", f"Expected {count} NVMe disks; observed {len(nvme)}", nvme
    if any(d["model"] and d["model"] != model for d in nvme):
        return "FAIL", f"Unexpected NVMe model; expected {model} on all target disks", nvme
    if any(not d["model"] or not d["serial"] for d in nvme) or len({d["serial"] for d in nvme}) != count:
        return "NOT_TESTED", "NVMe models and distinct serial numbers could not be established", nvme
    return "PASS", f"{count} {model} disks with distinct serials; health and target NOT_CERTIFIED", nvme


def hardware_identity(sysroot=Path("/sys"), cpuinfo=Path("/proc/cpuinfo"), disks=None,
                      nvme_model="CT1000T705SSD3", nvme_count=2, meminfo=Path("/proc/meminfo")):
    """Stable identities only: no root UUID, kernel, user name or GPU card index."""
    status, detail, nvme = storage_observation(read_disks() if disks is None else disks,
                                               nvme_model, nvme_count)
    if status != "PASS":
        raise ValueError(detail)
    gpu = []
    for card in (sysroot / "class/drm").glob("card*"):
        if not re.fullmatch(r"card\d+", card.name):
            continue
        device = card / "device"
        if (device / "vendor").is_file() and (device / "device").is_file():
            identity = (read_text(device / "vendor").lower(), read_text(device / "device").lower())
            if identity == ("0x8086", "0xe20b"):
                gpu.append(identity)
    if not gpu:
        raise ValueError("B580 identity is unavailable")
    cpu = {}
    for line in cpuinfo.read_text().split("\n\n", 1)[0].splitlines():
        key, separator, value = line.partition(":")
        if separator and key.strip() in ("vendor_id", "cpu family", "model", "stepping", "model name"):
            cpu[key.strip()] = value.strip()
    if not cpu:
        raise ValueError("CPU identity is unavailable")
    board = {key: read_text(sysroot / "class/dmi/id" / key)
             for key in ("board_vendor", "board_name", "bios_version", "bios_date")}
    if not all(board.values()):
        raise ValueError("Board/BIOS identity is unavailable")
    # Round up to 4 GiB, as the baseline does, to tolerate kernel reservations.
    match = re.search(r"^MemTotal:\s+(\d+)\s+kB$", meminfo.read_text(), re.MULTILINE)
    if not match or int(match[1]) <= 0:
        raise ValueError("Memory identity is unavailable")
    unit = 4 * 1024 * 1024
    memory_gib = ((int(match[1]) + unit - 1) // unit) * 4
    return {"cpu": cpu, "board": board, "gpu": sorted(gpu), "nvme": nvme,
            "memory_class_gib": memory_gib}


def digest_identity(identity):
    return hashlib.sha256(json.dumps(identity, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def verify(data, catalog, commit, module_plan, hardware, max_age_days=None, now=None):
    keys = {"schema", "gate", "verdict", "environment", "project_commit", "module_plan_sha256",
            "source_tree_clean", "hardware_certification", "hardware_fingerprint_sha256",
            "live_kernel", "checks", "created_utc"}
    if not isinstance(data, dict) or set(data) != keys:
        raise ValueError("Unexpected Live proof fields")
    expected = {"schema": 2, "gate": 2, "verdict": "PASS", "environment": "live-usb",
                "project_commit": commit, "module_plan_sha256": module_plan,
                "source_tree_clean": True, "hardware_certification": "PREINSTALL_ONLY",
                "hardware_fingerprint_sha256": hardware}
    for key, value in expected.items():
        if type(data[key]) is not type(value) or data[key] != value:
            raise ValueError(f"Live proof mismatch: {key}")
    if not re.fullmatch(r"[0-9a-f]{40}", commit) or not all(
            re.fullmatch(r"[0-9a-f]{64}", value) for value in (module_plan, hardware)):
        raise ValueError("Invalid source or hardware identity")
    if not isinstance(data["live_kernel"], str) or not data["live_kernel"]:
        raise ValueError("Observed Live kernel is missing")
    created = datetime.strptime(data["created_utc"], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
    now = now or datetime.now(timezone.utc)
    if created > now:
        raise ValueError("Live proof creation time is in the future")
    if max_age_days is not None:
        if not 1 <= max_age_days <= 365:
            raise ValueError("Invalid Live proof maximum age")
        if now - created > timedelta(days=max_age_days):
            raise ValueError("Live proof is too old for initial installation/APPLY")
    if not isinstance(data["checks"], list):
        raise ValueError("Live checks must be an array")
    checked_results(data["checks"], catalog)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("hardware", "storage", "create", "verify"))
    parser.add_argument("--nvme-model", default="CT1000T705SSD3")
    parser.add_argument("--nvme-count", type=int, default=2)
    parser.add_argument("--file", type=Path)
    parser.add_argument("--catalog")
    parser.add_argument("--commit")
    parser.add_argument("--module-plan")
    parser.add_argument("--hardware")
    parser.add_argument("--kernel")
    parser.add_argument("--max-age-days", type=int)
    args = parser.parse_args()
    try:
        if args.action == "storage":
            status, detail, _ = storage_observation(read_disks(), args.nvme_model, args.nvme_count)
            print(f"{status}\t{detail}")
            return
        if args.action == "hardware":
            print(digest_identity(hardware_identity(nvme_model=args.nvme_model, nvme_count=args.nvme_count)))
            return
        catalog = catalog_items(args.catalog)
        if args.action == "create":
            data = {"schema": 2, "gate": 2, "verdict": "PASS", "environment": "live-usb",
                    "project_commit": args.commit, "module_plan_sha256": args.module_plan,
                    "source_tree_clean": True, "hardware_certification": "PREINSTALL_ONLY",
                    "hardware_fingerprint_sha256": args.hardware, "live_kernel": args.kernel,
                    "checks": parse_report(args.file.read_text(), catalog),
                    "created_utc": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")}
            verify(data, catalog, args.commit, args.module_plan, args.hardware)
            print(json.dumps(data, indent=2, ensure_ascii=False))
        else:
            verify(json.loads(args.file.read_text()), catalog, args.commit, args.module_plan, args.hardware,
                   max_age_days=args.max_age_days)
    except (ValueError, KeyError, TypeError, OSError, subprocess.SubprocessError) as error:
        parser.exit(1, f"Live evidence: {error}\n")


if __name__ == "__main__":
    main()
