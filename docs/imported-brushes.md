# Imported brushes (Procreate `.brush`, `.brushset`)

How Allscreen reads and draws brushes made for Procreate, what was measured to
get there, and what is left out. The README says how to use them.

## Procreate's images

Never commit Procreate's images, or bundle them with the app. They are Savage
Interactive's. A brush of the user's own carries its `Shape.png` and
`Grain.png`; one built into Procreate (Platypus, say) only names them:

```
bundledShapePath = "Procreate_Library/Platypus_Shape.png"
bundledGrainPath = "Procreate_Library/Sandpiper_Grain.png"
```

**Add Texture Library** (in the Import Brush sheet) copies a folder of those
images that the user has into `Application Support/ProcreateLibrary/<its
name>/`, left out of backups, and keeps a bookmark of the folder in
`Brushes/libraries.json` so **Reconnect** can copy it afresh without asking
where it is. Brushes added before it find their images then; **Remove**
deletes the copy, and brushes keep the images they found (each holds its
own). `.gitignore` ignores
`ProcreateLibrary/` and `Procreate_Library/`; for the harness, give a path
outside the repository (`LIBRARY=`).

How a name finds its file (`ImportedBrushes.resolve`):
- 862 of the 863 names in 630 brush files are exact paths in the library:
  `Procreate_Library/X.png`, `Classic_Library/X.png`, or a bare name at its
  top (`Brush-Preset-Hard.png`).
- One, `Dry-Acrylic-Wash`, has no extension; its file is a `.jpg`.
- Three names (`Wilsonia_*`) are in two folders with different pictures, so
  the folder decides first, then the name alone.

## Where things are

| Piece | File |
|---|---|
| Zip and bplist reader | `Allscreen/Engine/BrushCodec.c` |
| Settings to the engine's terms | `Allscreen/Engine/BrushTip.swift` |
| The library of brushes and images | `Allscreen/App/ImportedBrushes.swift` |
| The Import Brush sheet (add, try, import) | `Allscreen/App/ImportBrushSheet.swift` |
| The imported brushes in the sidebar | `CanvasViewController` (`rebuildImportedButtons`) |
| The brushes and their presets in the sidebar (`ToolArt.preview`, `PaperStrip`) | `Allscreen/App/ToolSidebar.swift` |
| How a dab is drawn (`tipFrame` .. `tipLay`) | `Allscreen/Shaders/CarnetCore.h` |
| `k_tip`; `k_invert` for the inverted brush | `Allscreen/Shaders/Kernels.metal` |
| The stroke's amount (`TEX_TIP_AMOUNT`), its serial | `Allscreen/Engine/Renderer.swift` |
| The brush in stroke files (version 19) | `Allscreen/Engine/StrokeDocument.swift` |

A brush is a folder in `Application Support/Brushes/`: `brush.json` (the tip
and every setting the file held, its sliders and, while it waits in the
Import Brush sheet, `staged`), `thumbnail.png`, and the images.
A staged brush is drawn as an imported one is (the sheet's paper uses the same
engine) but is not among the sidebar's; Import clears `staged` on the checked
ones and drops the rest from the app. The sheet can also drop a brush, a
section or a whole set from its list (`ImportedBrushes.delete`). The files
they were read from are never touched. The tip is
worked out again from the settings at each launch, so a better reading of them
reaches brushes already imported. A drawing keeps the tip's numbers with each
stroke and refers to the images by the brush's id.

In the sidebar, the brushes share one sheet of Carnet's scratch paper (`PaperStrip`),
torn along its top, right and bottom and as long as the list. Each is the
brush file's own thumbnail on it in the brush's color (`ToolArt.preview`),
darkened if it is too light to show on white. Every thumbnail has the same
frame, drawn at one scale, so fine brushes stay fine beside broad ones; the
stroke ends short of the paper's right edge and the rest runs off the screen.
The chosen brush's place is marked, and its settings, starting with its name,
lie on the paper under it. While it erases, its place is painted and the
stroke bare. A brush without a thumbnail has its name there. The paper
(`Assets.xcassets/Paper`) was cut by Carnet's `harness/paper_strip.cpp` with the
paper's own shader; it repeats without a seam.

