#!/bin/sh
# Run the iPad renderer offscreen on a Metal-capable Mac with Xcode.
set -eu
cd "$(dirname "$0")/../.."
out=harness/build/metal_check
mkdir -p "$out"
xcrun -sdk macosx metal -c Floodfill/Shaders/Kernels.metal -o "$out/Floodfill.air"
xcrun -sdk macosx metallib "$out/Floodfill.air" -o "$out/default.metallib"
for c in Floodfill/Engine/*.c; do clang -O2 -c "$c" -o "$out/$(basename "$c" .c).o"; done
xcrun -sdk macosx swiftc -O -import-objc-header Floodfill/Engine/Carnet-Bridging-Header.h \
    Floodfill/Engine/*.swift harness/metal_check/main.swift "$out"/*.o -lz -o "$out/run"
"$out/run" "$out/default.metallib"
# Cost of scripted strokes, compared with the commit before the ink rework.
harness/metal_bench/bench.sh
