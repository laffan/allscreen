// CarnetTypes.h
//
// Data layouts shared by three compilers:
//   * Swift (through Carnet-Bridging-Header.h, plain C)
//   * Metal Shading Language (Kernels.metal)
//   * the C++ verification harness in /harness (CARNET_HARNESS defined)
//
// Keep this file plain C: no C++ features, no arrays inside structs (Swift
// imports those as tuples), and only simd_* vector types so that the memory
// layout is identical on the CPU and the GPU.

#ifndef CARNET_TYPES_H
#define CARNET_TYPES_H

#if defined(CARNET_HARNESS)
#include "harness_simd.h"
#else
#include <simd/simd.h>
#endif

// ---------------------------------------------------------------------------
// Constants
// ---------------------------------------------------------------------------

#define CARNET_TOOL_INK      0
#define CARNET_TOOL_PENCIL   1
#define CARNET_TOOL_OIL      2
#define CARNET_TOOL_SPONGE   3   // drinks wet ink (k_inkDeposit), smears ink, paint and pencil
#define CARNET_STAMP_FILL    2.0f   // CarnetStampUniforms.ink for a Fill (see k_stamp)
#define CARNET_TOOL_MARKER   4   // Floodfill: a poster marker's flat, opaque line (k_marker)
#define CARNET_TOOL_IMPORTED 5   // a brush imported from Procreate: its tip and grain images stamped, the
                                 // ink laid dry into the stain (k_tip, CarnetTipParams)
#define CARNET_TIP_MIRRORED  8.0f // added to an imported dab's turn (Dab.turn) when it is a mirror image

#define CARNET_SURFACE_FLAT        0
#define CARNET_SURFACE_GRAPH       1
#define CARNET_SURFACE_WATERCOLOR  2
#define CARNET_SURFACE_DOT         3   // graph paper's stock, dot grid
// Or'd into any of the above: the same texture on nearly black slate stock.
#define CARNET_SURFACE_DARK_BIT    16
#define CARNET_SURFACE_TEXTURE(k)  ((k) & 15)
#define CARNET_SURFACE_IS_DARK(k)  (((k) & CARNET_SURFACE_DARK_BIT) != 0)
// Or'd in: a paper set in the canvas settings (Tint, Texture, Pattern),
// its fields packed in the bits above. The low bits still name the
// nearest of the four papers (flat, or watercolor for a rough texture),
// which the dry-time table goes by.
#define CARNET_SURFACE_CUSTOM_BIT  32
#define CARNET_SURFACE_IS_CUSTOM(k) (((k) & CARNET_SURFACE_CUSTOM_BIT) != 0)
// Texture 0 (smooth bristol) .. 127 (cold-press watercolor).
#define CARNET_SURFACE_GRAIN(k)    (((k) >> 6) & 127)
// CARNET_PATTERN_*, printed on the stock.
#define CARNET_SURFACE_PATTERN(k)  (((k) >> 13) & 7)
// Pattern spacing step 0..31: 0.5x * 8^(step / 30), so step 10 is 1x.
#define CARNET_SURFACE_SPACING(k)  (((k) >> 16) & 31)
// Tint: hue 0..63 round the color wheel, strength 0 (none) .. 15.
#define CARNET_SURFACE_HUE(k)      (((k) >> 21) & 63)
#define CARNET_SURFACE_TINT(k)     (((k) >> 27) & 15)

#define CARNET_PATTERN_NONE        0
#define CARNET_PATTERN_GRID        1   // quarter-inch graph rule
#define CARNET_PATTERN_DOT         2   // 5 mm dot grid
#define CARNET_PATTERN_LINES       3   // ruled lines, 7 mm apart
#define CARNET_PATTERN_ISOMETRIC   4   // triangles: vertical rule and rules at 30 degrees

// Simulation / dirty-region tile edge in pixels. Kernels that run over tile
// lists use one threadgroup of CARNET_TILE_SIZE x CARNET_TILE_SIZE per tile.
#define CARNET_TILE_SIZE     16

// Resolution of the oil brush paint buffer (brush-local space).
#define CARNET_BRUSH_RES     128

// Fine pixels per coarse ink cell. A 16 px tile holds 4 x 4 coarse cells.
#define CARNET_INK_COARSE    4

