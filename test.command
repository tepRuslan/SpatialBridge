#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export CLANG_MODULE_CACHE_PATH="$PWD/.build/clang-module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/swift-module-cache"
if xcrun --find xctest >/dev/null 2>&1; then
    xcrun swift test --disable-sandbox
else
    python3 Checks/run-with-clt.py
fi
