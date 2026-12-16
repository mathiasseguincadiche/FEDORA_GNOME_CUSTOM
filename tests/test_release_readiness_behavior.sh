#!/usr/bin/env bash
# Exercise actual downloaded ZIP validation, API success with invalid payload,
# incorrect UUID/major, missing schemas and pending-profile rejection.
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
python3 - "$ROOT" <<'PY'
import importlib.util, io, json, pathlib, sys, zipfile
root = pathlib.Path(sys.argv[1])
spec = importlib.util.spec_from_file_location("readiness", root / "scripts/development/release-readiness.py")
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
def archive(uuid="ding@rastersoft.com", shell="51", schemas=True):
    result=io.BytesIO()
    with zipfile.ZipFile(result,"w") as z:
        z.writestr("metadata.json",json.dumps({"uuid":uuid,"shell-version":[shell]}))
        if schemas: z.writestr("schemas/test.gschema.xml","<schemalist/>")
    return result.getvalue()
def transport(data):
    return lambda url: json.dumps({"version":97,"version_tag":80001}).encode() if "extension-info" in url else data
candidate=m.ego_candidate("ding@rastersoft.com",51,transport(archive()))
assert candidate["SHELL_VERSION"]=="51" and len(candidate["SHA256"])==64
for data in (b"not a zip",archive(shell="50"),archive(uuid="wrong"),archive(schemas=False)):
    try: m.ego_candidate("ding@rastersoft.com",51,transport(data))
    except (ValueError,zipfile.BadZipFile): pass
    else: raise AssertionError("API availability falsely called compatible")
# Replacement-candidate probe: reports facts from the real archive, rejects wrong major / no build.
def probe_archive(shell="51"):
    result=io.BytesIO()
    with zipfile.ZipFile(result,"w") as z:
        z.writestr("metadata.json",json.dumps({"uuid":"Vitals@CoreCoding.com","shell-version":[shell]}))
        z.writestr("schemas/x.gschema.xml",'<schemalist><enum id="org.example.e"><value nick="left" value="0"/></enum><schema id="org.example.v"><key name="a" type="b"><default>true</default></key><key name="p" enum="org.example.e"><default>\'left\'</default></key></schema></schemalist>')
    return result.getvalue()
def probe_transport(info, data):
    return lambda url: json.dumps(info).encode() if "extension-info" in url else data
good=m.probe_candidate(1460,51,probe_transport({"uuid":"Vitals@CoreCoding.com","version":85,"version_tag":90001,"name":"Vitals"},probe_archive()))
assert good["schemas"]=={"org.example.v":{"a":"b default=true","p":"enum:org.example.e default='left'"}} and good["enums"]=={"org.example.e":["left=0"]} and len(good["sha256"])==64 and good["review_id"]=="90001"
for info,data in (({"uuid":"Vitals@CoreCoding.com","version":85},probe_archive()),
                  ({"uuid":"Vitals@CoreCoding.com","version_tag":90001},probe_archive("50"))):
    try: m.probe_candidate(1460,51,probe_transport(info,data))
    except ValueError: pass
    else: raise AssertionError("probe accepted a candidate without a GNOME 51 build")
# Pinned-archive check: exact URL content, digest, UUID and GNOME major must still hold.
pa=probe_archive()
import hashlib
pins={"RESOURCE_MONITOR_UUID":"Vitals@CoreCoding.com","RESOURCE_MONITOR_SOURCE_URL":"https://extensions.gnome.org/review/download/1.shell-extension.zip","RESOURCE_MONITOR_SHA256":hashlib.sha256(pa).hexdigest()}
assert "verified" in m.pinned_check("RESOURCE_MONITOR",pins,51,lambda url: pa)
pins["RESOURCE_MONITOR_SCHEMA"]="org.example.other"
try: m.pinned_check("RESOURCE_MONITOR",pins,51,lambda url: pa)
except ValueError as error: assert "installer expects" in str(error)
else: raise AssertionError("archive without the installer schema file accepted")
pins["RESOURCE_MONITOR_SCHEMA"]="x"
assert "verified" in m.pinned_check("RESOURCE_MONITOR",pins,51,lambda url: pa)
pins["RESOURCE_MONITOR_SHA256"]="0"*64
try: m.pinned_check("RESOURCE_MONITOR",pins,51,lambda url: pa)
except ValueError as error: assert "digest changed" in str(error)
else: raise AssertionError("tampered pinned archive accepted")
# Release-day check: a pin equal to the newest build is UP-TO-DATE, a different newest build is NEWER.
lpins={"RESOURCE_MONITOR_UUID":"Vitals@CoreCoding.com","RESOURCE_MONITOR_VERSION":"85","RESOURCE_MONITOR_SHA256":hashlib.sha256(pa).hexdigest()}
def ltransport(version, data):
    return lambda url: json.dumps({"version":version,"version_tag":90001}).encode() if "extension-info" in url else data