// Resource binding slots shared by Kernels.metal and Renderer.swift.
#define TEX_PAPER       0   // r = relief height, g = absorbency, b = albedo shading, a = printed rule
#define TEX_BASE        1   // rgb = dry reflectance under the wet paint on white paper, a = paper showing through
#define TEX_SURF        2   // r = pencil amount, g = burnish, b = dried paint height, a = paint relief - 1
#define TEX_OIL         3   // rgb = wet paint color, a = wet paint volume
#define TEX_INK         4   // fine ink (authoritative): rgb = suspended pigment, a = water depth
#define TEX_INK_NEXT    5   // fine ink pass output, copied back to TEX_INK
#define TEX_CFIELD      6   // coarse: rg = velocity (fine px / s), b = fibre moisture, a = puddle stir
#define TEX_CFIELD_NEXT 7
#define TEX_STAIN       8   // rgb = deposited ink optical density, a = light ink body (scattering)
#define TEX_DISPLAY     9   // composited sRGB image
#define TEX_BRUSH_IN    10  // brush paint: rgb = color, a = volume
#define TEX_BRUSH_OUT   11
#define TEX_CWATER      12  // coarse: r = mean water, g = wet fraction, b = mean absorbed, a = mean paint
#define TEX_CPAPER      13  // coarse: r = mean relief, g = mean absorbency, b = sizing (uneven drying)
#define TEX_BRUSH_INK_IN  14  // brush ink: rgb = carried pigment, a = carried water
#define TEX_BRUSH_INK_OUT 15
#define TEX_LEAD        16  // rgb = optical density of the pencil color laid here, a = share of the
                            // lodged ink a drying edge left that water can still lift
#define TEX_BRUSH_LEAD_IN  17  // sponge: rgb = density of the graphite it carries, a = graphite amount
#define TEX_BRUSH_LEAD_OUT 18
#define TEX_SOLUBLE     19  // r = share of the pencil laid here that water can dissolve (water-soluble leads)
#define TEX_SHIFT_SRC   20  // k_shiftLayer: a copy of one layer as it was before the move
#define TEX_SHIFT_DST   21  // k_shiftLayer: that layer, moved
// A piece floating over the canvas (lifted with the scissors, or a pasted
// image) before it is placed. Piece pixels, "zero is empty":
#define TEX_PIECE_BASE  22  // rgb = paint on black (base rgb - base a), a = how much it hides the paper
#define TEX_PIECE_SURF  23  // as TEX_SURF
#define TEX_PIECE_STAIN 24  // as TEX_STAIN
#define TEX_PIECE_LEAD  25  // rgb = as TEX_LEAD, a = as TEX_SOLUBLE
#define TEX_PIECE_MASK  26  // k_liftPiece: r = inside the drawn outline (antialiased)
#define TEX_PIECE_IMAGE 27  // k_pieceFromImage: the image, sRGB, premultiplied alpha
#define TEX_PIECE_TEAR  28  // k_placePiece, k_tear: r = how much of the piece is left after tearing (1: all)
#define TEX_PIECE_OIL   29  // wet paint, still workable: rgb = color x volume, a = volume
#define TEX_STAMP_FACE  30  // k_stamp: r = the stamp's rubber (1: raised, takes ink), face pixels
// k_composite in a layered scrap (CARNET_COMPOSITE_LAYERS): the other layers,
// flattened, sRGB with premultiplied alpha. They share their slots with
// two piece textures, which k_composite never binds.
#define TEX_LAYERS_UNDER 22
#define TEX_LAYERS_OVER  23
// k_composite with the open layer clipped: the clipping layer's ink (R8,
// over CarnetUniforms.layerClipRect). Shares its slot with a piece texture.
#define TEX_LAYER_CLIP   24
// k_tip (an imported brush): its tip's shape and its grain, r = how much
// paint passes (Procreate's own images, white the paint unless inverted).
// TEX_TIP_AMOUNT: how far the stroke has built up at each pixel, as
// Procreate keeps it, r = the stroke's serial << 16 | the amount (unorm16);
// a pixel tagged with another serial holds none of this stroke. They share
// their slots with the piece's mask, image and tearing, which k_tip never
// binds. A dual brush's second brush has its own three (its amount kept
// with pigment strength, guarded by the first serial), in the slots of the piece's pencil
// and wet paint and the stamp's face.
#define TEX_TIP_SHAPE   26
#define TEX_TIP_GRAIN   27
#define TEX_TIP_AMOUNT  28
#define TEX_TIP_AMOUNT2 25
#define TEX_TIP_SHAPE2  29
#define TEX_TIP_GRAIN2  30
#define TEX_TIP_BASE    31  // stain before a dual stroke

// Stored as one plus the archive blend mode. Zero means no second tip.
#define CARNET_TIP_NORMAL      1
#define CARNET_TIP_DIFFERENCE  7
#define CARNET_TIP_DODGE      10
#define CARNET_TIP_DIVIDE     27

#define BUF_UNIFORMS    0
#define BUF_DABS        1
#define BUF_TILES       2   // tile xy packed in a uint; dab kernels pair xy with a dab bit mask
#define BUF_WET_FLAGS   3   // one byte per dispatched tile (see CARNET_TILE_*)
#define BUF_TILE_DT     4   // float per canvas tile: seconds advanced this pass, 0 = not simulated
#define BUF_PIECE       5   // CarnetPieceUniforms
#define BUF_COUNT       6   // k_liftPiece: atomic count of lifted pixels that hold marks
#define BUF_TEAR        7   // CarnetTearUniforms
#define BUF_PIECE_WARP  8   // CarnetPieceWarp
#define BUF_STAMP       9   // CarnetStampUniforms
#define BUF_TIP         10  // CarnetTipParams (k_tip)
#define BUF_TIP2        11  // CarnetTipParams: a dual brush's second brush (k_tip)
#define BUF_TONE        12  // the open layer's tone (k_composite), see CARNET_TONE_FLOATS

