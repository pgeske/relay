#!/usr/bin/env bash
# Builds Relay, relay's macOS app for tasks and PRs, and installs it to ~/Applications.
#   macos/scripts/build.sh               build for this Mac and install it (reopening it if it was open)
#   macos/scripts/build.sh --zip <path>  build for Apple Silicon and Intel into a zip, without installing
# Needs Swift 6.2 or newer with the macOS 26 SDK: Xcode 26, or just its Command Line Tools.
set -euo pipefail

macos="$(cd "$(dirname "$0")/.." && pwd)"
repo="$(dirname "$macos")"
name="Relay"
bundle_id="io.github.pgeske.relay.board"

zip=""
case "${1:-}" in
  "") ;;
  --zip) zip="${2:?--zip needs a path}" ;;
  *) echo "usage: $0 [--zip <path>]" >&2; exit 2 ;;
esac

version="$(sed -n 's/^  "version": "\(.*\)",$/\1/p' "$repo/package.json")"
[[ -n "$version" ]] || { echo "build.sh: couldn't read the version from package.json" >&2; exit 1; }
build="$macos/.build"
app="$build/$name.app"

if [[ -n "$zip" ]]; then archs=(arm64 x86_64); else archs=("$(uname -m)"); fi
binaries=()
resource_dir=""
for arch in "${archs[@]}"; do
  triple="$arch-apple-macosx26.0"
  swift build -c release --package-path "$macos" --triple "$triple"
  bin_dir="$(swift build -c release --package-path "$macos" --triple "$triple" --show-bin-path)"
  cp "$bin_dir/Relay" "$build/Relay-$arch"
  binaries+=("$build/Relay-$arch")
  resource_dir="$bin_dir"
done

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
lipo -create "${binaries[@]}" -output "$app/Contents/MacOS/Relay"
sed "s/__VERSION__/$version/g" "$macos/Info.plist" > "$app/Contents/Info.plist"

# Bundle SwiftPM resource bundles (GhosttyTerminal's terminfo and shell-integration) into Contents/Resources.
for bundle in "$resource_dir"/*.bundle; do
  [[ -e "$bundle" ]] || continue
  ditto "$bundle" "$app/Contents/Resources/$(basename "$bundle")"
done

# The iPhone app's icon, on the macOS icon grid.
iconset="$build/AppIcon.iconset"
rm -rf "$iconset"
swift "$macos/scripts/make-icon.swift" "$repo/ios/Relay/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png" "$iconset"
iconutil -c icns "$iconset" -o "$app/Contents/Resources/AppIcon.icns"

# The icons omp puts in front of session titles are Nerd Font glyphs; the iPhone app ships the same font.
cp "$repo/ios/Relay/Resources/Fonts/SymbolsNerdFont-Regular.ttf" "$app/Contents/Resources/"

# Ad-hoc signed, like relay's own binary: Apple Silicon runs nothing unsigned.
codesign --force --sign - "$app"

if [[ -n "$zip" ]]; then
  mkdir -p "$(dirname "$zip")"
  rm -f "$zip"
  ditto -c -k --keepParent "$app" "$zip"
  echo "Built $name $version into $zip"
  exit 0
fi

dest="$HOME/Applications/$name.app"
legacy_dest="$HOME/Applications/Relay Board.app"
running_app_count() {
  osascript -l JavaScript - "$bundle_id" <<'EOF'
ObjC.import("AppKit");
function run(argv) {
  return $.NSRunningApplication.runningApplicationsWithBundleIdentifier(argv[0]).count;
}
EOF
}
quit_running_apps() {
  osascript -l JavaScript - "$bundle_id" <<'EOF'
ObjC.import("AppKit");
function run(argv) {
  const apps = $.NSRunningApplication.runningApplicationsWithBundleIdentifier(argv[0]);
  for (let i = 0; i < apps.count; i++) apps.objectAtIndex(i).terminate;
}
EOF
}
running=false
if [[ "$(running_app_count)" -gt 0 ]]; then
  running=true
  quit_running_apps >/dev/null
  for _ in $(seq 1 50); do
    [[ "$(running_app_count)" -eq 0 ]] && break
    sleep 0.2
  done
  if [[ "$(running_app_count)" -gt 0 ]]; then
    echo "build.sh: timed out waiting for $bundle_id to quit" >&2
    exit 1
  fi
fi
mkdir -p "$HOME/Applications"
rm -rf "$dest" "$legacy_dest"
ditto "$app" "$dest"
# So `open -b` and Spotlight find it right away.
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$dest"
echo "Installed $name $version to $dest"
if $running; then open "$dest"; fi
