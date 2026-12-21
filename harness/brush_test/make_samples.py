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
    with open(out + "/damaged.brush", "wb") as f:
        data = open(out + "/sample.brush", "rb").read()
        f.write(data[: len(data) // 2])


if __name__ == "__main__":
    main(sys.argv[1])
