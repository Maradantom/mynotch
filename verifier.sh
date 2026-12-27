#!/bin/bash
# Verifie que le code Swift de l'installeur compile, sans rien installer.
set -euo pipefail
cd "$(dirname "$0")"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
bash -n installer-mynotch.sh
sed "1,/<<'SWIFT'/d;/^SWIFT\$/,\$d" installer-mynotch.sh > "$TMP/MyNotch.swift"
xcrun swiftc -typecheck -parse-as-library -swift-version 5 \
  -target "$(uname -m)-apple-macos14.0" "$TMP/MyNotch.swift"
echo "OK : $(wc -l < "$TMP/MyNotch.swift" | tr -d ' ') lignes, $(grep -m1 '^VERSION=' installer-mynotch.sh)"