// A layer's levels and threshold (the app's LayerTone) as the GPU takes
// them: the ink shown for each amount drawn, 0/255 ... 255/255, then
// 1 when they are to be used (0: the ink as drawn).
#define CARNET_TONE_STEPS  256
#define CARNET_TONE_FLOATS 257

// Per-tile feedback from the ink passes.
#define CARNET_TILE_WET      1   // surface water remains
#define CARNET_TILE_FLOWING  2   // carried by flow or a wet front advanced: step at full rate
#define CARNET_TILE_MOIST    4   // fibres still damp (coarse field)
#define CARNET_TILE_CHANGED  8   // something visible changed: recomposite

// k_oilBrushLoad / k_oilBrush / k_oilCanvas modes (CarnetUniforms.flags)
#define CARNET_EXCHANGE_OIL  0   // oil brush: paint + carried ink
#define CARNET_EXCHANGE_INK  1   // ink brush: mixes wet ink, drags wet paint
#define CARNET_EXCHANGE_SPONGE 2 // sponge: smears wet ink and paint, smudges pencil

// k_composite modes (CarnetUniforms.flags)
#define CARNET_COMPOSITE_VIEW   0   // on the current paper
#define CARNET_COMPOSITE_CLEAR  1   // on flat white, alpha = paint covering the paper (export)
#define CARNET_COMPOSITE_PAPER  2   // the current paper alone, as if every layer were empty (move preview)
// Or'ed with VIEW or PAPER for a layered scrap (one opened from a PSD): the
// open layer's marks as CLEAR makes them, laid as a transparent export
// lays them (ImageExport.whiteToAlpha) at CarnetUniforms.layerOpacity,
// between the paper's color with the layers under it (TEX_LAYERS_UNDER)
// and the layers over it (TEX_LAYERS_OVER). With PAPER: the paper and the
// layers under the open one only (the move preview's still part).
#define CARNET_COMPOSITE_LAYERS 4
// Or'ed with any mode, Floodfill's print look: the marks as flat ink, no
// light or relief (see carnet::printCoverage), how much of the paper
// they cover laid in CarnetUniforms.inkColor over canvasColor (the open
// color group's color over the canvas color, sRGB). With CLEAR: the
// coverage alone, as grey on white with alpha = coverage, which a
// transparent export turns into black at that alpha
// (ImageExport.whiteToAlpha).
#define CARNET_COMPOSITE_PRINT 8
#define CARNET_COMPOSITE_MODE(flags) ((flags) & 3)

// Floodfill's pattern layers (CarnetUniforms.patternParams.x; PatternRepeat
// in PatternRepeat.swift): how the tile repeats across the canvas.
#define CARNET_REPEAT_GRID    0   // side by side, in rows and columns
#define CARNET_REPEAT_BRICK   1   // each row offset by half a tile
#define CARNET_REPEAT_DROP    2   // each column offset by half a tile
#define CARNET_REPEAT_MIRROR  3   // each copy the mirror image of its neighbours
#define CARNET_REPEAT_RADIAL  4   // patternParams.y copies turned about patternParams.zw

#define CARNET_KERNEL_FLAG_FULL 1

// k_dryAll modes (CarnetUniforms.flags)
#define CARNET_DRY_ALL       0   // wet paint and ink dry
#define CARNET_DRY_INK_ONLY  1   // only the ink dries; wet paint stays wet (the scissors, placing)

// ---------------------------------------------------------------------------
// One brush/pencil contact sample on the stroke path, in canvas pixels.
// ---------------------------------------------------------------------------
typedef struct {
    simd_float2 pos;        // canvas pixel position of the contact centre
    simd_float2 dir;        // unit tangent of the stroke at this dab
    simd_float2 azimuth;    // unit vector, direction the pencil barrel leans
    // For imported brushes with dynamics, TipDynamics.stamps packs the
    // size, depth, flow, opacity and bleed inputs into pressure, altitude,
    // dt, reservoir and strokeTime respectively, after applying the curves.
    // Wet masked paint uses ds for pigment strength. Inverted strokes
    // retain the actual ds and dt for the eraser.
    float pressure;         // 0..1, already passed through the pressure curve
    float altitude;         // radians; pi/2 = pencil perpendicular to glass
    float dt;               // seconds since the previous dab of this stroke
    float ds;               // pixels travelled since the previous dab
    float speed;            // pixels / second (smoothed)
    float reservoir;        // 0..1 ink left in the brush (ink tool)
    float seed;             // per-stroke random number 0..1 (re-forms the brush)
    float strokeTime;       // seconds since the stroke began
    float travel;           // canvas pixels travelled since the stroke began
    float pad1;             // marker: seconds held; oil: its lift; imported brush: a pattern copy's turn
                            // (radians, plus CARNET_TIP_MIRRORED for a mirror image)
} CarnetDab;                 // 64 bytes