**+** at the foot of a brush's settings keeps it with its Size and Opacity as a
preset (not its color: `ImportedBrushes.Preset`, in `Brushes/presets.json`).
The presets lie under the brushes on a sheet of paper of their own. Each is the
brush's thumbnail made as thick as its marks at that size: true up to 7 points,
then growing as the square root (`ToolArt.thickness`), since the largest marks
are hundreds of points across; and lighter the lower its opacity. A tap takes
the brush up with its sliders set so, its settings folded away; the preset the
brush in hand is set to is marked. A hold puts them in order or deletes them, and
a brush deleted takes its presets with it.

## Brush sets

The sheet uses the name and brush order from `brushset.plist` (XML or
binary). Missing lists fall back to ZIP order. Unlisted live brushes follow
the listed ones. Each `Sub01` belongs to the preceding tip in its own folder.
Reset copies never appear as extra brushes. The folder-labelled divider
stamps in Beat Tones and The Rusty Nib become section headings.

The app keeps a temporary, private archive under `Brushes/<uuid>.brushset`
while staged brushes still need it. The sheet saves each brush's settings
and Quick Look thumbnail. A pending entry records which archive and index
to read. Trying a brush extracts its embedded shape and grain, including
both tips of a dual brush. The app checks image bytes for possible duplicates.
Embedded images take priority over presets in a connected texture library.
A blank preset means no grain. A missing named shape or grain can still be
filled in by connecting the library later.

Import reads any remaining images for the checked brushes before discarding
the rest. If extraction fails, the selection remains available to edit.
Cancel discards the staged brushes. Neither action deletes the source file.
The app releases its copy once no staged brush needs it.

## What the settings mean

Procreate does not publish its format. These were measured on 630 brush files
against the images and each file's own preview (`QuickLook/Thumbnail.png`,
1060 x 324 at 264 ppi).

- **Polarity.** White is the paint, in shape and grain; `shapeInverted` and
  `textureInverted` turn it. The images' alpha hardly matters.
- **Shape orientation** adds the source turn to `shapeAngle` before the
  tip follows the stroke or the Pencil. For stroke direction, orientations
  1–4 give 0°, 180°, +90° and −90°. The azimuth frame reverses the quarter
  turns. The Rusty Nib's Fine Engraver Triple has three spots in one image.
  Its orientation of 4 puts the row across the path. Turning the tip leaves
  the three spots side by side even where the path bends. The brush library
  rebuilds the angle on load. Saved strokes keep their recorded angle.
- **Spacing** is `plotSpacing`^(2/3) of the tip's width (at least 0.3%):
  Meander's dashes in its preview (0.44 -> 0.58 of its tip) and the faint
  ripple in Platypus's (0.0017 -> about 1.5%) both fit it. The square root
  fitted Meander only, and put Platypus's dabs 4% apart, which drew bands
  across its strokes.
- **Size** comes from a slider as Procreate's: 1% to 100% runs from `minSize`
  to `maxSize`, 530 pixels across at a size of 1 (Platypus at its `paintSize`
  draws a bar about 348 px wide, as on an iPad in Procreate). Each brush
  keeps its own slider, starting at `paintSize`.
- **Azimuth** (`shapeAzimuth`) turns the shape with the Pencil's lean, a
  quarter turn on from the stroke's frame: the same hand gives Platypus's
  bar across both down and sideways strokes in Procreate, which the turn
  without it did not.
- **Grain movement.** Texturized grain stays on the page. For Moving
  grain, the current estimate of how far it moves with the tip is
  `mix(1 − movement, movement, 1 − textureZoom)`. This keeps fully
  rolling cropped grain fixed on the paper. Pipeline's 98% movement
  leaves specks rather than dragging them into long lines. In a Normal
  dual brush with wet paint, part of the texture travels with the
  bristles for half the nominal radius before its origin is updated.
