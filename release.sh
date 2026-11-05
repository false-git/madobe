#!/bin/zsh
set -euo pipefail

# このスクリプトはリポジトリ直下から実行する。
cd "$(dirname "$0")"

derived_data=".build/release"
app_path="$derived_data/Build/Products/Release/Madobe.app"
destination="/Applications/Madobe.app"
staging="/Applications/.Madobe.app.staged"
previous="/Applications/.Madobe.app.previous"

cleanup() {
  # 途中で失敗した場合は、退避した既存アプリを元に戻す。
  if [[ -d "$previous" && ! -d "$destination" ]]; then
    mv "$previous" "$destination"
  fi
  rm -rf "$staging"
}
trap cleanup EXIT

xcodegen generate

rm -rf "$derived_data"
xcodebuild -project Madobe.xcodeproj -scheme Madobe \
  -configuration Release -derivedDataPath "$derived_data" build

if [[ ! -d "$app_path" ]]; then
  echo "Release build not found: $app_path" >&2
  exit 1
fi

# 先に新しいビルドをステージングし、成功してから /Applications を置き換える。
# コピーに失敗しても、既存の Madobe.app は消さない。
rm -rf "$staging"
ditto "$app_path" "$staging"

# 前回の中断で退避ファイルだけが残っている場合は、先に戻しておく。
if [[ ! -d "$destination" && -d "$previous" ]]; then
  mv "$previous" "$destination"
fi

rm -rf "$previous"
if [[ -d "$destination" ]]; then
  mv "$destination" "$previous"
fi

if ! mv "$staging" "$destination"; then
  if [[ -d "$previous" ]]; then
    mv "$previous" "$destination"
  fi
  exit 1
fi

rm -rf "$previous"
rm -rf "$derived_data"
