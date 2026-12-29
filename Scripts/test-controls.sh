#!/bin/bash
# Add the XCUITest target only in the throw-away simulator build directory.
set -euo pipefail
device="$(cat "$RUNNER_TEMP/device-id")"
scratch="$(mktemp -d "$RUNNER_TEMP/gestures.XXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
cp -R App Scripts Tests "$scratch/"
sed '/^schemes:/,$d' project.yml > "$scratch/project.yml"
cat >> "$scratch/project.yml" <<'YAML'
  TouchTests:
    type: bundle.ui-testing
    platform: iOS
    sources: [Tests/Touch]
    dependencies:
      - target: RaumScan
    settings:
      base:
        TEST_TARGET_NAME: RaumScan
        PRODUCT_BUNDLE_IDENTIFIER: de.p1337.raumscan.touchTests
        SWIFT_VERSION: "5.0"
        TARGETED_DEVICE_FAMILY: "1"
        GENERATE_INFOPLIST_FILE: YES
schemes:
  CameraControls:
    build:
      targets:
        RaumScan: all
        TouchTests: [test]
    test:
      targets: [TouchTests]
YAML
evidence="$PWD/QA"
filter=()
if [[ "${1:-}" == print ]]; then filter=(-only-testing:TouchTests/CaptureTouchTests/testPreparePrintInsideEditor); fi
cd "$scratch"
bash Scripts/generate.sh
if ! xcodebuild test ${filter[@]+"${filter[@]}"} -scheme CameraControls -configuration Debug \
    -destination "platform=iOS Simulator,id=$device" -parallel-testing-enabled NO \
    -derivedDataPath "$RUNNER_TEMP/gesture-build" ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO \
    -resultBundlePath "$scratch/Tests.xcresult" -quiet; then
    mkdir -p "$evidence"
    xcrun simctl io "$device" screenshot "$evidence/last-test.png" || true
    xcrun xcresulttool get test-results tests --path "$scratch/Tests.xcresult" || true
    exit 1
fi
