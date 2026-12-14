#!/bin/bash
# Build TodoBar.app and optionally install it.
#   ./app/build.sh              build target/TodoBar.app for this Mac
#   ./app/build.sh --universal  build a universal (Apple Silicon + Intel) target/TodoBar.app
#   ./app/build.sh --install    build, copy to /Applications/TodoBar.app and launch it
# Ad-hoc signed by default; set SIGN_IDENTITY to sign with a Developer ID.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
out="$root/target/TodoBar.app"
mode="${1:-}"
identity="${SIGN_IDENTITY:--}"
if [[ "$identity" == "-" ]]; then timestamp=--timestamp=none; else timestamp=--timestamp; fi
sign() { codesign --force --options runtime "$timestamp" --sign "$identity" "$@"; }
swift_sources=("$root/app/main.swift" "$root/app/Model.swift" "$root/app/Linear.swift" "$root/app/Panel.swift")

rm -rf "$out"
mkdir -p "$out/Contents/MacOS" "$out/Contents/Resources"
cp "$root/app/Info.plist" "$out/Contents/Info.plist"
cp "$root/LICENSE" "$out/Contents/Resources/"

# "todobar" would clash with "TodoBar" on a case-insensitive filesystem, so use todobar-cli
if [[ "$mode" == "--universal" ]]; then
  for t in aarch64-apple-darwin x86_64-apple-darwin; do
    cargo build --release --target "$t" --manifest-path "$root/Cargo.toml"
  done
  mkdir -p "$root/target/universal"
  lipo -create -output "$root/target/universal/todobar" \
    "$root/target/aarch64-apple-darwin/release/todobar" \
    "$root/target/x86_64-apple-darwin/release/todobar"
  cp "$root/target/universal/todobar" "$out/Contents/MacOS/todobar-cli"
  swiftc -O -target arm64-apple-macos13 -o "$root/target/TodoBar-arm64" "${swift_sources[@]}"
  swiftc -O -target x86_64-apple-macos13 -o "$root/target/TodoBar-x86_64" "${swift_sources[@]}"
  lipo -create -output "$out/Contents/MacOS/TodoBar" "$root/target/TodoBar-arm64" "$root/target/TodoBar-x86_64"
else
  cargo build --release --manifest-path "$root/Cargo.toml"
  cp "$root/target/release/todobar" "$out/Contents/MacOS/todobar-cli"
  swiftc -O -target "$(uname -m)-apple-macos13" -o "$out/Contents/MacOS/TodoBar" "${swift_sources[@]}"
fi
sign --identifier com.github.hina-kura49.todobar.cli "$out/Contents/MacOS/todobar-cli"
sign "$out"
codesign --verify --deep --strict "$out"
echo "Built: $out"

if [[ "$mode" == "--install" ]]; then
  pkill -x TodoBar 2>/dev/null && sleep 1 || true
  rm -rf /Applications/TodoBar.app
  cp -R "$out" /Applications/TodoBar.app
  open /Applications/TodoBar.app
  echo "Installed and launched: /Applications/TodoBar.app"
fi
