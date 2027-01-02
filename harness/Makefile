# Verification harness for the Floodfill (Carnet) paint engine (Linux, clang + Swift).
#
#   make check     strict syntax/type check of Kernels.metal against a mock
#                  metal_stdlib (catches C++-level mistakes, not Metal-only rules)
#   make psd       PSD reader and writer: round trip, damaged files, and a
#                  cross-check with ImageMagick when it is installed
#   make brush     Procreate brush reader: sample and damaged files
#                  (BRUSHES=a.brush prints what it reads from your own)
#   make library   the imported brushes' library, on a Mac (LIBRARY=folder of
#                  Procreate's images, BRUSHES=a.brush: checks your own)
#   make tips      your own brushes drawn by the iPad's renderer, on a Mac
#   make pencil    a test sheet of the pencil's grades (build/out)
#   make stamp     a test sheet of rubber stamp prints (build/out)
#   make guides    the guides' curve and its stems, and the ruler's middle
#   make run       build everything, render all scenarios on all surfaces
#                  into build/out/*.png
#
# SWIFTC defaults to swiftc on PATH.

SWIFTC   ?= swiftc
CXX      := clang++
SHADERS  := ../Floodfill/Shaders
CXXFLAGS := -std=c++17 -O2 -fopenmp -DCARNET_HARNESS -flax-vector-conversions=none \
            -Wall -Wextra -Wno-unused-parameter -I. -I$(SHADERS)
BUILD    := build
SCENARIOS := ink wash pencil oil mixed interact blend
SURFACES  := 0 1 2

.PHONY: all check test run clean psd brush library tips pencil stamp projectfiles guides

all: $(BUILD)/run $(BUILD)/strokegen

$(BUILD):
	mkdir -p $(BUILD)/out

$(BUILD)/run: run.cpp engine.cpp engine.h $(SHADERS)/CarnetCore.h $(SHADERS)/CarnetCompat.h $(SHADERS)/CarnetTypes.h | $(BUILD)
	$(CXX) $(CXXFLAGS) run.cpp engine.cpp -o $@

$(BUILD)/strokegen: strokegen/main.swift ../Floodfill/Engine/StrokeEngine.swift ../Floodfill/Engine/StrokeDocument.swift ../Floodfill/Engine/PatternRepeat.swift ../Floodfill/Engine/BrushTip.swift | $(BUILD)
	$(SWIFTC) -O ../Floodfill/Engine/StrokeEngine.swift ../Floodfill/Engine/StrokeDocument.swift ../Floodfill/Engine/PatternRepeat.swift ../Floodfill/Engine/BrushTip.swift strokegen/main.swift -o $@

