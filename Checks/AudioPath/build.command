#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
target=$PWD/.build/audio-check
destination=${1:-"$target/Spatial Bridge Audio Check.app"}
stage=$(mktemp -d "${TMPDIR:-/tmp}/spatial-audio-check.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
bundle="$stage/Spatial Bridge Audio Check.app"
mkdir -p "$target" "$bundle/Contents/MacOS"
xcrun clang++ -std=c++17 -O2 -fobjc-arc -target arm64-apple-macosx14.2 \
    -I Sources/CaptureBridge/include -c Sources/CaptureBridge/AudioCaptureBridge.mm -o "$target/CaptureBridge.o"
xcrun swiftc -O -D SPATIALBRIDGE_AUDIO_CHECK -target arm64-apple-macosx14.2 \
    -module-cache-path "$target/module-cache" -I Sources/CaptureBridge/include \
    Sources/SpatialBridge/Audio/*.swift Sources/SpatialBridge/AudioSource.swift \
    Sources/SpatialBridge/RelayViewModel.swift Checks/AudioPath/*.swift \
    -Xlinker "$target/CaptureBridge.o" -lc++ -framework AppKit -framework AVFoundation -framework CoreAudio \
    -o "$bundle/Contents/MacOS/AudioCheck"
cp Resources/Info.plist "$bundle/Contents/Info.plist"
plist="$bundle/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string local.SpatialBridge.AudioCheck "$plist"
plutil -replace CFBundleExecutable -string AudioCheck "$plist"
plutil -replace CFBundleDisplayName -string "Spatial Bridge Audio Check" "$plist"
plutil -replace CFBundleName -string "Spatial Bridge Audio Check" "$plist"
plutil -replace NSAudioCaptureUsageDescription -string "Проверка захватывает только тихий сигнал собственного тестового генератора." "$plist"
plutil -remove CFBundleIconFile "$plist"
Probe/build-probe.command "$bundle/Contents/Helpers/Spatial Bridge Audio Probe.app"
xattr -cr "$bundle"
codesign --force --sign - "$bundle"
python3 Resources/copy-bundle.py "$bundle" "$destination"
echo "$destination"
