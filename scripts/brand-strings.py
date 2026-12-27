#!/usr/bin/env python3
"""Make the String Catalog say Optician where Crisp's text says Crisp.

The keys are Crisp's English text and stay as they are, so its changes merge cleanly; only what people read is
replaced. Run it again after merging from Crisp. With --check it changes nothing and fails if a run is due.
"""
import json
import re
import sys

CATALOG = "Crisp/Resources/Localizable.xcstrings"
# These are about Crisp itself.
ABOUT_CRISP = {"Built on Crisp by Didrik Galteland, who did most of the work.", "Support Crisp"}


def branded(text: str) -> str:
    # The same rule as branded() in CrispControlModes.swift.
    return text.replace("crispctl", "opticianctl").replace("Crisp", "Optician")


raw = open(CATALOG, encoding="utf-8").read()
catalog = json.loads(raw)
for key, entry in catalog["strings"].items():
    if key in ABOUT_CRISP or branded(key) == key:
        continue
    languages = entry.setdefault("localizations", {})
    languages.setdefault("en", {"stringUnit": {"state": "translated", "value": key}})
    for language in languages.values():
        language["stringUnit"]["value"] = branded(language["stringUnit"]["value"])
    entry["localizations"] = dict(sorted(languages.items()))

out = json.dumps(catalog, ensure_ascii=False, indent=2, separators=(",", " : "))
out = re.sub(r'^(\s*)("(?:[^"\\]|\\.)*") : \{\}(,?)$', r"\1\2 : {\n\n\1}\3", out, flags=re.M)  # as Xcode writes it
out += "\n" if raw.endswith("\n") else ""
if out == raw:
    sys.exit(0)
if "--check" in sys.argv:
    sys.exit(f"{CATALOG} still says Crisp somewhere: run scripts/brand-strings.py")
open(CATALOG, "w", encoding="utf-8").write(out)
