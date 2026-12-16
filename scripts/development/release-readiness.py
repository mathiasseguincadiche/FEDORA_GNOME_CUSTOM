#!/usr/bin/env python3
"""Inspect downloaded GNOME artifacts and the real target Fedora packages.
Candidate output never promotes the production profile or certifies hardware.
"""
import argparse
import hashlib
import importlib.util
import io
import json
import pathlib
import re
import shutil
import stat
import subprocess
import sys
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET
import zipfile

ROOT = pathlib.Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("profile", ROOT / "scripts/development/fedora-profile.py")
profile = importlib.util.module_from_spec(spec)
spec.loader.exec_module(profile)


def fetch(url):
    if not url.lower().startswith(("https://extensions.gnome.org/", "https://api.github.com/",
                           "https://github.com/leleat/", "https://github.com/ubuntu/tiling-assistant/", "https://copr.fedorainfracloud.org/")):
        raise ValueError("unapproved source URL")
    with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "FEDORA_GNOME_CUSTOM-readiness"}), timeout=30) as response:
        if not response.url.startswith("https://"):
            raise ValueError("insecure redirect")
        data = response.read(32 * 1024 * 1024 + 1)
        if len(data) > 32 * 1024 * 1024:
            raise ValueError("artifact too large")
        return data


def inspect_zip(data, uuid, shell):
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        names = archive.namelist()
        if names.count("metadata.json") != 1:
            raise ValueError("missing or duplicate metadata")
        if any(pathlib.PurePosixPath(n).is_absolute() or ".." in pathlib.PurePosixPath(n).parts for n in names):
            raise ValueError("unsafe archive path")
        if sum(info.file_size for info in archive.infolist()) > 64 * 1024 * 1024:
            raise ValueError("expanded archive too large")
        metadata = json.loads(archive.read("metadata.json"))
        if metadata.get("uuid") != uuid or str(shell) not in [str(s) for s in metadata.get("shell-version", [])]:
            raise ValueError("downloaded metadata does not match UUID/GNOME")
        if not any(n.startswith("schemas/") and n.endswith(".gschema.xml") for n in names):
            raise ValueError("extension schemas missing")
    return hashlib.sha256(data).hexdigest()


def ego_candidate(uuid, shell, transport=fetch):
    query = urllib.parse.urlencode({"uuid": uuid, "shell_version": shell})
    answer = json.loads(transport("https://extensions.gnome.org/extension-info/?" + query))
    version, tag = str(answer.get("version", "")), str(answer.get("version_tag", ""))
    if not version.isdigit() or not tag.isdigit():
        raise ValueError("no reviewed candidate for target GNOME")
    url = "https://extensions.gnome.org/review/download/" + tag + ".shell-extension.zip"
    digest = inspect_zip(transport(url), uuid, shell)
    return {"SOURCE_URL": url, "REVIEW_ID": tag, "VERSION": version,
            "SHELL_VERSION": str(shell), "SHA256": digest}


def tiling_candidate(uuid, shell, transport=fetch):
    answer = json.loads(transport("https://api.github.com/repos/ubuntu/Tiling-Assistant/releases/latest"))
    tag = answer.get("tag_name", "")
    if not re.fullmatch(r"v[0-9]+", tag) or answer.get("prerelease") or answer.get("draft"):
        raise ValueError("no final Tiling Assistant release")
    name = uuid + ".shell-extension.zip"
    assets = [a["browser_download_url"] for a in answer.get("assets", []) if a.get("name") == name]
    if len(assets) != 1 or not assets[0].lower().startswith("https://github.com/ubuntu/tiling-assistant/releases/download/" + tag.lower() + "/"):
        raise ValueError("unexpected Tiling Assistant release asset")
    digest = inspect_zip(transport(assets[0]), uuid, shell)
    return {"SOURCE_URL": assets[0], "VERSION": tag[1:],
            "SHELL_VERSION": str(shell), "SHA256": digest}


