#!/bin/sh
# macOS app bundle: build/mac/ngPlayer.app (SDL2 + SDL3 inside, SoundFont in Resources, Quick Look extension in PlugIns); "dmg" as $1 also makes dist/ngPlayer-<version>-macos-<arch>.dmg
set -e
cd "$(dirname "$0")/.."
VERSION=${VERSION:-$(git describe --tags --always --dirty 2>/dev/null || echo dev)}
ARCH=$(uname -m)
APP=build/mac/ngPlayer.app
C=$APP/Contents

make build/ngplayer build/ngplayer-quicklook
[ -f assets/soundfont/GeneralUser-GS.sf2 ] || sh tools/fetch-soundfont.sh

rm -rf build/mac && mkdir -p "$C/MacOS" "$C/Resources" "$C/Frameworks"
cp build/ngplayer "$C/MacOS/ngplayer"
cp assets/soundfont/GeneralUser-GS.sf2 assets/soundfont/LICENSE-GeneralUser-GS.txt "$C/Resources/"
cp LICENSE "$C/Resources/LICENSE.txt"

# SDL2 (sdl2-compat) loads SDL3 at run time from @loader_path/libSDL3.dylib
SDL2=$(otool -L build/ngplayer | awk '/libSDL2/ { print $1 }')
SDL3=$(pkg-config --variable=libdir sdl3 2>/dev/null || echo "$(sdl2-config --prefix)/lib")/libSDL3.0.dylib
[ -f "$SDL2" ] || { echo "libSDL2 not found ($SDL2)"; exit 1; }
cp -L "$SDL2" "$C/Frameworks/libSDL2-2.0.0.dylib"
if [ -f "$SDL3" ]; then cp -L "$SDL3" "$C/Frameworks/libSDL3.dylib"; fi
chmod u+w "$C"/Frameworks/*.dylib
install_name_tool -change "$SDL2" @executable_path/../Frameworks/libSDL2-2.0.0.dylib "$C/MacOS/ngplayer"
install_name_tool -id @rpath/libSDL2-2.0.0.dylib "$C/Frameworks/libSDL2-2.0.0.dylib"
[ -f "$C/Frameworks/libSDL3.dylib" ] && install_name_tool -id @rpath/libSDL3.dylib "$C/Frameworks/libSDL3.dylib"
for f in "$C"/Frameworks/*.dylib "$C/MacOS/ngplayer"; do
    if otool -L "$f" | tail -n +2 | grep -q '/opt/homebrew\|/usr/local/opt\|/usr/local/Cellar'; then
        echo "warning: $f still links to a Homebrew library:"; otool -L "$f" | grep '/opt/homebrew\|/usr/local'
    fi
done

QL=$C/PlugIns/ngPlayerQuickLook.appex/Contents
mkdir -p "$QL/MacOS"
cp build/ngplayer-quicklook "$QL/MacOS/ngplayer-quicklook"
cp macos/quicklook/Info.plist "$QL/Info.plist"

# icon
IS=build/mac/ngplayer.iconset; mkdir -p "$IS"
for s in 16 32 128 256 512; do
    sips -z $s $s assets/ngplayer-512.png --out "$IS/icon_${s}x${s}.png" >/dev/null
    d=$((s * 2)); sips -z $d $d assets/ngplayer-512.png --out "$IS/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$IS" -o "$C/Resources/ngplayer.icns"

# Info.plist with every extension of fmt_from_name() (as tools/gen_iss.py)
python3 - "$C/Info.plist" "$QL/Info.plist" "$VERSION" <<'EOF'
import sys, plistlib
sys.path.insert(0, "tools")
from gen_iss import extensions
out, qlout, version = sys.argv[1], sys.argv[2], sys.argv[3]
short = version.lstrip("v").split("-")[0]
if not short[:1].isdigit(): short = "0.0"
ql = plistlib.load(open(qlout, "rb"))
ql["CFBundleShortVersionString"], ql["CFBundleVersion"] = short, version
plistlib.dump(ql, open(qlout, "wb"))
midi = {"mid", "midi", "kar", "rmi", "m32"}       # MIDI keeps the system type and its preview
plistlib.dump({
    "CFBundleName": "ngPlayer",
    "CFBundleDisplayName": "ngPlayer",
    "CFBundleIdentifier": "org.ngplayer.ngPlayer",
    "CFBundleExecutable": "ngplayer",
    "CFBundleIconFile": "ngplayer",
    "CFBundlePackageType": "APPL",
    "CFBundleShortVersionString": short,
    "CFBundleVersion": version,
    "CFBundleInfoDictionaryVersion": "6.0",
    "LSApplicationCategoryType": "public.app-category.music",
    "LSMinimumSystemVersion": "11.0",
    "NSHighResolutionCapable": True,
    "NSPrincipalClass": "NSApplication",
    "NSHumanReadableCopyright": "GPL-3.0-or-later",
    "CFBundleDocumentTypes": [
        {"CFBundleTypeName": "Music module", "CFBundleTypeRole": "Viewer", "LSHandlerRank": "Alternate",
         "CFBundleTypeIconFile": "ngplayer", "CFBundleTypeExtensions": extensions()},
        {"CFBundleTypeName": "Folder", "CFBundleTypeRole": "Viewer", "LSHandlerRank": "Alternate",
         "LSItemContentTypes": ["public.folder"]},
    ],
    "UTImportedTypeDeclarations": [
        {"UTTypeIdentifier": "org.ngplayer.module", "UTTypeDescription": "Music module",
         "UTTypeConformsTo": ["public.data", "public.content"], "UTTypeIconFile": "ngplayer",
         "UTTypeTagSpecification": {"public.filename-extension": [e for e in extensions() if e not in midi]}},
    ],
}, open(out, "wb"))
EOF

# inside out: the libraries, the extension with its sandbox, then the app (--deep would drop the entitlements of the extension)
for f in "$C"/Frameworks/*.dylib; do codesign --force --sign - "$f"; done
codesign --force --sign - --entitlements macos/quicklook/quicklook.entitlements "$C/PlugIns/ngPlayerQuickLook.appex"
codesign --force --sign - "$APP"
echo "$APP ($VERSION)"

if [ "$1" = dmg ]; then
    mkdir -p dist build/mac/dmg
    cp -R "$APP" build/mac/dmg/
    ln -s /Applications build/mac/dmg/Applications
    DMG=dist/ngPlayer-$VERSION-macos-$ARCH.dmg
    rm -f "$DMG"
    hdiutil create -volname ngPlayer -srcfolder build/mac/dmg -format UDZO -o "$DMG" >/dev/null
    echo "$DMG"
fi
