#!/usr/bin/env python3
"""Portable observations from a native Live USB; never an installed-system certificate."""
import argparse
from datetime import datetime, timedelta, timezone
import hashlib
import json
import os
from pathlib import Path
import posixpath
import re
import subprocess

PROOF_SCHEMA = 3
MAX_AGE_DAYS = 7
CONTRACT_EXCLUDE = "lib/live_contract.exclude"
CONTRACT_DOMAIN = b"fgc-live-contract-v1\n"
EXCLUDE_ENTRY = re.compile(r"[A-Za-z0-9._-]+(?:/[A-Za-z0-9._-]+)*/?")
SHA256 = re.compile(r"[0-9a-f]{64}")
COMMIT = re.compile(r"[0-9a-f]{40}")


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


def git_output(root, *args):
    """Read the repository itself: GIT_DIR and similar variables cannot redirect it."""
    environment = {key: value for key, value in os.environ.items() if not key.startswith("GIT_")}
    return subprocess.run(["git", "-C", str(root), *args], check=True, capture_output=True,
                          env=environment, timeout=60).stdout


def contract_excluded(path, exclusions):
    return any(path.startswith(entry) if entry.endswith("/") else path == entry
               for entry in exclusions)


def contract_exclusions(text):
    exclusions = []
    for line in text.splitlines():
        entry = line.strip()
        if not entry or entry.startswith("#"):
            continue
        if not EXCLUDE_ENTRY.fullmatch(entry) or any(
                part in (".", "..") for part in entry.rstrip("/").split("/")):
            raise ValueError(f"Invalid Live contract exclusion: {entry}")
        if entry in exclusions:
            raise ValueError(f"Duplicated Live contract exclusion: {entry}")
        exclusions.append(entry)
    if contract_excluded(CONTRACT_EXCLUDE, exclusions):
        raise ValueError("The Live contract exclusion list cannot exclude itself")
    return exclusions


def contract_entries(root):
    """Included HEAD entries as (path, mode, type, object id), sorted by path bytes.

    Inclusion is the default: only the committed exclusion list removes paths.
    The working tree is not read; callers require a clean checkout separately.
    """
    exclusions = contract_exclusions(
        git_output(root, "cat-file", "blob", f"HEAD:{CONTRACT_EXCLUDE}").decode("utf-8"))
    entries = []
    for record in git_output(root, "ls-tree", "-r", "-z", "--full-tree", "HEAD").split(b"\0"):
        if not record:
            continue
        meta, separator, raw_path = record.partition(b"\t")
        fields = meta.decode("ascii").split(" ")
        if not separator or len(fields) != 3 or not raw_path:
            raise ValueError("Unexpected Git tree entry")
        path = raw_path.decode("utf-8")
        if contract_excluded(path, exclusions):
            continue
        mode, kind, oid = fields
        if mode == "120000":
            # An included link may not make excluded or external content effective.
            target = git_output(root, "cat-file", "blob", oid).decode("utf-8")
            resolved = posixpath.normpath(posixpath.join(posixpath.dirname(path), target))
            # A link to a directory that contains an excluded path (the root
            # included) would also make excluded content reachable through it.
            if (target.startswith("/") or resolved == ".." or resolved.startswith("../") or
                    resolved == "." or contract_excluded(resolved, exclusions) or
                    contract_excluded(resolved + "/", exclusions) or
                    any(entry.startswith(resolved + "/") for entry in exclusions)):
                raise ValueError(f"Included symbolic link leaves the Live contract: {path}")
        entries.append((path, mode, kind, oid))
    if not entries:
        raise ValueError("Empty Live contract")
    return sorted(entries, key=lambda entry: entry[0].encode("utf-8"))


def contract_digest(entries):
    digest = hashlib.sha256(CONTRACT_DOMAIN)
    for path, mode, kind, oid in entries:
        digest.update(f"{mode} {kind} {oid}\t".encode("ascii") + path.encode("utf-8") + b"\0")
    return digest.hexdigest()


def live_contract(root):
    return contract_digest(contract_entries(root))


def worktree_matches(root, entries):
    """Refuse included files whose working-tree content is not their HEAD blob.

    Git index flags (assume-unchanged, skip-worktree) or an fsmonitor hook can
    hide a local change from git status; this check reads the files themselves.
    """
    root = Path(root)
    for path, mode, kind, oid in entries:
        if kind != "blob":
            raise ValueError(f"Unsupported Live contract entry: {path}")
        file = root / path
        if mode == "120000":
            data = os.readlink(file).encode() if file.is_symlink() else None
        elif file.is_file() and not file.is_symlink():
            data = file.read_bytes()
        else:
            data = None
        algorithm = hashlib.sha1() if len(oid) == 40 else hashlib.sha256()
        if data is not None:
            algorithm.update(b"blob %d\0" % len(data) + data)
        if data is None or algorithm.hexdigest() != oid:
            raise ValueError(f"Working tree differs from HEAD for a Live contract file: {path}")