# Informational probes (EGO numeric ids). They never change READY/BLOCKED and never write a lock.
# The original DING has no GNOME 51 build yet; report it so a native build is noticed.
PROBES = (("DING (rastersoft) native GNOME 51 build", 2087),)


def probe_candidate(pk, shell, transport=fetch):
    query = urllib.parse.urlencode({"pk": pk, "shell_version": shell})
    answer = json.loads(transport("https://extensions.gnome.org/extension-info/?" + query))
    uuid, tag = str(answer.get("uuid", "")), str(answer.get("version_tag", ""))
    if not uuid or not tag.isdigit():
        raise ValueError("no build offered for GNOME " + str(shell))
    url = "https://extensions.gnome.org/review/download/" + tag + ".shell-extension.zip"
    data = transport(url)
    digest = inspect_zip(data, uuid, shell)
    schemas, enums = {}, {}
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        metadata = json.loads(archive.read("metadata.json"))
        for name in archive.namelist():
            if name.startswith("schemas/") and name.endswith(".gschema.xml"):
                root = ET.fromstring(archive.read(name))
                for node in root.iter("enum"):
                    enums[node.get("id")] = [value.get("nick") + "=" + value.get("value")
                                             for value in node.iter("value")]
                for node in root.iter("schema"):
                    schemas[node.get("id")] = {
                        key.get("name"): (key.get("type") or "enum:" + str(key.get("enum")))
                        + " default=" + (key.findtext("default") or "").strip()
                        for key in node.iter("key")}
    return {"name": answer.get("name"), "uuid": uuid, "version": answer.get("version"),
            "review_id": tag, "source_url": url, "sha256": digest,
            "shell_versions": metadata.get("shell-version"), "schemas": schemas, "enums": enums}


def pinned_check(prefix, pins, shell, transport=fetch):
    """Download the exact pinned archive and prove URL, digest, UUID and GNOME major still hold."""
    url = pins[prefix + "_SOURCE_URL"]
    data = transport(url)
    digest = inspect_zip(data, pins[prefix + "_UUID"], shell)
    if digest != pins[prefix + "_SHA256"]:
        raise ValueError("pinned archive digest changed: " + digest)
    version = pins.get(prefix + "_VERSION")
    if version is not None:
        with zipfile.ZipFile(io.BytesIO(data)) as archive:
            if str(json.loads(archive.read("metadata.json")).get("version")) != version:
                raise ValueError("pinned archive metadata version is not v" + version)
    schema = pins.get(prefix + "_SCHEMA", "")
    if schema:
        # scripts/gnome/install-pinned-extension.sh refuses an archive without this exact file.
        with zipfile.ZipFile(io.BytesIO(data)) as archive:
            if "schemas/" + schema + ".gschema.xml" not in archive.namelist():
                raise ValueError("installer expects schemas/" + schema + ".gschema.xml in the archive")
    return "pinned archive downloaded; UUID/GNOME " + str(shell) + " metadata and SHA256 verified"


EGO_REVIEW_URL = re.compile(r"https://extensions\.gnome\.org/review/download/([0-9]+)\.shell-extension\.zip")


def provenance_check(prefix, pins, shell, transport=fetch):
    """Prove the source side of a pin (development time only; never at installation).

    EGO: the URL names exactly the lock REVIEW_ID, and the EGO API reports this exact
    version as approved (status 3) for this UUID and GNOME major. GitHub (Tiling
    Assistant): the URL is exactly the upstream release asset of tag v<VERSION>. This
    is trust in the source, not a signature: neither EGO nor this release signs the ZIP;
    the lock SHA-256 stays the only cryptographic anchor.
    """
    url, uuid, version = pins[prefix + "_SOURCE_URL"], pins[prefix + "_UUID"], pins[prefix + "_VERSION"]
    match = EGO_REVIEW_URL.fullmatch(url)
    if match:
        if match.group(1) != pins.get(prefix + "_REVIEW_ID", ""):
            raise ValueError("source URL review id is not the lock REVIEW_ID")
        answer = json.loads(transport("https://extensions.gnome.org/api/v1/extensions/"
                                      + urllib.parse.quote(uuid, safe="@") + "/versions/" + version + "/"))
        if answer.get("extension") != uuid or str(answer.get("version")) != version:
            raise ValueError("EGO API does not describe " + uuid + " v" + version)
        if answer.get("status") != 3:
            raise ValueError("EGO version v" + version + " is not approved (status " + str(answer.get("status")) + ")")
        if int(shell) not in [entry.get("major") for entry in answer.get("shell_versions", [])]:
            raise ValueError("EGO does not list v" + version + " for GNOME " + str(shell))
        return "EGO review " + match.group(1) + " is approved v" + version + " for GNOME " + str(shell)
    expected = ("https://github.com/ubuntu/Tiling-Assistant/releases/download/v" + version + "/"
                + urllib.parse.quote(uuid, safe="") + ".shell-extension.zip")
    if prefix == "TILING_ASSISTANT" and url == expected:
        return "GitHub release asset of tag v" + version + " (no upstream signature)"
    raise ValueError("source URL is neither the EGO review nor the expected release asset")


