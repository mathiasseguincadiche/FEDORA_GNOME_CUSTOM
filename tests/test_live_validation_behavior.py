#!/usr/bin/env python3
"""Live observations stay portable preinstallation evidence, using only fixtures."""
import copy
from datetime import datetime, timedelta, timezone
import hashlib
import importlib.util
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("live_validation", ROOT / "lib/live_validation.py")
LIVE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(LIVE)
CATALOG_TEXT = subprocess.check_output(
    ["bash", "-c", 'source "$1"; live_check_catalog', "bash",
     str(ROOT / "lib/live_preflight_probe.sh")], text=True)
CATALOG = LIVE.catalog_items(CATALOG_TEXT)
COMMIT = "1" * 40
PLAN = "2" * 64
HARDWARE = "3" * 64
CONTRACT = "4" * 64
PARAMETERS = "5" * 64


def results(optional="NOT_TESTED"):
    return [{"id": identifier, "status": "PASS" if requirement == "required" else optional,
             "detail": "captured fixture observation"}
            for identifier, (requirement, _) in CATALOG.items()]


def report(checks):
    return ("SCHEMA\tfgc-live-preflight\t2\nSTATUS\tCHECK\tDETAIL\n" +
            "".join(f"{item['status']}\t{item['id']}\t{item['detail']}\n" for item in checks) +
            "SUMMARY\tFAIL=0\trequired NOT_TESTED=0\n"
            "DECISION\tGO\tpreinstallation only; installed system NOT_CERTIFIED\n")


