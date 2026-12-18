#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export CLANG_MODULE_CACHE_PATH="$PWD/.build/clang-module-cache"
DESTINATION="${1:-$PWD/../Spatial Bridge.app}"
if [[ "$(uname -m)" != "arm64" ]]; then
    echo "Для Spatial Audio нужен Mac с Apple silicon (M1 или новее)."
    exit 1
fi
stage=$(mktemp -d "${TMPDIR:-/tmp}/spatial-bridge-build.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
APP_PATH="$stage/Spatial Bridge.app"
mkdir -p .build/local
xcrun clang++ -std=c++17 -O2 -fobjc-arc -target arm64-apple-macosx14.2 \
    -I Sources/CaptureBridge/include \
    -c Sources/CaptureBridge/AudioCaptureBridge.mm -o .build/local/CaptureBridge.o
xcrun swiftc -O -whole-module-optimization -target arm64-apple-macosx14.2 \
    -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    -I Sources/CaptureBridge/include \
    Sources/SpatialBridge/Audio/*.swift Sources/SpatialBridge/*.swift \
    -Xlinker "$PWD/.build/local/CaptureBridge.o" -lc++ \
    -framework AppKit -framework AVFoundation -framework CoreAudio -framework ServiceManagement -framework WebKit \
    -o .build/local/SpatialBridge
mkdir -p "$APP_PATH/Contents/MacOS" "$APP_PATH/Contents/Resources"
cp .build/local/SpatialBridge "$APP_PATH/Contents/MacOS/SpatialBridge"
cp Resources/Info.plist "$APP_PATH/Contents/Info.plist"
python3 Resources/build-icon.py Resources/AppIcon.png "$APP_PATH/Contents/Resources/AppIcon.icns"
cp LICENSE "$APP_PATH/Contents/Resources/LICENSE-SpatialRelay.txt"
cp Resources/Help.ru.html "$APP_PATH/Contents/Resources/Help.ru.html"
cp NOTICE.txt "$APP_PATH/Contents/Resources/NOTICE.txt"
xattr -cr "$APP_PATH"
codesign --force --sign - "$APP_PATH"
codesign --verify --deep --strict "$APP_PATH"
python3 Resources/copy-bundle.py "$APP_PATH" "$DESTINATION"
echo "Готово: $DESTINATION"