def latest_status(prefix, pins, shell, transport=fetch):
    """Compare the pinned archive with the newest build published for this GNOME major.

    Returns (status, detail, candidate) where status is UP-TO-DATE, NEWER or UNKNOWN and candidate
    holds the pin fields of the newest build (empty when it cannot be inspected).
    """
    uuid = pins[prefix + "_UUID"]
    try:
        fetch_latest = tiling_candidate if prefix == "TILING_ASSISTANT" else ego_candidate
        latest = fetch_latest(uuid, shell, transport)
    except (ValueError, KeyError, OSError, zipfile.BadZipFile) as error:
        return "UNKNOWN", "newest build could not be inspected: " + str(error), {}
    if latest["SHA256"] == pins[prefix + "_SHA256"]:
        return "UP-TO-DATE", "pinned v" + pins[prefix + "_VERSION"] + " is the newest build", latest
    detail = "pinned v" + pins[prefix + "_VERSION"] + " -> available v" + latest["VERSION"]
    if "REVIEW_ID" in latest:
        detail += " (review " + latest["REVIEW_ID"] + ")"
    return "NEWER", detail + " sha256=" + latest["SHA256"], latest


# Independent identities from the downloaded 2026-11-24 readiness evidence.
# These are review inputs, NEVER production locks or installation authorization.
DING_REVIEW_INPUTS = (
    ("gtk4", "gtk4-ding@smedius.gitlab.com", "148", "78597",
     "c695a52a8719209daa2c9e83e510e36618dbe201c357a58d8b2d6d5a5aadfd22",
     "org.gnome.shell.extensions.gtk4-ding"),
    ("original", "ding@rastersoft.com", "105", "78123",
     "84d9bf55afc5d050bd1eb10fa19019b23625e69b86c347d6ec3355e1708d4896",
     "org.gnome.shell.extensions.ding"),
)


