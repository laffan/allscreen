"""Cuts the imported brushes' tip pictures in art/sheets/tips/ into one image
per size (Allscreen/Assets.xcassets/Tips), smallest first, the same way
extract_tools.py cuts the tools' (cropped to the tool, its far end made
straight and long), and writes beside each a grey mask of the part that
takes the brush's color: a brush's hairs, the charcoal's stick, the
marker's felt, a pen's point, the quill's nib.

    python3 art/extract_tips.py            # cut them all
    python3 art/extract_tips.py --sheets DIR   # first take new sheets from DIR

The sheets are the artist's, each a column of five sizes of one tool on a
clear ground, the tip to the right. Kept here with the clear pixels'
color cleared (it is never seen, and it is most of their size).
"""
import json, os, sys
import numpy as np
from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import extract_tools as tools  # noqa: E402

SHEETS = os.path.join(HERE, "sheets", "tips")
OUT = os.path.join(HERE, "..", "Allscreen", "Assets.xcassets", "Tips")

# The tips, in the order the Import Brush sheet shows them, and what of
# each takes the color. The names are kept with the brushes: never change
# one (TipArt in ToolSidebar.swift lists them too).
TIPS = [
    ("round", "bristles"), ("calligraphy", "bristles"), ("fan", "bristles"),
    ("quill", "nib"), ("steelpen", "point"), ("clickpen", "point"),
    ("ballpoint", "metal point"), ("marker", "felt"), ("charcoal", "stick"),
]
# The largest size's height on screen, in points: about the ink brush's.
LARGEST = 56
PX_PER_PT = 3


def columns(p):
    """Each column's median luminance and saturation over its opaque
    pixels (nan where it has too few), and its opaque height."""
    L = tools.luma(p)
    r, g, b = p[..., 0], p[..., 1], p[..., 2]
    mx = np.maximum(np.maximum(r, g), b)
    sat = (mx - np.minimum(np.minimum(r, g), b)) / np.maximum(mx, 1)
    solid = p[..., 3] > 200
    h, w = L.shape
    lum, sa = np.full(w, np.nan), np.full(w, np.nan)
    for x in range(w):
        m = solid[:, x]
        if m.sum() > 2:
            lum[x] = np.median(L[:, x][m])
            sa[x] = np.median(sat[:, x][m])
    return lum, sa, (p[..., 3] > 128).sum(axis=0).astype(np.float32)


def right_end(hs):
    return int(np.max(np.where(hs > 0)[0]))


def scan(flags, right, run):
    """From `right` leftwards, the first column of a run of `run` columns
    whose flag is set: where the part at the tip ends."""
    x = right
    while x > run and not flags[x - run + 1:x + 1].all():
        x -= 1
    return x


def ramp(w, start, end):
    xs = np.arange(w, dtype=np.float32)
    return np.clip((xs - start) / max(end - start, 1), 0, 1)


def mask_of(p, part):
    """The part that takes the color, 0...1, and where it starts."""
    lum, sat, hs = columns(p)
    w = p.shape[1]
    alpha = p[..., 3] / 255
    right = right_end(hs)
    run = max(3, w // 80)
    if part == "bristles":
        # Back to the ferrule (grey metal) or the horn (warm, darker).
        stop = (np.nan_to_num(lum, nan=1.0) < 0.7) | (np.nan_to_num(sat, nan=0.0) > 0.15)
        start = scan(stop, right, run)
        span = max(right - start, 1)
        # The color fades in from the ferrule, as the ink brush's.
        m = ramp(w, start + 0.12 * span, start + 0.57 * span)
    elif part == "stick":
        # Back to the wrapper (white).
        start = scan(np.nan_to_num(lum, nan=0.0) > 0.6, right, run)
        m = ramp(w, start, start + 0.04 * (right - start))
    elif part == "metal point":
        # A metal point in a white cone: back to the white.
        start = scan(np.nan_to_num(lum, nan=0.0) > 0.7, right, max(2, run // 2))
        m = ramp(w, start, start + max(run, 0.01 * w))
    elif part == "nib":
        # Back to the white body; the ink is on the nib's front half.
        start = scan(np.nan_to_num(lum, nan=0.0) > 0.75, right, run)
        span = max(right - start, 1)
        m = ramp(w, start + 0.35 * span, start + 0.7 * span)
    else:
        # The felt or the pen's point: the narrow end, back to the first
        # shoulder (the largest step up in height near the end).
        near = int(right - 0.14 * w)
        smooth = np.convolve(hs, np.ones(run) / run, mode="same")
        step = np.zeros(w, np.float32)
        step[near:right] = smooth[near - run:right - run] - smooth[near:right]
        start = int(np.argmax(step)) - run // 2
        m = ramp(w, start, start + max(run, 0.01 * w))
    return np.broadcast_to(m, alpha.shape) * alpha, start


def take_sheets(src):
    """Copies the sheets in `src` (named <tip>.png) here, the color of
    their clear pixels cleared."""
    os.makedirs(SHEETS, exist_ok=True)
    for name, _ in TIPS:
        a = np.array(Image.open(os.path.join(src, name + ".png")).convert("RGBA"))
        a[a[..., 3] == 0] = 0
        Image.fromarray(a, "RGBA").save(os.path.join(SHEETS, name + ".png"), optimize=True)


def main():
    if "--sheets" in sys.argv:
        take_sheets(sys.argv[sys.argv.index("--sheets") + 1])
    tools.OUT = OUT
    os.makedirs(OUT, exist_ok=True)
    json.dump({"info": {"author": "xcode", "version": 1}, "properties": {"provides-namespace": False}},
              open(os.path.join(OUT, "Contents.json"), "w"), indent=2)
    for name, part in TIPS:
        ps = tools.pieces(os.path.join(SHEETS, name + ".png"))
        assert len(ps) == 5, (name, len(ps))
        scale = LARGEST / ps[-1].shape[0]      # points per sheet pixel
        sizes = []
        for i, p in enumerate(ps):
            mask, _ = mask_of(p, part)
            p, mask = tools.lengthen(p, np.ascontiguousarray(mask, np.float32), "ink",
                                     int(tools.MIN_LENGTH / scale))
            tools.save(f"tip-{name}-{i}", p, scale * PX_PER_PT, mask)
            sizes.append([round(p.shape[1] * scale), round(p.shape[0] * scale)])
        print(name, "sizes in points:", sizes)


if __name__ == "__main__":
    main()
