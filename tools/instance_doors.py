"""Forever's new dungeon doors, which classic-db predates."""

# Forever's new dungeons: [AreaTrigger on a walking continent] = the instance map it leads into. Only the Shaper's
# Terrace has a door trigger in the AreaTrigger table at the pinned build (10557, in the Barrens, with its exit trigger
# 10556 on the instance map); the instance's AreaTable is "Excavation Site - Bael Modan". WFA-28: curated pairing.
FOREVER_DOORS = {10557: 3001}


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
