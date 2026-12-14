#!/bin/bash
# Build Shuin.app and optionally install it.
#   ./app/build.sh              build target/Shuin.app for this Mac
#   ./app/build.sh --universal  build a universal (Apple Silicon + Intel) target/Shuin.app
#   ./app/build.sh --install    build, copy to /Applications/Shuin.app and launch it
# Ad-hoc signed by default; set SIGN_IDENTITY to sign with a Developer ID.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
out="$root/target/Shuin.app"
mode="${1:-}"
identity="${SIGN_IDENTITY:--}"
if [[ "$identity" == "-" ]]; then timestamp=--timestamp=none; else timestamp=--timestamp; fi
sign() { codesign --force --options runtime "$timestamp" --sign "$identity" "$@"; }
swift_sources=("$root/app/main.swift" "$root/app/Model.swift" "$root/app/Linear.swift" "$root/app/Panel.swift")

rm -rf "$out"
mkdir -p "$out/Contents/MacOS" "$out/Contents/Resources"
cp "$root/app/Info.plist" "$out/Contents/Info.plist"
cp "$root/LICENSE" "$out/Contents/Resources/"
cp "$root/app/AppIcon.icns" "$out/Contents/Resources/AppIcon.icns"

# "shuin" would clash with "Shuin" on a case-insensitive filesystem, so use shuin-cli
if [[ "$mode" == "--universal" ]]; then
  for t in aarch64-apple-darwin x86_64-apple-darwin; do
    cargo build --release --target "$t" --manifest-path "$root/Cargo.toml"
  done
  mkdir -p "$root/target/universal"
  lipo -create -output "$root/target/universal/shuin" \
    "$root/target/aarch64-apple-darwin/release/shuin" \
    "$root/target/x86_64-apple-darwin/release/shuin"
  cp "$root/target/universal/shuin" "$out/Contents/MacOS/shuin-cli"
  swiftc -O -target arm64-apple-macos13 -o "$root/target/Shuin-arm64" "${swift_sources[@]}"
  swiftc -O -target x86_64-apple-macos13 -o "$root/target/Shuin-x86_64" "${swift_sources[@]}"
  lipo -create -output "$out/Contents/MacOS/Shuin" "$root/target/Shuin-arm64" "$root/target/Shuin-x86_64"
else
  cargo build --release --manifest-path "$root/Cargo.toml"
  cp "$root/target/release/shuin" "$out/Contents/MacOS/shuin-cli"
  swiftc -O -target "$(uname -m)-apple-macos13" -o "$out/Contents/MacOS/Shuin" "${swift_sources[@]}"
fi
sign --identifier com.github.hina-kura49.shuin.cli "$out/Contents/MacOS/shuin-cli"
sign "$out"
codesign --verify --deep --strict "$out"
echo "Built: $out"

if [[ "$mode" == "--install" ]]; then
  pkill -x Shuin 2>/dev/null && sleep 1 || true
  rm -rf /Applications/Shuin.app
  cp -R "$out" /Applications/Shuin.app
  open /Applications/Shuin.app
  echo "Installed and launched: /Applications/Shuin.app"
fi
