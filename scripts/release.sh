#!/bin/zsh
# Builds the downloadable release: Release configuration, always ad-hoc signed (a personal certificate from
# Config/Local.xcconfig would put the developer's name into the signature) and fully stripped (the debug map would
# otherwise carry the absolute build paths). papyr-mcp goes inside the app (Contents/Helpers), so one download updates
# both. Zipped with ditto. Extra arguments are passed to xcodebuild as build settings (e.g. MARKETING_VERSION=0.2.0).
# Output: build/release/Papyr-<version>.zip and its SHA-256.
set -euo pipefail
cd "${0:A:h}/.."
OUT=build/release
rm -rf $OUT; mkdir -p $OUT
trap '"$PWD"/scripts/unregister-build.sh' EXIT

xcodegen generate -q
for scheme in Papyr papyr-mcp; do
  xcodebuild -project Papyr.xcodeproj -scheme $scheme -configuration Release \
    -derivedDataPath $OUT/derived.noindex CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= CODE_SIGN_STYLE=Manual \
    DEPLOYMENT_POSTPROCESSING=YES STRIP_INSTALLED_PRODUCT=YES STRIP_STYLE=all DEBUG_INFORMATION_FORMAT=dwarf-with-dsym \
    "$@" build > $OUT/$scheme.log 2>&1 || { grep -E "error:" $OUT/$scheme.log | head -20; print "RESULT: RED (build $scheme)"; exit 1 }
done

PRODUCTS=$OUT/derived.noindex/Build/Products/Release
APP=$PRODUCTS/Papyr.app
TOOL=$APP/Contents/Helpers/papyr-mcp
mkdir -p ${TOOL:h}
cp $PRODUCTS/papyr-mcp $TOOL
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" $APP/Contents/Info.plist)
ID=$(/usr/libexec/PlistBuddy -c "Print CFBundleIdentifier" $APP/Contents/Info.plist)

# Ad-hoc signatures default to a designated requirement of "this exact cdhash", which changes with every build: macOS would
# then forget privacy permissions (Contacts, Automation, …) after each update. Re-sign with a requirement on the
# identifier instead. Nested code first: signing the app seals it.
sign() {   # <path> <identifier>
  codesign --force --sign - --identifier "$2" --preserve-metadata=entitlements,flags,runtime -r="designated => identifier \"$2\"" $1
  [[ $(codesign -d -r- $1 2>&1) == *"designated => identifier \"$2\""* ]] || { print "RESULT: RED (designated requirement $2)"; exit 1 }
  [[ $(codesign -dv $1 2>&1) == *"Signature=adhoc"* ]] || { print "RESULT: RED (not ad-hoc signed: $2)"; exit 1 }
}
sign $TOOL $ID-mcp
sign $APP $ID
codesign --verify --deep --strict $APP || { print "RESULT: RED (signature)"; exit 1 }
! LC_ALL=C grep -r -a -q -e "$HOME" -e "$PWD" $APP || { print "RESULT: RED (build paths left in the app)"; exit 1 }

ZIP=$OUT/Papyr-$VERSION.zip
ditto -c -k --norsrc --noextattr --keepParent $APP $ZIP
print "$ZIP"
shasum -a 256 $ZIP
print "RESULT: GREEN"
