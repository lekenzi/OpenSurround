#!/bin/bash
# Makes OpenSurround.dmg for both Apple silicon and Intel Macs in the folder given as an argument.
# Builds from a copy in /private/tmp so that no personal folder names end up in the app.
set -euo pipefail
cd "$(dirname "$0")"
out=${1:?usage: ./release.sh output-folder}
mkdir -p "$out"; out=$(cd "$out" && pwd)
work=$(mktemp -d /private/tmp/opensurround.XXXXXX)
trap 'rm -rf "$work"' EXIT
cp -R Package.swift Sources build.sh LICENSE "$work/"
ARCHS="arm64 x86_64" "$work/build.sh" "$work/out"
if grep -aq "/Users/" "$work/out/OpenSurround.app/Contents/MacOS/OpenSurround"; then
  echo "error: the app contains a personal folder path" >&2; exit 1
fi
mkdir "$work/dmg"
cp -R "$work/out/OpenSurround.app" "$work/LICENSE" "$work/dmg/"
ln -s /Applications "$work/dmg/Applications"
hdiutil create -quiet -volname OpenSurround -srcfolder "$work/dmg" -format UDZO -ov "$out/OpenSurround.dmg"
(cd "$out" && shasum -a 256 OpenSurround.dmg | tee OpenSurround.dmg.sha256)