status,detail,_=m.latest_status("RESOURCE_MONITOR",lpins,51,ltransport(85,pa))
assert status=="UP-TO-DATE", (status,detail)
status,detail,found=m.latest_status("RESOURCE_MONITOR",dict(lpins,RESOURCE_MONITOR_SHA256="0"*64),51,ltransport(86,pa))
assert status=="NEWER" and "v85 -> available v86" in detail and found["VERSION"]=="86", (status,detail)
status,detail,found=m.latest_status("RESOURCE_MONITOR",lpins,51,lambda url: (_ for _ in ()).throw(OSError("HTTP Error 503")))
assert status=="UNKNOWN" and found=={} and "503" in detail, (status,detail)
# A pending profile is refused on a disposable copy; the repository profile itself
# must validate once promoted, and be refused as pending otherwise.
import shutil, tempfile
with tempfile.TemporaryDirectory() as work:
    copy = pathlib.Path(work) / "repo"
    shutil.copytree(root, copy, ignore=shutil.ignore_patterns(".git"))
    (copy / "profiles/fedora45/profile.json").write_text(
        json.dumps({"schema":1,"release":45,"gnome_major":51,"status":"pending"}) + "\n")
    try: m.profile.validate(copy,45)
    except ValueError as error: assert "pending" in str(error)
    else: raise AssertionError("unqualified future profile accepted")
if json.loads((root / "profiles/fedora45/profile.json").read_text())["status"] == "ready":
    m.profile.validate(root,45)
else:
    try: m.profile.validate(root,45)
    except ValueError as error: assert "pending" in str(error)
    else: raise AssertionError("unqualified future profile accepted")
uuid="tiling-assistant@leleat-on-github"
tiling_url="https://github.com/ubuntu/Tiling-Assistant/releases/download/v55/tiling-assistant%40leleat-on-github.shell-extension.zip"
release={"tag_name":"v55","prerelease":False,"draft":False,"assets":[{"name":uuid+".shell-extension.zip","browser_download_url":tiling_url}]}
def tiling_transport(url):
    return json.dumps(release).encode() if "api.github.com" in url else archive(uuid=uuid)
assert m.tiling_candidate(uuid,51,tiling_transport)["SOURCE_URL"]==tiling_url
release["assets"][0]["browser_download_url"]="https://github.com/untrusted/Tiling-Assistant/releases/download/v55/extension.zip"
try: m.tiling_candidate(uuid,51,tiling_transport)
except ValueError: pass
else: raise AssertionError("untrusted Tiling publisher accepted")
source=(root / "scripts/development/release-readiness.py").read_text()
assert 'skipped work is BLOCKED' in source
# The report block must exist exactly once: a duplicated copy prints every line twice and repeats the network probes.
for needle in ('blocked = any(x["status"]', 'print("OVERALL="', 'for label, pk in PROBES:', 'for prefix in found_prefixes:'):
    assert source.count(needle) == 1, "duplicated report block: " + needle
assert '"status": "BLOCKED" if blocked else "READY"' in source
assert "candidate-gnome-extensions.lock" in source
# DING review is pinned, read-only, and cannot claim runtime qualification.
def ding_archive(keys=True, duplicate=False):
    result=io.BytesIO()
    with zipfile.ZipFile(result,"w") as z:
        z.writestr("metadata.json",json.dumps({"uuid":"ding@rastersoft.com","shell-version":["51"]}))
        names=("show-trash","show-home","show-volumes","show-network-volumes") if keys else ("show-trash",)
        xml='<schemalist><schema id="org.gnome.shell.extensions.ding">'+''.join(
            '<key name="'+name+'" type="b"><default>false</default></key>' for name in names)+'</schema></schemalist>'
        z.writestr("schemas/org.gnome.shell.extensions.ding.gschema.xml",xml)
        z.writestr("dingManager.js","disable() { this.isEnabled = false; }")
        if duplicate: z.writestr("other/dingManager.js","different")
    return result.getvalue()
def ding_record(data):
    return ("original","ding@rastersoft.com","105","78123",hashlib.sha256(data).hexdigest(),"org.gnome.shell.extensions.ding")
