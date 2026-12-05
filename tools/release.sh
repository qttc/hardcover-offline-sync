#!/bin/sh
# Builds dist/hardcoveroffline.koplugin.zip with the plugin only: unzip it into koreader/plugins as is.
# The asset name ends in .koplugin.zip so appstore.koplugin installs it into the same folder as a manual install.
set -eu
cd "$(dirname "$0")/.."
NAME=hardcoveroffline.koplugin
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/$NAME" dist
cp main.lua _meta.lua LICENSE "$STAGE/$NAME/"
cp -R hardcoveroffline "$STAGE/$NAME/"
find "$STAGE" -name .DS_Store -delete
rm -f "dist/$NAME.zip"
(cd "$STAGE" && zip -qr -X "$OLDPWD/dist/$NAME.zip" "$NAME")
VERSION=$(sed -n 's/.*version = "\(.*\)".*/\1/p' _meta.lua)
echo "dist/$NAME.zip (version $VERSION)"
shasum -a 256 "dist/$NAME.zip"
