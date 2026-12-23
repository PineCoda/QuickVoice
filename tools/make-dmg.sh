#!/bin/sh
# Package an already-built app. Never alter a signature or write to Applications.
set -eu
test "$#" = 1 || { echo "Usage: sh tools/make-dmg.sh /path/to/QuickVoice Community.app" >&2; exit 2; }
app=$1
test -d "$app" && test ! -L "$app"
codesign --verify --deep --strict "$app"
info="$app/Contents/Info.plist"
read_info() { /usr/libexec/PlistBuddy -c "Print :$1" "$info"; }
test "$(read_info CFBundleIdentifier)" = org.quickvoice.community
version=$(read_info CFBundleShortVersionString)
build=$(read_info CFBundleVersion)
case "$version-$build" in *[!0-9.-]*) exit 2 ;; esac
out=$(mktemp -d "$(dirname "$app")/installer.XXXXXX")
umask 022
mkdir "$out/content"
ditto "$app" "$out/content/QuickVoice Community.app"
sh "$(dirname "$0")/check-bundle.sh" "$out/content/QuickVoice Community.app"
ln -s /Applications "$out/content/拖到这里安装（应用程序）"
image="$out/QuickVoice-$version-b$build.dmg"
hdiutil create -quiet -fs HFS+ -volname "QuickVoice Install" -format UDZO -srcfolder "$out/content" "$image"
hdiutil verify -quiet "$image"
printf '%s\n' "$image"
