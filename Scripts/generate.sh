#!/bin/bash
set -euo pipefail
# Universal release binary pinned here for both Intel and Apple Silicon.
scratch="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/rsproj.XXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
curl --proto '=https' --tlsv1.2 -fsSL --retry 3 --max-time 90 \
  https://github.com/yonaskolb/XcodeGen/releases/download/2.49.1/xcodegen.zip -o "$scratch/xcodegen.zip"
(
  cd "$scratch"
  echo "85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b  xcodegen.zip" | shasum -a 256 -c -
  unzip -q xcodegen.zip
)
if [[ "${CI:-}" == true ]]; then
  # The hosted macOS image can briefly lose its mounted Metal compiler.
  # Test the executable before letting the full build depend on it.
  if ! xcrun --sdk iphoneos metal --version; then
    xcodebuild -downloadComponent MetalToolchain
    xcrun --sdk iphoneos metal --version
  fi
fi
"$scratch/xcodegen/bin/xcodegen" generate
