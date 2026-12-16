"""The newest WoW: Forever client build listed on wago.tools."""

import json
import urllib.request

BUILDS_URL = "https://wago.tools/api/builds"
# Wago publishes the live Forever client under its own `wowf` product; `wow_classic_beta` also carries Classic betas.
LIVE_PRODUCT = "wowf"


def version_key(version: str) -> tuple[int, ...]:
    return tuple(int(part) for part in version.split("."))


def select(builds: dict) -> str:
    """The highest live Forever build in a wago.tools build catalogue."""
    live = builds.get(LIVE_PRODUCT)
    if not live:
        raise SystemExit("no live Forever build listed on wago.tools")
    return max((build["version"] for build in live), key=version_key)


def latest(user_agent: str) -> str:
    """The highest live Forever build listed under wago.tools' wowf product."""
    request = urllib.request.Request(BUILDS_URL, headers={"User-Agent": user_agent})
    with urllib.request.urlopen(request, timeout=60) as response:
        builds = json.load(response)
    return select(builds)