- **Grain size.** Texturized: a grain pixel is `textureScale` / √2 pixels.
  Moving: the whole image is 256√2 · `textureScale` across, whatever its
  pixels, times (tip diameter / 264)^(1 − `textureZoom`). The second fits to
  about 5%, and does not explain brushes with movement 0.
- **Laying the stroke.** Procreate mixes a stroke into the canvas in the
  display's values (sRGB), not in light (its brushes' `blendGammaCorrect` is
  off). Carnet mixed in light and its strokes looked faded until it changed;
  here a stroke's cover already prints as sRGB darkness (`tipPrint`), so
  nothing changed.
- **Grain sampling.** A Moving grain is sampled at full size: averaged down
  to a small tip, a fine grain went flat grey, and Linear Burn and the like
  took nearly all of it (Inveresk drew thin lines). A Texturized grain is
  still averaged down.
- **Rendering modes.** The six combinations of `renderingMaxTransfer`,
  `renderingModulatedTransfer` and `renderingRecursiveMixing` in the library
  are Procreate's six rendering modes. The commonest (351 of 630: off, off,
  on) is its default, Light Glaze, and builds up under close dabs; reading
  it as a glaze that holds at each dab's level fitted the previews worse.
- **Opacity** starts at `paintOpacity` and uses the range from
  `minOpacity` to `maxOpacity`. With recursive mixing and no maximum
  transfer, we apply the maximum to each dab and cap the accumulated
  stroke at the normalized slider value. In the supplied 5.4.15 presets,
  51 of 60 such brushes with a maximum below 99% had peak preview alpha
  at least four 8-bit levels above their maximum. Inveresk is one. In
  other modes we apply the maximum to the whole stroke.
- **Bleed** (`dynamicsPressureBleed`): light pressure lets through only what is
  dense enough, past a floor of bleed × (1 − pressure), with an edge
  1 − bleed wide (at least 0.05). A full-bleed brush lays crisp, solid stamps,
  as its preview does. Fitted on the 131 bleed brushes: it took their darkness
  error from 0.32 to 0.14.
  With full bleed, zero spacing and Follow Stroke, stamps can overlap
  enough to fill the gaps between soft spots. For these image tips with
  a linear bleed curve, we blend two responses in proportion to the
  size sensitivity. The fixed-width contribution reaches 60% at ordinary
  Pencil pressure. The pressure-sized contribution continues linearly
  to full pressure. This keeps the Fine and Bold Engraver lines
  distinct at firm pressure. Custom curves and recorded strokes retain
  their own response.
- **`Reset/`** in a file is its author's reset point, not another brush.
- No grain named, or `Brush-Preset-Blank.png`, is no grain.

## How Procreate draws a stroke

Procreate's shaders are in the app as an unencrypted Metal library
(`ValkyrieMetal.metallib`); `xcrun metal-objdump -d` gives their LLVM IR,
with argument names. These parts of the drawing come from it, written afresh
here (`CarnetCore.h`); nothing of Procreate's is copied or shipped.

- **A dab** (`ValkyrieFragmentParticles`): the shape image's value s (turned
  if inverted); a Moving grain blended in (below); then
  `saturate(bleed · s + bleedOffset) × opacity` (`tipDab`).
- **The grain's blend** (`blendGrain`): first
  `G = saturate((contrast + 1)(g − 0.5) + brightness + 0.5)`, then
  `mix(s, blend(s, G), depth)` by `grainBlendMode` (Procreate's layer blend
  modes by number: 1 Multiply, 7 Subtract, 8 Linear Burn and so on;
  `tipBlendChannel`). The extended modes 27 Height and 28 Linear Height push
  the grain up through the shape: `saturate(12 · s · depth − G)`.
- **The stroke's amount** A at each pixel, raised by each dab a with flow t
  (`tipAmount`). By default `d = a·t`, A' = d + (1 − d) A: close dabs run up
  to full. Modulated (`renderingModulatedTransfer`) `d = a (1 − A) t`. A glaze
  (`renderingMaxTransfer`) raises A to `a·t` (modulated: `mix(A, t, a)`) and no
  further.
