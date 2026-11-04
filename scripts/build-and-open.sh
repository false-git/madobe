#!/bin/zsh
set -euo pipefail

cd "$(dirname "$0")/.."

echo "Madobe: generating project and building Debug..."
xcodegen generate
xcodebuild \
  -project Madobe.xcodeproj \
  -scheme Madobe \
  -configuration Debug \
  -derivedDataPath .build \
  build

exec /usr/bin/open .build/Build/Products/Debug/Madobe.app
