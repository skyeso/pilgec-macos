#!/bin/bash
# Başka Mac'lere kolayca indirip kurmak için DMG ve ZIP dağıtım paketlerini üretir.
set -euo pipefail
cd "$(dirname "$0")"

LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

if [ ! -d "build/Pilgeç.app" ]; then
  ./build.sh
fi

VERSION="${GITHUB_REF_NAME:-v1.1.0}"
ZIP_OUT="build/pilgec-${VERSION}.zip"
DMG_OUT="build/pilgec-${VERSION}.dmg"
STAGE="build/dmg_stage"

rm -f "$ZIP_OUT" "$DMG_OUT"
ditto -c -k --keepParent "build/Pilgeç.app" "$ZIP_OUT"

rm -rf "$STAGE"
mkdir -p "$STAGE"
ditto "build/Pilgeç.app" "$STAGE/Pilgeç.app"
ln -s /Applications "$STAGE/Applications"

hdiutil create -volname "Pilgeç" -srcfolder "$STAGE" -ov -format UDZO "$DMG_OUT" >/dev/null
"$LSREGISTER" -u "$(pwd)/$STAGE/Pilgeç.app" 2>/dev/null || true
rm -rf "$STAGE"

# Dağıtım arşivleri üretildikten sonra geçici .app paketini kaldır ki Spotlight'ta çift görünmesin
"$LSREGISTER" -u "$(pwd)/build/Pilgeç.app" 2>/dev/null || true
rm -rf "build/Pilgeç.app"
"$LSREGISTER" -gc 2>/dev/null || true

echo "Hazır:"
echo "  ZIP: $(pwd)/$ZIP_OUT"
echo "  DMG: $(pwd)/$DMG_OUT"
