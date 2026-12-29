#!/bin/sh
# Type-checks the app's Swift sources on Linux against stub Apple modules.
# Usage: SWIFTC=/path/to/swiftc ./typecheck.sh
# Limits: the stubs declare Apple APIs from memory, so this verifies the
# app's own code (names, types, optionals, C struct fields from
# CarnetTypes.h) rather than the exact Apple signatures. @objc/#selector are
# rewritten because Linux Swift has no Objective-C runtime. It emits SIL
# (into build/) rather than only type-checking, so the checks that run on
# SIL, such as definite initialisation, run too. Not to /dev/null: swiftc
# deletes its output when it fails, which as root deletes the device.
set -e
SWIFTC=${SWIFTC:-swiftc}
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
OUT=$HERE/../build/stubs
rm -rf "$OUT/src"; mkdir -p "$OUT/src"
mod() { "$SWIFTC" -emit-module -parse-as-library -module-name "$1" -I "$OUT" "$HERE/$1.swift" -o "$OUT/$1.swiftmodule"; }
mod CoreGraphics; mod ImageIO; mod UniformTypeIdentifiers; mod os; mod Compression; mod CoreText
mod Metal; mod QuartzCore; mod simd; mod UIKit; mod MetalKit; mod SwiftUI
for f in "$ROOT"/Allscreen/App/*.swift "$ROOT"/Allscreen/Engine/*.swift; do
  sed -e 's/@objc //' -e 's/#selector(\([A-Za-z_]*\)\(([^)]*)\)\{0,1\})/Selector("\1")/g' "$f" > "$OUT/src/$(basename "$f")"
done
"$SWIFTC" -wmo -emit-sil -o "$OUT/app.sil" -Xfrontend -solver-expression-time-threshold=120 -I "$OUT" -import-objc-header "$ROOT/Allscreen/Engine/Carnet-Bridging-Header.h" \
  -Xcc -DCARNET_HARNESS -Xcc -I"$ROOT/harness" "$OUT"/src/*.swift
echo "Swift type-check OK"
