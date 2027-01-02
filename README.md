# Floodfill

An iPad app (Swift + Metal) for drawing and laying out designs for screen printing. Each design is a project of up to five color groups, one per screen. Every mark is drawn in black ink, and the group it is in gives its color. Export gives the print shop a film for each screen.

Floodfill started as a fork of [Carnet](https://github.com/laffan/carnet), a painting app, and keeps Carnet's wet-media engine. Its ink, pencil and paint still flow, pool and drag as they do there, but every mark now prints as one flat, opaque ink. How the engine works is in [docs/ENGINE.md](docs/ENGINE.md) (Carnet's notes, kept as they were).

**Status:** the app has not yet been built with Xcode or run on an iPad. All of its Swift type-checks on Linux against stub Apple modules, and the engine's C++ harness tests pass (see [Verification](#verification)). The first Xcode build may still turn up errors that the stubs can't catch.

## Projects

The app opens to a grid of projects, newest first, with no title over it. Each thumbnail opens its project, and a long press gives Rename, Duplicate, Export and Delete. The large **+** at the top right (as in Carnet) has:
* **New File**: a new, empty project (below).
* **Import PSD**: a Photoshop file from Files (see [Photoshop files](#photoshop-files)).
* **Open Image**: a picture from Files becomes a project the picture's size at its own resolution (300 dpi when the file names none, and smaller when the iPad can't hold it at full size), with one color group holding the picture as an image layer.

**New File** has these options:
* Width and height in inches or centimetres.
* US print-shop presets: Half Letter, Letter, Legal, Tabloid, 12 × 18, 18 × 24 and 24 × 36. Each comes in portrait or landscape.
* 300 dpi, unless **Change DPI** sets another resolution. The sheet shows the pixel size, and warns when a size is too large for the iPad.

A project is a layered drawing that maps onto a Photoshop file (see [Photoshop files](#photoshop-files)). Carnet's notebooks, scraps, desk and scratch paper are gone. So are its paper, canvas and color options, but for the patterns of its paper (see [Background pattern](#background-pattern)): the canvas lies on dark grey.

## Color groups

The color groups run left to right along the top bar, after the Projects, Background Pattern and menu buttons and the [planning layer](#planning-layer), the top of the list first. After them comes the **Paper** chip, then a **+** that makes a new group (dimmed once there are five). Each group's chip has its color as a swatch filling its left end, then a layer's name: the open layer in the open layer's group (that group's chip is lighter, with a white outline), otherwise the layer edited last in that group (its drawing's last change; of layers changed within a second of each other the higher one, so a group nothing has been drawn in since it was made or imported gives its top layer), or the layer last open in it, or its top layer. Beside the name, a small symbol shows the layer's kind: **T** (textformat) for a text layer, a photo for an image layer, a grid for a pattern layer, two squares for a clipping layer (a mask) and an arrow for a layer clipped to one; a plain drawing layer has none. The group chips share the bar's width, up to 195 points each.

* **Tap the swatch** to open the color picker for that group, under it. On the Paper chip, a tap anywhere opens the picker for the canvas color, the paper the print is shown on (it goes into exports).
* **Hold the swatch** (or anywhere on the Paper chip) for a third of a second and it grows into a field of colors over the page, hue from left to right and lightness from top to bottom, as Carnet's color strip does when it is held. Slide down into it without lifting and the group or the canvas follows the finger, a ring marking the color; lift to keep it. The color doesn't change until the finger is in the field, and lifting before then leaves it as it was. The field is at the color's own saturation, or full saturation for a black, white or grey, so a muted color stays muted; the picker sets saturation (`HeldColorField` in `ColorWheel.swift`).
* **Tap the name** of a group that isn't the open layer's to open the layer its chip names, the one edited last in that group (a panel that is up closes). **Tap the name of the open layer's group** to open its panel under it, its layers, and tap it again to close the panel. A group with no layers opens its panel.
* **Hold the name** of a group for its menu, which opens under it and stays when the finger lifts (a secondary click opens it too):
  * **Duplicate** makes a copy of the group and all its layers, in the same color, just to its left (above it in print). The open layer stays open. A project with five groups can't take another, and says so. A guide held over the open layer is released first when that layer is in the group, so the copy has its marks.
  * **Delete** deletes the group and its layers, after asking. It can't be undone.
* **Hold the name** of a group and drag it left or right to reorder the groups; its menu closes, or never opens if the drag starts at once, and the others move aside to show where it will go. The Paper chip stays put. With VoiceOver, each group chip has **Change Color**, **Move Left**, **Move Right**, **Duplicate** and **Delete** actions.
* The color picker has a big color wheel, recent colors, and the palettes under the wheel. At the top, a swatch split in two shows the original color and the new one side by side. It scrolls only when the drag starts on its grey background: a touch on the wheel, a swatch or the compared colors is theirs alone.
* The **eyedropper**, at the picker's top right, leaves the picker open. Touch the canvas and drag: a loupe shows the color under the finger and a magnifier the pixels round it. Lifting the finger puts that color (from the canvas as shown) into the picker, as if it had been picked there, so the group or the canvas takes it. **Cancel** in the note at the top gives up, and so does closing the picker.

Each color pick can be undone and redone (two-finger and three-finger tap, or Command-Z and Command-Shift-Z), in step with the strokes: Undo takes back the latest of the two. A drag on the wheel or in a held swatch's field, a swatch tapped and an eyedropper pick are each one step (picks for the same group, or the canvas, less than 0.6 s apart join into one). Using a color version is one step too. Color steps are kept while the project stays open.

The panel shows the one group it was opened from:

* A group is a top-level folder with one color. It can hold any number of layers, and a project has at most five groups. Groups are shown by their color alone, with no name; a Photoshop export names each with its color in hex (see [Photoshop files](#photoshop-files)).
* Each layer's row has an eye, which hides it, and beside that a contrast button (a half-filled circle) for its [levels and threshold](#levels-and-threshold).
* The group's heading has an eye at the left and a **+** menu (New Layer, New Pattern Layer) at the right. Hold the heading for **Duplicate Group** and **Delete Group**. The open layer's highlight shares the chips' corner radius, the thumbnails a smaller one inside it.
* Rows can be dragged up and down, hidden, renamed and deleted. To move a layer to another group, drag it out of the panel onto that group's chip in the top bar: the chip lights up in the tint color while the layer would drop there, and the layer goes to the top of that group. (A group's own chip doesn't light up.) A row's menu also has **Move to Group**, which does the same. While the panel is up the chips still answer: tap the panel's own chip to close it, or another group's chip to open that group's layer edited last (the panel closes). The row menu also has **Merge Down**: it draws the layer onto the drawing layer under it, at the canvas's resolution, then removes it. Undo on that layer takes the marks back off.
* **Clipping layers** are masks. Hold a layer and choose **Make Clipping Layer** (its name is then underlined; **Release Clipping Layer** undoes it). Layers clipped to it sit directly above it, indented, with a small arrow down to it, and show only where it has ink. To clip a layer, drag it onto the clipping layer (just above it, or among its clipped layers), or choose **Clip to Layer Below** when the layer under it clips or is clipped. A layer dropped at the top of the clipped layers keeps how it was, unless it was pulled sideways while dragged: about an indent to the right clips it, to the left releases it. Dragged anywhere else, it is released; **Release from Clipping Layer** does the same in place. A clipping layer's own ink doesn't show or print: it only decides where its clipped layers show (a pattern clipped to a big dot shows as a dotted disc). A clipping layer with nothing clipped to it is an ordinary layer. While a clipped layer is open, the part its clipping layer hides shows at 30%. While the clipping layer itself is open, its ink shows at 30% so it can be drawn on, and its clipped layers follow each stroke. Hiding the clipping layer hides its clipped layers too. Exports are always clipped. A Photoshop export keeps the clipped layers' own pixels and marks them clipped, as Photoshop does, and gives the clipping layer a fill opacity of 0, so it masks there without showing.

### Levels and threshold

The contrast button on a layer's row opens a menu of **Levels** and **Threshold**. Choosing one closes the panel and brings up its controls at the bottom of the canvas, where the selection's tools show (`ToneTray.swift`). They read as they do for a grayscale picture of the layer, whatever its group's color: black (0) is solid ink, white (255) is bare paper.

* **Levels**: a histogram with three handles under it. Tones at the black handle and darker print solid, tones at the white one and lighter don't print, and the grey one sets the midtones between.
* **Threshold**: one handle. Tones darker than it print solid, the rest not at all, so the layer's film has no greys.

The layer shows each change as it is made. **Done** keeps it (one step, for Undo), **Cancel** puts the layer back, **Reset** starts that control over, and the trash can takes it off the layer. Anything that leaves the layer or lifts a selection is Done. You can go on drawing meanwhile.

Nothing drawn is changed by them: a layer keeps its levels and threshold as settings (`LayerTone` in `ProjectFiles.swift`), laid over its ink in that order on screen and in every export, and marks drawn later go through them too. The button is lit on a layer that has any, its menu checks which, and **Remove All** takes them off. Where a layer has no ink it stays bare. A clipping layer's apply to the shape it clips to. Cut or Copy to New Layer gives the new layer the same settings; Merge Down makes them into the marks it draws, which then go through the settings of the layer below, if it has any. A Photoshop export has them made into the layer's pixels.

### Planning layer

The pill between the menu button and the first color group is the planning layer: a layer to sketch on, over every color group, that doesn't print. It has a color, its name (**Plan**) and an eye, and no list of layers.

* **Tap Plan** to draw on it: it opens as any layer does (shown, if it was hidden). The pill has a white outline while the planning layer is the one drawn on; tap a group's name to go back to its layer.
* **Tap the color** for the color picker, with an **Opacity** slider below the wheel. It starts in photo blue (#A4DDED) at 50%. As with a group's swatch, this doesn't change the layer drawn on; **hold the color** for the field of colors.
* **Tap the eye** to hide or show it.

It takes every tool a layer does, and its changes of color and opacity can be undone. Text set and images added while it is open go to the top color group, as it holds only drawing. It isn't one of the five color groups, color versions leave its color alone, and no export, film or Photoshop file has it. The project's thumbnail does, as it shows the canvas. It is made in a project the first time any part of its pill is tapped.

### Color versions

At the right of the top bar are two joined buttons. **+**, at the far right, keeps the colors as they are now: every group's color and the canvas color, as a new color version ("Version 1", "Version 2" …). The button beside it shows how many versions are kept and opens their list, newest first. Each row shows the version's colors (the groups' in the chips' order, then the canvas in a square), its name and when it was kept.

* **Hover** over a row (with a pointer, or an Apple Pencil that hovers) and it is shaded, and the canvas, the chips and the tool icons show that version's colors. Move off the row, or close the list, and your current colors come back. Pressing a row with a finger shows it the same way while the finger is down. The preview recolors the layers on the GPU from the ink the app already keeps for them, as a color pick does, so it is the canvas at full resolution.
* **Tap** a row to use that version. The groups and canvas take its colors, and the list closes. A group made after the version was kept keeps its own color.
* **Swipe** a row left for **Delete** and **Rename**, as with layers. **Hold** a row for **Rename**, **Replace with Current Colors** and **Delete**.

Versions are saved with the project. Showing a version on hover changes nothing in the project.

On the canvas, the open layer draws live in its group's color. The other layers lie under and over it in their own groups' colors. The canvas shows marks as print ink: their coverage, with no light, relief or texture on top.

### Background pattern

The button between Projects and the menu opens the background pattern, the **Pattern** tab of Carnet's canvas settings: **None**, **Grid**, **Dot** or **Isometric**, with sliders for **Spacing** (half to twice the usual size, a quarter inch between a grid's rules and 5 mm between dots or isometric rules, at the size the page prints) and **Opacity**. **Overlay**, checked to start, lays the pattern over the layers, and over a selection, picture or guide held on the canvas, so it shows on top of the marks; unchecked, it is a background on the canvas color, under every layer. Its rules are pale blue and its dots grey, laid lighter over dark colors. It is there to draw by, so it shows only on screen, never in an export, a film or a project's thumbnail, and the eyedropper picks the colors under an overlay, not its lines. Each project keeps its own (`BackgroundPatternPanel.swift`; `backgroundPattern()` in `CarnetCore.h`, laid by `f_display` as an overlay and by `k_composite` as a background). It has nothing to do with [pattern layers](#pattern-layers), which print.

### Night Mode

**Night Mode**, at the foot of the menu (☰), dims the whole screen but for one hole, which keeps its normal brightness; choose it again to turn it off. Drag the bar under the hole to move it and the arc at its lower right corner to size it. The bar to its right is a slider for the dimming: drag up for brighter, down for darker. Every other touch, in the hole or the dimmed part, goes to the app as usual, and where a handle lies over a button or a panel, that takes the touch. The hole and the dimming come back as they were left; Night Mode itself is off at each launch. How dark it can go, and starts: `NightShade` in `NightMode.swift`.

## Tools

The sidebar holds the brush tools and the selection, stamp and text tools. From the top it has Move, Zoom, Guides, Reference images and Recent brushes, then the active brushes, the tools with their presets, and the imported brushes with theirs. Hold any of the tools, presets, imported brushes or active brushes (in the sidebar) and all of them jiggle at once, the sidebar staying where it is: drag one to put it elsewhere in its own section (a tool takes its presets along), tap the × on a preset, an imported brush or anything in the active tray to remove it, and tap outside to finish. The brushes (and their presets and recent brushes) are shown in the color of the open layer's color group, the color their marks will print in.

| Tool | What it does |
| --- | --- |
| **Ink** | Carnet's ink brush, fully opaque in print. Its load, water and hair presence are joined in one **Ink** setting. A full brush lays wet ink that flows and pools; near 100% it floods, leaving more liquid than the paper takes, which spreads, beads where the brush rests and stays wet longer. While a pool is wet, a later ink stroke through it pulls the liquid along with it, like a stick dragged through spilt ink; a drier brush pulls a cleaner trail, a full one mostly adds to the flood. A dry one drags, and its hairs show. |
| **Pencil** | Graphite with less paper grain than Carnet's, for cleaner screens. |
| **Marker** | A poster marker's felt nib laying opaque ink. By default the nib's broad edge lies square across the stroke, so every line is the same width and starts and ends flat, with frayed, fibrous ends rather than a hard cut. The **Chisel** switch makes it a chisel nib instead: its broad edge lies across the way the Pencil leans, as a real one sits flat on the paper, so a line drawn across the edge is broad, one drawn along it thin, and every stroke starts and ends on the edge's slanted cut. Its **Age** setting is how dried out it is. A fresh marker lays a solid line whose edge follows the paper's fibres and wanders a little, with specks of paper along its edges and a small lip of ink where it lands. An old one streaks along the stroke, breaks at its rim and skips on the paper's tooth, more the faster it moves. A stroke drains the nib and a pause refills it. Ends landed or lifted on the move thin and streak. Held still, a fresh nib bleeds into the paper round its print; an old one stays streaked. |
| Imported brushes | Brushes made for Procreate, brought in through **Import Brush…** in the menu; each is a tool of its own, in a section under the presets. See below. |
| **Oil** | Paint from a flat brush, printed flat: one even ink with no highlights or shadows, however thick the paint lies. A loaded brush covers the whole width of its stroke; a dry one breaks into its bristles' streaks. Its ends are square and ragged with its bristles, and lifted on the move it frays into streaks. |
| **Cut** | Select marks to float them. Cut's tray (under the scissors, as the ruler's is) has **Shape**: **Lasso** (draw round them, the default), **Rectangle** (shown as **Rect** on the button) and **Ellipse** (drag from corner to corner), or **Polygon** (tap corner after corner; tap the first corner, which is ringed, or tap the last one again to close it; the corners stay on the page if it is slid or zoomed between taps). The tray's **Invert** inverts a floating selection, or with none selects the whole layer. While a selection, picture or text floats, everything outside it is shaded 30% so it stands out. Then move, turn, scale, repeat, tear, copy, remove, or **Fill** the outline with ink (the bucket). **Flip Horizontal** and **Flip Vertical** flip the selection as it is seen, about its frame's middle (a pasted image or a guide being moved flips too). **Invert Selection** puts the selection down where it is and selects the rest of the layer instead; inverting again gives the shape back. The layers button (**To New Layer**) has **Copy to New Layer** and **Cut to New Layer**: the marks as they float (torn and recolored, without their repeats) go onto a new layer just above this one, where they lie, as a placed picture, and that layer opens; Cut also takes them off this layer (Undo there brings them back). An outline round nothing stays up as an empty selection: only Fill and Cancel can be used on it, and the other tools are dimmed until it is filled. After Fill the selection stays up, holding the fill (and anything under it), ready to move, copy and the rest; tap outside it to put it down. Color tools such as Tint are gone. |
| **Ruler** | Carnet's guides: ruler, circle, square and curve. See [below](#the-ruler-and-its-shapes). |
| **Stamp** | Carnet's stamps, printed clean: the stamp's shape laid flat at full ink, without the paper's grain, the pad's clouds or grit. Drag it to move it; drag a corner, or pinch with the first finger on it, to scale it (always evenly, so a stamp is never stretched), from about a quarter of an inch to 16 inches, its size in the project's units beside it; the knob, or two fingers, turns it. The size is kept between sessions and for every stamp, and holds for a moment at the standard 2.67 inches. **Random** in its settings turns every print a different way: the knob goes away, two fingers no longer turn the stamp, and the stamp over the page already shows the turn the next print will have. **Tap** prints with a single tap: a finger or the Pencil tapped anywhere on the page moves the stamp there, its middle under the tap, and prints it at once (on a guide's line too). Dragging, sizing and turning the stamp are as before, and a finger dragged off it still slides the page. The two toggles work together. Without Tap, a tap on the stamp prints it where it is. The Pencil down elsewhere on the page brings the stamp there; off the page, or while a color picker is open, it doesn't. |
| **Text** | Tap to set text. Tap text to select it: its frame shows, with handles to move, scale or turn it. Double-tap selected text, or use Edit Text, to type in it; a tap outside the text while typing ends typing and goes back to the frame. Put down with Done or a tap off the frame; with another tool, a tap on the canvas brings the frame back. See below. |

**Create Guide** (in the selection's tray) turns the selection into a guide: a tinted, see-through picture held over the canvas to draw against. Marks made into a guide come off the page, so the guide alone shows them (after Copy, the copy becomes the guide and the original stays). The guide's menu (its button at the top right corner) has its tint and opacity, **Edit Guide** (move, turn, scale or tear it), **Release Guide**, which puts it back on the page as marks where it is now, and **Delete Guide**, which removes it and leaves nothing behind (after a confirmation; Undo can bring the marks back, as taking them off the page was a step). A guide is not saved with the drawing. Switching layers or cropping releases it, and so does any other way of leaving the layer. If the app is ended while it is away, the guide is kept beside its layer and comes back when the layer opens.

Imported brushes come from Procreate's `.brush` and `.brushset` files, through **Import Brush…** in the menu (`ImportBrushSheet.swift`). It opens a sheet: on its left, **Add Texture Library** with the texture libraries added (each with **Reconnect**, which copies its images afresh from the folder it came from, or asks for the folder when that can't be found, and **Remove**), and **Add Brushes**, which takes brush files from Files, several at once, with the brushes added so far under it: each with Procreate's own picture of it, what images it lacks, a check circle, and a trash button that takes it off the list (a set's heading has one for its section or the whole set, and asks first). A brush sent to Floodfill from another app is added to the sheet the same way. Choosing a brush tries it on the square to the right: dot paper with a light tooth, drawn on with the Pencil or a finger in the open layer's color (the trash can clears it), with the brush's **Size** and **Opacity** on the right. A brush added by itself starts checked; a set's brushes don't. **Import** imports the checked brushes and drops the others from the list (the files they came from stay as they are); **Cancel** deletes them all, after asking. Brushes added and not imported are kept with the sheet until then. Once imported, the brushes are tools in the sidebar under the presets: each is a stroke of the brush (Procreate's picture of it) in the open group's color, running off the screen's edge, all on one torn sheet of paper; each is picked as a tool is, and has its tray under it, below its name: **Size** and **Opacity**, sliders as Procreate's (1% to 100%: Size from the brush's smallest size to its largest, Opacity from its least to its most; each brush keeps its own, starting where it was left in the sheet, or in Procreate). **+** under them keeps the brush at that size and opacity as a preset, on a second sheet of paper under the brushes, its stroke as thick and as strong as the preset is: tap one to paint with it. Hold a brush or a preset to put them in order or to delete one (a brush asks first, and takes its presets with it). A stroke builds up to its opacity and not past, and it prints as coverage; the next stroke builds afresh over it. A stroke is drawn as Procreate's own shaders draw it: each dab raises how far the stroke has built up, by the brush's flow, its glaze or not, its grain's blend mode, contrast and brightness, and its bleed; what shows has its wet edges and a Texturized grain, and its alpha threshold. The brush's shape, grain, spacing, jitter, scatter, rotation, size jitter, how pressure sets its size, opacity and flow, and how speed sets its opacity are read. So is a dual brush: its second brush draws its own dabs and is combined with the first by the brush's blend mode. A brush imported before this must be imported again to get its second brush. Its wet mix, burnt edges, tapers and color changes are not read. A brush built into Procreate holds only the names of its shape and grain. **Add Texture Library** copies a folder of those images, if you have one, into the app (Floodfill comes with none), and brushes added before find theirs; until then they are drawn with a round tip and a plain grain, and the sheet says so. A deleted brush's drawings keep its strokes as they are until they are redrawn, then draw them with a plain round tip. Presets and recent brushes don't hold imported brushes. How the files are read and the strokes drawn is in `docs/imported-brushes.md`.

Carnet's sponge is not offered. The engine still has it, so a drawing with sponge strokes from before it was taken out redraws as it was.

A double tap on the Apple Pencil's barrel inverts the current brush: the same brush with the same settings (size, pressure, load, nib) takes marks away instead of laying them down, and a second double tap turns it back. Each inverted brush takes every kind of mark on the layer, whatever brush made it: ink, pencil, marker and paint alike, in its own footprint (the pencil's grain, the ink brush's hairs, the marker's nib, the oil brush's bristles). Its picture in the sidebar turns round while it is inverted; choosing a tool turns it back. Strokes made with the older erasers (the pencil and ink erasers, which took only their own marks, and the oil brush's solvent) still redraw as they were made. See *The other end* in [docs/ENGINE.md](docs/ENGINE.md) for how it works (`k_invert`).

**Active brushes** are the brushes in hand for the work going on, between a tool and a preset: a preset is kept as it was saved, but an active brush keeps up with its settings as they are changed while it is in use, and there can be several of one tool. Their tray is in the sidebar, between Move, Zoom and the rest and the tools (`ActiveTray.swift`):

* **Add a brush** by pulling it to the right out of the sidebar: a tool, a preset, an imported brush or one of its presets. It slides stiffly at first, comes out with a tick, and flies into the tray when let go; a quick swipe does it too. Pushed back in, or let go before it is out, it goes back.
* **Add a color** by pulling a swatch down out of the top bar (a group's or the canvas's). Tapping a color in the tray gives it to the open layer's color group, as the color picker does; Undo takes it back.
* **Tap** a brush to take it up, and again to show or hide its settings, which open under it in the tray. Taking one up sets its tool to its settings, as a preset does.
* **Move the tray** by its grip, or by dragging it right out of the sidebar. It floats over the canvas where it is left (kept between launches), and a slim dashed dock stays in its place. Drag it near the sidebar and the dock opens to its size; let go there, or tap the dock, to put it back.
* **Hold** anything in the tray to put its brushes and its colors in order or take them out.

It holds up to 10 brushes and 10 colors. Cut, Ruler, Stamp and Text can't go in it. With VoiceOver, each brush has **Add to Active Brushes**, each item in the tray **Remove**, and the grip **Move Over Canvas** or **Dock in Sidebar**.

**Sets of them:** the three dots along the foot of the active brushes' tray open the sets of active brushes (`ActiveSets.swift`), of which one is in the tray at a time. The sets have no names: each is shown as its brushes, turned a quarter to stand in a row with their tips up, and its colors after them. **Current** is the set in the tray, with **Save**; under **Saved** are the others, each with **Use**, which puts it in the tray and closes the list; swipe one left to delete it. **New** empties the tray, for a new set. A tray never saved asks before it is replaced. A saved set goes on being saved while it is in the tray: changed settings, and what is added or taken out, are kept with it. Emptied by hand, the tray lets go of the set, which stays as it was when it was last put in the tray or saved.

**Hiding the sidebar:** the faint arrow just right of the sidebar, halfway down, slides it off the screen's left edge and goes along with it, then turns round in a small dark circle, which brings the sidebar back. The page stays where it is, and so does a tray of active brushes floating over the canvas; one in its dock goes with the sidebar. Docking a floating tray brings the sidebar back (with it hidden, drag the tray right to the screen's edge). Hidden or not is kept between launches. Scrolling with a trackpad or a mouse's wheel, with the pointer over the sidebar, slides it as a drag does.

Above the tools are five buttons, in a dark tray of their own that comes out of the screen's left edge, so they show over a light background or page:
* **Move**: while it is on, no other tool is. A drag (finger or Pencil) moves everything in the open layer: a drawing layer's marks, or an image or text layer itself, which is put down where it is let go. Tap it again to go back to the tool. Under the button, while it is on, is what it moves (`MoveTarget.swift`, kept between launches):
  * **Layer**: the open layer alone.
  * **Color**: every layer of the open layer's color group, hidden ones, clipping layers, and image and text layers included, so they stay in register. Undo takes the whole move back as one step, and Redo makes it again. The Plan group moves the same way. Radial pattern layers are left where they are, since their copies turn about the page's middle. The other layers' drawings take the move when they are next opened; marks that went past the page's edge are cut off then, as with any move.
* **Zoom** (a magnifying glass with the size it shows in its lens) has three sizes, and a tap goes on to the next: **1:1**, the page at the size it prints (the default: every page opens at the size last chosen, this one at first); a double arrow, the whole page fitted between the bars; and **2×** (or 3×, 4×), that many times the size it prints, so an inch on paper is two on the screen. Hold Zoom to choose 2×, 3× or 4×: Zoom uses it until it is changed (kept between launches). The size it prints is the page's inches at its dpi: the project's size, in inches or centimetres, at its resolution. The screen's density is taken from the iPad's model (163 points to the inch on an iPad mini, 132 on the other iPads), as iOS doesn't give it. Each size zooms about the middle of the screen; the whole page goes back to the middle. Crop shows the whole page while its box is up, then goes back to the size chosen. A tap on the page's angle puts it back square, at the size chosen, in the middle. The turn is kept with the project to the nearest quarter turn, and the project opens turned that way: a landscape page left turned 90° opens as portrait, fitted on its side (one left at 30° opens square). The project's thumbnail in the file list is shown turned the same way. Only the view turns: the pixels and exports keep the page's own orientation.
* **Guides**: rulers along the top and left of the page, in the project's units (inches or centimetres). Drag from a ruler to make a guide across the page (dropped back on the ruler, or off the page, it isn't made). Each guide has a marker on the ruler it crosses: drag the marker along the ruler, or the guide itself with a finger, to move it; tap the marker to remove the guide, after a confirmation. While a guide is dragged, its distances to the nearest page edge or guide on each side (of the same direction) are shown, measured in the project's units, beside the finger. A guide moved off the page stops at its edge. Guides are saved with the project and hide when the rulers do.
* **Reference images**: shows or hides the pictures kept to look at or trace. While they show, an **Opacity** slider sits under the button. See [below](#reference-images).
* **Recent brushes**: the brushes used last.

On the canvas, a two-finger tap undoes and a three-finger tap redoes.

A stroke may start off the page. It is drawn as if the page went on past its edge, so where it crosses onto the page it has the width, pressure and ink it would have there. Only the part on the page leaves marks. A stroke that never comes within 48 points of the page is dropped. A tap on a text or image layer, or with the text tool, still has to land on the page.

### The ruler and its shapes

The **Ruler** tool lays a shape over the canvas that strokes are drawn against (`Guides.swift`; the curve's geometry is in `GuideGeometry.swift`). It is not the **Guides** button, which shows the rulers along the page.

* **Ruler:** one finger on it moves it, with its markings. Three fingers, anywhere on the canvas, slide its markings along it.
* **Circle and square:** one finger on the edge sizes them.
* **Curve:** one finger on a point moves it. Tap the curve to add a point, and double tap a point to take it away.
  * **Hold** a point to pick it. Its two rotation controls grow out of it, in line with each other: drag either to turn the curve there and set how far it swings. An end point has one.
  * **Hold** a rotation control to free it, so that it moves without the other and the curve can turn a corner. A small reset button shows at the foot of its stem while it is free: tap it to bring the control back in line.
  * Tap anywhere off the point to let go of it. The controls go back in, and the curve keeps its shape.
* **Any of them:** two fingers move and turn it (it holds at each 45°).

No finger moves a guide while the Pencil is drawing. The guide isn't saved.

### Reference images

Reference images are a layer of their own over the canvas, for pictures to look at or trace. It is hidden until **Reference images**, under Guides in the sidebar, is turned on, and again whenever another project opens. Its images are the project's, not a color group's: they are on screen only, never in an export, a film, a Photoshop file or a project's thumbnail (`ReferenceImages.swift`).

* **Add** an image by dragging it in from another app or pasting it while they show. It goes to the reference images, where otherwise it would make an image layer, and comes in upright on the screen at half the page's size, where it was dropped or in the middle of the view. Several dragged together all come in.
* **Tap** an image with a finger to pick it: a frame shows with its handles. Drag it to move it, a corner to size it (always evenly), or the knob to turn it (it holds at each 45°). Two fingers do all three.
* The small **trash can** beside the picked image deletes it (so does Delete on a keyboard).
* Tap it again, or anywhere off it, to let go of it. An image that isn't picked lets the page slide under a finger. With the stamp's **Tap** on, taps print instead of picking: to pick an image, turn Tap off or take another tool. With one picked already, a finger's tap off it and off the stamp lets go of it and doesn't print.
* The Pencil draws through them, on the open layer. With an image picked, it can also take the image's handles and the trash can.
* **Opacity** is for all of them together, 50% to start, and is kept with the project.

Undo and redo take changes to them along with the strokes, until they are hidden. An image is kept at no more than 2400 pixels on its longer side, in color.

### Crop

The menu (☰) shows the project's print size at the top ("11 × 17 in · 300 dpi"); choose it to crop the page. The page is fitted, square to the screen, with a box round all of it, and stays still while the box is up (the canvas's pan, zoom and turn are off). Drag inside the box to move it, or drag a corner or edge to size it. Its size shows above it, in the project's units and in pixels. Tap the size to type it exactly: width and height in inches, centimeters or pixels (kept inside the page, the box's middle staying put). **Crop** cuts this project to the box after a confirmation, as it can't be undone. **New Copy** makes a cropped copy and opens it, leaving this project as it is. The copy's thumbnail in the file list shows the cropped page. Every layer shows only the part in the box, at the same resolution and on the same paper, and nothing is enlarged. Image and text layers, a pattern's tile and the ruler guides keep their place on the page; guides outside the box go. A radial pattern turns about the new page's middle.

### Image layers

A pasted or dropped image becomes a layer of its own, like a Photoshop smart object. The original is kept at its own resolution, up to 16 megapixels. The layer is drawn from it wherever the image is placed, so moving, turning and scaling never wear it down. Its ink is the image's darkness, or its alpha where it has transparency. It first floats in the transform frame, [upright](#which-way-up), fitted inside what shows of the page (never larger than its own pixels), and is put down at the size and place it is left at.

An image layer is not painted on. Tap the canvas while it is open to float it in the transform frame, which offers only Cancel and Done. Merge Down draws it, at the canvas's resolution, into the layer below.

Image and text layers can't be drawn on. A Pencil stroke on one, or dragged from outside its transform frame, does nothing to the layer: the open layer's group in the top bar turns red for a moment and says so ("Text layer: can't draw here"), with a warning tap. A finger dragged outside the frame still moves the layer, and with Move on, any drag does. Text layers can't be cut with the lasso either ("Text layer: No lasso select" in Cut). On an image layer the lasso works: when the outline is closed, **Rasterize Image Layer?** asks to turn the layer into a drawing layer at the canvas's resolution, as it is placed, and the cut goes on from there. That drops the full-resolution original, so the layer can't be scaled up from it again; Undo on the layer then takes the picture off, leaving it empty.

In the transform frame, and when turning the stamp, a guide or a piece in the stamp editor, holding **Shift** on a hardware keyboard turns in 45° steps only. Without Shift, the stamp and guides still hold briefly at each 45°.

### Which way up

Two fingers turn the page, and a project keeps its turn to the nearest quarter: that is the way up its thumbnail shows it. New text, and images pasted or dropped in (reference images too), come in upright for that same quarter turn. On a page turned on its side they are on their side in the project, and read upright on the screen. A page a few degrees off square gets them square to the page (`PageTurn` in `ProjectFiles.swift`). What is already on the page isn't turned.

### Text layers

Text is typed in place, at the canvas's zoom and turn, in its group's color. New text starts [upright](#which-way-up). **Text Options** sets:
* family and style;
* size, in points at the project's resolution;
* line height and letter spacing;
* alignment: left, center, right or justified (both sides, a paragraph's last line left; it spreads only lines that wrap, as Text Options notes when wrapping is off);
* wrapping, with a wrap width in the project's units. Turning **Wrap Lines** on wraps the text at the page's width, its box across the page (for text on its side, the page's height). While lines wrap, the box has a handle on each side: drag one to change the width they wrap at (the other side stays put).

Text pasted or typed that runs past twice the page's width without wrapping (a paragraph or two pasted in) wraps at the page's width on its own. Turned off again in Text Options, it stays unwrapped.

Done makes the text a layer of its own. A tap on it selects it in the transform frame, which adds **Edit Text**; a double-tap inside the frame edits it too. With the Text tool, a tap off a selected text only deselects it; the next tap sets new text. Scaling a text layer changes its type size rather than its pixels: when a handle or a two-finger pinch is let go, the text is set again at the new size, so it stays sharp while still in the frame, and Done keeps it so.

**Fonts** come in through **Import Font…** (in the menu or the font list), or by dropping font files on the canvas. They go into an app-wide library in Application Support/Fonts, which every project can use. Imported families can be removed from the font list. A project opened on another iPad keeps its text pictures. Editing text there needs the font, and text whose font is missing is set in Helvetica.

### Pattern layers

**New Pattern Layer**, in a group's menu, makes a layer whose tile repeats over the whole canvas. The tile shows as a dashed frame, a quarter of the page's shorter side to start, in the middle. Draw in the tile or on any copy of it: every stroke is drawn into the tile, so it shows on every copy. A stroke that crosses the tile's edge carries on at the far edge, so the copies meet without a seam. Drag a handle of the frame with a finger to size the tile; the layer is redrawn from its strokes when you let go. With a brush as the tool, one finger dragged from anywhere outside the tile moves the tile and the design with it, as **Move** does (it stays on the page, and Undo takes it back); inside the tile, one finger still slides the page, and two fingers slide it anywhere. The repeat is shown in blue dashed lines like a guide: around the tile for Brick and Half Drop (one repeat), along every line the tile is mirrored about, across the page, for Mirror, and for Radial around the tile and along the seams, the lines from the middle half way between neighbouring copies. Grid has only the tile's handles.

While a pattern layer is open, the top bar shows how its tile repeats, as a menu on a button shaded like the color groups:
* **Grid**: side by side, in rows and columns.
* **Brick**: each row offset by half a tile.
* **Half Drop**: each column offset by half a tile.
* **Mirror**: each copy the mirror image of its neighbours.
* **Radial**: copies turned about the page's middle, 2 to 24 of them (set with the − and + beside the menu, or pick a number from the count between them). Copies may overlap, and outside them nothing shows. A tile over the middle makes a rosette.

Changing the repeat also redraws the layer. **Move** slides the whole pattern; its tile moves by less than one repeat and stays on the page, which looks the same. (Dragged with its color group while another layer is open, it shows a blank strip along the page's edge until it is let go.) Stamps print on every copy. The lasso is not offered: a cut piece would not repeat, so Cut says "Pattern layer: No lasso select". Exports, the layer's thumbnail and its picture under other layers show the repeated pattern.

## Export

The menu's **Export** (and a project's long-press menu) offers, in this order:
* **Colors (subtractive)**, the default for screen printing: one film per shown color group, as a PNG, black where the group prints and white elsewhere, with edges anti-aliased in grey. Each group's film has the groups above it cut out of it, so every color is printed on bare paper and none overprints another. Where a group above is partly covered (a grey edge), what is left is in proportion.
* **Colors (additive)**: each group's film is that group together with every group above it, so each screen prints over the ones before and the upper colors cover the lower.
* **Colors (unchanged)**: each group's film is its own marks, as drawn, overprints and all.
* **PNG (Transparent)**: the inks alone, on a transparent background.
* **PSD**: the layered project. See below.
* **JPG**: the print on the canvas color.

Films are numbered in print order, the bottom group first (`… 1 Color 1.png` is the first screen to print).

Every export is at the project's pixel size and says its resolution, so it opens at print size.

## Photoshop files

**Exported PSDs** are laid out like this:
* A "Canvas" layer in the canvas color is at the bottom.
* Above it, each color group is a folder holding its layers, named with the group's color in hex: `#D8382E`. A group with a name of its own (one read from a Photoshop file) keeps it after the hex: `#D8382E Shadows`.
* Each layer's pixels are in its group's color, with alpha as the ink.
* Anything unassigned (see below) comes after the groups, hidden and in black, under its own name.
* Layer names, visibility, opacity, folder open/closed state and clipping are kept.

A `.psd` can also be sent to Floodfill from another app (Files or a share sheet: pick **Floodfill**). The copy iPadOS leaves in the app's Inbox is moved into a private file at once; a file handed over any other way is copied in the background, 8 MB at a time. From the moment the file arrives until the project is open, a card over everything shows the file's name, the step (*Copying the file*, *Waiting to import* while another project opens, *Reading its layers*, *Making the layers*, *Opening*) and one bar for the whole import (`ImportProgressView` in `CanvasViewController.swift`); **Import PSD** shows the same card from *Reading its layers* on. To be quicker, the reader skips the merged picture of a file that has layers, frees each layer's decoded pixels once they are copied, the layers' pictures are made several at once (one per core, as far as the memory left allows), a layer that covers the whole page is encoded as PNG once rather than twice, and the grid's thumbnail is made from small copies in memory rather than by reading every layer's PNG back.

**Imported PSDs with hex-named groups**: when any top-level folder's name starts with a hex color (`#RRGGBB`, then nothing or a space and a name), as in a Floodfill export or a file set up for it in Photoshop:
* Those folders become the color groups, in exactly those colors (the rest of the name, if any, becomes the group's name). Folders inside them are flattened into their layers. Past five, the rest are left unassigned.
* Every other top-level folder, and every top-level layer outside a folder, is left **unassigned**: kept as layers of the project (its files are the project's, deleted, cropped and duplicated with it), but not shown, printed or exported as ink.
* The first time the project opens, **Assign to Color Groups** lists what is unassigned, each with a picture of its ink and a pull-down: Unassigned, one of the groups, or New Color Group (while there is room for one). **Done** moves the chosen ones (a folder's layers go to the top of the group, flattened, each with the folder's visibility and opacity folded in); **Later** leaves them all unassigned. It shows once (`LayerStack.assignPending`).
* While anything is unassigned, an **Unassigned** button with the count sits beside **+** in the groups bar. Its menu lists each item (name, folder or layer, how many layers) with **Move to Group**, **New Color Group** and **Delete…**, and **Assign to Groups…** opens the step above again. Unassigned items are kept in `LayerStack.unassigned`, outside the groups, so nothing else in the app sees them.
* The bottom canvas layer is read as below.

**Other imported PSDs** are read like this:
* Top-level folders become color groups. Folders inside them are flattened into their layers.
* Each run of top-level layers between folders becomes a group.
* Past five groups, the lowest are merged into the fifth.
* A group takes the color of its marks, so an older Floodfill export (groups named Color 1, Color 2 …) reads back with its colors.
* A bottom layer that is one opaque color becomes the canvas color.
* Each layer becomes ink: by alpha where it has transparency, or by darkness where it is opaque (a scan).
* Blend modes are read as Normal.
* A clipped layer is clipped into its own pixels (it comes in as an ordinary layer, already cut to its clipping layer).

Limits on Photoshop round trips:
* Image and text layers export as pixel layers, so their originals and text stay in Floodfill only.
* An empty group comes back in its own color through its hex name. Renamed in Photoshop to anything else, it is read as an ordinary folder: unassigned when other folders are hex-named, otherwise a group in a starting color.

## Files

Projects are kept in Application Support/Drawings:
* Each project has a `<id>.layers` file (JSON): its groups and layers (with their levels and thresholds), the planning layer, anything unassigned from a Photoshop file, canvas color, background pattern, resolution and units.
* Each layer is a drawing:
  * `<id>.carnet`: the recorded strokes (the engine's format; from version 16, a pattern layer's tile and repeat too; version 17 is written only when a placement is flipped, as a negative scale);
  * `.json`: name and size;
  * `.jpg`: thumbnail;
  * `.canvas`: the canvas as it was left;
  * `<id>.layer.png`: its picture, black with alpha as the ink;
  * `<id>.guide`: only while the app is away with a guide up (a property list: the guide's picture, place, tint and opacity).
* An image layer also keeps `<id>.image`, its original picture.
* Each reference image is a `<id>.reference` (a JPEG, or a PNG when some of it is clear); where it sits is in the project's `.layers` file.

## Build and run

1. Open `Floodfill.xcodeproj` in Xcode 15 or later. The project targets iPadOS 17.
2. Select the **Floodfill** target → *Signing & Capabilities* → choose your Team. If the bundle identifier `io.natelaffan.floodfillstudio` is taken, change it.
3. Pick an iPad as the run destination and press Run. The Simulator can't run the engine, which needs tier-2 read-write textures.

To build in CI, copy [tools/ci/ipados-build.yml](tools/ci/ipados-build.yml) to `.github/workflows/`. The session that wrote it could not push workflow files.

## Verification

These run on Linux or macOS from `harness/`:

* `sh swiftstubs/typecheck.sh` type-checks every app Swift file against stub UIKit, Metal, CoreGraphics, CoreText and other modules. The stubs are written from memory, so this checks the app's own code: names, types, optionals and C struct fields. It cannot confirm Apple's exact signatures.
* `make check` mock-compiles `Kernels.metal` and checks the Metal names.
* `make test` runs the engine's stroke, style, media, erase and placement tests and the PSD codec tests.
* `./build/strokegen pattern <grid|brick|half|mirror|radial> out.dabs` draws strokes across a pattern tile's edges, inside it and on a far copy, and prints the `CARNET_PATTERN=…` setting to render them with: `CARNET_PATTERN=… CARNET_PRINT=1 ./build/run out.dabs 0 out`. The Swift that draws strokes into the tile (`Engine/PatternRepeat.swift`) and the shader code that shows it (`patternSource` in `CarnetCore.h`) are the app's own.
* `make guides` runs the tests of the guides' geometry: the curve, its stems and the corners they make, and how the ruler stays on the screen. `make test` runs it too.
* `make brush`, `make library` and (on a Mac) `make tips` check and draw imported brushes; see `docs/imported-brushes.md`. Keep Procreate's images out of the repository.
* `make projectfiles` runs the tests for color groups, coverage, levels and threshold, composites, the PSD import plan (hex-named groups too), print sizes and the flood fill (FloodFill, kept for a fill of a closed shape though no tool uses it now).

`make test` stops at one check in `media_test` (the move preview on dark graph paper differs by 6.3 of 255 against a limit of 6). Carnet's own harness fails the same check, and Floodfill doesn't offer that paper. The tests after it (`erase_test`, `place_test`) pass when run on their own. Three `stroke_test` checks inherited from Carnet assumed rules its engine no longer has. They now test the current rules.

## Known limitations

* Not yet built with Xcode or tried on a device. The stubs catch most errors, but not mistakes in Apple API signatures or runtime behaviour.
* While text is being typed, a tap off it is Done, and the canvas can't be zoomed or slid. The keyboard can cover text set low on the page.
* Films are anti-aliased in grey, not halftoned. A layer with a [threshold](#levels-and-threshold) has none of the grey.
* The histogram of a layer's tones is of its marks as they were when the tray opened.
* Invert Selection selects with the nonzero rule: where a lasso crosses itself, a loop it runs the other way round is selected in both the selection and its inverse.
* A guide kept while the app is away does not keep tears made on it after it became a guide.
* Marks made into a guide are not in the drawing until the guide is released, so an export made while a guide is up leaves them out.
* Crop redraws every layer from its strokes as it opens (the canvases kept beside them are dropped), so the first opening of each layer after a crop is slower.
* Moving a clipping layer leaves its clipped layers where they were: they are released, unless they now sit over another clipping layer. While dragging a layer in the list, the indent it would take is not shown until it is let go.
* Rasterizing an image layer for the lasso is not undone by Undo: Undo takes the rasterized picture off the layer, and the original image is gone.
* A project too large for the iPad's memory opens on a smaller canvas (fewer pixels, same page). Image and text layers keep their place in the project's pixels, so they sit the same on any iPad; their pictures under the canvas are drawn at the canvas's resolution.
* Pattern layers: wet ink and paint flow only where they were drawn, so a pool that spreads across the tile's edge after the stroke does not carry on at the far edge, and can leave a slight seam. Undo takes back strokes, not a change of tile or repeat. Merge Down onto a pattern layer repeats what is merged (only its part inside the tile shows).
* The eyedropper picks colors from the canvas, not from the reference images over it.
* Crop hides the reference images; they keep their place on the page.
* Carnet's engine notes in docs/ENGINE.md still describe features Floodfill hides (paper surfaces, color mixing, the scratch paper).
