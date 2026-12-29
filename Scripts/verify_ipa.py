"""Check RaumScan delivery metadata. Never print raw profile data or device IDs."""
import argparse
import datetime
import hashlib
from pathlib import Path
import plistlib
import struct
import subprocess
import zipfile


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def check(ipa, profile_path=None, expected_build=None):
    base = 'Payload/RaumScan.app/'
    with zipfile.ZipFile(ipa) as z:
        require(not z.testzip(), 'Damaged IPA')
        names = z.namelist()
        require(len(names) == len(set(names)), 'Duplicate archive entries')
        require(all((n.startswith(base) or n == 'Payload/') and '..' not in n.split('/') for n in names), 'Unexpected package contents')
        require(not any(n.lower().endswith(('.p12','.pem','.p8','.key','.cer','.keychain-db')) for n in names), 'Unexpected signing file')
        info = plistlib.loads(z.read(base+'Info.plist'))
        require(info['CFBundleIdentifier'] == 'de.p1337.raumscan' and info['CFBundleExecutable'] == 'RaumScan', 'Wrong bundle')
        for permission in ['NSCameraUsageDescription','NSMotionUsageDescription','NSLocationWhenInUseUsageDescription']:
            require(info.get(permission), 'Missing '+permission)
        build = info['CFBundleVersion']
        require(build.isdigit() and (expected_build is None or build == str(expected_build)), 'Wrong build')
        require(info['CFBundleSupportedPlatforms'] == ['iPhoneOS'] and 1 in info['UIDeviceFamily'], 'Wrong platform')
        binary = z.read(base+'RaumScan')
        require(z.getinfo(base+'RaumScan').external_attr >> 16 & 0o111 != 0, 'Executable bit missing')
        require(struct.unpack_from('<II',binary) == (0xfeedfacf,0x0100000c), 'Expected arm64 Mach-O')
        require(z.read(base+'_CodeSignature/CodeResources'), 'Missing resources signature')
        raw = z.read(base+'embedded.mobileprovision')
        if profile_path:
            require(profile_path.read_bytes() == raw, 'Profile differs from uploaded profile')
        xml = subprocess.run(['openssl','cms','-verify','-binary','-inform','DER','-noverify'],input=raw,
                             capture_output=True, check=True).stdout
        profile = plistlib.loads(xml)
        ent = profile['Entitlements']
        require(ent['application-identifier'] == '89B3TGN3YC.de.p1337.raumscan' and not ent['get-task-allow'], 'Not a distribution profile')
        require(profile['ExpirationDate'] > datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None), 'Expired profile')
        require(profile.get('ProvisionedDevices') and not profile.get('ProvisionsAllDevices'), 'Not an ad hoc profile')
        require(any(cert in binary for cert in profile['DeveloperCertificates']), 'No matching embedded leaf certificate')
        print('iPhone arm64',info['CFBundleShortVersionString'],'build',build,'iOS',info['MinimumOSVersion'])
        print('Ad hoc',len(profile['ProvisionedDevices']),'devices, expires',profile['ExpirationDate'].date())
        print(ipa.stat().st_size,'bytes',hashlib.sha256(ipa.read_bytes()).hexdigest())
        return info


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('ipa',type=Path)
    parser.add_argument('--profile',type=Path)
    parser.add_argument('--build')
    args=parser.parse_args()
    check(args.ipa,args.profile,args.build)