- **What shows** (`ValkyrieFragmentStrokeSynthesize`, `tipShown`): wet edges,
  `mix(A, 1 − |sin(4.5A) / 4.5A|, wetEdgesAmount)`; a Texturized grain blended
  into that, the same way, adding paint only where the stroke has some
  (`A + min(1, 63.75 A) · (more)`); with `alphaThreshold`, solid past
  `alphaThresholdAmount` and nothing short of it. The stroke's opacity goes on
  once, at the end: a stroke never passes it, however it goes back over
  itself, and the next stroke builds afresh.

The primary texture stores the coverage and stroke serial as two 16-bit
values. The serial guards both tips. A second texture holds the other
tip's coverage and the primary pigment strength. A new stroke ignores
any pixel that still carries an earlier serial.

A dual brush can cover a pixel completely before its second pass removes
some of that coverage. The original colour cannot be recovered from
an opaque pixel. Version 2 dual strokes save the pre-stroke stain on the
first hit from either tip, then composite against it as the amounts change.
The RGBA16Float texture is allocated on demand and adds 8 bytes per
canvas pixel, about 43 MiB at 2732 × 2048. If allocation fails the shader
uses the incremental path, which can lose detail under opaque passes.
Allscreen composites in print coverage and retains denser ink already on the page.

**Pattern layers.** A pattern's copies of a dab turn and mirror its tip with
them (`Dab.turn`), so strokes meet across the tile's edges. The grain does
not turn: it stays the canvas's, as the paper's tooth does for the pencil.

The 5.4.15 IPA exposes the Metal operations. The main executable is
encrypted. The shader inputs alone do not establish Procreate's rules for
placing and sizing dabs or converting raw Pencil samples to parameters.
The mappings below are estimates.

**Historical preview measurements.** Before the pressure and stamp changes,
one comparison of 615 preview strokes found a mean darkness error of 0.19
and correlation of 0.79. Those figures describe the earlier engine.

![Tip sheet](harness/imported.png)

The sheet (from `tip_test`, with shapes and grains it makes itself): a round
tip; a bar shape following the stroke; grain lying on the paper; grain dragged
with the tip; the stand-in grain; size and opacity from pressure, in a glaze.
(Not glazed, dabs that crowd run up to full, as in Procreate.)

## Pressure and stamp dynamics

Reimport a brush once if it was added before pressure curves were supported.
The previous reader discarded nested points. When the rest of the settings
and images match, the library adds the curves to the same entry. It keeps
the brush ID, name and sliders. Old strokes without the dynamics block
keep their previous response.

- `BrushCodec.c` follows the archive's `points` and `NS.objects` references.
  The endpoints come first. `TipCurve` sorts up to six knots by input,
  interpolates linearly and uses the identity for missing or invalid data.
  The overall curve feeds separate size, opacity, flow, bleed and grain
  depth curves on each brush. A negative opacity response lowers opacity
  as pressure rises. Inveresk has a response of −0.29.
- For size, the mapped input raised to the size sensitivity scales the
  diameter. Zero sensitivity keeps the diameter constant. Both placement
  and the GPU use the same size response. The two tips have separate paths.
- `TipDynamics.stamps` estimates the count as `1 + round(15 × shapeCount)`.
  Count, size, sideways and longitudinal jitter use a stable seed and
  distance along the stroke. We bin the resulting centres and radii. Flip
  and depth jitter vary per stamp. Moving grain offset jitter chooses a
  phase once per stroke. Splitting the path into batches preserves the
  random choices.
- Speed affects size, spacing and opacity. With `v` in reference pixels
  per second, a positive speed size and the spacing use `v / (v + 2400)`,
  and full pressure can still reach the selected diameter. A negative
  speed size `k` thins slow strokes at every pressure, by
  `1 + k / (1 + (v / 12000)^4)`. Ordinary drawing speeds stay close to
  `1 + k`, and grain that follows the brush size is scaled by that.