def proof():
    return {"schema": 3, "gate": 2, "verdict": "PASS", "environment": "live-usb",
            "project_commit": COMMIT, "live_contract_sha256": CONTRACT,
            "live_parameters_sha256": PARAMETERS, "module_plan_sha256": PLAN,
            "source_tree_clean": True, "hardware_certification": "PREINSTALL_ONLY",
            "hardware_fingerprint_sha256": HARDWARE, "live_kernel": "7.1.8-live.fc45.x86_64",
            "checks": results(), "created_utc": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")}


def verify(value, contract=CONTRACT, parameters=PARAMETERS, plan=PLAN, hardware=HARDWARE, **options):
    LIVE.verify(value, CATALOG, contract, parameters, plan, hardware, **options)


class LiveProofPolicy(unittest.TestCase):
    def test_real_catalog_has_all_sixteen_results(self):
        self.assertEqual(len(CATALOG), 16)
        self.assertEqual(sum(item[0] == "required" for item in CATALOG.values()), 6)
        parsed = LIVE.parse_report(report(results()), CATALOG)
        self.assertEqual(len(parsed), 16)
        self.assertEqual({item["id"] for item in parsed}, set(CATALOG))

    def test_every_observed_failure_is_refused_even_when_optional(self):
        for identifier in CATALOG:
            with self.subTest(check=identifier):
                value = proof()
                next(item for item in value["checks"] if item["id"] == identifier)["status"] = "FAIL"
                with self.assertRaises(ValueError):
                    verify(value)

    def test_every_required_not_tested_result_is_refused(self):
        for identifier, (requirement, _) in CATALOG.items():
            if requirement != "required":
                continue
            with self.subTest(check=identifier):
                value = proof()
                next(item for item in value["checks"] if item["id"] == identifier)["status"] = "NOT_TESTED"
                with self.assertRaises(ValueError):
                    verify(value)

    def test_optional_not_tested_is_only_preinstallation_evidence(self):
        value = proof()
        verify(value)
        self.assertEqual(value["hardware_certification"], "PREINSTALL_ONLY")
        self.assertTrue(any(item["status"] == "NOT_TESTED" for item in value["checks"]))
        for forbidden in ("PASS", "CERTIFIED", "Golden runtime-certified"):
            with self.subTest(hardware_certification=forbidden):
                forged = copy.deepcopy(value)
                forged["hardware_certification"] = forbidden
                with self.assertRaises(ValueError):
                    verify(forged)

    def test_report_requires_the_exact_version_two_schema_header(self):
        valid = report(results())
        for header in ("", "SCHEMA\tfgc-live-preflight\t1\n",
                       "SCHEMA\tother-report\t2\n"):
            with self.subTest(header=header):
                invalid = valid.replace("SCHEMA\tfgc-live-preflight\t2\n", header)
                with self.assertRaises(ValueError):
                    LIVE.parse_report(invalid, CATALOG)
        with self.assertRaises(ValueError):
            LIVE.parse_report(valid.replace("STATUS\tCHECK\tDETAIL\n", ""), CATALOG)

    def test_incomplete_duplicate_unknown_and_malformed_results_are_refused(self):
        baseline = results()
        mutations = [baseline[:-1], baseline + [copy.deepcopy(baseline[0])],
                     baseline + [{"id": "not_in_catalog", "status": "PASS", "detail": "fixture"}]]
        for checks in mutations:
            with self.subTest(checks=len(checks)):
                with self.assertRaises(ValueError):
                    LIVE.parse_report(report(checks), CATALOG)
        for field, replacement in (("status", "UNKNOWN"), ("detail", 1)):
            value = proof()
            value["checks"][0][field] = replacement
            with self.assertRaises(ValueError):
                verify(value)

    def test_legacy_schema_or_vm_environment_cannot_be_imported(self):
        for field, values in (("schema", (1, 2, 0, 4, "3", 3.0, True, None)),
                              ("gate", (1, 3, "2")),
                              ("environment", ("wsl2", "virtualbox", "qemu", "vm", "baremetal")),
                              ("source_tree_clean", (False, "true"))):
            for replacement in values:
                with self.subTest(field=field, value=replacement):
                    value = proof()
                    value[field] = replacement
                    with self.assertRaises(ValueError):
                        verify(value)
        for change in ("missing", "additional"):
            value = proof()
            if change == "missing":
                del value["checks"]
            else:
                value["manual_visual"] = "PASS"
            with self.assertRaises(ValueError):
                verify(value)

    def test_schema_two_proof_requires_a_new_live_qualification(self):
        legacy = proof()
        legacy["schema"] = 2
        for key in ("live_contract_sha256", "live_parameters_sha256"):
            del legacy[key]
        with self.assertRaisesRegex(ValueError, "schema 2.*new Live qualification .schema 3"):
            verify(legacy)

    def test_contract_parameter_module_plan_or_physical_identity_mismatch_is_refused(self):
        for expected in ({"contract": "a" * 64}, {"parameters": "b" * 64}, {"plan": "c" * 64},
                         {"hardware": "d" * 64}):
            with self.subTest(expected=expected):
                with self.assertRaises(ValueError):
                    verify(proof(), **expected)
        for field in ("live_contract_sha256", "live_parameters_sha256"):
            for forged in ("4" * 63, "4" * 64 + "\n", 0, None, "G" * 64):
                with self.subTest(field=field, forged=forged):
                    value = proof()
                    value[field] = forged
                    with self.assertRaises(ValueError):
                        verify(value)

    def test_invalid_expected_identities_are_refused(self):
        for expected in ({"contract": ""}, {"parameters": "5" * 40}, {"plan": None},
                         {"hardware": "3" * 65}):
            with self.subTest(expected=expected):
                with self.assertRaises(ValueError):
                    verify(proof(), **expected)

    def test_recorded_commit_is_informative_but_must_be_well_formed(self):
        value = proof()
        value["project_commit"] = "a" * 40
        verify(value)
        for forged in ("", "a" * 39, "A" * 40, "a" * 64, None, 1):
            with self.subTest(forged=forged):
                value["project_commit"] = forged
                with self.assertRaises(ValueError):
                    verify(value)

    def test_observed_live_kernel_may_differ_from_installed_kernel(self):
        value = proof()
        installed_kernel = "7.3.2-vanilla.fc45.x86_64"
        self.assertNotEqual(value["live_kernel"], installed_kernel)
        with mock.patch.object(LIVE.subprocess, "check_output",
                               side_effect=AssertionError("verification must not probe the current kernel")):
            verify(value)
        for invalid in ("", None):
            value["live_kernel"] = invalid
            with self.assertRaises(ValueError):
                verify(value)

    def test_cli_creates_and_verifies_real_json_from_the_catalog_report(self):
        with tempfile.TemporaryDirectory(prefix="fgc-live-proof-") as directory:
            file = Path(directory) / "report.tsv"
            file.write_text(report(results()))
            common = ["--file", str(file), "--catalog", CATALOG_TEXT, "--contract", CONTRACT,
                      "--parameters", PARAMETERS, "--module-plan", PLAN, "--hardware", HARDWARE]
            created = subprocess.run([sys.executable, str(ROOT / "lib/live_validation.py"),
                                      "create", *common, "--commit", COMMIT,
                                      "--kernel", "fixture-live-kernel"],
                                     capture_output=True, text=True, timeout=10)
            self.assertEqual(created.returncode, 0, created.stderr)
            value = json.loads(created.stdout)
            self.assertEqual(value["hardware_certification"], "PREINSTALL_ONLY")
            self.assertEqual(len(value["checks"]), 16)
            self.assertEqual(value["live_kernel"], "fixture-live-kernel")
            self.assertEqual((value["project_commit"], value["live_contract_sha256"],
                              value["live_parameters_sha256"]), (COMMIT, CONTRACT, PARAMETERS))
            file.write_text(created.stdout)
            verified = subprocess.run([sys.executable, str(ROOT / "lib/live_validation.py"),
                                       "verify", *common], capture_output=True, text=True, timeout=10)
            self.assertEqual(verified.returncode, 0, verified.stderr)
            schema = json.loads((ROOT / "manifests/validation-gate-proof.schema.json").read_text())
            self.assertEqual(set(value), set(schema["required"]))
            self.assertIs(schema["additionalProperties"], False)
            self.assertEqual(schema["properties"]["schema"]["const"], 3)
            self.assertEqual(schema["properties"]["hardware_certification"]["const"], "PREINSTALL_ONLY")


    def test_initial_admission_age_and_future_timestamp(self):
        now = datetime(2026, 12, 11, tzinfo=timezone.utc)
        value = proof()
        value["created_utc"] = (now - timedelta(days=8)).strftime("%Y-%m-%dT%H:%M:%SZ")
        verify(value, now=now)
        with self.assertRaises(ValueError):
            verify(value, max_age_days=7, now=now)
        # The admission window can be shortened, never extended beyond 7 days.
        for bound in (0, 8, 9, 365, True, 7.0):
            with self.assertRaisesRegex(ValueError, "maximum age"):
                verify(value, max_age_days=bound, now=now)
        value["created_utc"] = (now - timedelta(days=6)).strftime("%Y-%m-%dT%H:%M:%SZ")
        verify(value, max_age_days=7, now=now)
        with self.assertRaises(ValueError):
            verify(value, max_age_days=5, now=now)
        value["created_utc"] = (now + timedelta(seconds=1)).strftime("%Y-%m-%dT%H:%M:%SZ")
        with self.assertRaises(ValueError):
            verify(value, now=now)


class LiveContract(unittest.TestCase):
    """The Live contract is computed from real Git trees, never from mocks."""

    EXCLUDE = (ROOT / "lib/live_contract.exclude").read_text()

    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="fgc-live-contract-")
        self.addCleanup(self.temporary.cleanup)
        self.base = Path(self.temporary.name)

    @staticmethod
    def git(repo, *args):
        subprocess.run(["git", "-C", str(repo), "-c", "user.name=Fixture",
                        "-c", "user.email=fixture@example.invalid", *args],
                       check=True, capture_output=True, timeout=30)

    def repo(self, name="repo", files=None, exclude=None):
        repo = self.base / name
        content = {"lib/live_contract.exclude": self.EXCLUDE if exclude is None else exclude,
                   "lib/a.sh": "echo a\n", "config/hardware.conf": "EXPECTED_NVME_COUNT=\"2\"\n",
                   "docs/guide.txt": "guide\n", "tests/test_a.sh": "true\n",
                   ".github/workflows/tests.yml": "on: push\n", "README.md": "readme\n",
                   "CHANGELOG.md": "log\n", "CONTRIBUTING.md": "contributing\n",
                   "SECURITY.md": "security\n", "LICENSE": "license\n", "VERSION": "0.1\n",
                   "tools/README.md": "tool readme\n"}
        content.update(files or {})
        for path, text in content.items():
            (repo / path).parent.mkdir(parents=True, exist_ok=True)
            (repo / path).write_text(text)
        subprocess.run(["git", "init", "-q", str(repo)], check=True, timeout=30)
        self.commit(repo, "fixture")
        return repo

    def commit(self, repo, message):
        self.git(repo, "add", "-A")
        self.git(repo, "commit", "-q", "--allow-empty", "-m", message)

    def change(self, repo, path, text="changed\n"):
        (repo / path).parent.mkdir(parents=True, exist_ok=True)
        (repo / path).write_text(text)
        self.commit(repo, f"change {path}")
        return LIVE.live_contract(repo)

    def test_frozen_vector_fixes_the_serialisation(self):
        repo = self.base / "vector"
        for path, text in {"lib/live_contract.exclude": "docs/\n", "lib/a.sh": "echo a\n",
                           "docs/guide.txt": "guide\n"}.items():
            (repo / path).parent.mkdir(parents=True, exist_ok=True)
            (repo / path).write_text(text)
        (repo / "lib/a.sh").chmod(0o755)
        subprocess.run(["git", "init", "-q", str(repo)], check=True, timeout=30)
        self.commit(repo, "vector")
        entries = [("lib/a.sh", "100755", "blob", "a32055f47624c6a77f4dc2b13c1de24dd7b71170"),
                   ("lib/live_contract.exclude", "100644", "blob",
                    "77f12ae2e582202ae7050950e87eb04da7471fb1")]
        self.assertEqual(LIVE.contract_entries(repo), entries)
        serialised = (b"fgc-live-contract-v1\n"
                      b"100755 blob a32055f47624c6a77f4dc2b13c1de24dd7b71170\tlib/a.sh\0"
                      b"100644 blob 77f12ae2e582202ae7050950e87eb04da7471fb1\tlib/live_contract.exclude\0")
        frozen = "75f1a89dbadbd26b749f03a2ce5b4e965e96723ec8a6fadb0f719d0d70b7e8b4"
        self.assertEqual(hashlib.sha256(serialised).hexdigest(), frozen)
        self.assertEqual(LIVE.live_contract(repo), frozen)

    def test_only_reviewed_paths_are_excluded(self):
        repo = self.repo()
        initial = LIVE.live_contract(repo)
        for path in ("docs/guide.txt", "docs/new/page.txt", "tests/test_a.sh", "tests/new.py",
                     ".github/workflows/tests.yml", "README.md", "CHANGELOG.md",
                     "CONTRIBUTING.md", "SECURITY.md", "LICENSE"):
            with self.subTest(excluded=path):
                self.assertEqual(self.change(repo, path), initial)
        self.git(repo, "commit", "-q", "--allow-empty", "-m", "empty commit")
        self.assertEqual(LIVE.live_contract(repo), initial)
        for path in ("lib/a.sh", "config/hardware.conf", "VERSION", "tools/README.md",
                     "docsx/page.md", "lib/docs/page.txt", "lib/tests/x.sh", "new-top-level-file",
                     "new-directory/file", "docs.md", "README.txt", "lib/live_contract.exclude"):
            with self.subTest(included=path):
                previous = LIVE.live_contract(repo)
                text = self.EXCLUDE + "# reviewed note\n" if path.endswith(".exclude") else f"{path}\n"
                self.assertNotEqual(self.change(repo, path, text), previous)

    def test_mode_rename_and_removal_change_the_contract(self):
        repo = self.repo()
        initial = LIVE.live_contract(repo)
        (repo / "lib/a.sh").chmod(0o755)
        self.commit(repo, "mode")
        executable = LIVE.live_contract(repo)
        self.assertNotEqual(executable, initial)
        self.git(repo, "mv", "lib/a.sh", "lib/b.sh")
        self.commit(repo, "rename")
        renamed = LIVE.live_contract(repo)
        self.assertNotEqual(renamed, executable)
        self.git(repo, "rm", "-q", "lib/b.sh")
        self.commit(repo, "remove")
        self.assertNotIn(LIVE.live_contract(repo), (initial, executable, renamed))

    def test_only_head_is_read_and_git_variables_cannot_redirect_it(self):
        repo = self.repo()
        other = self.repo("other", files={"lib/a.sh": "echo other\n"})
        initial = LIVE.live_contract(repo)
        (repo / "lib/a.sh").write_text("uncommitted\n")
        (repo / "lib/untracked.sh").write_text("untracked\n")
        self.assertEqual(LIVE.live_contract(repo), initial)
        redirections = {"GIT_DIR": str(other / ".git"), "GIT_WORK_TREE": str(other),
                        "GIT_INDEX_FILE": str(other / ".git/index"),
                        "GIT_OBJECT_DIRECTORY": str(other / ".git/objects")}
        with mock.patch.dict(LIVE.os.environ, redirections):
            self.assertEqual(LIVE.live_contract(repo), initial)
        self.assertNotEqual(LIVE.live_contract(other), initial)

    def test_invalid_or_missing_exclusion_list_is_refused(self):
        for exclude in ("*.md\n", "/docs/\n", "../docs/\n", "docs/../lib/\n", "./docs/\n",
                        "docs/*\n", "docs dir/\n", "lib/\n", "lib/live_contract.exclude\n",
                        "docs/\ndocs/\n", "docs\\\n"):
            with self.subTest(exclude=exclude):
                with self.assertRaises(ValueError):
                    LIVE.live_contract(self.repo(f"invalid-{len(list(self.base.iterdir()))}", exclude=exclude))
        repo = self.repo("missing")
        self.git(repo, "rm", "-q", "lib/live_contract.exclude")
        self.commit(repo, "remove exclusions")
        with self.assertRaises(subprocess.CalledProcessError):
            LIVE.live_contract(repo)
        with self.assertRaises(subprocess.CalledProcessError):
            LIVE.live_contract(self.base / "not-a-repository")
        # Comments and blank lines are part of the reviewed file, not exclusions.
        self.assertEqual(LIVE.contract_exclusions("# note\n\n  docs/  \nREADME.md\n"),
                         ["docs/", "README.md"])

    def test_included_symbolic_links_cannot_reach_excluded_or_external_content(self):
        repo = self.repo()
        initial = LIVE.live_contract(repo)
        (repo / "docs/escape").symlink_to("../lib/a.sh")
        self.commit(repo, "excluded link to an included file")
        self.assertEqual(LIVE.live_contract(repo), initial)
        (repo / "lib/inner").symlink_to("a.sh")
        self.commit(repo, "included link to an included file")
        self.assertNotEqual(LIVE.live_contract(repo), initial)
        for name, target in (("docs-file", "../docs/guide.txt"), ("docs-dir", "../docs"),
                             ("tests-dir", "../tests/"), ("readme", "../README.md"),
                             ("absolute", "/etc/passwd"), ("outside", "../../outside"),
                             ("root", ".."), ("root-dot", "../."), ("github", "../.github/workflows")):
            with self.subTest(link=name):
                link = repo / "lib" / name
                link.symlink_to(target)
                self.commit(repo, f"link {name}")
                with self.assertRaisesRegex(ValueError, "symbolic link"):
                    LIVE.live_contract(repo)
                link.unlink()
                self.commit(repo, f"remove {name}")
                LIVE.live_contract(repo)

    def test_included_symlink_cannot_reach_a_nested_exclusion(self):
        repo = self.repo("nested", exclude=self.EXCLUDE + "tools/notes/\n",
                         files={"tools/notes/draft.sh": "echo draft\n", "tools/run.sh": "echo run\n"})
        initial = LIVE.live_contract(repo)
        self.assertEqual(self.change(repo, "tools/notes/draft.sh", "echo changed\n"), initial)
        for name, target in (("tools-dir", "../tools"), ("notes-dir", "../tools/notes")):
            with self.subTest(link=name):
                link = repo / "lib" / name
                link.symlink_to(target)
                self.commit(repo, f"link {name}")
                with self.assertRaisesRegex(ValueError, "symbolic link"):
                    LIVE.live_contract(repo)
                link.unlink()
                self.commit(repo, f"remove {name}")
        (repo / "lib/run").symlink_to("../tools/run.sh")
        self.commit(repo, "included link to an included file beside the exclusion")
        self.assertNotEqual(LIVE.live_contract(repo), initial)

    def test_cli_refuses_working_tree_content_hidden_from_git_status(self):
        repo = self.repo("hidden")
        cli = [sys.executable, str(ROOT / "lib/live_validation.py"), "contract", "--repo", str(repo)]
        clean = subprocess.run(cli, capture_output=True, text=True, timeout=30)
        self.assertEqual((clean.returncode, clean.stdout), (0, LIVE.live_contract(repo) + "\n"))
        for flag in ("--assume-unchanged", "--skip-worktree", None):
            with self.subTest(flag=flag):
                if flag:
                    self.git(repo, "update-index", flag, "lib/a.sh")
                (repo / "lib/a.sh").write_text("echo hidden\n")
                if flag:
                    status = subprocess.run(["git", "-C", str(repo), "status", "--porcelain"],
                                            capture_output=True, text=True, check=True).stdout
                    self.assertEqual(status, "", "fixture must hide the change from git status")
                result = subprocess.run(cli, capture_output=True, text=True, timeout=30)
                self.assertEqual(result.returncode, 1)
                self.assertIn("Working tree differs from HEAD for a Live contract file: lib/a.sh",
                              result.stderr)
                # The HEAD digest itself is unchanged: only the content check sees it.
                self.assertEqual(LIVE.live_contract(repo), clean.stdout.strip())
                (repo / "lib/a.sh").write_text("echo a\n")
                if flag:
                    self.git(repo, "update-index", flag.replace("--", "--no-"), "lib/a.sh")
        (repo / "lib/a.sh").unlink()
        self.assertEqual(subprocess.run(cli, capture_output=True, timeout=30).returncode, 1)
        (repo / "lib/a.sh").write_text("echo a\n")
        # Excluded files are not part of the content check.
        (repo / "docs/guide.txt").write_text("local note\n")
        self.assertEqual(subprocess.run(cli, capture_output=True, text=True, timeout=30).stdout,
                         clean.stdout)

    def test_cli_prints_the_contract_and_refuses_a_missing_repository(self):
        repo = self.repo()
        result = subprocess.run([sys.executable, str(ROOT / "lib/live_validation.py"), "contract",
                                 "--repo", str(repo)], capture_output=True, text=True, timeout=30)
        self.assertEqual((result.returncode, result.stdout), (0, LIVE.live_contract(repo) + "\n"))
        for args in ([], ["--repo", str(self.base / "absent")]):
            with self.subTest(args=args):
                result = subprocess.run([sys.executable, str(ROOT / "lib/live_validation.py"),
                                         "contract", *args], capture_output=True, text=True, timeout=30)
                self.assertEqual((result.returncode, result.stdout), (1, ""))


