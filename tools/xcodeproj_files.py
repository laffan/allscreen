#!/usr/bin/env python3
"""Add or remove source files in Allscreen.xcodeproj/project.pbxproj.

The project file is kept by hand (Xcode may rewrite it; that is fine).
This adds a file to a group (App, Engine or Shaders) and, for .swift,
.metal and .c files, to the target's Sources; or takes one out of both.

    python3 tools/xcodeproj_files.py add App TextLayers.swift
    python3 tools/xcodeproj_files.py remove App ReplayCropOverlayView.swift

Then run python3 tools/check_pbxproj.py.
"""
import hashlib
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
PBX = ROOT / "Allscreen.xcodeproj" / "project.pbxproj"
TYPES = {".swift": "sourcecode.swift", ".metal": "sourcecode.metal", ".c": "sourcecode.c.c", ".h": "sourcecode.c.h"}
COMPILED = (".swift", ".metal", ".c")


def oid(name: str) -> str:
    return hashlib.md5(("allscreen:" + name).encode()).hexdigest()[:24].upper()


def group_block(text: str, group: str) -> re.Match:
    m = re.search(r"\t\t[0-9A-F]{24} /\* " + re.escape(group) + r" \*/ = \{\n\t\t\tisa = PBXGroup;\n\t\t\tchildren = \(\n(.*?)\t\t\t\);",
                  text, re.S)
    if not m:
        sys.exit(f"no group {group}")
    return m


def add(text: str, group: str, name: str) -> str:
    if not (ROOT / "Allscreen" / group / name).exists():
        sys.exit(f"missing Allscreen/{group}/{name}")
    if f"/* {name} */" in text:
        sys.exit(f"{name} is already in the project")
    ext = pathlib.Path(name).suffix
    ref, bf = oid("ref:" + group + "/" + name), oid("build:" + group + "/" + name)
    text = text.replace("/* End PBXFileReference section */",
                        f"\t\t{ref} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = {TYPES[ext]}; "
                        f'path = "{name}"; sourceTree = "<group>"; }};\n/* End PBXFileReference section */')
    m = group_block(text, group)
    text = text[:m.end(1)] + f"\t\t\t\t{ref} /* {name} */,\n" + text[m.end(1):]
    if ext in COMPILED:
        text = text.replace("/* End PBXBuildFile section */",
                            f"\t\t{bf} /* {name} in Sources */ = {{isa = PBXBuildFile; fileRef = {ref} /* {name} */; }};\n"
                            "/* End PBXBuildFile section */")
        m = re.search(r"isa = PBXSourcesBuildPhase;\n\t\t\tbuildActionMask = \d+;\n\t\t\tfiles = \(\n(.*?)\t\t\t\);", text, re.S)
        text = text[:m.end(1)] + f"\t\t\t\t{bf} /* {name} in Sources */,\n" + text[m.end(1):]
    return text


def remove(text: str, name: str) -> str:
    lines = [l for l in text.split("\n") if f"/* {name} */" not in l and f"/* {name} in Sources */" not in l]
    return "\n".join(lines)


def main() -> None:
    if len(sys.argv) != 4 or sys.argv[1] not in ("add", "remove"):
        sys.exit(__doc__)
    text = PBX.read_text()
    text = add(text, sys.argv[2], sys.argv[3]) if sys.argv[1] == "add" else remove(text, sys.argv[3])
    PBX.write_text(text)


if __name__ == "__main__":
    main()
