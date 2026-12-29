"""Check the project a user opens directly in Xcode without running XcodeGen."""
from collections import Counter
from pathlib import Path
import re
import sys
import xml.etree.ElementTree as ET


def check(root):
    project = root / "RaumScan.xcodeproj"
    pbx = (project / "project.pbxproj").read_text()
    spec = (root / "project.yml").read_text()
    scheme = ET.parse(project / "xcshareddata/xcschemes/RaumScan.xcscheme")
    workspace = ET.parse(project / "project.xcworkspace/contents.xcworkspacedata")
    assert workspace.find("FileRef").get("location") == "self:"
    refs = scheme.findall(".//BuildableReference")
    assert refs and not scheme.findall(".//ExecutionAction")
    for ref in refs:
        assert ref.get("BuildableName") == "RaumScan.app"
        assert ref.get("ReferencedContainer") == "container:RaumScan.xcodeproj"
        assert ref.get("BlueprintIdentifier") + " /* RaumScan */" in pbx
    assert "PBXShellScriptBuildPhase" not in pbx and "XCRemoteSwiftPackageReference" not in pbx
    for name in ("CURRENT_PROJECT_VERSION", "MARKETING_VERSION", "PRODUCT_BUNDLE_IDENTIFIER",
                 "DEVELOPMENT_TEAM", "CODE_SIGN_STYLE", "SWIFT_OBJC_BRIDGING_HEADER", "INFOPLIST_FILE"):
        expected = re.search(r'^\s*' + name + r':\s*"?([^"\s]+)', spec, re.M).group(1)
        actual = re.findall(r'^\s*' + name + r'\s*=\s*([^;]+);', pbx, re.M)
        assert actual == [expected, expected], (name, actual, expected)
    flags = (".c", ".m", ".mm", ".swift", ".metal", ".cpp")
    app = root / "App"
    files = [p for p in app.rglob("*") if p.is_file() and p.suffix in flags]
    phase = pbx.split("/* Begin PBXSourcesBuildPhase section */")[1].split("/* End PBXSourcesBuildPhase")[0]
    required = Counter(p.name for p in files)
    linked = Counter(re.findall(r"/\* (.+?) in Sources \*/", phase))
    assert linked == required, f"Missing {required - linked}, unexpected {linked - required}"
    if "compilerFlags: [-O2]" in spec:
        # A development install through Run must optimise the printing
        # kernel without disabling interactive Swift debugging.
        printer = next(line for line in pbx.splitlines()
                       if "Printer.cpp in Sources" in line and "PBXBuildFile" in line)
        assert re.search(r'COMPILER_FLAGS = "?-O2"?;', printer)
        assert 'SWIFT_OPTIMIZATION_LEVEL = "-Onone";' in pbx
    assert pbx.count("Assets.xcassets in Resources") == 2 and (app / "Assets.xcassets").is_dir()
    assert pbx.count("libz.tbd in Frameworks") == 2
    assert (app / "DocumentTypes.plist").is_file() and (app / "Bridge.h").is_file()
    print(f"Xcode · {len(files)} sources · shared scheme, app resources and both configurations verified")


if __name__ == "__main__":
    check(Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).resolve().parents[1])
