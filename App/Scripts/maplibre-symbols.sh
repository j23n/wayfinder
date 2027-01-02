#!/bin/sh
# Adds MapLibre's debug symbols to an archive, so that App Store Connect can name MapLibre's functions in crash reports.
# MapLibre's Swift package comes without them, but each of its releases has them as a separate download.
#
# project.yml runs it in archives only. Without a connection, it warns, and the archive goes on without the symbols.
set -eu

framework="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH/MapLibre.framework"
symbols="$DWARF_DSYM_FOLDER_PATH/MapLibre.framework.dSYM"

uuids() {
  dwarfdump --uuid "$1" | awk '{ print $2 }' | sort
}

skip() {
  echo "warning: The archive has no debug symbols for MapLibre: $1"
  exit 0
}

[ -f "$framework/MapLibre" ] || skip "the app has no MapLibre.framework"
expected=$(uuids "$framework/MapLibre")
[ -n "$expected" ] || skip "MapLibre.framework has no UUID"

# An earlier archive can have left them there.
if [ -d "$symbols" ] && [ "$(uuids "$symbols")" = "$expected" ]; then
  exit 0
fi

version=$(plutil -extract CFBundleShortVersionString raw "$framework/Info.plist")
name=MapLibre_ios_device
folder=$(mktemp -d)
trap 'rm -rf "$folder"' EXIT
curl --fail --silent --show-error --location --retry 3 --output "$folder/symbols.zip" \
  "https://github.com/maplibre/maplibre-native/releases/download/ios-v$version/$name.framework.dSYM.zip" ||
  skip "the download for version $version failed"
unzip -q "$folder/symbols.zip" -d "$folder" || skip "the download for version $version can't be opened"

found=$(uuids "$folder/$name.framework.dSYM" || true)
[ "$found" = "$expected" ] || skip "version $version's have the UUID ${found:-(none)} instead of $expected"

# The names that Xcode gives a framework's symbols.
mv "$folder/$name.framework.dSYM/Contents/Resources/DWARF/$name" "$folder/$name.framework.dSYM/Contents/Resources/DWARF/MapLibre"
mkdir -p "$DWARF_DSYM_FOLDER_PATH"
rm -rf "$symbols"
mv "$folder/$name.framework.dSYM" "$symbols"
echo "MapLibre's debug symbols: $version, $expected"