- Opacity (`tipOpacity` in `CarnetCore.h`) goes by the square of the
  mapped pressure. With `slow = 1 / (1 + (v / 4500)^4)`, a positive speed
  opacity `o` multiplies it by `1 − o (1 − slow)` and a negative one by
  `1 + o · slow`. In an unmodulated maximum transfer glaze a positive one
  instead adds `1.3 · o · slow` to the pressure before squaring, and is
  not a cut. A single brush with wet mix keeps linear pressure, as its
  dilution already responds to pressure.
- Pressure also changes the tip's transverse scale up to full roundness.
- The 36-number tip prefix precedes the optional second tip and its own
  dynamics. Version 2 groups four flags into one number to fit the speed
  and roundness parameters. Two complete tips still fit in 252 numbers.
  Version 3 has the same layout. It marks the opacity rule above and
  allows a negative speed size. Version 4 has the same layout too, and
  marks the start of a stroke described below. Strokes of earlier
  versions keep the responses they were drawn with.
  Earlier recordings retain their stored pressure, spacing and grain
  responses. The library rebuilds new tips from saved brush settings.

**How a stroke starts** (version 4). Strokes used to open with a full stamp
however light the touch, for two reasons. iOS gives a made-up force until
the Pencil's first reading arrives. The first dab was also drawn at zero
speed, which brushes that darken when slow (Classic Watercolor Wash) turned
nearly solid. In Procreate's demos a stroke opens light and narrow and
follows the force from there.

- `TouchdownForces` (used by `CanvasView`, imported brushes only) holds the
  first samples until a force has been read, for 20 samples at most, and
  never draws with the made-up one. Samples from before the first reading
  rise to it from zero. A tap waits up to 0.1 s after lifting for its
  forces. If no reading comes within 0.25 s of touchdown, the Pencil is
  taken to have no force sensor and iOS's value is used.
- `StrokeEngine` lays nothing until the tip leaves the touchdown point (6%
  of the radius, at least 1 px). The first dab then goes back at that point
  with the pressure, heading and speed the stroke moves off with. A tip
  held still marks after 0.12 s. A tap lays one dab at its peak pressure.
- Where a slow stroke is stronger (`BrushTip.strongerSlow`), dabs are drawn
  as if at 6000 px/s at first, fading with a time constant of 0.1 s, so the
  extra strength comes in along the stroke and not in its first dab.

`style_test` covers these rules. How a real Pencil's forces arrive can only
be checked on an iPad.

**How the speed and opacity rules were fitted.** Procreate draws every
preview along one stroke at a constant 5600 px/s, with pressure rising from
0.11 to 1 and falling again. We drew 520 of the built-in and Rusty Nib
brushes along it at matched widths and compared the darkness along the
stroke. The mean error fell from 0.207 to 0.191. 155 brushes improved by
more than 0.005 and 54 got worse. Single maximum transfer glazes with full
pressure opacity fell from 0.167 to 0.073. Of 183 brushes with neither
pressure nor speed opacity on the first tip, 181 moved by less than that.

One preview speed cannot show how a response changes with speed. That
comes from a single pair of demos of Classic Watercolor Wash at 20%, drawn
by the same hand in both apps. Carnet ignored negative speed size then, so
its stroke widths give the pressures (about 0.09, 0.36 and 0.91). At those
pressures Procreate's strokes are 0.36, 0.30 and 0.34 of the full width,
close to `1 + k` = 0.32 at all three speeds. The 4500, 12000 and 1.3 are
estimates from that pair. The dark light stroke rules out a multiplier on
opacity for this glaze. Brushes with a negative pressure opacity fit their
previews slightly worse than before.

Burnt edges, tapers, smoothing, colour dynamics, grain rotation, spacing
jitter, tilt dynamics and barrel roll still need work.

Procreate's previews lean the Pencil (`previewTiltEnabled`) by
`previewTiltAngleOffset`; with `shapeAzimuth` that turns the tip. Platypus's
bristle bar lies about 33° off across its preview stroke.

