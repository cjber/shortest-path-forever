"""Refuse secret comparisons and wrong-flavor APIs in this addon's shipped Lua (forever_tools.wowlua).

wowlua-ls checks Lua against the WoW client. This lint keeps its secret-value and wrong-flavor-API findings and
drops its general type diagnostics. A finding is excused by `-- wowlua-ok: <reason>` on its line or the line above;
a waiver that names no reason or excuses nothing fails.
"""

import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
# forever_tools is tools/forever_tools in a consumer and the skill pack's tooling in forever-core.
TOOLS = Path(__file__).resolve().parent
for _base in (TOOLS, TOOLS.parent / ".agents/skills/wow-forever-addon/tooling"):
    if (_base / "forever_tools" / "wowlua.py").is_file():
        if str(_base) not in sys.path:
            sys.path.insert(0, str(_base))
        break

from forever_tools import wowlua  # noqa: E402


def main() -> int:
    return wowlua.run(ROOT)


if __name__ == "__main__":
    sys.exit(main())