// ---------------------------------------------------------------------------
// Physical description of a drawing surface.
// ---------------------------------------------------------------------------
typedef struct {
    float relief;           // strength of paper grain in the lighting
    float tooth;            // how strongly grain gates dry media contact
    float absorbency;       // rate surface water soaks into the fibres
    float capacity;         // water the fibres hold before they saturate
    float tauDry;           // surface-tension threshold to wet dry paper
    float terrain;          // how strongly the paper relief steers water
    float capillary;        // moisture diffusion through the fibres
    float evaporation;      // surface water evaporation, depth units / s
    float edgeEvaporation;  // extra evaporation at wet edges (coffee ring)
    float settle;           // pigment settling rate, 1 / s
    float granulation;      // extra settling in paper valleys
    float moistureEvap;     // drying rate of water held in the fibres, 1 / s
    float mottle;           // uneven sizing: blotchy evaporation and settling
    float edgeTexture;      // fibre-scale irregularity of a wet front
    float resScale;         // canvas pixels per reference pixel (264 ppi)
    float swirl;            // eddies in a puddle that stir ink dropped in, px / s
    float frontRate;        // how fast a wet front advances onto dry paper (dry time), 1 = natural
    float feather;          // how strongly the fibres steer wet fronts and ink in water (branching)
    float padS1;
    float padS2;
} CarnetSurfaceParams;       // 80 bytes

// ---------------------------------------------------------------------------
// The active tool.
// ---------------------------------------------------------------------------
typedef struct {
    simd_float4 color;      // linear-light RGB reflectance, a = 1
    float radius;           // maximum contact radius in canvas pixels
    float load;             // 0..1 ink / paint carried by the brush
    int   kind;             // CARNET_TOOL_*
    float bristles;         // oil: number of bristles across the brush
    float water;            // ink: 0 = straight ink .. 1 = very dilute wash; pencil: 1 = water-soluble lead
    float presence;         // ink: 0 = smooth film .. 1 = strong hair marks
    float paintDensity;     // oil: 0 = soft paint that levels smooth .. 1 = stiff impasto
    float shape;            // sponge: outline, 0 = roughly round, 1 = roughly square, 2 = torn
    float erase;            // 1: the pencil and ink take away instead of laying down, the oil brush carries solvent
    float chisel;           // marker (Floodfill): 1 = a chisel nib following the pencil's lean, 0 = square across the stroke
    float hardness;         // pencil grade, 0 = 8B .. 1 = 6H (carnet::pencilGrade); below 0 the pencil
                            // as it was before grades (strokes older versions recorded)
    float padT3;
} CarnetToolParams;          // 64 bytes

// ---------------------------------------------------------------------------
// Uniform block passed (setBytes) to every compute kernel.
// ---------------------------------------------------------------------------
typedef struct {
    simd_int2 canvasSize;   // canvas texture size in pixels
    simd_int2 rectOrigin;   // origin of the dispatch rectangle
    simd_int2 rectSize;     // size of the dispatch rectangle
    int   dabCount;         // dabs in the dab buffer (batched tools)
    int   surfaceKind;      // CARNET_SURFACE_*
    float time;             // document seconds (turns the eddies in standing ink)
    float dt;               // seconds represented by this dispatch
    float pxPerMM;          // canvas pixels per millimetre of "paper"
    float seed;             // random seed for this dispatch
    simd_float4 light;      // xyz = unit vector towards the key light
    CarnetSurfaceParams surface;
    CarnetToolParams tool;
    CarnetDab dab;           // the single dab for per-dab kernels (oil)
    int   tileCount;        // number of tiles in the tile list
    int   flags;            // kernel specific
    int   coarseW;          // coarse ink grid size
    int   coarseH;
    simd_float2 paperOrigin; // canvas pixel offset of this canvas on the sheet
    float layerOpacity;     // k_composite with CARNET_COMPOSITE_LAYERS: the open layer's opacity
    float patternFade;      // k_paperInit: how faint the paper's printed pattern is (0 = as printed, 1 = gone)
    simd_float4 inkColor;   // k_composite with CARNET_COMPOSITE_PRINT: the ink's color (sRGB, a = 1)
    simd_float4 canvasColor; // k_composite with CARNET_COMPOSITE_PRINT: the canvas color under it (sRGB, a = 1)
    simd_float4 patternRect; // k_composite with CARNET_COMPOSITE_PRINT: a pattern layer's tile (canvas
                             // pixels: x, y, width, height); width 0 when the open layer is no pattern
    simd_float4 patternParams; // x = CARNET_REPEAT_*, y = radial copies, zw = the middle they turn about
    simd_float4 layerClipRect; // k_composite with CARNET_COMPOSITE_LAYERS, the open layer clipped by a
                               // clipping layer: that layer's ink (TEX_LAYER_CLIP) lies over x0, y0
                               // to x1, y1 (canvas pixels)
    simd_float4 layerClipParams; // x = 1: the open layer is clipped; y = how much of it shows where
                                 // the clipping layer has no ink (0.3 on screen, 0 in a picture)
    simd_float4 patternSlide; // k_composite, a pattern layer: xy = canvas pixels its tile is shown
                              // slid by with its design (read back by xy), while its frame is dragged
    simd_float4 background;   // k_composite with CARNET_COMPOSITE_PRINT: the background pattern on the
                              // canvas color, under every layer: x = CARNET_PATTERN_* (0: none), y = its
                              // spacing and z = half its rules' width (canvas pixels), w = its opacity.
                              // On screen only: left 0 for exports and thumbnails, and where it is an
                              // overlay (CarnetDisplayUniforms.overlay)
} CarnetUniforms;            // 416 bytes

