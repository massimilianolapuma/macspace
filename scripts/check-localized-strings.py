#!/usr/bin/env python3
"""Fails the build when the strings in the code and the keys of the string catalog differ (#100).

The catalog is edited by hand: a label added in the code and not in the catalog would have no
English text, and nothing else would notice. The compiler writes the strings it finds in each
source file to a .stringsdata file (SWIFT_EMIT_LOC_STRINGS); this compares them with the catalog,
both ways. Run as a build phase after the sources compile; it reads Xcode's build settings from
the environment.
"""
import glob
import json
import os
import sys


def main():
    catalog_path = os.path.join(os.environ["SRCROOT"], "App/MacSpace/Resources/Localizable.xcstrings")
    with open(catalog_path, encoding="utf-8") as file:
        catalog = set(json.load(file)["strings"])

    objects = os.environ["OBJECT_FILE_DIR_normal"]
    target = os.environ["TARGET_NAME"]
    failed = False
    for arch in os.environ["ARCHS"].split():
        folder = os.path.join(objects, arch)
        # A removed source file leaves its .stringsdata behind: only today's sources count.
        with open(os.path.join(folder, target + ".SwiftFileList"), encoding="utf-8") as file:
            sources = {line.strip() for line in file if line.strip()}
        found = {}
        read = 0
        for path in glob.glob(os.path.join(folder, "*.stringsdata")):
            with open(path, encoding="utf-8") as file:
                data = json.load(file)
            if data.get("source") not in sources:
                continue
            read += 1
            for table, entries in data.get("tables", {}).items():
                for entry in entries:
                    if table != "Localizable":
                        print(f"{data['source']}:{entry['location']['startingLine']}: error: "
                              f"string in table {table}: the catalog is Localizable")
                        failed = True
                    found.setdefault(entry["key"], (data["source"], entry["location"]["startingLine"]))
        if read == 0:
            print(f"error: no extracted strings in {folder}: is SWIFT_EMIT_LOC_STRINGS on?")
            return 1
        for key in sorted(set(found) - catalog):
            source, line = found[key]
            print(f"{source}:{line}: error: string not in the catalog (add it with its Italian and "
                  f"English text): {key!r}")
            failed = True
        for key in sorted(catalog - set(found)):
            print(f"{catalog_path}: error: catalog key no longer in the code (remove it): {key!r}")
            failed = True
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