def inspect_ding_review(record, transport=fetch):
    """Read the exact reviewed ZIP, not GitLab main; never execute its JS."""
    label, uuid, version, review, expected, schema = record
    url = "https://extensions.gnome.org/review/download/" + review + ".shell-extension.zip"
    data = transport(url)
    if hashlib.sha256(data).hexdigest() != expected:
        raise ValueError("DING candidate archive digest mismatch")
    inspect_zip(data, uuid, 51)
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        infos = archive.infolist()
        names = [entry.filename for entry in infos]
        if len(names) != len(set(names)):
            raise ValueError("duplicate DING archive member")
        if any(stat.S_ISLNK(entry.external_attr >> 16) for entry in infos):
            raise ValueError("symlink in DING candidate")
        schema_name = "schemas/" + schema + ".gschema.xml"
        tree = ET.fromstring(archive.read(schema_name))
        selected = [node for node in tree.iter("schema") if node.get("id") == schema]
        if len(selected) != 1:
            raise ValueError("DING candidate schema identity mismatch")
        keys = [node.get("name") for node in selected[0].iter("key")]
        required = {"show-trash", "show-home", "show-volumes", "show-network-volumes"}
        boolean = {node.get("name") for node in selected[0].iter("key") if node.get("type") == "b"}
        if len(keys) != len(set(keys)) or not required <= boolean:
            raise ValueError("DING candidate does not preserve four boolean desktop settings")
        managers = [name for name in names if pathlib.PurePosixPath(name).name == "dingManager.js"]
        if len(managers) != 1:
            raise ValueError("DING manager source missing or ambiguous")
        manager = archive.read(managers[0])
        source = manager.decode("utf-8")
        # The exact old patch is useful as a review probe, not as a generic patch.
        patch_status = "NOT_APPLICABLE_TO_ORIGINAL"
        patched_digest = None
        if label == "gtk4":
            patch_spec = importlib.util.spec_from_file_location(
                "current_ding_patch", ROOT / "scripts/gnome/ding-shutdown-fix.py")
            patch = importlib.util.module_from_spec(patch_spec)
            patch_spec.loader.exec_module(patch)
            try:
                patched_digest = hashlib.sha256(patch.patched_source(manager)).hexdigest()
                patch_status = "OLD_ANCHORS_MATCH_REVIEW_REQUIRED"
            except ValueError as error:
                patch_status = "OLD_ANCHORS_CHANGED_REVIEW_REQUIRED: " + str(error)
        return {"candidate": label, "uuid": uuid, "version": version, "review_id": review,
                "source_url": url, "archive_sha256": expected, "schema": schema,
                "desktop_boolean_keys": sorted(required),
                "manager_path": managers[0], "manager_sha256": hashlib.sha256(manager).hexdigest(),
                "lifecycle_lines": [
                    {"line": index, "source": line.strip()}
                    for index, line in enumerate(source.splitlines(), 1)
                    if any(token in line for token in (
                        "isEnabled", "_doRelaunch", "_launchDesktop", "startupPrepare",
                        "waylandClient", "disable(", "enable("))
                ][:200],
                "patch_probe": patch_status, "experimental_patched_sha256": patched_digest,
                "verdict": "STATIC_REVIEW_ONLY", "runtime": "NOT_TESTED", "production": "UNCHANGED"}


