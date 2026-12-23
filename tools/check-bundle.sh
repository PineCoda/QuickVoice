#!/bin/sh
# Verify the copy that will be installed, including the generated signature files.
set -eu
app=${1:?Expected an application path}
test -d "$app" && test ! -L "$app"
codesign --verify --deep --strict "$app"
info="$app/Contents/Info.plist"
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundlePackageType' "$info")" = APPL
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleInfoDictionaryVersion' "$info")" = 6.0
bad=$(find "$app" \( -type d ! -perm 0755 \) -o \( -type f ! -perm 0644 ! -perm 0755 \) -o -type l)
if [ -n "$bad" ]; then printf 'Unexpected bundle permissions or links: %s\n' "$bad" >&2; exit 1; fi
for bin in "$app/Contents/MacOS/QuickVoice" "$app/Contents/Helpers/QuickVoiceSense"; do
    if [ -e "$bin" ]; then test "$(stat -f '%Lp' "$bin")" = 755; fi
done
test -x "$app/Contents/MacOS/QuickVoice"