// ---------------------------------------------------------------------------
// Uniforms for drawing the composited canvas into the view.
// ---------------------------------------------------------------------------
typedef struct {
    simd_float2 canvasSize;  // canvas pixels
    simd_float2 offset;      // drawable pixels of the canvas origin
    float scale;             // drawable pixels per canvas pixel
    float moving;            // 1 while the move tool drags the marks (textures 1 and 2 bound)
    simd_float2 shift;       // canvas pixels the marks are dragged by (while moving)
    float fold;              // 1 to draw a notebook page's fold down the middle
    float radius;            // drawable pixels of rounding at the canvas corners (0: square)
    float floating;          // 1 while a piece floats over the canvas (textures 3 to 6, and its
                             // tear in 8, bound)
    float backdrop;          // 1: the canvas holds marks only (on white, alpha = cover), laid
                             // over texture 7, a picture under the canvas (the background sheet)
    // Canvas pixel -> piece pixel while floating: (dot(axisX, p - center),
    // dot(axisY, p - center)) + size / 2.
    simd_float2 pieceCenter;
    simd_float2 pieceAxisX;
    simd_float2 pieceAxisY;
    simd_float2 pieceSize;
    // What shows past the canvas's edge (premultiplied): the gutter's
    // grey, or clear where the background sheet lies under the canvas.
    simd_float4 gutter;
    float print;             // 1: Floodfill's print look (CARNET_COMPOSITE_PRINT): while moving,
                             // the dragged marks (coverage as grey on white) laid in inkColor
    float layers;            // 1: a layered scrap; while moving, texture 12 (the layers over
                             // the open one, premultiplied) is laid over the dragged marks
    // The page turned on screen (cos, sin of the clockwise turn) about
    // turnPivot (drawable pixels): a drawable point is turned back by it
    // before anything else. Off when turn is (0, 0).
    simd_float2 turn;
    // The canvas's place in the view at zoom 1 (drawable pixels: x0, y0,
    // x1, y1). Zoomed in, the canvas is shown only inside it, so its edge
    // stays where it was. Off when x1 <= x0.
    simd_float4 frame;
    // A guide (a pasted image or cut marks held over the canvas to work
    // from, see Renderer.makeGuide): canvas pixel -> guide pixel as for
    // the floating piece; textures 9 (its base, as an image piece's) and
    // 10 (what tearing left of it). Shown at guideOpacity, and when
    // guideTint.w is 1 colored: its darks in guideTint.rgb (linear), its
    // lights white.
    simd_float2 guideCenter;
    simd_float2 guideAxisX;
    simd_float2 guideAxisY;
    simd_float2 guideSize;
    simd_float4 guideTint;
    float guide;             // 1: a guide is shown
    float guideOpacity;
    simd_float2 turnPivot;
    // The floating piece's color and repeats, as CarnetPieceUniforms'.
    simd_float4 pieceTint;
    simd_float2 pieceStepX;
    float pieceHue;
    float pieceWarp;
    simd_int4 pieceGrid;
    simd_float2 pieceStepY;
    float pieceJitter;       // the copies' random turns and sizes, as CarnetPieceUniforms' jitter
    float pieceJitterReach;
    // With `print`: the open group's color (sRGB), which the dragged
    // marks and a floating piece are shown in; a = the opacity of the
    // dragged marks.
    simd_float4 inkColor;
    // The background pattern as an overlay, over the layers, the guide and
    // a floating piece: as CarnetUniforms.background. Left 0 for thumbnails.
    simd_float4 overlay;
} CarnetDisplayUniforms;      // 288 bytes

// ---------------------------------------------------------------------------
// Floodfill: the other layers of a project, composed on the GPU into the
// layers under and over the open one (TEX_LAYERS_UNDER, TEX_LAYERS_OVER).
// Each layer's ink is kept as coverage (R8) cropped to where it has any.
// v_layerInk / f_layerInk draw one such texture as a quad over `rect`
// (x0, y0, x1, y1 target pixels; the texture's pixel (0, 0) is at its top
// left), `color.rgb` x coverage x `color.a`, premultiplied: blended
// "over" into a group's color, or with color 1 as ink over ink into a
// group's gathered coverage (1 - (1 - a)(1 - b)).
// ---------------------------------------------------------------------------
typedef struct {
    simd_float4 rect;
    simd_float4 color;
    simd_float2 target;      // the target's width and height (pixels)
    simd_float2 unused;
} CarnetLayerInkUniforms;     // 48 bytes