def ding_review_report(transport=fetch):
    entries = []
    for record in DING_REVIEW_INPUTS:
        try:
            entries.append(inspect_ding_review(record, transport))
        except (ValueError, KeyError, OSError, zipfile.BadZipFile, ET.ParseError) as error:
            entries.append({"candidate": record[0], "version": record[2], "review_id": record[3],
                            "verdict": "BLOCKED", "detail": str(error),
                            "runtime": "NOT_TESTED", "production": "UNCHANGED"})
    return {"scope": "static source review only; no GNOME runtime qualification",
            "candidates": entries, "production": "UNCHANGED", "physical_gate3": "DEFERRED"}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--fedora", type=int, default=45)
    parser.add_argument("--shell", type=int, default=51)
    parser.add_argument("--pin", action="store_true", help="print candidate pins after actual archive inspection")
    parser.add_argument("--report-only", action="store_true", help="collect blockers, exit zero; never means qualified")
    parser.add_argument("--latest", action="store_true",
                        help="also compare every pin with the newest published build (release-day check)")
    parser.add_argument("--ding-review", action="store_true",
                        help="inspect exact DING candidate ZIPs without installing or promoting")
    parser.add_argument("--output", type=pathlib.Path)
    args = parser.parse_args()
    if (args.fedora, args.shell) != (45, 51):
        parser.error("only Fedora 45 / GNOME 51 is supported")
    entries = []
    profile_lock = ROOT / "profiles/fedora45/gnome-extensions.lock"
    lock = profile.assignments(profile_lock if profile_lock.exists() else ROOT / "config/gnome-extensions.lock")
    candidate = dict(lock)
    found_prefixes = []
    kernel_seen = []

    def check(component, action):
        try:
            detail = action()
            entries.append({"component": component, "status": "READY", "detail": str(detail)})
        except (ValueError, KeyError, OSError, subprocess.SubprocessError, zipfile.BadZipFile) as error:
            entries.append({"component": component, "status": "BLOCKED", "detail": str(error)})

    def extension(prefix):
        if profile_lock.exists():
            return pinned_check(prefix, lock, args.shell) + "; " + provenance_check(prefix, lock, args.shell)
        uuid = lock[prefix + "_UUID"]
        result = (tiling_candidate if prefix == "TILING_ASSISTANT" else ego_candidate)(uuid, args.shell)
        candidate.update({prefix + "_" + key: value for key, value in result.items()})
        found_prefixes.append(prefix)
        return "downloaded UUID/GNOME metadata and SHA256 verified"

    for prefix in profile.PREFIXES:
        check(prefix, lambda prefix=prefix: extension(prefix))

    def packages():
        if not shutil.which("dnf5"):
            raise ValueError("target Fedora package checks unavailable; skipped work is BLOCKED")
        actual = subprocess.check_output(["rpm", "-E", "%fedora"], text=True).strip()
        if actual != str(args.fedora):
            raise ValueError("must inspect packages inside actual Fedora 45")
        paths = [p for p in sorted(ROOT.glob("manifests/packages-*.txt")) if p.name != "packages-nautilus.txt"]
        paths.append(ROOT / "profiles/fedora45/packages-nautilus.txt")
        names = sorted({line.strip() for path in paths for line in path.read_text().splitlines()
                        if line.strip() and not line.lstrip().startswith("#")})
        missing = []
        for name in names:
            found = subprocess.run(["dnf5", "-q", "repoquery", "--available", "--qf", "%{NAME}", name],
                                   capture_output=True, text=True, check=False)
            if found.returncode or not found.stdout.strip():
                missing.append(name)
        if missing:
            raise ValueError("unresolved target packages: " + ", ".join(missing))
        return str(len(names)) + " Fedora/RPMFusion packages resolved"
    check("Fedora45 packages", packages)

    def rpm_extensions():
        compatible, incompatible = [], []
        for uuid in ("dash-to-dock@micxgx.gmail.com", "appindicatorsupport@rgcjonas.gmail.com"):
            metadata = json.loads((pathlib.Path("/usr/share/gnome-shell/extensions") / uuid / "metadata.json").read_text())
            if metadata.get("uuid") != uuid or "51" not in [str(v) for v in metadata.get("shell-version", [])]:
                incompatible.append(uuid)
            else:
                compatible.append(uuid)
        if incompatible:
            # Report every extension, not only the first failure.
            raise ValueError("installed RPM extension incompatible with GNOME 51: " + ", ".join(incompatible)
                             + ("; compatible: " + ", ".join(compatible) if compatible else ""))
        return "installed RPM extension metadata compatible: " + ", ".join(compatible)
    check("GNOME51 RPM extensions", rpm_extensions)

    def kernel():
        sys.path.insert(0, str(ROOT / "scripts/kernel"))
        from importlib import import_module
        upstream = import_module("upstream-release").fetch_release()
        if not shutil.which("dnf5"):
            raise ValueError("no actual upstream RPM query available")
        result = subprocess.check_output(["dnf5", "-q", "--refresh",
            "--repo=*group_kernel-vanilla:stable", "--repo=*group_kernel-vanilla:fedora",
            "repoquery", "--available", "--qf", "%{VERSION}-%{RELEASE}.%{ARCH}\n", "kernel-core"], text=True)
        # ADR 0027: the newest final RPM at or below kernel.org; a COPR lag is reported.
        def key(version):
            parts = [int(x) for x in version.split(".")]
            return tuple(parts + [0] * (3 - len(parts)))
        finals = []
        for candidate in result.splitlines():
            match = re.fullmatch(r"([0-9]+[.][0-9]+(?:[.][0-9]+)?)-[1-9][0-9]*(?:[.][0-9]+)*[.]vanilla[.]fc45[.]x86_64", candidate)
            if match and key(match.group(1)) <= key(upstream):
                finals.append((key(match.group(1)), candidate))
        if not finals:
            raise ValueError("kernel.org=" + upstream + "; no final Fedora 45 RPM at or below it: " + result.strip())
        best = max(finals)
        kernel_seen.append(upstream)
        if best[0] == key(upstream):
            return "newest available upstream RPM " + best[1] + " = kernel.org " + upstream
        return "newest available upstream RPM " + best[1] + "; kernel.org " + upstream + " not yet in the COPR"
    check("Upstream Linux45", kernel)
    check("Final production profile", lambda: profile.validate(ROOT, 45)["promotion_source_commit"])
    blocked = any(x["status"] != "READY" for x in entries)
    report = {"schema": 1, "fedora": 45, "gnome": 51, "status": "BLOCKED" if blocked else "READY",
              "scope": "readiness-only; no production promotion or hardware certification",
              "report_only": args.report_only, "checks": entries}
    for item in entries:
        print(item["status"], item["component"], item["detail"], sep="\t")
    print("OVERALL=" + report["status"] + " REPORT_ONLY=" + str(args.report_only).lower())
    probes = []
    for label, pk in PROBES:
        try:
            found = probe_candidate(pk, args.shell)
        except (ValueError, KeyError, OSError, zipfile.BadZipFile, ET.ParseError) as error:
            found = {"unavailable": str(error)}
        probes.append({"candidate": label, "pk": pk, **found})
        print("PROBE", label, json.dumps(found, sort_keys=True), sep="\t")
    report["replacement_probes"] = probes
    if args.ding_review:
        review = ding_review_report()
        report["ding_candidate_review"] = review
        for item in review["candidates"]:
            print("DING_REVIEW", item["candidate"], item["verdict"],
                  item.get("patch_probe", item.get("detail", "")), sep="\t")
        if args.output:
            args.output.mkdir(parents=True, exist_ok=True)
            (args.output / "ding-candidate-review.json").write_text(json.dumps(review, indent=2) + "\n")
    if args.latest:
        newest = dict(lock)
        report["latest"] = []
        for prefix in profile.PREFIXES:
            status, detail, found = latest_status(prefix, lock, args.shell)
            report["latest"].append({"component": prefix, "status": status, "detail": detail})
            print("LATEST", prefix, status + " " + detail, sep="\t")
            if status == "NEWER":
                newest.update({prefix + "_" + key: value for key, value in found.items()})
        if kernel_seen:
            minimum = profile.assignments(ROOT / "config/kernel.conf").get("KERNEL_MIN_VERSION", "")
            note = "kernel.org stable " + kernel_seen[0] + " (configured floor " + (minimum or "unset") + ")"
            print("LATEST", "KERNEL", note, sep="\t")
            report["latest"].append({"component": "KERNEL", "status": "INFO", "detail": note})
        if any(item["status"] == "NEWER" for item in report["latest"]):
            newest_text = "# NEWER BUILDS FOUND: review each one, then replace the matching pins by hand.\n" + "".join(
                key + '="' + value + '"\n' for key, value in newest.items())
            if args.output:
                args.output.mkdir(parents=True, exist_ok=True)
                (args.output / "latest-gnome-extensions.lock").write_text(newest_text)
    for prefix in found_prefixes:
        print("CANDIDATE", prefix, json.dumps({k[len(prefix) + 1:]: v for k, v in candidate.items()
                                                if k.startswith(prefix + "_")}, sort_keys=True), sep="\t")
    all_extensions = all(x["status"] == "READY" for x in entries[:4])
    pins = "# CANDIDATE ONLY: metadata checked; review and runtime qualification still required.\n"
    pins += "".join(key + '="' + value + '"\n' for key, value in candidate.items())
    if args.output:
        args.output.mkdir(parents=True, exist_ok=True)
        (args.output / "readiness.json").write_text(json.dumps(report, indent=2) + "\n")
        if all_extensions:
            (args.output / "candidate-gnome-extensions.lock").write_text(pins)
    if args.pin and all_extensions:
        print(pins, end="")
    return 0 if args.report_only or not blocked else 1


if __name__ == "__main__":
    raise SystemExit(main())
