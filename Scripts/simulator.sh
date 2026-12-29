#!/bin/bash
# Manual UI and data smoke test on temporary simulator. Synthetic data only.
set -euo pipefail
mkdir -p QA
if [[ "$1" == build ]]; then
xcodebuild -version
xcrun swiftc Scripts/check_ui.swift -o "$RUNNER_TEMP/check_ui"
xcrun simctl list runtimes
device="$(xcrun simctl list devices available -j | python3 -c '
import sys, json
devices = json.load(sys.stdin)["devices"]
for family in ["iPhone 15 Pro Max","iPhone 17 Pro Max","iPhone 16 Pro Max","iPhone"]:
  for runtime in sorted(devices,reverse=True):
    for phone in devices[runtime]:
      if family in phone["name"]:
        print(phone["name"],runtime,file=sys.stderr)
        print(phone["udid"])
        sys.exit(0)
sys.exit("No iPhone runtime found")
')"
echo "$device" > "$RUNNER_TEMP/device-id"
# The focused interaction suite builds and installs its own app with
# the UI test target. Do not compile the identical sources twice.
if [[ "${RS_SIMULATOR_SUITE:-}" == printControls ]]; then exit 0; fi
xcodebuild -quiet -scheme RaumScan -configuration Debug -destination "platform=iOS Simulator,id=$device" \
    -derivedDataPath "$RUNNER_TEMP/qa-build" ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO build
exit 0
fi
device="$(cat "$RUNNER_TEMP/device-id")"
app="$RUNNER_TEMP/qa-build/Build/Products/Debug-iphonesimulator/RaumScan.app"
if [[ "$1" == boot ]]; then
# Wait for SpringBoard and its install service, even on first boot.
# A hosted runner can briefly restart CoreSimulator while the runtime mounts.
if ! xcrun simctl bootstatus "$device" -b; then
    xcrun simctl shutdown "$device" || true
    xcrun simctl bootstatus "$device" -b
fi
if [[ "${RS_SIMULATOR_SUITE:-}" == printControls ]]; then exit 0; fi
if ! xcrun simctl install "$device" "$app"; then
    xcrun simctl bootstatus "$device" -b
    xcrun simctl install "$device" "$app"
fi
bundle=de.p1337.raumscan
root="$(xcrun simctl get_app_container "$device" "$bundle" data)/Documents"
xcrun simctl status_bar "$device" override --time 9:41 --batteryState charged --batteryLevel 100 || true
echo "$root" > "$RUNNER_TEMP/documents"
exit 0
fi
root="$(cat "$RUNNER_TEMP/documents")"
bundle=de.p1337.raumscan
mode="$1"
rm -f "$root/error.txt" "$root/$mode.ready" "$root/fine.rendered"
xcrun simctl launch --terminate-running-process "$device" "$bundle" "--rs-test-$mode"
    attempts=75
    if [[ "$mode" == placement || "$mode" == advanced || "$mode" == rangePanel || "$mode" == sensorOptions || "$mode" == movie || "$mode" == photoModel ]]; then attempts=180; fi
    if [[ "$mode" == drivePack || "$mode" == driveProjects || "$mode" == projects || "$mode" == backupSettings || "$mode" == driveSettings || "$mode" == timeline || "$mode" == restoreStep || "$mode" == refit || "$mode" == firstModel || "$mode" == focus || "$mode" == toolDrawer || "$mode" == modelFallback || "$mode" == fullModel || "$mode" == darkScan || "$mode" == vision || "$mode" == privacy || "$mode" == colorPrint || "$mode" == print || "$mode" == printSection || "$mode" == printOptions || "$mode" == pivot || "$mode" == liveColor || "$mode" == cutout || "$mode" == metric || "$mode" == finish || "$mode" == axes || "$mode" == quickResult || "$mode" == processing ]]; then attempts=305; fi
    if [[ "$mode" == movieFull || "$mode" == flight ]]; then attempts=1140; fi
    if [[ "$mode" == studio ]]; then attempts=1500; fi
    for ((poll=0;poll<attempts;poll++)); do
        if [[ "$mode" == fullModel ]] && test -f "$root/fine.rendered" && ! test -f "QA/fine.png"; then
            xcrun simctl io "$device" screenshot "QA/fine.png"
        fi
        if test -f "$root/$mode.ready" || test -f "$root/error.txt"; then break; fi
        sleep 1
    done
    if test -f "$root/error.txt"; then
        cat "$root/error.txt"
        if [[ "$mode" == studio && -d "$root/export" ]]; then cp -R "$root/export" QA/; fi
        exit 1
    fi
    # Keep the independent file-integrity evidence and its fixtures even
    # when a later screenshot assertion fails on a new iOS rendering.
    if test -f "$root/$mode.ready"; then cp "$root/$mode.ready" QA/; fi
    if test -d "$root/export"; then cp -R "$root/export" QA/; fi
    # First-boot system banners can obscure the navigation title.
    if [[ "$mode" == vision || "$mode" == flight || "$mode" == timeline || "$mode" == toolDrawer || "$mode" == refit ]]; then sleep 12; fi
    # On a cold simulator the first SwiftUI frame can arrive well after
    # the fixture has finished. Do not accept the white launch screen.
    tries=4
    if [[ "$mode" == colorPrint || "$mode" == print || "$mode" == printSection ]]; then tries=6; fi
    if [[ "$mode" == drivePack || "$mode" == driveProjects || "$mode" == projects || "$mode" == backupSettings || "$mode" == driveSettings ]]; then tries=7; fi
    for ((attempt=1; attempt<=tries; attempt++)); do
        sleep "$((attempt*3))"
        xcrun simctl io "$device" screenshot "QA/$mode.png"
        if "$RUNNER_TEMP/check_ui" "QA/$mode.png"; then break; fi
        if [[ "$attempt" == "$tries" ]]; then
            xcrun simctl spawn "$device" log show --last 90s --predicate 'process == "RaumScan"' --style compact | tail -50
            exit 1
        fi
    done
    if test -f "$root/error.txt"; then
        cat "$root/error.txt"
        if [[ "$mode" == studio && -d "$root/export" ]]; then cp -R "$root/export" QA/; fi
        exit 1
    fi
    if ! test -f "$root/$mode.ready"; then
        xcrun simctl spawn "$device" log show --last 2m --predicate 'process == "RaumScan"' --style compact | tail -60
        find "$HOME/Library/Logs/DiagnosticReports" -name 'RaumScan*.ips' -exec head -c 4200 '{}' \;
        exit 1
    fi
    cat "$root/$mode.ready"
