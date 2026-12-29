"""Generate versioned OTA metadata only after the signed build."""
import argparse
import hashlib
import json
import plistlib
import shutil
import zipfile
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument("--asset", action="store_true", help="Point to a versioned GitHub release instead of committing an IPA")
parser.add_argument("--out",type=Path,default=Path("docs"))
parser.add_argument("--ipa",type=Path,default=Path("RaumScan.ipa"))
args = parser.parse_args()
ipa = args.ipa
with zipfile.ZipFile(ipa) as archive:
    app = plistlib.loads(archive.read("Payload/RaumScan.app/Info.plist"))
    assert "Payload/RaumScan.app/embedded.mobileprovision" in archive.namelist()
bundle = app["CFBundleIdentifier"]
build = str(app["CFBundleVersion"])
version = app["CFBundleShortVersionString"]
assert bundle == "de.p1337.raumscan" and build.isdigit()
root = args.out
(root / "demo").mkdir(parents=True,exist_ok=True)
shutil.copyfile(Path("App/Assets.xcassets/Practice.dataset/Orbit.raumscan"), root / "demo/Orbit.raumscan")
base = "https://p1337.github.io/3D-Scanner/"
filename = f"RaumScan-{build}.ipa"
if args.asset:
    url = f"https://github.com/p1337/3D-Scanner/releases/download/raumscan-{version}-b{build}/{filename}"
else:
    url = base + filename
    shutil.copyfile(ipa, root / filename)
digest = hashlib.sha256(ipa.read_bytes()).hexdigest()
item = {
    "assets": [{"kind": "software-package", "url": url},
               {"kind": "display-image", "url": base + "icon.png"},
               {"kind": "full-size-image", "url": base + "icon.png"}],
    "metadata": {"bundle-identifier": bundle, "bundle-version": build,
                 "kind": "software", "title": "RaumScan"}
}
(root / f"manifest-{build}.plist").write_bytes(plistlib.dumps({"items": [item]}))
(root / "release.json").write_text(json.dumps(dict(build=build, version=version, sha256=digest, bytes=ipa.stat().st_size)))