class StableHardwareIdentity(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="fgc-live-hardware-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.sysroot = self.root / "sys"
        board = self.sysroot / "class/dmi/id"
        board.mkdir(parents=True)
        (board / "board_vendor").write_text("Micro-Star International Co., Ltd.\n")
        (board / "board_name").write_text("MAG B850M MORTAR WIFI\n")
        (board / "bios_version").write_text("1.0\n")
        (board / "bios_date").write_text("11/01/2026\n")
        self.meminfo = self.root / "meminfo"
        self.meminfo.write_text("MemTotal:       49000000 kB\n")
        self.card = self.sysroot / "class/drm/card7"
        self.add_gpu(self.card)
        self.add_gpu(self.sysroot / "class/drm/card7-DP-1")
        self.cpuinfo = self.root / "cpuinfo"
        self.cpuinfo.write_text(
            "processor : 0\nvendor_id : AuthenticAMD\ncpu family : 25\nmodel : 97\n"
            "stepping : 2\nmodel name : AMD Ryzen 7 7700 8-Core Processor\n"
            "cpu MHz : 2000\n\nprocessor : 1\ncpu MHz : 4000\n")
        self.disks = [dict(name="nvme0n1", type="disk", tran="nvme", model="CT1000T705SSD3", serial="SYSTEM-SERIAL"),
                      dict(name="nvme1n1", type="disk", tran="nvme", model="CT1000T705SSD3", serial="DATA-SERIAL")]

    @staticmethod
    def add_gpu(card):
        (card / "device").mkdir(parents=True)
        (card / "device/vendor").write_text("0x8086\n")
        (card / "device/device").write_text("0xe20b\n")

    def identity(self, disks=None):
        with mock.patch.object(LIVE.subprocess, "check_output",
                               side_effect=AssertionError("fixture identity must not inspect host disks")):
            return LIVE.hardware_identity(self.sysroot, self.cpuinfo,
                                          self.disks if disks is None else disks, meminfo=self.meminfo)

    def test_two_serials_are_sorted_and_gpu_connector_is_not_an_extra_gpu(self):
        identity = self.identity()
        self.assertEqual([disk["serial"] for disk in identity["nvme"]], ["DATA-SERIAL", "SYSTEM-SERIAL"])
        self.assertEqual(identity["gpu"], [("0x8086", "0xe20b")])

    def test_disk_names_root_uuid_card_indices_and_frequency_do_not_change_identity(self):
        before = self.identity()
        self.card.rename(self.card.with_name("card42"))
        disks = copy.deepcopy(list(reversed(self.disks)))
        for number, disk in enumerate(disks, 8):
            disk.update(name=f"nvme{number}n1", uuid="new-installed-root-uuid",
                        mountpoints=["/" if number == 8 else "/data"])
        self.cpuinfo.write_text(self.cpuinfo.read_text().replace("cpu MHz : 2000", "cpu MHz : 5500"))
        self.assertEqual(LIVE.digest_identity(before), LIVE.digest_identity(self.identity(disks)))
        self.assertEqual(set(before), {"cpu", "board", "gpu", "nvme", "memory_class_gib"})
        self.assertTrue(all(set(disk) == {"model", "serial"} for disk in before["nvme"]))

    def test_missing_duplicate_or_extra_t705_serials_are_refused(self):
        duplicate = copy.deepcopy(self.disks)
        duplicate[1]["serial"] = duplicate[0]["serial"]
        empty = copy.deepcopy(self.disks)
        empty[0]["serial"] = ""
        for disks in ([], self.disks[:1], duplicate, empty,
                      self.disks + [dict(self.disks[0], serial="THIRD-SERIAL")]):
            with self.subTest(disks=disks):
                with self.assertRaises(ValueError):
                    self.identity(disks)

    def test_storage_observation_and_proof_use_the_same_model_and_count(self):
        wrong_model = copy.deepcopy(self.disks)
        wrong_model[0]["model"] = "CT2000T705SSD3"
        extra_disk = self.disks + [dict(self.disks[0], model="OTHER", serial="EXTRA")]
        for disks in (wrong_model, extra_disk):
            with self.subTest(disks=disks):
                self.assertEqual(LIVE.storage_observation(disks)[0], "FAIL")
                with self.assertRaises(ValueError):
                    self.identity(disks)
        self.assertEqual(LIVE.storage_observation(self.disks + [{"type": "disk", "tran": "usb"}])[0], "PASS")

    def test_changed_bios_or_memory_changes_identity(self):
        before = self.identity()
        (self.sysroot / "class/dmi/id/bios_version").write_text("2.0\n")
        self.assertNotEqual(before, self.identity())
        (self.sysroot / "class/dmi/id/bios_version").write_text("1.0\n")
        self.meminfo.write_text("MemTotal:       32000000 kB\n")
        self.assertNotEqual(before, self.identity())

    def test_changed_physical_serial_or_board_changes_the_identity(self):
        original = LIVE.digest_identity(self.identity())
        disks = copy.deepcopy(self.disks)
        disks[0]["serial"] = "REPLACEMENT-SERIAL"
        self.assertNotEqual(original, LIVE.digest_identity(self.identity(disks)))
        (self.sysroot / "class/dmi/id/board_name").write_text("OTHER-BOARD")
        self.assertNotEqual(original, LIVE.digest_identity(self.identity()))

    def test_missing_cpu_or_real_b580_is_refused(self):
        shutil.rmtree(self.card)
        with self.assertRaises(ValueError):
            self.identity()
        self.add_gpu(self.card)
        self.cpuinfo.write_text("")
        with self.assertRaises(ValueError):
            self.identity()


if __name__ == "__main__":
    unittest.main(verbosity=2)
