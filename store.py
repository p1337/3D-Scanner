"""Generate versioned OTA metadata only after the signed build."""
import json
import plistlib
import shutil
import zipfile
from pathlib import Path

ipa = Path("RaumScan.ipa")
with zipfile.ZipFile(ipa) as archive:
    app = plistlib.loads(archive.read("Payload/RaumScan.app/Info.plist"))
    assert "Payload/RaumScan.app/embedded.mobileprovision" in archive.namelist()
bundle = app["CFBundleIdentifier"]
build = str(app["CFBundleVersion"])
version = app["CFBundleShortVersionString"]
assert bundle == "de.p1337.raumscan" and build.isdigit()
root = Path("docs")
base = "https://p1337.github.io/3D-Scanner/"
filename = f"RaumScan-{build}.ipa"
shutil.copyfile(ipa, root / filename)
item = {
    "assets": [{"kind": "software-package", "url": base + filename},
               {"kind": "display-image", "url": base + "icon.png"},
               {"kind": "full-size-image", "url": base + "icon.png"}],
    "metadata": {"bundle-identifier": bundle, "bundle-version": build,
                 "kind": "software", "title": "RaumScan"}
}
(root / f"manifest-{build}.plist").write_bytes(plistlib.dumps({"items": [item]}))
(root / "release.json").write_text(json.dumps(dict(build=build, version=version)))