**Dual brushes.** A brush with a `Sub01/` folder draws a second brush:
`Sub01/Brush.archive` holds its settings, and `Sub01/Shape.png` and
`Grain.png` its images. Gagebrook, Inveresk and Platypus are dual brushes.
The second brush lays its own dabs at its own spacing, size and jitter,
along the same stroke, into an amount of its own (`TEX_TIP_AMOUNT2`).
`carnet::tipShownDual` combines the two as Procreate's `synthesizeStroke`
does:

- The first brush's wet edges and Texturized grain are applied first.
- The second brush is blended in by the first's `dualBlendMode`
  (`dualBlendModeExtended` when there), with the same per-channel blend
  modes as the grain (`blendSecondaryBrush`). Gagebrook uses Difference,
  which carves the second brush's terrazzo grain into the first. Inveresk
  uses Color Dodge, which darkens the first where the second has paint and
  leaves its gaps. Platypus uses Normal, the two together.
- Except in Normal, the result may not rise past the first brush's own
  amount wherever that is near nothing (Procreate's 63.75 rule), so the
  second brush only shows inside the first.

The second brush's size follows the same Size slider through its own
`minSize` and `maxSize` (a guess: Procreate's second-brush size rule is on
its CPU). Its opacity goes into each of its dabs; the stroke's opacity is
the first's. A brush imported before dual brushes were read must be
imported again to get its second brush; the library adds it to the entry
it has.

**Wet mix on white paper.** In the supplied Metal library,
`ValkyrieFragmentParticles` can modulate a deposit by sampled wetness.
With recursive mixing, pigment and accumulated coverage are separate.
`ValkyrieKernelSmudge` updates a reservoir of colour under the moving
brush, including pickup from the canvas.

For a wet primary with a secondary mask, coverage builds independently
of pigment strength. The estimated strength is
`1 − mix × (1 − p)^(1 + 5 × wetPressure)` with overall mapped pressure
`p`. Each primary deposit updates the strength by its share of the
coverage. Apply it after blending the two amounts. This keeps the mask
from overtaking a very diluted primary at low pressure. A maximum-transfer
Difference mask gets stronger with pressure to bring out Gagebrook's
terrazzo at the firm end.

Other wet brushes still dilute flow. For Normal dual brushes we carry
grain in short sections and add a second fixed sample to keep detail.
The result approximates streaks on white paper. Colour pickup, smearing
and a full reservoir simulation remain open.

**Moving grain in dual brushes** (version 5). In a wet Normal pair with
Multiply grain, closely spaced bristles can fill the paper at even the
lightest pressure. Limit angular scatter and give the stationary grain
sample more weight. On the accumulating primary, use the grain before
brightness adjustment to vary pigment pickup. Ease in the flow with the
tip's pressure response, leaving the secondary glaze visible. Everlasting
uses this combination.

Colour Dodge can fill the gaps in a deep grain as the two tips build up.
For a Linear Burn primary and a Hard Mix secondary, bring grain depth
closer to full as pressure rises and reduce flow according to the speed
opacity setting. A fast primary loses more paint. Inveresk uses this pair.
Both responses are estimates fitted to the pressure and speed demos.
Older strokes keep their recorded dynamics. These changes reuse the
existing grain samples and add no texture reads.

Pipeline combines its two tips with Divide. When both amounts are small,
their pressure responses can cancel. For modulated Divide masks, use a
flow floor that fades with pressure and increase the primary flow at
higher pressures. Both grain samples are magnified by 1.65. These and
the wet mask response are fitted estimates for the rendering modes.
No lookups by brush name are involved.

## Opening files from other apps

The imported types in `Info.plist` use the identifiers declared in
Procreate 5.4.15, `si.savage.procreate.brush` and
`si.savage.procreate.brushset`. Both Open In and **Add Brushes** send
the picked files to the same sheet.

## Checks

From `harness/`:
- `make brush BRUSHES=a.brush`: the reader; prints every setting.
- `make library LIBRARY=... BRUSHES=...`: the brush library, and that every
  image the brushes name is found. For a local test with multiple sets, use
  `make library LIBRARY=../../SourceLibrary 'BRUSHES=../../brushsets/*.brushset'`.
  This stages the sets together, reloads the sheet, imports the brushes and
  verifies their images after reopening.
- `make tips LIBRARY=... BRUSHES=...` (a Mac): strokes by the iPad's renderer
  under Procreate's previews. Don't commit the pictures. `TIP_STROKE=` a JSON
  list of the preview stroke's points (`{x, y, t, p}`, from your own copy of
  Procreate's `ValkyrieBrushThumbnailStroke.plist`) draws along the preview's
  own path. The Pencil leans as in the preview. Set `TIP_SAVED=1` to try
  a set with the size and opacity sliders the Import Brush sheet starts with.
- `TIP_BENCH='Fat Super Dry,Sumi E Watery,Fine Engraver Triple' make tips LIBRARY=../../SourceLibrary BRUSHES=../../brushsets/The_Rusty_Nib.brushset`
  measures offscreen drawing at the saved slider and at least 75% size.
  Each frame gets two 240 Hz samples. After a warmup stroke it reports
  mean and 95th percentile CPU encoding and GPU times over 120 frames.
  These timings exclude Pencil delivery and display latency. Prepared
  stamps use their rotated bounds for tile assignment. Each Metal tile
  computes the stamp transform and shape mip level once per dab, shared
  across the pixels of that tile.
- `build/tip_test`: the CPU mirror of the kernel, and Procreate's arithmetic.
- `metal_check/check.sh` (a Mac): imported strokes building up, undone and
  redrawn, through the iPad's renderer.

### Crosses and pressure demos

On a Mac with a tier-2 Metal device, run these from `harness/` with the
local test files beside the repository.

```sh
TIP_COMPARE=crosses make tips LIBRARY=../../SourceLibrary \
  BRUSHES='"../../test-brushes/Platypus 2.brush" ../../test-brushes/Inveresk.brush ../../test-brushes/Gagebrook.brush'
TIP_COMPARE=pressure make tips LIBRARY=../../SourceLibrary \
  BRUSHES='"../../test-brushes/Platypus 2.brush"'
```

The outputs are `build/tips/crosses.png` and `build/tips/pressure.png`.
The scripted strokes use a fixed seed, black ink and full opacity on a
2732 × 2048 canvas. They approximate the supplied JPEGs, which contain no
recorded pressure, azimuth or timing samples.

| Brush | Size | Nominal force | Horizontal speed in px/s |
|---|---:|---:|---:|
| Platypus | 29% | 0.28 | 3500 |
| Inveresk | 20% | 0.48 | 4200 |
| Gagebrook | 19.6% | 0.36 | 3500 |

The pressure demo uses Platypus at 29% with nominal forces of 0.03,
0.12, 0.18 and 0.50 and speeds of 1200, 2000, 3500 and 4800 px/s.
The script overrides exported slider values for these comparisons only.
For example, the Inveresk file stores about 3.5% size while the reference
says 20%. Gagebrook stores about 57% opacity.

### Four brush pressure and speed comparison

Use the following command from `harness/` for the matched Metal runs.

```sh
TIP_COMPARE=series TIP_SIZES=0.196,0.34555,0.20,0.29 \
  make tips LIBRARY=../../SourceLibrary \
  BRUSHES='../../test-brushes/Gagebrook.brush ../../test-brushes/Pipeline.brush ../../test-brushes/Inveresk.brush "../../test-brushes/Platypus 2.brush"'
```

Each file produces its own PNG. Without `TIP_SIZES` the series uses each
brush's saved slider. The nominal forces are 0.03, 0.095, 0.215 and 0.55.
Speeds are 900, 1800, 3000 and 4800 reference pixels per second. Each
stroke ramps up and varies slightly. The renderer processes the samples
in bursts of eight. Only compare revisions with identical inputs.
The original JPEGs were drawn by hand and have no timing or force data.

The offscreen test in `harness/metal_check/main.swift` also exercises
a Difference stroke over existing marks, undo, pressure-dependent wet
dilution and a full redraw. iPad performance and Pencil feel still need
device verification.
