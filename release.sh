#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "Usage: ./release.sh <version> [release_notes]"
  echo "Example: ./release.sh 2.4.0 \"Nâng cấp tự sửa lỗi kiểu Laban và tự cập nhật 1 chạm\""
  exit 1
fi

VERSION="$1"
NOTES="${2:-Phiên bản GODA.mac v$VERSION}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

cd "$SCRIPT_DIR"
./build.sh --local

ZIP_PATH="$SCRIPT_DIR/build/GODA.mac.zip"
rm -f "$ZIP_PATH"
ditto -c -k --sequesterRsrc --keepParent "$SCRIPT_DIR/build/GODA.mac.app" "$ZIP_PATH"

echo "Publishing GitHub Release v$VERSION..."
gh release create "v$VERSION" "$ZIP_PATH" \
  --title "GODA.mac v$VERSION" \
  --notes "$NOTES"

echo "Done! Users can now update in 1 click or download from:"
echo "https://github.com/phannhatgoda/GODA.mac/releases/tag/v$VERSION"
