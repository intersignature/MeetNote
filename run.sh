#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="MeetNote"
BUILD_DIR=".build"
APP="$BUILD_DIR/Build/Products/Debug/$APP_NAME.app"

if [ ! -f "$APP_NAME.xcodeproj/project.pbxproj" ]; then
    echo "==> Generating Xcode project"
    if ! command -v xcodegen &>/dev/null; then
        echo "Error: xcodegen not found.  brew install xcodegen"
        exit 1
    fi
    xcodegen generate
fi

echo "==> Building $APP_NAME"
xcodebuild \
    -project "$APP_NAME.xcodeproj" \
    -scheme "$APP_NAME" \
    -configuration Debug \
    -derivedDataPath "$BUILD_DIR" \
    build

echo "==> Launching $APP_NAME"
pkill -x "$APP_NAME" 2>/dev/null || true
open "$APP"
