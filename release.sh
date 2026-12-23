#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "Usage: ./release.sh <version> [release_notes]"
  echo "Example: ./release.sh 1.8.9 \"Mô tả cập nhật\""
  exit 1
fi

VERSION="$1"
NOTES="${2:-Phiên bản GODA.KiT v$VERSION}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

cd "$SCRIPT_DIR"
./build.sh --local

ZIP_PATH="$SCRIPT_DIR/build/GODA.KiT.zip"
rm -f "$ZIP_PATH"
ditto -c -k --sequesterRsrc --keepParent "$SCRIPT_DIR/build/GODA.KiT.app" "$ZIP_PATH"

echo "Publishing GitHub Release v$VERSION..."
gh release create "v$VERSION" "$ZIP_PATH" \
  --title "GODA.KiT v$VERSION" \
  --notes "$NOTES"

echo "Done! Users can now update in 1 click or download from:"
echo "https://github.com/phannhatgoda/GODA.KiT/releases/tag/v$VERSION"