// f_layerClip: a clipped layer's ink (texture 0, over `rect`) where the
// layer clipping it has ink (texture 1, its top left at `color.xy`,
// canvas pixels), and `color.z` of it where that has none (0, or 0.3 for
// an open picture layer): into a texture the clipped layer's size.
// `target` is that size; `unused` is the clipped ink's own top left on
// the canvas.

// f_layerTone: a layer's ink (texture 0, over `rect`) through its tone
// (buffer 1: CARNET_TONE_FLOATS), into a texture its size.

// k_inkTake: the open layer's coverage (the alpha of a CLEAR composite in
// TEX_DISPLAY) from canvas pixel (rect.x, rect.y) on, into TEX_LAYER_INK
// (R8). The slot is TEX_BRUSH_IN's, which no kernel binding this one uses.
#define TEX_LAYER_INK 10

// ---------------------------------------------------------------------------
// A piece being lifted or placed (k_liftPiece, k_pieceFromImage,
// k_placePiece). Canvas pixel p (continuous) -> piece pixel
// (dot(axisX, p - center), dot(axisY, p - center)) + size / 2.
// ---------------------------------------------------------------------------
typedef struct {
    simd_float2 center;      // canvas pixels where the piece's centre lands
    simd_float2 axisX;
    simd_float2 axisY;
    simd_float2 size;        // piece pixels
    simd_int2 origin;        // k_liftPiece: canvas pixel of piece pixel (0, 0)
    int   taps;              // k_placePiece: n x n samples per canvas pixel (shrinking)
    int   image;             // 1: only TEX_PIECE_BASE holds anything (a pasted image)
    // Where it is placed or shown (k_placePiece, k_pieceRaster): its
    // color turned by `hue` (turns) and tinted (rgb sRGB, a = how far),
    // see carnet::pieceAdjusted; and repeated in a grid of copies,
    // columns grid.x...grid.z and rows grid.y...grid.w, copy (i, j) laid
    // i * stepX + j * stepY piece pixels from the piece, plus its offset
    // in CarnetPieceWarp when `warp` > 0 (the longest offset, piece pixels;
    // see carnet::pieceCopiesAt; grid all zero: the piece alone). Each
    // copy may also be turned, sized and tinted at random: `jitter` is
    // seed * 4 + flags (1 turned, 2 sized; 0 with no seed: none, see
    // carnet::pieceCopyJitter, and CarnetPieceWarp for the turns' pivot,
    // how far they size and the tints), and `jitterReach` how far past
    // its box a copy so turned and sized can reach (piece pixels).
    simd_float4 tint;
    simd_float2 stepX;
    float hue;
    float warp;
    simd_int4 grid;
    simd_float2 stepY;
    float jitter;
    float jitterReach;
} CarnetPieceUniforms;        // 112 bytes

// How the copies differ from one another (BUF_PIECE_WARP, and buffer 1
// of f_display). `offset`: each copy's offset from its place on the grid
// (piece pixels), row by row from the grid's first column and row, read
// only when the piece's `warp` is above zero. The rest is read only when
// the piece's `jitter` is set (see carnet::pieceCopyJitter): `pivot`, the
// piece pixel each copy turns and sizes about (the middle of the frame
// the copies are spaced by); `scale`, how much larger or smaller a copy
// may be (a share of its size, Scale); and `tints`, the first
// `tintCount` of which the copies pick from at random (Tint; rgb sRGB,
// w how far, as CarnetPieceUniforms' tint; none: each keeps the piece's).
#define CARNET_PIECE_COPIES_MAX 400
#define CARNET_PIECE_TINTS_MAX 16
typedef struct {
    simd_float2 offset[CARNET_PIECE_COPIES_MAX];
    simd_float4 tints[CARNET_PIECE_TINTS_MAX];
    simd_float2 pivot;
    float scale;
    int   tintCount;
} CarnetPieceWarp;            // 3472 bytes

// ---------------------------------------------------------------------------
// The tear tool (k_tear): one stretch of a pull from a to b (x, y and the
// tool's radius, tear units) over piece pixels [rect.x, rect.z) x
// [rect.y, rect.w). Piece pixel q is at tear point (q + 0.5 + origin) / unit.
// ---------------------------------------------------------------------------
typedef struct {
    simd_float4 a;
    simd_float4 b;
    simd_float2 origin;
    float unit;
    float scale;      // size of the edge's wander and fibres (1: as usual)
    simd_int4 rect;
} CarnetTearUniforms;          // 64 bytes

