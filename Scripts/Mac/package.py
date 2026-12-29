#!/usr/bin/env python3
"""Package the independently verified Xcode project. Never copy a key or device profile."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import stat
import subprocess
import zipfile

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
PROJECT = "RaumScan.xcodeproj/"
PBX = PROJECT + "project.pbxproj"
PROJECT_FILES = (PBX, PROJECT + "project.xcworkspace/contents.xcworkspacedata",
                 PROJECT + "xcshareddata/xcschemes/RaumScan.xcscheme")


def git(*args):
    return subprocess.check_output(["git", *args], cwd=REPO)


def sources(commit):
    tree = git("ls-tree", "-r", "--name-only", "-z", commit, "--", "App")
    names = tree.decode("utf-8").strip("\0").split("\0")
    if len(names) < 10 or any(not name.startswith("App/") or
          name.endswith((".key", ".p12", ".pem", ".mobileprovision", ".cer", ".p8", ".ipa", ".keychain-db"))
          for name in names):
        raise ValueError("Unexpected source list")
    return {name: git("show", commit + ":" + name) for name in names}


def package(artifact, sha, build, target):
    if not re.fullmatch(r"[a-f0-9]{40}", sha) or not re.fullmatch(r"[1-9]\d{0,3}", build):
        raise ValueError("Expected source commit and build number")
    src = sources(sha)
    spec = git("show", sha + ":project.yml")
    version = re.search(rb'MARKETING_VERSION:\s*"(\d+\.\d+\.\d+)"', spec).group(1).decode("ascii")
    default_build = re.search(rb'CURRENT_PROJECT_VERSION:\s*(\d+)', spec).group(1).decode("ascii")
    prepared = b"DEVELOPMENT_TEAM: 89B3TGN3YC" in spec
    if artifact.is_dir():
        files = {f: (artifact / f).read_bytes() for f in [*src, *PROJECT_FILES]}
    else:
        with zipfile.ZipFile(artifact) as z:
            if len(z.namelist()) != len(set(z.namelist())):
                raise ValueError("Duplicate artifact entries")
            files = {f: z.read(f) for f in [*src, *PROJECT_FILES]}
    if any(files[f] != b for f, b in src.items()):
        raise ValueError("App files differ from source commit")
    pbx = files[PBX].decode("utf-8")
    if ("PBXShellScriptBuildPhase" in pbx or "XCRemoteSwiftPackageReference" in pbx or
            "ExecutionAction" in files[PROJECT_FILES[2]].decode("utf-8")):
        raise ValueError("Unexpected Xcode project action")
    expected = {"MARKETING_VERSION": version, "PRODUCT_BUNDLE_IDENTIFIER": "de.p1337.raumscan",
                "CURRENT_PROJECT_VERSION": default_build, "DEVELOPMENT_TEAM": "89B3TGN3YC",
                "CODE_SIGN_STYLE": "Automatic"}
    for key, value in expected.items():
        matches = re.findall(r"^\s*" + key + r"\s*=\s*([^;]+);", pbx, re.M)
        needed = 0 if not prepared and key in ("DEVELOPMENT_TEAM", "CODE_SIGN_STYLE") else 2
        if matches != [value] * needed:
            raise ValueError("Unexpected Xcode setting: " + key)
    # Older source archives predate the ready-to-open Xcode checkout.
    override = "CURRENT_PROJECT_VERSION = " + build + ";"
    if not prepared:
        override += "\n\t\t\t\tDEVELOPMENT_TEAM = 89B3TGN3YC;\n\t\t\t\tCODE_SIGN_STYLE = Automatic;"
    pbx = pbx.replace("CURRENT_PROJECT_VERSION = " + default_build + ";", override)
    files[PBX] = pbx.encode("utf-8")
    files["RaumScan-IPA.command"] = (HERE / "RaumScan-IPA.command").read_bytes()
    files["Lies-mich.txt"] = (HERE / "Lies-mich.txt").read_bytes()
    meta = {"commit": sha, "build": build, "version": version,
            "files": {name: hashlib.sha256(data).hexdigest() for name, data in files.items()}}
    files["Build.json"] = (json.dumps(meta, indent=2, sort_keys=True) + "\n").encode()
    name = "RaumScan-Mac-" + version
    with zipfile.ZipFile(target, "w") as archive:
        for path, data in sorted(files.items()):
            item = zipfile.ZipInfo(name + "/" + path, (2026, 1, 1, 0, 0, 0))
            item.create_system = 3
            mode = 0o755 if path.endswith(".command") else 0o644
            item.external_attr = (stat.S_IFREG | mode) << 16
            archive.writestr(item, data, compress_type=zipfile.ZIP_DEFLATED)
    print(name, "·", len(src), "App-Dateien ·", hashlib.sha256(target.read_bytes()).hexdigest())


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("artifact", type=Path, help="Xcode artifact zip or local generated checkout")
    parser.add_argument("commit")
    parser.add_argument("build")
    parser.add_argument("target", type=Path)
    opt = parser.parse_args()
    package(opt.artifact, opt.commit, opt.build, opt.target)
