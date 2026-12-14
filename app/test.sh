#!/bin/bash
# Test the menu bar app's Foundation-only parts.
#   ./app/test.sh
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$root/target"
swiftc -o "$root/target/todobar-app-tests" "$root/app/Localization.swift" "$root/app/tests/main.swift"
"$root/target/todobar-app-tests"
