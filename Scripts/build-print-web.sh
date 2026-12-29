#!/usr/bin/env bash
# Build the static Safari printer from the same C++ as Xcode. Requires
# Emscripten 4.0.20, tar, curl and sha256sum or shasum. No cloud API.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
emcc --version | head -1
curl -fsSL --retry 2 https://zlib.net/fossils/zlib-1.3.1.tar.gz -o "$tmp/z.tar.gz"
hash=9a93b2b7dfdac77ceba5a558a580e74667dd6fede4585b91eefb60f03b72df23
(
  cd "$tmp"
  if command -v sha256sum >/dev/null; then
    echo "$hash  z.tar.gz" | sha256sum -c -
  else
    echo "$hash  z.tar.gz" | shasum -a 256 -c -
  fi
  tar xzf z.tar.gz
  cd zlib-1.3.1
  emcc -O3 -c adler32.c crc32.c deflate.c trees.c zutil.c compress.c
  emar rcs ../libz.a ./*.o
)
mkdir -p docs/druck
em++ -O3 -std=c++17 -fexceptions -IApp -I"$tmp/zlib-1.3.1" \
  App/Printer.cpp App/PrintFiles.cpp Scripts/PrintWasm.cpp "$tmp/libz.a" \
  -sALLOW_MEMORY_GROWTH=1 -sMAXIMUM_MEMORY=536870912 -sSTACK_SIZE=2097152 \
  -sMODULARIZE=1 -sEXPORT_NAME=createPrintEngine -sENVIRONMENT=worker \
  -sEXPORTED_FUNCTIONS='["_malloc","_free","_rsWebBuild","_rsWebExport","_rsWebSection","_rsWebRelease"]' \
  -sEXPORTED_RUNTIME_METHODS='["FS","HEAPU8","HEAPU32","HEAPF32"]' \
  -sDYNAMIC_EXECUTION=0 -sFILESYSTEM=1 -sASSERTIONS=0 -sNO_EXIT_RUNTIME=1 \
  -o "$tmp/print-engine.js"
cp "$tmp"/print-engine.{js,wasm} docs/druck/
chmod 644 docs/druck/print-engine.{js,wasm}
cp "$tmp/zlib-1.3.1/LICENSE" docs/druck/zlib-license.txt
ls -lh docs/druck/print-engine.*
