# Imported brushes (Procreate `.brush`): not started here

The Imported brush menu, which imports Procreate brushes, is being built in
Carnet first. Its engine side is done there, on the branch
`claude/peaceful-euler-yttxv6` of laffan/carnet, in commit 7c93e27:
- the tool kind, the `k_tip` kernel and the tip functions in CarnetCore.h;
- the `.brush` and `.brushset` reader (Engine/BrushCodec.c);
- `BrushTip`;
- stroke files that record the tip;
- the harness tests.

The plan for the rest, and the notes for porting it here, are in Carnet's
`docs/imported-brushes.md`. Its last section, "Allscreen", lists what
differs in this app:
- **The marker's ink.** Here it is a flat, opaque line, so `k_tip` should
  write `markerPrintDensity(markerDensity(color), m)` into `stain.xyz`, as
  `k_marker` does.
- **File version.** Stroke files are already version 18 here, so imported
  strokes make version 19.
- **No scratch paper.** The Imported panel goes under the presets panel,
  where the scratch paper was.
- **Texture slots.** Check that `TEX_LAYER_INK` (10) and `TEX_LAYER_CLIP`
  (24) are not bound by `k_tip` or `k_invert`. The tip uses slots 26 and 27,
  and `BUF_TIP` 10.

The Procreate library images that built-in brushes name (for example
`Procreate_Library/Platypus_Shape.png`) belong to Procreate's maker. Keep
them out of the repository: `.gitignore` lists `ProcreateLibrary/` and
`Procreate_Library/`.
