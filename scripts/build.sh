#!/bin/bash
# Generates the Xcode project and produces a universal Release build in ./dist/DropInstall.app
set -euo pipefail
cd "$(dirname "$0")/.."
command -v xcodegen >/dev/null || { echo "xcodegen is required: brew install xcodegen"; exit 1; }
command -v xcodebuild >/dev/null || { echo "Xcode is required."; exit 1; }
xcodegen generate
xcodebuild -project DropInstall.xcodeproj -scheme DropInstall -configuration Release \
  -derivedDataPath build/DerivedData -destination 'generic/platform=macOS' ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO build
mkdir -p dist && rm -rf dist/DropInstall.app
ditto build/DerivedData/Build/Products/Release/DropInstall.app dist/DropInstall.app
echo "Built dist/DropInstall.app"; lipo -archs dist/DropInstall.app/Contents/MacOS/DropInstall
codesign --verify --deep --strict dist/DropInstall.app && echo "Signature structure OK" || echo "Note: app is not signed with a Developer ID (see docs/INSTALLATION.md)."
