#!/bin/sh
# Run the iPad renderer offscreen on a Metal-capable Mac with Xcode.
set -eu
cd "$(dirname "$0")/../.."
out=harness/build/metal_check
mkdir -p "$out"
xcrun -sdk macosx metal -c Carnet/Shaders/Kernels.metal -o "$out/Carnet.air"
xcrun -sdk macosx metallib "$out/Carnet.air" -o "$out/default.metallib"
xcrun -sdk macosx swiftc -O -import-objc-header Carnet/Engine/Carnet-Bridging-Header.h \
    Carnet/Engine/*.swift harness/metal_check/main.swift -o "$out/run"
"$out/run" "$out/default.metallib"
# Cost of scripted strokes, compared with the commit before the ink rework.
harness/metal_bench/bench.sh
