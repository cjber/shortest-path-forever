"""Flight durations from InFlight's Defaults.lua, read as the addon itself loads them on WoW: Forever."""

import re


def observations(content, table):
    section = content.split(f"local {table} = {{", 1)[1].split("\n}\n", 1)[0]
    found, faction, source = {}, None, None
    for line in section.splitlines():
        side = re.fullmatch(r'  \["(\w+)"\] = \{', line)
        node = re.fullmatch(r"    \[(\d+)\] = \{", line)
        duration = re.fullmatch(r"      \[(\d+)\] = (\d+),", line)
        if side:
            faction = side[1]
        elif node:
            source = int(node[1])
        elif duration and source is not None:
            found[faction, source, int(duration[1])] = int(duration[2])
    if not found:
        raise ValueError(f"InFlight {table} section has no duration pairs")
    return found


def inflight(content):
    """The Classic Era table with global_forever applied on top, per faction."""
    observed = observations(content, "global_classic") | observations(content, "global_forever")
    durations = {}
    for (_, source, destination), seconds in observed.items():
        # Shared neutral endpoints occasionally have faction-specific observations.
        key = source, destination
        durations[key] = min(seconds, durations.get(key, seconds))
    return durations
