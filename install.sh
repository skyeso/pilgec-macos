#!/bin/bash
# Pilgeç'i derler ve /Applications/Pilgeç.app olarak kurup başlatır.
set -euo pipefail
cd "$(dirname "$0")"

LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

./build.sh

echo "Uygulamalar klasörüne kuruluyor..."
killall Pilgec 2>/dev/null || true

rm -rf "/Applications/Pilgeç.app"
ditto "build/Pilgeç.app" "/Applications/Pilgeç.app"
xattr -cr "/Applications/Pilgeç.app" 2>/dev/null || true

"$LSREGISTER" -u "$(pwd)/build/Pilgeç.app" 2>/dev/null || true
rm -rf "build/Pilgeç.app"

"$LSREGISTER" -gc 2>/dev/null || true
"$LSREGISTER" -f "/Applications/Pilgeç.app" 2>/dev/null || true

echo "Kurulum tamamlandı: /Applications/Pilgeç.app"
open "/Applications/Pilgeç.app"
