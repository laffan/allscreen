# Allscreen

An iPad app (Swift + Metal) for drawing and laying out designs for screen printing. Each design is a project of up to five colour groups, one per screen. Every mark is drawn in black ink, and the group it is in gives its colour. Export gives the print shop a film for each screen.

Allscreen started as a fork of [Carnet](https://github.com/laffan/carnet), a painting app, and keeps Carnet's wet-media engine. Its ink, pencil and paint still flow, pool and drag as they do there, but every mark now prints as one flat, opaque ink. How the engine works is in [docs/ENGINE.md](docs/ENGINE.md) (Carnet's notes, kept as they were).

**Status:** the app has not yet been built with Xcode or run on an iPad. All of its Swift type-checks on Linux against stub Apple modules, and the engine's C++ harness tests pass (see [Verification](#verification)). The first Xcode build may still turn up errors that the stubs can't catch.

## Projects

The app opens to a grid of projects, newest first. Each thumbnail opens its project, and a long press gives Rename, Duplicate, Export and Delete. At the top right are **New Project** (+) and **Import Photoshop File**.

**New Project** has these options:
* Width and height in inches or centimetres.
* US print-shop presets: Half Letter, Letter, Legal, Tabloid, 12 × 18, 18 × 24 and 24 × 36. Each comes in portrait or landscape.
* 300 dpi, unless **Change DPI** sets another resolution. The sheet shows the pixel size, and warns when a size is too large for the iPad.

A project is a layered drawing that maps onto a Photoshop file (see [Photoshop files](#photoshop-files)). Carnet's notebooks, scraps, desk and scratch paper are gone. So are its paper, canvas and colour options: the canvas lies on dark grey.

## Colour groups

The **Colour Groups** panel opens from the top bar, where Carnet's layers button was. It lists the groups, top first, and each group's layers.

* A group is a top-level folder with one colour. It can hold any number of layers, and a project has at most five groups. Groups are shown by their colour alone, with no name; a Photoshop export still names them (Colour 1, Colour 2 …).
* A group's heading has a drag handle and an eye at the left, and a **+** menu (New Layer, New Pattern Layer) and the group's colour dot at the right. The handle sits over the layers' pictures, and the dots line up with the canvas's dot under the groups. Drag the handle to move the group up or down the list; a line shows where it will go. Hold the heading for **Delete Group**. A thin rule parts the groups; the open layer's highlight, the canvas row and the button share one corner radius, the thumbnails a smaller one inside it.
* A colour dot opens the colour picker. The picker has a big colour wheel, recent colours, and the palettes under the wheel. At the top, a swatch split in two shows the original colour and the new one side by side. It scrolls only when the drag starts on its grey background: a touch on the wheel, a swatch or the compared colours is theirs alone.
* Under the groups is the **canvas colour**, the paper the print is shown on. It goes into exports.
* Rows can be dragged between groups, hidden, renamed and deleted. The row menu also has **Merge Down**: it draws the layer onto the drawing layer under it, at the canvas's resolution, then removes it. Undo on that layer takes the marks back off.

On the canvas, the open layer draws live in its group's colour. The other layers lie under and over it in their own groups' colours. The canvas shows marks as print ink: their coverage, with no light, relief or texture on top.

## Tools

The sidebar holds the brush tools and the selection, stamp and text tools. Hold a button to reorder them.

| Tool | What it does |
| --- | --- |
| **Ink** | Carnet's ink brush, fully opaque in print. Its load, water and hair presence are joined in one **Ink** setting. A full brush lays wet ink that flows and pools; near 100% it floods, leaving more liquid than the paper takes, which spreads, beads where the brush rests and stays wet longer. While a pool is wet, a later ink stroke through it pulls the liquid along with it, like a stick dragged through spilt ink; a drier brush pulls a cleaner trail, a full one mostly adds to the flood. A dry one drags, and its hairs show. |
| **Pencil** | Graphite with less paper grain than Carnet's, for cleaner screens. |
| **Marker** | A poster marker's felt nib laying opaque ink. By default the nib's broad edge lies square across the stroke, so every line is the same width and starts and ends flat, with frayed, fibrous ends rather than a hard cut. The **Chisel** switch makes it a chisel nib instead: its broad edge lies across the way the Pencil leans, as a real one sits flat on the paper, so a line drawn across the edge is broad, one drawn along it thin, and every stroke starts and ends on the edge's slanted cut. Its **Age** setting is how dried out it is. A fresh marker lays a solid line whose edge follows the paper's fibres and wanders a little, with specks of paper along its edges and a small lip of ink where it lands. An old one streaks along the stroke, breaks at its rim and skips on the paper's tooth, more the faster it moves. A stroke drains the nib and a pause refills it. Ends landed or lifted on the move thin and streak. Held still, a fresh nib bleeds into the paper round its print; an old one stays streaked. |
| **Oil** | Heavy paint that keeps its strokes, with no highlights or shadows, from a flat brush: its ends are square and ragged with its bristles, and lifted on the move it frays into streaks. |
| **Cut** | Draw around marks to float them. Then move, turn, scale, repeat, tear, copy, remove, or **Fill** the outline with ink (the bucket). **Flip Horizontal** and **Flip Vertical** flip the selection as it is seen, about its frame's middle (a pasted image or a guide being moved flips too). **Invert Selection** puts the selection down where it is and selects the rest of the layer instead; inverting again gives the shape back. The layers button (**To New Layer**) has **Copy to New Layer** and **Cut to New Layer**: the marks as they float (torn and recoloured, without their repeats) go onto a new layer just above this one, where they lie, as a placed picture, and that layer opens; Cut also takes them off this layer (Undo there brings them back). An outline round nothing stays up as an empty selection: only Fill and Cancel can be used on it, and the other tools are dimmed until it is filled. After Fill the selection stays up, holding the fill (and anything under it), ready to move, copy and the rest; tap outside it to put it down. Colour tools such as Tint are gone. |
| **Ruler** | Carnet's guides: ruler, circle, square and curve. |
| **Stamp** | Carnet's stamps, printed clean: the stamp's shape laid flat at full ink, without the paper's grain, the pad's clouds or grit. |
| **Text** | Tap to set text, or tap text to edit it. Once a text layer is set or opened, its frame shows: drag its handles to move, scale or turn it (the text is set again at the new size), or use Edit Text. Put down with Done or a tap off it; with another tool, a tap on the canvas brings the frame back. See below. |

**Create Guide** (in the selection's tray) turns the selection into a guide: a tinted, see-through picture held over the canvas to draw against. Marks made into a guide come off the page, so the guide alone shows them (after Copy, the copy becomes the guide and the original stays). The guide's menu (its button at the top right corner) has its tint and opacity, **Edit Guide** (move, turn, scale or tear it), **Release Guide**, which puts it back on the page as marks where it is now, and **Delete Guide**, which removes it and leaves nothing behind (after a confirmation; Undo can bring the marks back, as taking them off the page was a step). A guide is not saved with the drawing. Switching layers or cropping releases it, and so does any other way of leaving the layer. If the app is ended while it is away, the guide is kept beside its layer and comes back when the layer opens.

Carnet's sponge is not offered. The engine still has it, so a drawing with sponge strokes from before it was taken out redraws as it was.

Above the tools are four buttons:
* **Move**: while it is on, no other tool is. A drag moves the open layer: a drawing layer's marks, or an image or text layer itself. Tap it again to go back to the tool.
* **Zoom**: the page's zoom.
* **Guides**: rulers along the top and left of the page, in the project's units (inches or centimetres). Drag from a ruler to make a guide across the page (dropped back on the ruler, or off the page, it isn't made). Each guide has a marker on the ruler it crosses: drag the marker along the ruler, or the guide itself with a finger, to move it; tap the marker to remove the guide, after a confirmation. A guide moved off the page stops at its edge. Guides are saved with the project and hide when the rulers do.
* **Recent brushes**: the brushes used last.

### Crop

Tap the print size at the top right of the top bar to crop the page. The page is fitted, square to the screen, with a box round all of it. Drag inside the box to move it, or drag a corner or edge to size it. Its size shows above it, in the project's units and in pixels. **Crop** cuts this project to the box after a confirmation, as it can't be undone. **New Copy** makes a cropped copy and opens it, leaving this project as it is. Every layer shows only the part in the box, at the same resolution and on the same paper, and nothing is enlarged. Image and text layers, a pattern's tile and the ruler guides keep their place on the page; guides outside the box go. A radial pattern turns about the new page's middle.

### Image layers

A pasted or dropped image becomes a layer of its own, like a Photoshop smart object. The original is kept at its own resolution, up to 16 megapixels. The layer is drawn from it wherever the image is placed, so moving, turning and scaling never wear it down. Its ink is the image's darkness, or its alpha where it has transparency.

An image layer is not painted on. Tap the canvas while it is open to float it in the transform frame, which offers only Cancel and Done. Merge Down draws it, at the canvas's resolution, into the layer below.

Image and text layers can't be drawn on or cut with the lasso. A Pencil stroke on one, or dragged from outside its transform frame, does nothing to the layer: the colour groups button turns red for a moment and says so ("Text layer: can't draw here", or "Text layer: No lasso select" in Cut), with a warning tap. A finger dragged outside the frame still moves the layer, and with Move on, any drag does.

In the transform frame, and when turning the stamp, a guide or a piece in the stamp editor, holding **Shift** on a hardware keyboard turns in 45° steps only. Without Shift, the stamp and guides still hold briefly at each 45°.

### Text layers

Text is typed in place, at the canvas's zoom and turn, in its group's colour. **Text Options** sets:
* family and style;
* size, in points at the project's resolution;
* line height and letter spacing;
* alignment;
* wrapping, with a wrap width in the project's units.

Done makes the text a layer of its own. Like an image layer, tapping it floats it in the transform frame, which adds **Edit Text**. Scaling a text layer changes its type size rather than its pixels, so it stays sharp.

**Fonts** come in through **Import Font…** (in the menu or the font list), or by dropping font files on the canvas. They go into an app-wide library in Application Support/Fonts, which every project can use. Imported families can be removed from the font list. A project opened on another iPad keeps its text pictures. Editing text there needs the font, and text whose font is missing is set in Helvetica.

### Pattern layers

**New Pattern Layer**, in a group's menu, makes a layer whose tile repeats over the whole canvas. The tile shows as a dashed frame, a quarter of the page's shorter side to start, in the middle. Draw in the tile or on any copy of it: every stroke is drawn into the tile, so it shows on every copy. A stroke that crosses the tile's edge carries on at the far edge, so the copies meet without a seam. Drag a handle of the frame with a finger to size the tile. With a brush as the tool, one finger dragged from anywhere outside the tile moves the tile (it stays on the page); inside the tile, one finger still slides the page, and two fingers slide it anywhere. The layer is redrawn from its strokes when you let go. Mirror shows the lines the tile is mirrored about as dotted lines across the page; Radial shows each turned copy's outline and a cross at the middle they turn about.

While a pattern layer is open, the top bar shows how its tile repeats, as a menu on a button shaded like the colour groups button:
* **Grid**: side by side, in rows and columns.
* **Brick**: each row offset by half a tile.
* **Half Drop**: each column offset by half a tile.
* **Mirror**: each copy the mirror image of its neighbours.
* **Radial**: copies turned about the page's middle, 2 to 24 of them (set with the − and + beside the menu, or pick a number from the count between them). Copies may overlap, and outside them nothing shows. A tile over the middle makes a rosette.

Changing the repeat also redraws the layer. **Move** slides the whole pattern; its tile moves by less than one repeat and stays on the page, which looks the same. Stamps print on every copy. The lasso is not offered: a cut piece would not repeat, so Cut says "Pattern layer: No lasso select". Exports, the layer's thumbnail and its picture under other layers show the repeated pattern.

## Export

The menu's **Export** offers:
* **JPEG**: the print on the canvas colour.
* **PNG**: the inks alone, on a transparent background.
* **Photoshop (PSD)**: the layered project. See below.
* **Export Screen Print**: one film per shown colour group, black where the group prints and white elsewhere, with edges anti-aliased in grey. You can have either a PNG per group, or one Photoshop file with a layer per group.

Every export is at the project's pixel size and says its resolution, so it opens at print size.

## Photoshop files

**Exported PSDs** are laid out like this:
* A "Canvas" layer in the canvas colour is at the bottom.
* Above it, each colour group is a folder holding its layers.
* Each layer's pixels are in its group's colour, with alpha as the ink.
* Group and layer names, visibility, opacity and folder open/closed state are kept.

**Imported PSDs** are read like this:
* Top-level folders become colour groups. Folders inside them are flattened into their layers.
* Each run of top-level layers between folders becomes a group.
* Past five groups, the lowest are merged into the fifth.
* A group takes the colour of its marks, so an Allscreen export reads back with its colours.
* A bottom layer that is one opaque colour becomes the canvas colour.
* Each layer becomes ink: by alpha where it has transparency, or by darkness where it is opaque (a scan).
* Blend modes are read as Normal.

Limits on Photoshop round trips:
* Image and text layers export as pixel layers, so their originals and text stay in Allscreen only.
* An empty group exports no pixels, so it comes back with a starting colour, not its own.

## Files

Projects are kept in Application Support/Drawings:
* Each project has a `<id>.layers` file (JSON): its groups and layers, canvas colour, resolution and units.
* Each layer is a drawing:
  * `<id>.carnet`: the recorded strokes (the engine's format; from version 16, a pattern layer's tile and repeat too; version 17 is written only when a placement is flipped, as a negative scale);
  * `.json`: name and size;
  * `.jpg`: thumbnail;
  * `.canvas`: the canvas as it was left;
  * `<id>.layer.png`: its picture, black with alpha as the ink;
  * `<id>.guide`: only while the app is away with a guide up (a property list: the guide's picture, place, tint and opacity).
* An image layer also keeps `<id>.image`, its original picture.

## Build and run

1. Open `Allscreen.xcodeproj` in Xcode 15 or later. The project targets iPadOS 17.
2. Select the **Allscreen** target → *Signing & Capabilities* → choose your Team. If the bundle identifier `io.natelaffan.allscreen` is taken, change it.
3. Pick an iPad as the run destination and press Run. The Simulator can't run the engine, which needs tier-2 read-write textures.

To build in CI, copy [tools/ci/ipados-build.yml](tools/ci/ipados-build.yml) to `.github/workflows/`. The session that wrote it could not push workflow files.

## Verification

These run on Linux or macOS from `harness/`:

* `sh swiftstubs/typecheck.sh` type-checks every app Swift file against stub UIKit, Metal, CoreGraphics, CoreText and other modules. The stubs are written from memory, so this checks the app's own code: names, types, optionals and C struct fields. It cannot confirm Apple's exact signatures.
* `make check` mock-compiles `Kernels.metal` and checks the Metal names.
* `make test` runs the engine's stroke, style, media, erase and placement tests and the PSD codec tests.
* `./build/strokegen pattern <grid|brick|half|mirror|radial> out.dabs` draws strokes across a pattern tile's edges, inside it and on a far copy, and prints the `CARNET_PATTERN=…` setting to render them with: `CARNET_PATTERN=… CARNET_PRINT=1 ./build/run out.dabs 0 out`. The Swift that draws strokes into the tile (`Engine/PatternRepeat.swift`) and the shader code that shows it (`patternSource` in `CarnetCore.h`) are the app's own.
* `make projectfiles` runs the tests for colour groups, coverage, composites, the PSD import plan, print sizes and the flood fill (FloodFill, kept for a fill of a closed shape though no tool uses it now).

`make test` stops at one check in `media_test` (the move preview on dark graph paper differs by 6.3 of 255 against a limit of 6). Carnet's own harness fails the same check, and Allscreen doesn't offer that paper. The tests after it (`erase_test`, `place_test`) pass when run on their own. Three `stroke_test` checks inherited from Carnet assumed rules its engine no longer has. They now test the current rules.

## Known limitations

* Not yet built with Xcode or tried on a device. The stubs catch most errors, but not mistakes in Apple API signatures or runtime behaviour.
* While text is being typed, a tap off it is Done, and the canvas can't be zoomed or slid. The keyboard can cover text set low on the page.
* Films are anti-aliased in grey, not halftoned or thresholded.
* Invert Selection selects with the nonzero rule: where a lasso crosses itself, a loop it runs the other way round is selected in both the selection and its inverse.
* A guide kept while the app is away does not keep tears made on it after it became a guide.
* Marks made into a guide are not in the drawing until the guide is released, so an export made while a guide is up leaves them out.
* Crop redraws every layer from its strokes as it opens (the canvases kept beside them are dropped), so the first opening of each layer after a crop is slower.
* Pattern layers: wet ink and paint flow only where they were drawn, so a pool that spreads across the tile's edge after the stroke does not carry on at the far edge, and can leave a slight seam. Undo takes back strokes, not a change of tile or repeat. Merge Down onto a pattern layer repeats what is merged (only its part inside the tile shows).
* Carnet's engine notes in docs/ENGINE.md still describe features Allscreen hides (paper surfaces, colour mixing, the scratch paper).
