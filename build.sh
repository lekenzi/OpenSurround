#!/bin/bash
# Builds OpenSurround.app here, or in the folder given as an argument.
# Needs only the Xcode Command Line Tools. ARCHS="arm64 x86_64" builds for both kinds of Mac.
set -euo pipefail
cd "$(dirname "$0")"
dest=${1:-$PWD}
build="$dest/.build"
bins=()
for arch in ${ARCHS:-$(uname -m)}; do
  args=(-c release --scratch-path "$build/$arch" --triple "$arch-apple-macosx14.4")
  swift build "${args[@]}"
  bins+=("$(swift build "${args[@]}" --show-bin-path)/OpenSurround")
done
app="$dest/OpenSurround.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
lipo -create "${bins[@]}" -output "$app/Contents/MacOS/OpenSurround"
strip -S -x "$app/Contents/MacOS/OpenSurround"
cat > "$app/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.opensurround</string>
<key>CFBundleName</key><string>OpenSurround</string>
<key>CFBundleExecutable</key><string>OpenSurround</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.4</string>
<key>LSUIElement</key><true/>
<key>NSAudioCaptureUsageDescription</key><string>OpenSurround captures the sound your apps play so it can turn it into surround sound for your headphones. Nothing is recorded or sent anywhere.</string>
<key>NSMicrophoneUsageDescription</key><string>macOS treats a virtual audio device as a microphone. OpenSurround uses this to read 7.1 sound from it, not to listen to your real microphone.</string>
</dict></plist>
P
codesign --force --sign - "$app"
echo "Built $app"
