"""Prepare the ephemeral keychain on a GitHub-hosted runner. Never print input data."""
import base64
import datetime
import os
from pathlib import Path
import plistlib
import re
import secrets
import subprocess
import sys
import textwrap

APP_ID = "89B3TGN3YC.de.p1337.raumscan"

def openssl(*args, data=b"", password=None):
    env = {"PATH": os.environ["PATH"]}
    if password is not None:
        env["INPUT_PASSWORD"] = password
    result = subprocess.run(["openssl",*args],input=data,capture_output=True,env=env)
    if result.returncode:
        raise ValueError("OpenSSL konnte Signierdaten nicht lesen. Dateiformat und Passwort prüfen.")
    return result.stdout

def decode(name):
    value = os.environ.get(name,"")
    if not value:
        raise ValueError(name+" fehlt.")
    try:
        return base64.b64decode("".join(value.split()),validate=True)
    except ValueError:
        raise ValueError(name+" ist kein gültiges Base64.") from None

def validate(data):
    xml = openssl("cms","-verify","-binary","-inform","DER","-noverify",data=data)
    profile = plistlib.loads(xml)
    entitlements=profile["Entitlements"]
    if (entitlements["application-identifier"] != APP_ID or
        entitlements.get("get-task-allow", True) or
        not profile.get("ProvisionedDevices") or not profile.get("DeveloperCertificates") or
        profile["ExpirationDate"] <= datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)):
        raise ValueError("Ad-hoc-Profil, App-ID, Geräte oder Laufzeit prüfen.")
    if not re.fullmatch(r"[A-Fa-f0-9-]{36}",profile["UUID"]):
        raise ValueError("Ungültige Profil-ID.")
    return profile

def prepare(work):
    raw=decode("PROFILE_BASE64")
    profile=validate(raw)
    (work/"app.mobileprovision").write_bytes(raw)
    cert_path=work/"cert.p12"
    if os.environ.get("RAUMSCAN_KEY_BASE64"):
        key=decode("RAUMSCAN_KEY_BASE64")
        password=os.environ.get("RAUMSCAN_KEY_PASSWORD")
        if not password:
            raise ValueError("RAUMSCAN_KEY_PASSWORD fehlt.")
        protected = ("-----BEGIN ENCRYPTED PRIVATE KEY-----\n"+
                     "\n".join(textwrap.wrap(base64.b64encode(key).decode("ascii"),64))+
                     "\n-----END ENCRYPTED PRIVATE KEY-----\n").encode("ascii")
        pub=openssl("pkey","-passin","env:INPUT_PASSWORD","-pubout",data=protected,password=password)
        certificate=next((cert for cert in profile["DeveloperCertificates"]
            if openssl("x509","-inform","DER","-noout","-pubkey",data=cert)==pub),None)
        if not certificate:
            raise ValueError("Schlüssel und Profil passen nicht zusammen. Ad-hoc-Profil mit dem neuen Zertifikat erstellen.")
        keyfile=work/"key.pem"
        keyfile.write_bytes(protected)
        cert=openssl("x509","-inform","DER","-outform","PEM",data=certificate)
        # Re-protect the transient PKCS#12 using a fresh runner-only password.
        temporary_password=secrets.token_urlsafe(32)
        passfile=work/"import-password"
        passfile.write_text(temporary_password)
        cert_path.write_bytes(openssl("pkcs12","-export","-inkey",str(keyfile),
            "-passin","env:INPUT_PASSWORD","-passout","file:"+str(passfile),
            "-name","RaumScan",data=cert,password=password))
        keyfile.unlink()
    else:
        password=os.environ.get("P12_PASSWORD")
        if not password:
            raise ValueError("P12_PASSWORD fehlt.")
        cert_path.write_bytes(decode("P12_BASE64"))
        (work/"import-password").write_text(password)
    return profile["UUID"]

if __name__=="__main__":
    os.umask(0o077)
    try:
        prepare(Path(sys.argv[1]))
    except ValueError as exc:
        # Only known, locally constructed error messages may enter CI output.
        if str(exc).startswith(("OpenSSL ","Ad-hoc-","Schlüssel und Profil","Ungültige Profil-ID","RAUMSCAN_","P12_","PROFILE_BASE64")):
            sys.exit(str(exc))
        sys.exit("Signierdaten überprüfen.")
    except Exception:
        sys.exit("Profil konnte nicht vorbereitet werden.")
