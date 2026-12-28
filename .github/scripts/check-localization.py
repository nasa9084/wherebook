#!/usr/bin/env python3
"""Check that every Japanese string literal in the app has an English translation in Localizable.xcstrings.

The catalog's keys are the Japanese text in the code, with interpolations as format specifiers (%lld, %@); each key
lists both its English and its Japanese (the same as the key). A literal is matched to a key with both reduced to "{}"
in place of each interpolation. Exits with 1 when a literal has no key, or a key lacks English or Japanese."""
import glob
import json
import re
import sys

CATALOG = "Sources/Wherebook/Localizable.xcstrings"
SOURCES = ["Sources/Wherebook/*.swift", "Apps/RecordingActivityWidget/*.swift"]
JAPANESE = re.compile("[ぁ-んァ-ヶ一-龥]")
SPECIFIER = re.compile(r"%(?:\d+\$)?(?:lld|ld|d|@|f|\.\d+f)")


def literal_end(line, i):
    """The index just after the string literal starting at line[i] (a quote). Handles \\( ... ) with nested strings"""
    j, depth = i + 1, 0
    while True:
        c = line[j]
        if depth == 0:
            if line.startswith("\\(", j):
                depth, j = 1, j + 2
                continue
            if c == "\\":
                j += 2
                continue
            if c == '"':
                return j + 1
        else:
            if c == "(":
                depth += 1
            elif c == ")":
                depth -= 1
            elif c == '"':
                j = literal_end(line, j)
                continue
        j += 1


def without_interpolations(text):
    out, j = "", 0
    while j < len(text):
        if text.startswith("\\(", j):
            depth, k = 1, j + 2
            while depth:
                depth += {"(": 1, ")": -1}.get(text[k], 0)
                k += 1
            out, j = out + "{}", k
        else:
            out, j = out + text[j], j + 1
    return out


def main():
    with open(CATALOG, encoding="utf-8") as f:
        strings = json.load(f)["strings"]
    keys = {SPECIFIER.sub("{}", key): key for key in strings}
    errors = []
    used = set()
    for path in sorted(path for pattern in SOURCES for path in glob.glob(pattern)):
        with open(path, encoding="utf-8") as f:
            for number, line in enumerate(f, 1):
                if line.lstrip().startswith("//"):
                    continue
                i = line.find('"')
                while i >= 0:
                    end = literal_end(line, i)
                    text = line[i + 1:end - 1]
                    if JAPANESE.search(text):
                        normalized = without_interpolations(text)
                        if normalized in keys:
                            used.add(keys[normalized])
                        else:
                            errors.append(f"{path}:{number}: not in {CATALOG}: \"{text}\"")
                    i = line.find('"', end)
    for key, entry in strings.items():
        localizations = entry.get("localizations", {})
        if not localizations.get("en"):
            errors.append(f"{CATALOG}: no English for \"{key}\"")
        # Without Japanese listed, the build makes no ja.lproj and Japanese devices see English
        if not localizations.get("ja"):
            errors.append(f"{CATALOG}: no Japanese for \"{key}\" (give the key itself)")
    for key in strings:
        if JAPANESE.search(key) and key not in used:
            print(f"note: \"{key}\" is in the catalog but not found in the code (maybe unused)")
    for error in errors:
        print(f"::error::{error}")
    print(f"{len(strings)} strings in the catalog, {len(errors)} problems")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
