#!/bin/bash
set -euo pipefail
umask 077
work=$(mktemp -d "$RUNNER_TEMP/raumscan.XXXXXX")
keychain="$work/sign.keychain-db"
password=$(openssl rand -hex 32)
cleanup() {
  security delete-keychain "$keychain" >/dev/null 2>&1 || true
  if [[ -n "${installed_profile:-}" ]]; then unlink "$installed_profile" || true; fi
  case "$work" in "$RUNNER_TEMP"/raumscan.??????) rm -rf -- "$work";; esac
}
trap cleanup EXIT
export PATH="$(brew --prefix openssl@3)/bin:$PATH"
python3 Scripts/signing.py "$work"
unset P12_BASE64 P12_PASSWORD PROFILE_BASE64 RAUMSCAN_KEY_BASE64 RAUMSCAN_KEY_PASSWORD
security create-keychain -p "$password" "$keychain"
security unlock-keychain -p "$password" "$keychain"
security set-keychain-settings -lut 3600 "$keychain"
security import "$work/cert.p12" -P "$(cat "$work/import-password")" -k "$keychain" -T /usr/bin/codesign
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$keychain" >/dev/null
security list-keychains -d user -s "$keychain"
security cms -D -i "$work/app.mobileprovision" > "$work/profile.plist"
read_profile() { /usr/libexec/PlistBuddy -c "Print :$1" "$work/profile.plist"; }
uuid=$(read_profile UUID)
team=$(read_profile TeamIdentifier:0)
identifier=$(read_profile Entitlements:application-identifier)
bundle=${identifier#*.}
[[ "$bundle" == "de.p1337.raumscan" ]] || { echo "Profil passt nicht zu de.p1337.raumscan"; exit 1; }
[[ "$bundle" =~ ^[a-zA-Z0-9.-]+$ ]]
read_profile ProvisionedDevices:0 >/dev/null
profiles="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
mkdir -p "$profiles"
if [[ ! -e "$profiles/$uuid.mobileprovision" ]]; then
  installed_profile="$profiles/$uuid.mobileprovision"
  cp "$work/app.mobileprovision" "$installed_profile"
fi
security find-identity -p codesigning -v "$keychain" | grep -q 'Apple Distribution' || {
  echo "Kein gültiges Apple-Distribution-Schlüsselpaar vorhanden"; exit 1;
}
xcodebuild -scheme RaumScan -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath "$work/build" CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="$team" \
  CURRENT_PROJECT_VERSION="${GITHUB_RUN_NUMBER:-1}" PRODUCT_BUNDLE_IDENTIFIER="$bundle" CODE_SIGN_IDENTITY="Apple Distribution" \
  PROVISIONING_PROFILE_SPECIFIER="$uuid" build
mkdir "$work/Payload"
ditto "$work/build/Build/Products/Release-iphoneos/RaumScan.app" "$work/Payload/RaumScan.app"
codesign --verify --deep --strict "$work/Payload/RaumScan.app"
ditto -c -k --keepParent "$work/Payload" RaumScan.ipa
