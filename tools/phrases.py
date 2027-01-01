#!/usr/bin/env python3
"""Print every phrase the addon translates, as a translation file to copy (stdlib only).

The phrases are the `L["..."]` keys in the Lua files the TOC loads, or the text a shared file passes to its
`phrase("...")` helper, English text being its own key. The output is committed as Locales/phrases.txt, and
tests/locales_spec.lua fails when the two differ, so after changing a phrase run

    python3 tools/phrases.py > Locales/phrases.txt

A translator copies it to Locales/<locale>.lua and translates the right-hand sides (Locales/README.md).
"""

import re
from pathlib import Path

if __package__:
    from .forever_tools.toc import file_lines
else:
    from forever_tools.toc import file_lines

ROOT = Path(__file__).resolve().parent.parent
TOC = ROOT / "ShortestPathForever.toc"
PHRASE = re.compile(r'\bL\["((?:\\.|[^"\\])*)"\]')
# A shared Forever file may choose its English text with a helper, `phrase("%s is out of date.", name)`, and read
# ns.L by that same key, so those strings are phrases too. StyLua wraps a long string onto the line after `phrase(`.
PHRASE_HELPER = re.compile(r'\bphrase\(\s*"((?:\\.|[^"\\])*)"')
# Place names the generated data spells in English and the code reads through L: every lift and tram
# site and stop in Data/Transports.lua, and each shipped portal in Data/Portals.lua with the place it leads to
# (Planner.PortalDestination drops its "Passage to " or "Portal to ").
DATA_NAME = re.compile(r'\b(?:site|name) = "((?:\\.|[^"\\])*)"')
PORTALS = re.compile(r"^ns\.Portals = \{$(.*?)^\}$", re.M | re.S)
PORTAL_WORDS = re.compile(r"^[A-Za-z]+ to ")


def data_places():
    found = set(DATA_NAME.findall((ROOT / "Data" / "Transports.lua").read_text(encoding="utf-8")))
    portals = PORTALS.search((ROOT / "Data" / "Portals.lua").read_text(encoding="utf-8"))
    for name in DATA_NAME.findall(portals.group(1)):
        found.update((name, PORTAL_WORDS.sub("", name)))
    return found


DYNAMIC = tuple(sorted(data_places()))
HEADER = """\
-- Copy this file to Locales/deDE.lua (or your language's code), set that code below, translate the text on the
-- right of each line and delete any line you leave in English. Then add the file to ShortestPathForever.toc after
-- Locales\\enUS.lua. See Locales/README.md.
local _, ns = ...
if GetLocale() ~= "deDE" then
	return
end
local L = ns.L
"""


def shipped_lua():
    for entry in file_lines(TOC.read_text()):
        # Translations use the same keys; collect the English from every client.
        if entry.path.endswith(".lua") and not entry.path.startswith("Locales/"):
            yield ROOT / entry.path


def phrases():
    found = set(DYNAMIC)
    for path in shipped_lua():
        text = path.read_text()
        found.update(PHRASE.findall(text))
        found.update(PHRASE_HELPER.findall(text))
    return sorted(found)


if __name__ == "__main__":
    print(HEADER, end="")
    for phrase in phrases():
        print(f'L["{phrase}"] = "{phrase}"')
