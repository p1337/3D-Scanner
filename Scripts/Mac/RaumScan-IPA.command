#!/usr/bin/python3
"""Build a RaumScan test IPA with the owner's local macOS signing identity."""
import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parent
PROJECT = ROOT / "RaumScan.xcodeproj"
TEAM = "89B3TGN3YC"
BUNDLE = "de.p1337.raumscan"
APP_ID = TEAM + "." + BUNDLE
# Apple's codesign accepts the SHA-1 fingerprint as an unambiguous keychain selector.
SIGNER = "B0E9EEB858A91B80FB95DE8B7A9EB18FF8F33723"
LEAF = "0b550bf8ae0cd9436052d71b9596bfe6390126b2485fc0efcda6d4dd00b706e0"
SOURCE = "https://p1337.github.io/3D-Scanner/RaumScan-29.ipa"
SOURCE_SHA = "4e73e90031f3a702ba9d7c0f9bec0fc1fd859beb2d9f34b7081fbcb4812d8a71"
PAYLOAD = "Payload/RaumScan.app/"
NATIVE = {
    "application-identifier": APP_ID,
    "com.apple.developer.team-identifier": TEAM,
    "get-task-allow": False,
    "keychain-access-groups": [APP_ID],
}


def require(ok, message):
    if not ok:
        raise ValueError(message)


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def validate_sources(root):
    meta = json.loads((root / "Build.json").read_text(encoding="utf-8"))
    require(re.fullmatch(r"[a-f0-9]{40}", meta["commit"]) and
            re.fullmatch(r"\d+\.\d+\.\d+", meta["version"]) and
            re.fullmatch(r"[1-9]\d{0,3}", meta["build"]), "Versionsangaben sind ungültig.")
    files = meta["files"]
    require("App/Cloud.swift" in files and "RaumScan.xcodeproj/project.pbxproj" in files
            and "App/Printer.cpp" in files, "Unvollständiges Projekt.")
    for name, checksum in files.items():
        path = root / name
        require(not Path(name).is_absolute() and ".." not in Path(name).parts and
                root in path.resolve().parents and path.is_file() and not path.is_symlink() and
                digest(path) == checksum,
                "Geänderte Projektdatei. Bitte das Paket neu entpacken oder direkt mit Xcode arbeiten.")
    return meta


def has_identity(raw):
    return SIGNER.encode() in re.findall(rb"(?im)^\s*\d+\)\s+([0-9A-F]{40})\s+", raw.upper())


def validate_profile(profile):
    ent = profile.get("Entitlements", {})
    now = datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
    require(ent.get("application-identifier") == APP_ID and
            ent.get("com.apple.developer.team-identifier") == TEAM and
            ent.get("get-task-allow") is False and
            profile.get("TeamIdentifier") == [TEAM] and
            profile.get("ProvisionedDevices") and not profile.get("ProvisionsAllDevices") and
            profile["ExpirationDate"] > now,
            "Das Geräteprofil fehlt, ist abgelaufen oder passt nicht zu RaumScan.")
    require(any(hashlib.sha256(cert).hexdigest() == LEAF and
                hashlib.sha1(cert).hexdigest().upper() == SIGNER
                for cert in profile.get("DeveloperCertificates", [])),
            "Das Profil gehört zu einer anderen Signatur.")


def validate_binary(app, meta):
    info = plistlib.loads((app / "Info.plist").read_bytes())
    require(info.get("CFBundleIdentifier") == BUNDLE and
            info.get("CFBundleExecutable") == "RaumScan" and
            info.get("CFBundlePackageType") == "APPL" and
            info.get("CFBundleSupportedPlatforms") == ["iPhoneOS"] and
            info.get("CFBundleVersion") == meta["build"] and
            info.get("CFBundleShortVersionString") == meta["version"] and
            1 in info.get("UIDeviceFamily", []) and os.access(app / "RaumScan", os.X_OK) and
            all(info.get(k) for k in ("NSCameraUsageDescription", "NSMotionUsageDescription",
                                      "NSLocationWhenInUseUsageDescription")),
            "Die erzeugte iPhone-App stimmt nicht mit dem Projekt überein.")
    require(not (app / "embedded.mobileprovision").exists() and
            not any(f.is_symlink() or f.suffix.lower() in
                    {".appex", ".app", ".framework", ".dylib", ".xpc", ".p12", ".pem", ".key"}
                    for f in app.rglob("*")), "Unerwartete eingebettete Dateien.")


def extract_profile(ipa):
    require(digest(ipa) == SOURCE_SHA, "Die Prüfsumme der Referenz-App stimmt nicht.")
    with zipfile.ZipFile(ipa) as archive:
        return archive.read(PAYLOAD + "embedded.mobileprovision")


def execute(*args, capture=False):
    return subprocess.run([str(s) for s in args], cwd=ROOT, check=True,
                          stdout=subprocess.PIPE if capture else None).stdout