check:
	$(CXX) -std=c++17 -fsyntax-only -x c++ -D__METAL_VERSION__=300 -flax-vector-conversions=none \
	    -Wall -Wno-unknown-attributes -Wno-unused-function -Imock_metal -I$(SHADERS) $(SHADERS)/Kernels.metal
	@echo "Kernels.metal: mock compile OK"
	@# Metal's own type names can't name a variable (C++ allows it, so the
	@# mock compile misses it).
	@! grep -nE '\b(float|int|uint|bool)[234]?[[:space:]]+(half|half[234]|bool[234]|char[234]?|uchar[234]?|short[234]?|ushort[234]?)[[:space:]]*[=;,)]' \
	    $(SHADERS)/*.h $(SHADERS)/*.metal || (echo "a Metal type name used as a variable"; false)
	@echo "Metal names: OK"

$(BUILD)/media_test: media_test.cpp engine.cpp engine.h $(SHADERS)/CarnetCore.h $(SHADERS)/CarnetCompat.h $(SHADERS)/CarnetTypes.h | $(BUILD)
	$(CXX) $(CXXFLAGS) media_test.cpp engine.cpp -o $@

$(BUILD)/erase_test: erase_test.cpp engine.cpp engine.h $(SHADERS)/CarnetCore.h $(SHADERS)/CarnetCompat.h $(SHADERS)/CarnetTypes.h | $(BUILD)
	$(CXX) $(CXXFLAGS) erase_test.cpp engine.cpp -o $@

$(BUILD)/place_test: place_test.cpp engine.cpp engine.h $(SHADERS)/CarnetCore.h $(SHADERS)/CarnetCompat.h $(SHADERS)/CarnetTypes.h | $(BUILD)
	$(CXX) $(CXXFLAGS) place_test.cpp engine.cpp -o $@

$(BUILD)/tip_test: tip_test.cpp engine.cpp engine.h $(SHADERS)/CarnetCore.h $(SHADERS)/CarnetCompat.h $(SHADERS)/CarnetTypes.h | $(BUILD)
	$(CXX) $(CXXFLAGS) tip_test.cpp engine.cpp -o $@

STROKE_TEST_SRC := ../Floodfill/Engine/StrokeEngine.swift ../Floodfill/Engine/CanvasTiles.swift \
                   ../Floodfill/Engine/ImageExport.swift ../Floodfill/Engine/StrokeDocument.swift \
                   ../Floodfill/Engine/PatternRepeat.swift ../Floodfill/Engine/BrushTip.swift

$(BUILD)/pencil_preview: pencil_preview.cpp engine.cpp engine.h $(SHADERS)/CarnetCore.h $(SHADERS)/CarnetCompat.h $(SHADERS)/CarnetTypes.h | $(BUILD)
	$(CXX) $(CXXFLAGS) pencil_preview.cpp engine.cpp -o $@

# The pencil's grades side by side (8B to 6H, and the pencil before
# grades) on cold-press and smooth paper: build/out/pencil_sheet_*.png
pencil: $(BUILD)/pencil_preview
	mkdir -p $(BUILD)/out
	$(BUILD)/pencil_preview $(BUILD)/out 2
	$(BUILD)/pencil_preview $(BUILD)/out 0
	python3 topng.py $(BUILD)/out

$(BUILD)/stamp_preview: stamp_preview.cpp engine.cpp engine.h $(SHADERS)/CarnetCore.h $(SHADERS)/CarnetCompat.h $(SHADERS)/CarnetTypes.h | $(BUILD)
	$(CXX) $(CXXFLAGS) stamp_preview.cpp engine.cpp -o $@

# Rubber stamps pressed with little, some and full ink, three faces, on
# smooth, graph and cold-press paper: build/out/stamp_s*.png
stamp: $(BUILD)/stamp_preview
	mkdir -p $(BUILD)/out
	python3 stamp_faces.py $(BUILD)/out
	for sf in 0 1 2; do $(BUILD)/stamp_preview $(BUILD)/out $$sf || exit 1; done
	python3 topng.py $(BUILD)/out

$(BUILD)/stroke_test: stroke_test/main.swift $(STROKE_TEST_SRC) | $(BUILD)
	$(SWIFTC) -O $(STROKE_TEST_SRC) stroke_test/main.swift -o $@

$(BUILD)/style_test: style_test/main.swift $(STROKE_TEST_SRC) | $(BUILD)
	$(SWIFTC) -O $(STROKE_TEST_SRC) style_test/main.swift -o $@

PSD_SRC := ../Floodfill/Engine/PSDCodec.c ../Floodfill/Engine/PSDCodec.h

# The PSD reader and writer, with the address and undefined-behaviour
# sanitizers where the compiler has them (gcc does here; clang's runtime
# may be missing).
$(BUILD)/psd_test: psd_test/main.c $(PSD_SRC) | $(BUILD)
	gcc -std=gnu11 -O1 -g -fsanitize=address,undefined -Wall -Wextra -Wno-unused-parameter \
	    -I../Floodfill/Engine ../Floodfill/Engine/PSDCodec.c psd_test/main.c -lz -lm -o $@ 2>/dev/null || \
	clang -std=gnu11 -O1 -g -Wall -Wextra -Wno-unused-parameter \
	    -I../Floodfill/Engine ../Floodfill/Engine/PSDCodec.c psd_test/main.c -lz -lm -o $@

BRUSH_SRC := ../Floodfill/Engine/BrushCodec.c ../Floodfill/Engine/BrushCodec.h

# The Procreate brush reader, with the sanitizers as the PSD test has them.
# BRUSHES=path/to/a.brush prints what the reader finds in your own files.
$(BUILD)/brush_test: brush_test/main.c $(BRUSH_SRC) | $(BUILD)
	gcc -std=gnu11 -O1 -g -fsanitize=address,undefined -Wall -Wextra -Wno-unused-parameter \
	    -I../Floodfill/Engine ../Floodfill/Engine/BrushCodec.c brush_test/main.c -lz -lm -o $@ 2>/dev/null || \
	clang -std=gnu11 -O1 -g -Wall -Wextra -Wno-unused-parameter \
	    -I../Floodfill/Engine ../Floodfill/Engine/BrushCodec.c brush_test/main.c -lz -lm -o $@

brush: $(BUILD)/brush_test
	python3 -I brush_test/make_samples.py $(BUILD)
	$(BUILD)/brush_test $(BUILD) $(BRUSHES)

# The imported brushes' library (Mac only: ImageIO reads the images).
# LIBRARY=path/to/Procreate's images BRUSHES=a.brush also checks that your
# own brushes find the images they name; both are only read.
LIBRARY_TEST_SRC := ../Floodfill/App/ImportedBrushes.swift ../Floodfill/Engine/BrushTip.swift

$(BUILD)/library_test: library_test/main.swift $(LIBRARY_TEST_SRC) $(BRUSH_SRC) | $(BUILD)
	clang -O2 -c ../Floodfill/Engine/BrushCodec.c -o $(BUILD)/BrushCodec.o
	$(SWIFTC) -O -D BRUSH_HARNESS -import-objc-header ../Floodfill/Engine/BrushCodec.h $(LIBRARY_TEST_SRC) library_test/main.swift \
	    $(BUILD)/BrushCodec.o -lz -o $@

library: $(BUILD)/library_test
	python3 -I brush_test/make_samples.py $(BUILD)
	LIBRARY="$(LIBRARY)" $(BUILD)/library_test $(BUILD) $(BRUSHES)

# Your own brushes drawn by the iPad's renderer, under Procreate's previews
# of them (a Mac with Metal): build/tips/*.png.
#   make tips LIBRARY=path/to/Procreate's images BRUSHES=a.brush
METAL_ENGINE := $(wildcard ../Floodfill/Engine/*.swift)

$(BUILD)/tip_preview: tip_preview/main.swift ../Floodfill/App/ImportedBrushes.swift $(METAL_ENGINE) $(BRUSH_SRC) | $(BUILD)
	for c in BrushCodec LayerInk; do clang -O2 -c ../Floodfill/Engine/$$c.c -o $(BUILD)/$$c.o || exit 1; done
	xcrun -sdk macosx swiftc -O -D BRUSH_HARNESS -suppress-warnings -import-objc-header ../Floodfill/Engine/Carnet-Bridging-Header.h \
	    $(METAL_ENGINE) ../Floodfill/App/ImportedBrushes.swift tip_preview/main.swift $(BUILD)/BrushCodec.o $(BUILD)/LayerInk.o -lz -o $@

$(BUILD)/default.metallib: $(wildcard $(SHADERS)/*) | $(BUILD)
	xcrun -sdk macosx metal -c $(SHADERS)/Kernels.metal -o $(BUILD)/Kernels.air
	xcrun -sdk macosx metallib $(BUILD)/Kernels.air -o $@

tips: $(BUILD)/tip_preview $(BUILD)/default.metallib
	$(BUILD)/tip_preview $(BUILD)/default.metallib "$(LIBRARY)" $(BUILD)/tips $(BRUSHES)

psd: $(BUILD)/psd_test
	$(BUILD)/psd_test
	psd_test/crosscheck.sh $(BUILD)/psd_test

# Ink coverage, color groups from Photoshop files, composites and print
# sizes (App/ProjectFiles.swift, plain Swift).
$(BUILD)/projectfiles: ../Floodfill/App/ProjectFiles.swift projectfiles/main.swift | $(BUILD)
	$(SWIFTC) -O ../Floodfill/App/ProjectFiles.swift projectfiles/main.swift -o $@

projectfiles: $(BUILD)/projectfiles
	$(BUILD)/projectfiles

# The guides' geometry (App/GuideGeometry.swift, plain Swift).
$(BUILD)/guide_test: ../Floodfill/App/GuideGeometry.swift guide_test/main.swift | $(BUILD)
	$(SWIFTC) -O ../Floodfill/App/GuideGeometry.swift guide_test/main.swift -o $@

guides: $(BUILD)/guide_test
	$(BUILD)/guide_test

test: $(BUILD)/guide_test $(BUILD)/media_test $(BUILD)/erase_test $(BUILD)/tip_test $(BUILD)/place_test $(BUILD)/stroke_test $(BUILD)/style_test psd brush
	$(BUILD)/guide_test
	$(BUILD)/style_test
	$(BUILD)/stroke_test
	OMP_NUM_THREADS=1 $(BUILD)/media_test
	$(BUILD)/erase_test
	$(BUILD)/tip_test
	$(BUILD)/place_test

run: all
	@for sc in $(SCENARIOS); do \
	    $(BUILD)/strokegen $$sc $(BUILD)/$$sc.dabs || exit 1; \
	    for sf in $(SURFACES); do \
	        $(BUILD)/run $(BUILD)/$$sc.dabs $$sf $(BUILD)/out/$${sc}_s$$sf || exit 1; \
	    done; \
	done
	python3 topng.py $(BUILD)/out

clean:
	rm -rf $(BUILD)