good=ding_archive()
review=m.inspect_ding_review(ding_record(good),lambda url: good)
assert review["verdict"]=="STATIC_REVIEW_ONLY" and review["runtime"]=="NOT_TESTED" and review["production"]=="UNCHANGED"
assert len(review["desktop_boolean_keys"])==4 and review["manager_sha256"]==hashlib.sha256(b"disable() { this.isEnabled = false; }").hexdigest()
assert review["lifecycle_lines"]==[{"line":1,"source":"disable() { this.isEnabled = false; }"}]
for record,data in ((ding_record(good),b"tampered"),(ding_record(ding_archive(False)),ding_archive(False)),
                    (ding_record(ding_archive(duplicate=True)),ding_archive(duplicate=True))):
    try: m.inspect_ding_review(record,lambda url: data)
    except ValueError: pass
    else: raise AssertionError("invalid DING review input accepted")
blocked=m.ding_review_report(lambda url: b"tampered")
assert all(x["verdict"]=="BLOCKED" for x in blocked["candidates"]) and blocked["production"]=="UNCHANGED"
# Lot 4B provenance (development time): EGO review id, approved status and GNOME 51
# listing of the exact version; exact Tiling Assistant release asset; metadata version.
vpins={"RESOURCE_MONITOR_UUID":"Vitals@CoreCoding.com","RESOURCE_MONITOR_VERSION":"86","RESOURCE_MONITOR_REVIEW_ID":"76696",
       "RESOURCE_MONITOR_SOURCE_URL":"https://extensions.gnome.org/review/download/76696.shell-extension.zip"}
def api(status=3, majors=(50,51), version=86, extension="Vitals@CoreCoding.com"):
    seen=[]
    def t(url):
        seen.append(url)
        return json.dumps({"extension":extension,"version":version,"status":status,
                           "shell_versions":[{"major":x,"minor":-1,"point":-1} for x in majors]}).encode()
    t.seen=seen
    return t
t=api(); assert "approved v86" in m.provenance_check("RESOURCE_MONITOR",vpins,51,t)
assert t.seen==["https://extensions.gnome.org/api/v1/extensions/Vitals@CoreCoding.com/versions/86/"], t.seen
for bad,expected in ((api(status=1),"not approved"),(api(majors=(50,)),"GNOME 51"),(api(version=85),"does not describe"),
                     (api(extension="other@x"),"does not describe")):
    try: m.provenance_check("RESOURCE_MONITOR",vpins,51,bad)
    except ValueError as error: assert expected in str(error), error
    else: raise AssertionError("provenance accepted: "+expected)
wrong=dict(vpins); wrong["RESOURCE_MONITOR_REVIEW_ID"]="1"
try: m.provenance_check("RESOURCE_MONITOR",wrong,51,api())
except ValueError as error: assert "REVIEW_ID" in str(error)
else: raise AssertionError("review id mismatch accepted")
tpins={"TILING_ASSISTANT_UUID":"tiling-assistant@leleat-on-github","TILING_ASSISTANT_VERSION":"56",
       "TILING_ASSISTANT_SOURCE_URL":"https://github.com/ubuntu/Tiling-Assistant/releases/download/v56/tiling-assistant%40leleat-on-github.shell-extension.zip"}
def no_network(url): raise AssertionError("GitHub provenance must stay offline")
assert "tag v56" in m.provenance_check("TILING_ASSISTANT",tpins,51,no_network)
for url in ("https://github.com/ubuntu/Tiling-Assistant/releases/download/v55/tiling-assistant%40leleat-on-github.shell-extension.zip",
            "https://github.com/leleat/Tiling-Assistant/releases/download/v56/tiling-assistant%40leleat-on-github.shell-extension.zip",
            "https://example.org/v56.zip"):
    try: m.provenance_check("TILING_ASSISTANT",dict(tpins,TILING_ASSISTANT_SOURCE_URL=url),51,no_network)
    except ValueError: pass
    else: raise AssertionError("unexpected release asset accepted: "+url)
vz=io.BytesIO()
with zipfile.ZipFile(vz,"w") as z:
    z.writestr("metadata.json",json.dumps({"uuid":"Vitals@CoreCoding.com","shell-version":["51"],"version":85}))
    z.writestr("schemas/x.gschema.xml","<schemalist/>")
vz=vz.getvalue()
mpins=dict(vpins,RESOURCE_MONITOR_SHA256=hashlib.sha256(vz).hexdigest())
try: m.pinned_check("RESOURCE_MONITOR",mpins,51,lambda url: vz)
except ValueError as error: assert "metadata version" in str(error)
else: raise AssertionError("archive of another version accepted")
print("release readiness behavior: PASS")
PY