def checked_live_contract(root):
    entries = contract_entries(root)
    worktree_matches(root, entries)
    return contract_digest(entries)


def verify(data, catalog, contract, parameters, module_plan, hardware, max_age_days=None, now=None):
    """Accept a proof only for the same Live contract, parameters, plan and PC.

    project_commit records where the observations were made. It is informative:
    a later commit is accepted only when its Live contract is identical.
    """
    keys = {"schema", "gate", "verdict", "environment", "project_commit", "live_contract_sha256",
            "live_parameters_sha256", "module_plan_sha256", "source_tree_clean",
            "hardware_certification", "hardware_fingerprint_sha256", "live_kernel", "checks",
            "created_utc"}
    if not isinstance(data, dict):
        raise ValueError("Unexpected Live proof fields")
    if type(data.get("schema")) is not int or data["schema"] != PROOF_SCHEMA:
        raise ValueError(f"Unsupported Live proof schema {data.get('schema')!r}; "
                         f"a new Live qualification (schema {PROOF_SCHEMA}) is required")
    if set(data) != keys:
        raise ValueError("Unexpected Live proof fields")
    if not all(isinstance(value, str) and SHA256.fullmatch(value)
               for value in (contract, parameters, module_plan, hardware)):
        raise ValueError("Invalid Live contract, parameter, plan or hardware identity")
    expected = {"gate": 2, "verdict": "PASS", "environment": "live-usb",
                "live_contract_sha256": contract, "live_parameters_sha256": parameters,
                "module_plan_sha256": module_plan,
                "source_tree_clean": True, "hardware_certification": "PREINSTALL_ONLY",
                "hardware_fingerprint_sha256": hardware}
    for key, value in expected.items():
        if type(data[key]) is not type(value) or data[key] != value:
            raise ValueError(f"Live proof mismatch: {key}")
    if not isinstance(data["project_commit"], str) or not COMMIT.fullmatch(data["project_commit"]):
        raise ValueError("Invalid recorded Live commit")
    if not isinstance(data["live_kernel"], str) or not data["live_kernel"]:
        raise ValueError("Observed Live kernel is missing")
    created = datetime.strptime(data["created_utc"], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
    now = now or datetime.now(timezone.utc)
    if created > now:
        raise ValueError("Live proof creation time is in the future")
    if max_age_days is not None:
        if type(max_age_days) is not int or not 1 <= max_age_days <= MAX_AGE_DAYS:
            raise ValueError("Invalid Live proof maximum age")
        if now - created > timedelta(days=max_age_days):
            raise ValueError("Live proof is too old for initial installation/APPLY")
    if not isinstance(data["checks"], list):
        raise ValueError("Live checks must be an array")
    checked_results(data["checks"], catalog)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("hardware", "storage", "contract", "create", "verify"))
    parser.add_argument("--nvme-model", default="CT1000T705SSD3")
    parser.add_argument("--nvme-count", type=int, default=2)
    parser.add_argument("--repo", type=Path)
    parser.add_argument("--file", type=Path)
    parser.add_argument("--catalog")
    parser.add_argument("--commit")
    parser.add_argument("--contract")
    parser.add_argument("--parameters")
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
        if args.action == "contract":
            if args.repo is None:
                raise ValueError("--repo is required")
            print(checked_live_contract(args.repo))
            return
        catalog = catalog_items(args.catalog)
        if args.action == "create":
            data = {"schema": PROOF_SCHEMA, "gate": 2, "verdict": "PASS", "environment": "live-usb",
                    "project_commit": args.commit, "live_contract_sha256": args.contract,
                    "live_parameters_sha256": args.parameters, "module_plan_sha256": args.module_plan,
                    "source_tree_clean": True, "hardware_certification": "PREINSTALL_ONLY",
                    "hardware_fingerprint_sha256": args.hardware, "live_kernel": args.kernel,
                    "checks": parse_report(args.file.read_text(), catalog),
                    "created_utc": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")}
            verify(data, catalog, args.contract, args.parameters, args.module_plan, args.hardware)
            print(json.dumps(data, indent=2, ensure_ascii=False))
        else:
            verify(json.loads(args.file.read_text()), catalog, args.contract, args.parameters,
                   args.module_plan, args.hardware, max_age_days=args.max_age_days)
    except (ValueError, KeyError, TypeError, OSError, subprocess.SubprocessError) as error:
        parser.exit(1, f"Live evidence: {error}\n")


if __name__ == "__main__":
    main()
