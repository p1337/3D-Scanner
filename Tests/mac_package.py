"""Exercise the actual Mac download without a key or interactive macOS access."""
import argparse
import datetime
from pathlib import Path, PurePosixPath
import plistlib
import runpy
import stat
import subprocess
import sys
import tempfile
import zipfile


def rejects(function, *args):
    try:
        function(*args)
        raise AssertionError("Unexpected acceptance")
    except ValueError:
        pass


def check(archive, reference=None, compile_project=False):
    with tempfile.TemporaryDirectory(prefix="Projekt mit Leerzeichen ") as tmp:
        with zipfile.ZipFile(archive) as z:
            names = z.namelist()
            assert z.testzip() is None and len(names) == len(set(names))
            top = {PurePosixPath(f).parts[0] for f in names}
            assert len(top) == 1
            # On macOS TMPDIR often starts at /var, an alias of /private/var.
            # Match the canonical __file__ location used by the real command.
            base = (Path(tmp) / top.pop()).resolve()
            for item in z.infolist():
                path = PurePosixPath(item.filename)
                mode = item.external_attr >> 16
                assert not path.is_absolute() and ".." not in path.parts and stat.S_ISREG(mode)
                assert path.suffix not in (".mobileprovision", ".p12", ".pem", ".key", ".cer", ".ipa")
                assert not (mode & 0o111) or item.filename.endswith(".command")
                assert b"-----BEGIN PRIVATE KEY-----" not in z.read(item)
                if item.filename.endswith(".command"):
                    assert mode & 0o111
            z.extractall(tmp)
        script = base / "RaumScan-IPA.command"
        script.chmod(0o755)
        source = runpy.run_path(str(script))
        data = source["validate_sources"](base)
        assert base.name == "RaumScan-Mac-" + data["version"]
        assert {str(f.relative_to(base)) for f in base.rglob("*") if f.is_file()} == set(data["files"]) | {"Build.json"}
        subprocess.run([sys.executable, str(script), "--check"], cwd=tmp, check=True)
        selector = source["SIGNER"].encode()
        assert source["has_identity"](b'  1) ' + selector + b' "Apple Distribution"\n')
        assert not source["has_identity"](b'  1) ' + b'0' * 40 + b' "' + selector + b'"\n')
        if reference:
            raw = source["extract_profile"](reference)
            xml = subprocess.run(["openssl", "cms", "-verify", "-binary", "-inform", "DER", "-noverify"],
                                 input=raw, capture_output=True, check=True).stdout
            profile = plistlib.loads(xml)
            verify = source["validate_profile"]
            verify(profile)
            for mod in ({"TeamIdentifier": ["Else"]}, {"ExpirationDate": datetime.datetime(2001, 1, 1)},
                        {"DeveloperCertificates": [b"testing"]}, {"ProvisionsAllDevices": True},
                        {"ProvisionedDevices": []},
                        {"Entitlements": dict(profile["Entitlements"], **{"get-task-allow": True})}):
                rejects(verify, dict(profile, **mod))
            with zipfile.ZipFile(reference) as ipa:
                output = Path(tmp) / "Test.app"
                output.mkdir()
                (output / "RaumScan").write_bytes(ipa.read("Payload/RaumScan.app/RaumScan"))
                (output / "RaumScan").chmod(0o755)
                info = plistlib.loads(ipa.read("Payload/RaumScan.app/Info.plist"))
                info.update(CFBundleVersion=data["build"], CFBundleShortVersionString=data["version"])
                (output / "Info.plist").write_bytes(plistlib.dumps(info))
                source["validate_binary"](output, data)
                (output / "Extra.framework").mkdir()
                rejects(source["validate_binary"], output, data)
                rejects(source["extract_profile"], output / "RaumScan")
        if compile_project:
            assert sys.platform == "darwin"
            subprocess.run([str(script), "--unsigned"], cwd=tmp, check=True)
        (base / "App/Printer.cpp").write_text("mismatch")
        rejects(source["validate_sources"], base)
        print("Quellen, Archiv und Ablehnung von Änderungen geprüft.")


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("archive", type=Path)
    p.add_argument("--reference", type=Path)
    p.add_argument("--compile", action="store_true")
    args = p.parse_args()
    check(args.archive, args.reference, args.compile)