// ---------------------------------------------------------------------------
// A rubber stamp pressed on the page (k_stamp). Canvas pixel p -> face
// pixel (dot(axisX, p - center), dot(axisY, p - center)) + size / 2, as for
// a piece; the face is TEX_STAMP_FACE. See carnet::stampCover for the look
// (flat: ink, tilt and seed are Carnet's and no longer change the print).
// ---------------------------------------------------------------------------
typedef struct {
    simd_float2 center;      // canvas pixels: the middle of the face
    simd_float2 axisX;
    simd_float2 axisY;
    simd_float2 size;        // face pixels
    simd_float4 density;     // rgb: the ink's optical density at full strength, a: its scattering body
    simd_float2 tilt;        // how the press leans across the face (pressure change per unit of uv)
    float ink;               // 0..1: how much ink the rubber took up from the pad; above 1
                             // (CARNET_STAMP_FILL), Floodfill's Fill: the face is a mask laid
                             // flat as dry ink, no rubber, spill or grit
    float seed;              // 0..1, new for each press
    float refScale;          // canvas pixels per reference (264 ppi) pixel
    float faceScale;         // face pixels per reference pixel
    float stampPad0;
    float stampPad1;
} CarnetStampUniforms;        // 80 bytes

// ---------------------------------------------------------------------------
// An imported brush's tip (k_tip): Procreate's Brush Studio settings as
// read from the brush file (BrushTip.swift), in the engine's terms. Each
// dab stamps the shape image, turned and sized, and the grain image lets
// paint through it. See carnet::tipDab and carnet::tipShown for how each is used.
// ---------------------------------------------------------------------------
typedef struct {
    float sizePressure;      // 0: pressure leaves the size .. 1: size follows pressure from minSize
    float minSize;           // share of the full size at no pressure
    float opacity;           // the stroke's most opacity, 0..1
    float opacityPressure;   // as sizePressure, for opacity
    float rotation;          // -1..1: how far the tip turns with the stroke's heading (-1 against it)
    float angle;             // radians: the tip's own turn
    float azimuth;           // 1: the tip turns with the Pencil's lean instead of the stroke
    float scatter;           // each dab turned at random, up to this share of a half turn
    float jitter;            // dabs strewn across the stroke, share of the tip's diameter
    float shapeInvert;       // 1: the shape image's dark is the paint
    float hasShape;          // 0: no image (Procreate's own, not in the file): a round tip
    float hardness;          // the round tip's edge, 0 soft .. 1 hard
    float grainDepth;        // 0: the grain shows not at all .. 1: fully
    float grainScale;        // canvas pixels per grain image pixel
    float grainMovement;     // 0: the grain lies on the paper .. 1: it is dragged along with the tip
    float grainInvert;       // 1: the grain image's dark lets the paint through
    float hasGrain;          // 0: no image: a stand-in grain from noise (when grainDepth > 0)
    float flipX;             // 1: the shape mirrored across
    float flipY;             // 1: the shape mirrored along
    float roundness;         // the tip squashed across, 1 = as drawn .. 0.05
    float grainBlend;        // how the grain goes into the shape: Procreate's blend mode, by the
                             // brush file's numbers (carnet::tipBlendChannel)
    float grainContrast;     // the grain's contrast (0: as drawn), and its brightness
    float grainBrightness;
    float flow;              // each dab's share of the way to full (Procreate's Flow)
    float flowPressure;      // as sizePressure, for the flow
    float maxTransfer;       // 1: a dab raises the stroke to its own amount and no further (glazes)
    float modulated;         // 1: a dab's share goes by what the stroke has yet to cover
    float wetEdges;          // the stroke's middle held back from its edges, 0..1
    float texturized;        // 1: the grain lies on the paper and goes into the whole stroke;
                             // 0: into each dab (it moves with grainMovement)
    float bleedPressure;     // light pressure lets only the shape's and grain's light through
    float opacityJitter;     // each dab's opacity lowered at random, up to this share
    float serial;            // the stroke, 1..65535: k_tip's amounts from other strokes count as none
    float alphaThreshold;    // -1: none; else the stroke is solid where it shows more than this
    float sizeJitter;        // each dab made smaller at random, up to this share
    float sizeScale;         // the tip's size to the tool's (a dual brush's second; 0 as 1)
    float dualMode;          // 0: one brush; else a dual brush, its second combined with the first
                             // by Procreate's blend mode dualMode - 1 (carnet::tipShownDual)
    float secondPass;        // BUF_TIP: 1 these dabs are the second brush's, 0 the first's;
                             // BUF_TIP2: 1, its opacity going into each of its dabs
    float speedOpacity;      // above 0 fast strokes lay fainter dabs, below 0 slow ones do
    float speedFull;         // speed scale in canvas pixels per second
    simd_float2 grainSize;   // grain image pixels
    simd_float2 shapeSize;   // shape image pixels
    float dynamics;          // 0 legacy, 1 pressure channels, 2 wet masks and rolling grain,
                             // 3 opacity and speed as in tipOpacity
    float depthJitter;
    float depthMinimum;
    float flipJitterX;
    float flipJitterY;
    float wetMix;
    float roundnessMinimum;  // minimum transverse scale under pressure
    float dabOpacity;        // primary recursive deposit before buildup
    simd_float2 grainOffset; // offset in grain tiles, fixed for the stroke
} CarnetTipParams;

