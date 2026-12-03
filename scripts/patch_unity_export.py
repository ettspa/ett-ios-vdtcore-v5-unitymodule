#!/usr/bin/env python3
"""Patch a Unity iOS export so that UnityFramework can be archived as a distributable framework.

Usage: patch_unity_export.py <export_dir> [--simulator]

All lookups are by name (never by object ID). Fails with a clear message when a
reference is missing. Idempotent: running it twice leaves the export unchanged.
"""
import hashlib
import re
import sys
from pathlib import Path

HEADER = "UnityAppController+NativeCommunication_v3.h"
PUBLIC_SETTINGS = "settings = {ATTRIBUTES = (Public, ); }; "
PRIVACY = "PrivacyInfo.xcprivacy"
EXTRA_SYMBOLS = (
    "_OBJC_CLASS_$_UnityAppController",
    "_OBJC_METACLASS_$_UnityAppController",
    "_OBJC_CLASS_$_UnityFramework",
    "_OBJC_METACLASS_$_UnityFramework",
)


class PatchError(Exception):
    pass


def find_one(pattern, text, what):
    matches = list(re.finditer(pattern, text, re.MULTILINE))
    if len(matches) != 1:
        raise PatchError(f"{what}: expected exactly 1 match, found {len(matches)}")
    return matches[0]


def mark_header_public(text):
    ref = find_one(
        rf'^\t\t(\w{{24}}) /\* {re.escape(HEADER)} \*/ = \{{isa = PBXFileReference;',
        text, f"PBXFileReference for {HEADER}")
    ref_id = ref.group(1)
    build = find_one(
        rf'^\t\t\w{{24}} /\* {re.escape(HEADER)} in Headers \*/ = \{{isa = PBXBuildFile; '
        rf'fileRef = {ref_id} /\* {re.escape(HEADER)} \*/;( settings = \{{[^}}]*\}};)? \}};$',
        text, f"PBXBuildFile (Headers) for {HEADER}")
    line = build.group(0)
    if "Public" in line:
        return text
    patched = line.replace(f"/* {HEADER} */; }};", f"/* {HEADER} */; {PUBLIC_SETTINGS}}};")
    if patched == line:
        raise PatchError(f"cannot patch header build file line: {line.strip()}")
    return text.replace(line, patched)


def add_data_to_framework_resources(text):
    data = find_one(
        r'^\t\t(\w{24}) /\* Data \*/ = \{isa = PBXFileReference; lastKnownFileType = folder; path = Data;',
        text, "PBXFileReference for folder 'Data'")
    data_ref = data.group(1)
    privacy_bf = find_one(
        rf'^\t\t(\w{{24}}) /\* {re.escape(PRIVACY)} in Resources \*/ = \{{isa = PBXBuildFile;',
        text, f"PBXBuildFile for {PRIVACY}").group(1)
    # Locate the Resources phase that contains the PrivacyInfo build file.
    phases = list(re.finditer(
        r'^\t\t\w{24} /\* Resources \*/ = \{\n\t\t\tisa = PBXResourcesBuildPhase;\n.*?\n\t\t\};\n',
        text, re.MULTILINE | re.DOTALL))
    target = [p for p in phases if privacy_bf in p.group(0)]
    if len(target) != 1:
        raise PatchError(f"Resources phase containing {PRIVACY}: expected 1, found {len(target)}")
    block = target[0].group(0)
    if "/* Data in Resources */" in block:
        return text
    new_id = hashlib.sha1(f"UnityFramework-Data-{data_ref}".encode()).hexdigest()[:24].upper()
    if new_id in text:
        raise PatchError(f"generated ID {new_id} already in use")
    entry = f"\t\t\t\t{new_id} /* Data in Resources */,\n"
    new_block = block.replace("\t\t\tfiles = (\n", "\t\t\tfiles = (\n" + entry, 1)
    text = text.replace(block, new_block)
    bf_line = (f"\t\t{new_id} /* Data in Resources */ = {{isa = PBXBuildFile; "
               f"fileRef = {data_ref} /* Data */; }};\n")
    marker = "/* End PBXBuildFile section */"
    if marker not in text:
        raise PatchError("PBXBuildFile section end marker not found")
    return text.replace(marker, bf_line + marker, 1)


def patch_symbols(export_dir):
    path = export_dir / "Libraries" / "il2cpp-symbols.txt"
    if not path.is_file():
        raise PatchError(f"{path} not found")
    lines = path.read_text().splitlines()
    missing = [s for s in EXTRA_SYMBOLS if s not in lines]
    if missing:
        path.write_text("\n".join(lines + missing) + "\n")


def main(argv):
    simulator = "--simulator" in argv
    args = [a for a in argv[1:] if not a.startswith("--")]
    if len(args) != 1:
        print(__doc__, file=sys.stderr)
        return 2
    export_dir = Path(args[0])
    pbx = export_dir / "Unity-iPhone.xcodeproj" / "project.pbxproj"
    try:
        if not pbx.is_file():
            raise PatchError(f"{pbx} not found")
        text = pbx.read_text()
        text = mark_header_public(text)
        text = add_data_to_framework_resources(text)
        pbx.write_text(text)
        if simulator:
            patch_symbols(export_dir)
    except PatchError as e:
        print(f"ERROR: {e}", file=sys.stderr)
        return 1
    print(f"patched {export_dir}{' (simulator)' if simulator else ''}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
