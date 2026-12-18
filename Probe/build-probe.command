#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
PROBE_APP="${1:-$PWD/.build/probe/Spatial Bridge Audio Probe.app}"
PROBE_CACHE="$PWD/.build/probe/module-cache"
mkdir -p "$PROBE_APP/Contents/MacOS" "$PROBE_CACHE"
xcrun swiftc -parse-as-library -O -target arm64-apple-macosx14.2 \
    -module-cache-path "$PROBE_CACHE" \
    Probe/AudioProbe.swift -framework AppKit -framework AVFoundation \
    -o "$PROBE_APP/Contents/MacOS/SpatialBridgeAudioProbe"
cp Probe/Info.plist "$PROBE_APP/Contents/Info.plist"
xattr -cr "$PROBE_APP"
codesign --force --sign - "$PROBE_APP"
codesign --verify --deep --strict "$PROBE_APP"
echo "$PROBE_APP"