// ---------------------------------------------------------------------------
// Default tuning. Used by Swift and by the harness; never by Metal code.
// ---------------------------------------------------------------------------
#if !defined(__METAL_VERSION__)

static inline CarnetSurfaceParams CarnetPaperSurface(int kind)
{
    CarnetSurfaceParams p;
    kind = CARNET_SURFACE_TEXTURE(kind);   // dark stock handles like light
    if (kind == CARNET_SURFACE_DOT || kind == CARNET_SURFACE_GRAPH) {
        // Uncoated 90 gsm paper: smooth, thirsty, fibrous. Ink feathers a
        // little, soaks in fast and leaves a damp halo.
        p.relief          = 0.30f;
        p.tooth           = 0.55f;
        p.absorbency      = 1.10f;
        p.capacity        = 0.60f;
        p.tauDry          = 0.26f;
        p.terrain         = 0.22f;
        p.capillary       = 0.040f;
        p.evaporation     = 0.15f;
        p.edgeEvaporation = 4.0f;
        p.settle          = 0.15f;
        p.granulation     = 0.5f;
        p.moistureEvap    = 0.30f;
        p.mottle          = 0.75f;
        p.edgeTexture     = 0.60f;
    } else if (kind == CARNET_SURFACE_WATERCOLOR) {
        // 300 gsm cold-press cotton: strong tooth, internally sized so it
        // drinks water but holds it near the surface.
        p.relief          = 1.00f;
        p.tooth           = 1.00f;
        p.absorbency      = 0.55f;
        p.capacity        = 1.40f;
        p.tauDry          = 0.22f;
        p.terrain         = 0.55f;
        p.capillary       = 0.060f;
        p.evaporation     = 0.11f;
        p.edgeEvaporation = 5.0f;
        p.settle          = 0.12f;
        p.granulation     = 2.5f;
        p.moistureEvap    = 0.18f;
        p.mottle          = 0.80f;
        p.edgeTexture     = 0.50f;
    } else {
        // Flat white: smooth hard-sized bristol. Ink sits on top as a bead,
        // pools, and dries slowly with a darker rim.
        p.relief          = 0.18f;
        p.tooth           = 0.40f;
        p.absorbency      = 0.18f;
        p.capacity        = 0.35f;
        p.tauDry          = 0.34f;
        p.terrain         = 0.12f;
        p.capillary       = 0.010f;
        p.evaporation     = 0.13f;
        p.edgeEvaporation = 6.0f;
        p.settle          = 0.06f;
        p.granulation     = 0.3f;
        p.moistureEvap    = 0.40f;
        p.mottle          = 0.75f;
        p.edgeTexture     = 0.50f;
    }
    p.resScale = 1.0f;
    // Eddies in a puddle: ink dropped into standing water wanders through
    // it before the water soaks in.
    p.swirl = 25.0f;
    p.frontRate = 1.0f;
    p.feather = 1.0f;
    p.padS1 = p.padS2 = 0.0f;
    return p;
}

// The paper's physics. A paper set in the canvas settings handles as the
// bristol and the cold-press sheet mixed by its texture.
static inline CarnetSurfaceParams CarnetDefaultSurface(int kind)
{
    if (!CARNET_SURFACE_IS_CUSTOM(kind)) return CarnetPaperSurface(kind);
    CarnetSurfaceParams a = CarnetPaperSurface(CARNET_SURFACE_FLAT);
    CarnetSurfaceParams b = CarnetPaperSurface(CARNET_SURFACE_WATERCOLOR);
    float t = (float)CARNET_SURFACE_GRAIN(kind) / 127.0f;
    float* pa = (float*)&a;
    const float* pb = (const float*)&b;
    for (unsigned i = 0; i < sizeof(CarnetSurfaceParams) / sizeof(float); ++i) pa[i] += (pb[i] - pa[i]) * t;
    return a;
}

// Dry time: drying sped up (k > 1) or slowed (k < 1). Water evaporates and
// soaks in, the fibres pass it on and dry, and pigment settles k times as
// fast. Flow, mixing and eddies inside the wet area keep their pace, so a
// slower drying wash stays workable for longer. Wet fronts advance onto dry
// paper at frontRate: slowed far more steeply than k, because a wash that
// stays deep keeps spilling. Measured on a broad water stroke (k from 1
// down to 0.02), its widest wet area then stays within -15% .. +50% of
// the natural one; with frontRate = k it covered the whole test canvas.
static inline CarnetSurfaceParams CarnetSurfaceDrying(CarnetSurfaceParams p, float k)
{
    p.evaporation  *= k;
    p.absorbency   *= k;
    p.moistureEvap *= k;
    p.capillary    *= k;
    p.settle       *= k;
    float k2 = k * k;
    p.frontRate    *= k >= 1.0f ? k : 0.003f + 0.997f * k2 * k2 * k2;
    return p;
}

#endif // !__METAL_VERSION__

#endif // CARNET_TYPES_H
