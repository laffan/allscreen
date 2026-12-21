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

**Add Texture Library…** copies a folder of those images that the user has
into `Application Support/ProcreateLibrary/`, left out of backups. Brushes
imported before it find their images then. `.gitignore` ignores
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
| The sidebar's menu | `Allscreen/App/ImportedPanel.swift` |
| How a dab is drawn (`tipFrame` .. `tipLay`) | `Allscreen/Shaders/CarnetCore.h` |
| `k_tip`; `k_invert` for the inverted brush | `Allscreen/Shaders/Kernels.metal` |
| The stroke's amount (`TEX_TIP_AMOUNT`), its serial | `Allscreen/Engine/Renderer.swift` |
| The brush in stroke files (version 19) | `Allscreen/Engine/StrokeDocument.swift` |

A brush is a folder in `Application Support/Brushes/`: `brush.json` (the tip
and every setting the file held), `thumbnail.png`, and the images. The tip is
worked out again from the settings at each launch, so a better reading of them
reaches brushes already imported. A drawing keeps the tip's numbers with each
stroke and refers to the images by the brush's id.

## What the settings mean

Procreate does not publish its format. These were measured on 630 brush files
against the images and each file's own preview (`QuickLook/Thumbnail.png`,
1060 x 324 at 264 ppi).

- **Polarity.** White is the paint, in shape and grain; `shapeInverted` and
  `textureInverted` turn it. The images' alpha hardly matters.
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
- **Grain movement.** `textureApplication` 1 is Texturized: the grain lies
  still on the paper. 0 is Moving, where `textureMovement` 1 also lies still
  and 0 is dragged with the tip.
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
- **Opacity** comes from a slider as Procreate's, from `minOpacity` to
  `maxOpacity`, starting at `paintOpacity` (the previews, drawn at full, pay
  it no mind; one brush has it at 0, which starts full here).
- **Bleed** (`dynamicsPressureBleed`): light pressure lets through only what is
  dense enough, past a floor of bleed × (1 − pressure), with an edge
  1 − bleed wide (at least 0.05). A full-bleed brush lays crisp, solid stamps,
  as its preview does. Fitted on the 131 bleed brushes: it took their darkness
  error from 0.32 to 0.14.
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

Allscreen keeps A for the stroke being drawn in `TEX_TIP_AMOUNT` (16 bits,
tagged with the stroke's serial, so another stroke's A counts as none), and
prints the stroke into the stain as it now shows. The share is counted in
print cover (`printInk`): what was printed before the stroke is worked back
out from what it shows now, `1 − (1 − m)(1 − now) / (1 − was)` (`tipLay`), so
the result is the same however the dabs are batched. The ink is the marker's
(`markerPrintDensity`), so it prints as it covers; it goes on dry, and denser
ink already there stays (`tipPrint`). (Carnet's ink is seen as light through
it, so there the share is of the light; the two draw the same stroke.)

**Pattern layers.** A pattern's copies of a dab turn and mirror its tip with
them (`Dab.turn`), so strokes meet across the tile's edges. The grain does
not turn: it stays the canvas's, as the paper's tooth does for the pencil.

Worked out on Procreate's CPU, so not in the shaders: where dabs go, their
size, opacity and flow by pressure, and bleed's two numbers. Those are read
from the settings as above, and checked against the previews.

**Against the previews** (615 brushes, the preview's own stroke, mean
darkness of what each draws): the first version's error was 0.24
(correlation 0.63); this one's is 0.19 (0.79). Plain brushes come within a
few percent. What is left is mostly wet mixing (its previews are darker and
smoother), dual brushes, and how large the preview's tip is, which no one
rule gives.

![Tip sheet](harness/imported.png)

The sheet (from `tip_test`, with shapes and grains it makes itself): a round
tip; a bar shape following the stroke; grain lying on the paper; grain dragged
with the tip; the stand-in grain; size and opacity from pressure, in a glaze.
(Not glazed, dabs that crowd run up to full, as in Procreate.)

Not read: wet mix
(dilution, charge, attack, pull, grade), burnt edges, dual brushes, tapers,
smoothing, colour dynamics, grain rotation, `shapeCount`, size and spacing
jitter, and tilt, roll and speed dynamics. Platypus is a wet-mix brush with
burnt edges, so its body is more broken up here than in Procreate.

Procreate's previews lean the Pencil (`previewTiltEnabled`) by
`previewTiltAngleOffset`; with `shapeAzimuth` that turns the tip. Platypus's
bristle bar lies about 33° off across its preview stroke.

Still open: dual brushes. Gagebrook, Inveresk and Platypus each draw a
second brush (`Sub01/`) with its own shape, grain, spacing and jitter, which
Procreate keeps in a channel of its own and blends into the first when it
shows the stroke. Gagebrook's chip-like flecks in Procreate look like its
second brush's grain. Platypus's streaks along the motion may come from
there or from its wet mix's pull. Dragging the grain less or more made
little difference against the previews.

## Opening files from other apps

`Info.plist` declares types of our own for the two extensions. Procreate's own
type identifiers are not published. If it exports them, the share sheet may
not offer Allscreen for its files until they are added to `LSItemContentTypes`
(read them on an iPad, from a shared file's `typeIdentifier`). **Import
Brush…** goes by extension and needs neither.

## Checks

From `harness/`:
- `make brush BRUSHES=a.brush`: the reader; prints every setting.
- `make library LIBRARY=... BRUSHES=...`: the brush library, and that every
  image the brushes name is found.
- `make tips LIBRARY=... BRUSHES=...` (a Mac): strokes by the iPad's renderer
  under Procreate's previews. Don't commit the pictures. `TIP_STROKE=` a JSON
  list of the preview stroke's points (`{x, y, t, p}`, from your own copy of
  Procreate's `ValkyrieBrushThumbnailStroke.plist`) draws along the preview's
  own path; the Pencil leans as in the preview.
- `build/tip_test`: the CPU mirror of the kernel, and Procreate's arithmetic.
- `metal_check/check.sh` (a Mac): imported strokes building up, undone and
  redrawn, through the iPad's renderer.

Not tried: a real iPad and Pencil, its speed there (Platypus lays a dab every
4% of its width), and a side-by-side with Procreate itself.

The measurements above were made in Carnet, whose copy of this document this
follows.
