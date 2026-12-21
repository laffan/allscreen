"""Writes sample Procreate brush files for brush_test: a .brush with its own
shape and grain (deflated) and a dual brush's Sub01, and a .brushset of two
brushes (stored). The archives are written the way NSKeyedArchiver writes
them: a binary property list, the settings in the root object's dictionary,
strings referenced by UID from $objects."""
import io
import plistlib
import sys
import zipfile


def archive(name, settings):
    root = {"$class": None}
    objects = ["$null", root]

    def ref(obj):
        objects.append(obj)
        return plistlib.UID(len(objects) - 1)

    for key, value in settings.items():
        if isinstance(value, list):
            points = ref({"NS.objects": [ref(p) for p in value]})
            root[key] = ref({"points": points})
        elif isinstance(value, str):
            root[key] = ref(value)
        else:
            root[key] = value
    root["name"] = ref(name)
    root["$class"] = ref({"$classname": "SilicaBrush", "$classes": ["SilicaBrush", "NSObject"]})
    top = {"$archiver": "NSKeyedArchiver", "$version": 100000,
           "$top": {"root": plistlib.UID(1)}, "$objects": objects}
    return plistlib.dumps(top, fmt=plistlib.FMT_BINARY)


def main(out):
    settings = {"plotSpacing": 0.0025, "paintSize": 0.4, "maxSize": 1.5, "minSize": 0.05,
                "paintOpacity": 0.8, "shapeInverted": True, "textureScale": 2.5,
                "grainDepth": 0.6, "bundledShapePath": ""}
    with zipfile.ZipFile(out + "/before-curves.brush", "w") as z:
        z.writestr("Brush.archive", archive("Curve Test", settings))
        z.writestr("Sub01/Brush.archive", archive("Sub", {}))
    curve = ["{0, 0}", "{1, 1}", "{0.25, 0.5}"]
    settings["dynamicsPressureOverall"] = curve
    with zipfile.ZipFile(out + "/with-curves.brush", "w") as z:
        z.writestr("Brush.archive", archive("Curve Test", settings))
        z.writestr("Sub01/Brush.archive", archive("Sub", {"dynamicsPressureSizeCurve": curve}))
    with zipfile.ZipFile(out + "/sample.brush", "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr("Brush.archive", archive("Sample \u00e9t\u00e9 \u2192", settings))
        z.writestr("Shape.png", b"SHAPE" * 100)
        z.writestr("Grain.png", b"GRAIN" * 200)
        z.writestr("QuickLook/Thumbnail.png", b"THUMB")
        z.writestr("Sub01/Brush.archive", archive("Second", {"plotSpacing": 0.5}))
        # The brush as its maker left it, beside it as it is now.
        z.writestr("Reset/Brush.archive", archive("As made", {"plotSpacing": 0.3}))
        z.writestr("Reset/Shape.png", b"RESET")
    with zipfile.ZipFile(out + "/sample.brushset", "w", zipfile.ZIP_STORED) as z:
        z.writestr("brushset.plist", plistlib.dumps({"name": "Set", "brushes": ["A", "B"]}))
        z.writestr("A/Brush.archive", archive("First", {"plotSpacing": 0.01, "bundledGrainPath": "Procreate_Library/X.png"}))
        z.writestr("B/Brush.archive", archive("Second", {"plotSpacing": 0.04}))
        z.writestr("B/Shape.png", b"B-SHAPE")
        z.writestr("B/Reset/Brush.archive", archive("Second as made", {"plotSpacing": 0.3}))
    # Manifest order differs from ZIP order. A divider, a dual brush,
    # reset copies and two namesakes with distinct embedded grains.
    with zipfile.ZipFile(out + "/ordered.brushset", "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr("brushset.plist", plistlib.dumps(
            {"name": "Inks", "brushes": ["HEAD", "B", "MISSING", "b", "A"]}, fmt=plistlib.FMT_BINARY))
        z.writestr("A/Brush.archive", archive("Dot", {"bundledShapePath": "Procreate_Library/X.png"}))
        z.writestr("A/Grain.png", b"DOT-A")
        z.writestr("B/Reset/Brush.archive", archive("Old", {}))
        z.writestr("B/Reset/Grain.png", b"RESET")
        z.writestr("B/Reset/Sub01/Brush.archive", archive("Old second", {}))
        z.writestr("B/Brush.archive", archive("Double", {"bundledGrainPath": "Procreate_Library/X.png"}))
        z.writestr("B/Shape.png", b"PRIMARY")
        z.writestr("B/Grain.png", b"PRIMARY GRAIN")
        z.writestr("B/QuickLook/Thumbnail.png", b"PREVIEW")
        z.writestr("B/Sub01/Brush.archive", archive("Nib", {}))
        z.writestr("B/Sub01/Shape.png", b"SECOND")
        z.writestr("B/Sub01/Grain.png", b"SECOND GRAIN")
        z.writestr("HEAD/Brush.archive", archive("📁 Pens", {"bundledGrainPath": "Brush-Preset-Blank.png"}))
        z.writestr("HEAD/Shape.png", b"SEPARATOR")
        z.writestr("C/Brush.archive", archive("Dot", {"bundledShapePath": "Procreate_Library/X.png"}))
        z.writestr("C/Grain.png", b"DOT-C")
    with zipfile.ZipFile(out + "/bad-image.brushset", "w", zipfile.ZIP_STORED) as z:
        z.writestr("A/Brush.archive", archive("Bad", {}))
        z.writestr("A/Grain.png", b"BAD-CRC")
        z.writestr("B/Brush.archive", archive("Good", {}))
        z.writestr("B/Shape.png", b"VALID")
    with open(out + "/bad-image.brushset", "r+b") as f:
        data = f.read().replace(b"BAD-CRC", b"BROKEN!")
        f.seek(0)
        f.write(data)
    with open(out + "/damaged.brush", "wb") as f:
        data = open(out + "/sample.brush", "rb").read()
        f.write(data[: len(data) // 2])


if __name__ == "__main__":
    main(sys.argv[1])
