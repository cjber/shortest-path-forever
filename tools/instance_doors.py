"""Curated instance door pairings: each door's exit, for its height, and Forever's new doors."""

# Forever's new dungeons: [AreaTrigger on a walking continent] = the instance map it leads into. Only the Shaper's
# Terrace has a door trigger in the AreaTrigger table at the pinned build (10557, in the Barrens, with its exit trigger
# 10556 on the instance map); the instance's AreaTable is "Excavation Site - Bael Modan". WFA-28: curated pairing.
FOREVER_DOORS = {10557: 3001}

# Each instance's classic-db areatrigger_teleport exit, whose landing gives its corpse-point door its height. 189 has
# four wing exits onto one court (602, 604, 606 and 608); 608 is paired. Heightless: 329 and 349 (no exit row lands at
# the door), and 429, 469, 509 and 531 (their exits land somewhere other than the corpse point).
INSTANCE_EXITS = {
    33: 194,  # Shadowfang Keep - Exiting
    34: 503,  # Stormwind stockades - Exiting
    36: 119,  # Deadmines - Exiting
    43: 226,  # The Barrens - Wailing Caverns
    47: 242,  # Razorfen Kraul - Exiting
    48: 259,  # Blackfathom Deeps Instance Start
    70: 288,  # Uldaman - Exiting
    90: 322,  # Gnomeregan Instance Start
    109: 448,  # Altar of Atal'Hakkar (Sunken Temple) - Exiting
    129: 444,  # Razorfen Downs Instance Start
    189: 608,  # Scarlet Monestary Library - Exiting
    209: 922,  # Zul'Farrak - Exiting
    229: 1470,  # Blackrock Spire - Exiting
    230: 1472,  # Blackrock Depths - Exiting
    249: 1064,  # Onyxia's Lair - Exiting
    289: 2568,  # Scholomance - Exiting
    309: 3930,  # Zul'Gurub - Exiting
    389: 2226,  # Ragefire Chasm - Exiting
    409: 2890,  # Molten Core Entrance, Inside
}


def exit_height(target, door, triggers, teleports):
    """The height of an instance's door: that of its INSTANCE_EXITS landing. Raises ValueError when the exit is missing
    from classic-db, lands off the door's continent, or has an AreaTrigger row on a map other than the instance."""
    key = INSTANCE_EXITS[target]
    landing, row = teleports.get(key), triggers.get(key)
    if landing is None:
        raise ValueError(f"{door['name']}: missing classic-db exit trigger {key}")
    if landing["map"] != door["map"]:
        raise ValueError(f"{door['name']}: exit trigger {key} lands on map {landing['map']}, not {door['map']}")
    if row and int(row["ContinentID"]) != target:
        raise ValueError(f"{door['name']}: exit trigger {key} is on map {row['ContinentID']}, not {target}")
    return landing["z"]


def forever_doors(triggers):
    """{AreaTrigger: instance map} for Forever's new dungeons that have a door trigger in the AreaTrigger table.

    classic-db predates them, so no areatrigger_teleport names their target; FOREVER_DOORS pairs each outside trigger
    with its instance, and the instance's own exit trigger (a row on the instance map) must exist in the table."""
    found = {}
    for trigger, target in FOREVER_DOORS.items():
        exits = [row for row in triggers.values() if int(row["ContinentID"]) == target]
        if trigger not in triggers or not exits:
            raise ValueError(f"Forever door {trigger} for map {target}: no trigger or no exit trigger in the instance")
        found[trigger] = target
    return found
