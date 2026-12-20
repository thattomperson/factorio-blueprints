#!/usr/bin/env python3
"""Check the mod's locale files the way Factorio reads them, so a broken one fails CI instead of the game.

Every line must be blank, a comment (; or #), a [section] or key=value. Keys must be unique in their section.
Every "bpd.<key>" the Lua code names (a whole string, not one built by concatenation) must exist in English.

Usage: python3 -I tools/check-locale.py
"""
import glob, os, re, sys

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
errors = []
english = {}

for path in sorted(glob.glob(os.path.join(root, "locale", "*", "*.cfg"))):
    rel = os.path.relpath(path, root)
    section = ""
    seen = set()
    with open(path, encoding="utf-8") as f:
        for n, raw in enumerate(f, 1):
            line = raw.rstrip("\r\n")
            stripped = line.strip()
            if not stripped or stripped[0] in ";#":
                continue
            m = re.fullmatch(r"\[([^\]]+)\]", stripped)
            if m:
                section = m.group(1)
                continue
            key, sep, value = line.partition("=")
            if not sep or not key.strip():
                errors.append(f"{rel}:{n}: not a [section] or key=value line (a raw line break inside a value?): {line[:80]!r}")
                continue
            full = f"{section}.{key.strip()}"
            if full in seen:
                errors.append(f"{rel}:{n}: duplicate key {full}")
            seen.add(full)
            if os.path.basename(os.path.dirname(path)) == "en":
                english[full] = value

for path in sorted(glob.glob(os.path.join(root, "scripts", "*.lua")) + [os.path.join(root, "control.lua")]):
    rel = os.path.relpath(path, root)
    with open(path, encoding="utf-8") as f:
        for n, line in enumerate(f, 1):
            for m in re.finditer(r'"(bpd\.[A-Za-z0-9_\-]+)"(\s*\.\.)?', line):
                key, concatenated = m.group(1), m.group(2)
                if concatenated or key.endswith("-"):
                    continue   # the rest of the key is added at run time
                if key not in english:
                    errors.append(f"{rel}:{n}: locale key {key} is not in locale/en")

if errors:
    print("\n".join(errors))
    sys.exit(1)
print(f"locale ok ({len(english)} English keys)")
