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

**Add Procreate Library…** copies a folder of those images that the user has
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
  `textureInverted` turn it. Grains blended with Subtract (`grainBlendMode` 7)
  come out the other way round. The images' alpha hardly matters.
- **Spacing** is the square root of `plotSpacing`.
- **Grain movement.** `textureApplication` 1 is Texturized: the grain lies
  still on the paper. 0 is Moving, where `textureMovement` 1 also lies still
  and 0 is dragged with the tip.
- **Grain size.** Texturized: a grain pixel is `textureScale` / √2 pixels.
  Moving: the whole image is 256√2 · `textureScale` across, whatever its
  pixels, times (tip diameter / 264)^(1 − `textureZoom`). The second fits to
  about 5%, and does not explain brushes with movement 0.
- **Build-up.** Each dab covers its share (shape × grain) of what shows, up to
  the stroke's opacity. The share is counted in print cover (`printInk`), and
  the ink is the marker's (`markerPrintDensity`), so a dab prints as it
  covers. (Carnet's ink is seen as light through it, so there the share is of
  the light.) Keeping only the densest dab, as the first version did, drew
  strokes far too pale: mean darkness 0.28 where the previews have 0.83.
  Building up halves the error (0.40 to 0.24).
- **Pattern layers.** A pattern's copies of a dab turn and mirror its tip with
  them (`Dab.turn`), so strokes meet across the tile's edges. The grain does
  not turn: it stays the canvas's, as the paper's tooth does for the pencil.
- **`Reset/`** in a file is its author's reset point, not another brush.
- No grain named, or `Brush-Preset-Blank.png`, is no grain.

![Tip sheet](harness/imported.png)

The sheet (from `tip_test`, with shapes and grains it makes itself): a round
tip; a bar shape following the stroke; grain lying on the paper; grain dragged
with the tip; the stand-in grain; size and opacity from pressure.

Not read: the brush's own size (the app's six sizes are used), wet mix, wet
and burnt edges, dual brushes, tapers, smoothing, colour dynamics, grain
brightness, contrast and rotation, the other blend modes, `shapeCount`, and
tilt, roll and speed dynamics. Platypus is a wet-mix brush with burnt edges,
so its body is more broken up here than in Procreate.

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
  under Procreate's previews. Don't commit the pictures.
- `build/tip_test`: the CPU mirror of the kernel.

The measurements above were made in Carnet, whose copy of this document this
follows.

Not tried: a real iPad and Pencil, its speed there (Platypus lays a dab every
4% of its width), and a side-by-side with Procreate itself.