def load_profile(work):
    print("Lade das Geräteprofil aus der bereits veröffentlichten Version 29.", flush=True)
    ipa = work / "reference.ipa"
    execute("/usr/bin/curl", "--proto", "=https", "--proto-redir", "=https",
            "--tlsv1.2", "--fail", "--location", "--silent", "--show-error",
            "--max-time", "75", "--retry", "1", "--output", ipa, SOURCE)
    path = work / "device.mobileprovision"
    path.write_bytes(extract_profile(ipa))
    profile = plistlib.loads(execute("/usr/bin/security", "cms", "-D", "-i", path, capture=True))
    validate_profile(profile)
    return path


def build(work, meta):
    print("Baue die iPhone-App mit Xcode. Das kann einige Minuten dauern.", flush=True)
    derived = work / "build"
    execute("/usr/bin/xcodebuild", "-quiet", "-project", PROJECT, "-scheme", "RaumScan",
            "-configuration", "Release", "-destination", "generic/platform=iOS",
            "-derivedDataPath", derived, "CODE_SIGNING_ALLOWED=NO",
            "CURRENT_PROJECT_VERSION=" + meta["build"], "build")
    app = derived / "Build/Products/Release-iphoneos/RaumScan.app"
    validate_binary(app, meta)
    return app


def sign_and_export(work, meta, app, profile):
    target = work / "Payload/RaumScan.app"
    target.parent.mkdir()
    execute("/usr/bin/ditto", "--norsrc", app, target)
    shutil.copyfile(profile, target / "embedded.mobileprovision")
    rights = work / "entitlements.plist"
    rights.write_bytes(plistlib.dumps(NATIVE))
    print("Signiere lokal. macOS kann den Zugriff auf den Schlüsselbund abfragen.", flush=True)
    execute("/usr/bin/codesign", "--force", "--sign", SIGNER, "--timestamp=none",
            "--generate-entitlement-der", "--entitlements", rights, target)
    execute("/usr/bin/codesign", "--verify", "--deep", "--strict", target)
    output = work / ("RaumScan-" + meta["version"] + "-" + meta["build"] + ".ipa")
    execute("/usr/bin/ditto", "-c", "-k", "--norsrc", "--keepParent", target.parent, output)
    with zipfile.ZipFile(output) as archive:
        require(not archive.testzip() and
                archive.read(PAYLOAD + "embedded.mobileprovision") == profile.read_bytes() and
                archive.getinfo(PAYLOAD + "RaumScan").external_attr >> 16 & 0o111 and
                archive.read(PAYLOAD + "_CodeSignature/CodeResources") and
                all(i.filename == "Payload/" or i.filename.startswith(PAYLOAD)
                    for i in archive.infolist()), "Die IPA-Prüfung ist fehlgeschlagen.")
    folder = Path(tempfile.mkdtemp(prefix="RaumScan-", dir=Path.home() / "Downloads"))
    result = folder / output.name
    shutil.move(str(output), str(result))
    print("Fertig. Installiere die IPA über Xcode → Window → Devices and Simulators → Apps (+).")
    print("Die IPA enthält die registrierten Geräte-IDs. Bitte privat aufbewahren.")
    print(result)
    subprocess.run(["/usr/bin/open", "-R", str(result)], check=False)


def main():
    parser = argparse.ArgumentParser(description="RaumScan lokal für das iPhone bauen")
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--check", action="store_true", help="Nur die Quelldateien prüfen")
    group.add_argument("--unsigned", action="store_true", help="Xcode-Build ohne Signatur testen")
    args = parser.parse_args()
    os.umask(0o077)
    meta = validate_sources(ROOT)
    print("RaumScan " + meta["version"] + " · Build " + meta["build"] + " · Dateien geprüft.", flush=True)
    if args.check:
        return
    require(sys.platform == "darwin", "Bitte das Projekt auf dem Mac mit Xcode öffnen.")
    if not os.environ.get("DEVELOPER_DIR") and Path("/Applications/Xcode.app/Contents/Developer").is_dir():
        os.environ["DEVELOPER_DIR"] = "/Applications/Xcode.app/Contents/Developer"
    execute("/usr/bin/xcodebuild", "-version")
    with tempfile.TemporaryDirectory(prefix="RaumScan-") as tmp:
        work = Path(tmp)
        if not args.unsigned:
            identities = execute("/usr/bin/security", "find-identity", "-v", "-p", "codesigning", capture=True)
            require(has_identity(identities),
                    "Der passende private Verteilungsschlüssel fehlt im Schlüsselbund.\n"
                    "Für den direkten Test RaumScan.xcodeproj öffnen, das iPhone verbinden,\n"
                    "in Xcode das passende Team wählen und ▶ drücken. Kein Zertifikat widerrufen.")
            profile = load_profile(work)
        metal = subprocess.run(["/usr/bin/xcrun", "--sdk", "iphoneos", "metal", "--version"],
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        require(metal.returncode == 0,
                "In Xcode → Settings → Components die Metal Toolchain installieren und erneut starten.")
        app = build(work, meta)
        if args.unsigned:
            print("iPhone-Build geprüft. Es wurde keine IPA signiert.")
        else:
            sign_and_export(work, meta, app, profile)


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        sys.exit("Abbruch bei " + Path(error.cmd[0]).name + ". Bitte die Meldung darüber prüfen.")
    except (ValueError, KeyError, TypeError, OSError, zipfile.BadZipFile, plistlib.InvalidFileException) as error:
        sys.exit("Abbruch. " + str(error))
