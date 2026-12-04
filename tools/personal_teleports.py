"""Extract personal teleports from the pinned client tables and server landings."""

from collections import defaultdict

# ImplicitTarget DEST_HOME (the bind point) and DEST_DB (the server's spell_target_position row).
TELEPORT_EFFECTS = {5, 252}
DEST_HOME, DEST_DB = 9, 17
# The Gadgetzan transporter calls a server script (CMaNGOS mangos-classic, SpellEffects.cpp).
# The script casts 23441 on success, or a separate spell on failure. classic-db has both rows but
# nothing joins them. Direct item teleports such as the Everlook ripper's 23442 need no entry here.
SCRIPTED_ITEM_TELEPORTS = {23453: 23441}
TRINKET = 12  # InventoryType, the trinket equipment slot.


def personal_teleports(tables, positions, maps):
    """Class teleports (SkillLineAbility with a class) and items with on-use teleports.

    Returns the entries, each with its spell name for the comments, and the class teleports with no sourced
    destination on a continent with walking maps.
    """
    names = {int(r["ID"]): r["Name_lang"] for r in tables["SpellName"]}
    targets = {
        int(r["SpellID"]): int(r["ImplicitTarget_1"])
        for r in tables["SpellEffect"]
        if int(r["Effect"]) in TELEPORT_EFFECTS and int(r["ImplicitTarget_1"]) in (DEST_HOME, DEST_DB)
    }
    classes = {int(r["Spell"]) for r in tables["SkillLineAbility"] if int(r["ClassMask"])}
    # TriggerType 0 is an item use; 6 teaches a spell, as the Tablet of Astral Recall does.
    effects = {int(r["ID"]): int(r["SpellID"]) for r in tables["ItemEffect"] if int(r["TriggerType"]) == 0}
    items = {int(r["ID"]): int(r["InventoryType"]) for r in tables["ItemSparse"]}
    carriers = defaultdict(set)
    for row in tables["ItemXItemEffect"]:
        if int(row["ItemID"]) in items and int(row["ItemEffectID"]) in effects:
            carriers[effects[int(row["ItemEffectID"])]].add(int(row["ItemID"]))
    casts = {int(r["ID"]): int(r["Base"]) for r in tables["SpellCastTimes"]}
    cast_index = {
        int(r["SpellID"]): int(r["CastingTimeIndex"]) for r in tables["SpellMisc"] if r["DifficultyID"] == "0"
    }
    reagents = {}
    for row in tables["SpellReagents"]:
        needed = {int(row[f"Reagent_{i}"]): int(row[f"ReagentCount_{i}"]) for i in range(8)}
        reagents[int(row["SpellID"])] = {item: count for item, count in needed.items() if item and count > 0}
    entries, unsourced = [], []
    for spell, target in sorted(targets.items()):
        if spell not in classes:
            continue
        entry = {"spell": spell}
        if target == DEST_HOME:
            entry["bind"] = True
        elif positions.get(spell, {}).get("map") in maps:
            entry["to"] = positions[spell]
        else:
            unsourced.append(f"{names[spell]} ({spell})")
            continue
        entry["cast"] = casts[cast_index[spell]]
        if reagents.get(spell):
            entry["reagents"] = reagents[spell]
        entries.append((names[spell], entry))
    # Keep one entry per item that carries the spell. Only a sourced landing on a continent with walking maps
    # can start a journey. Failure spells are never priced as the item's landing.
    for spell, carried in sorted(carriers.items()):
        landing = spell if spell in targets else SCRIPTED_ITEM_TELEPORTS.get(spell)
        target = targets.get(landing, -1)
        if target == DEST_HOME:
            carried = carried if len(carried) == 1 else set()
        elif positions.get(landing, {}).get("map") not in maps:
            carried = set()
        for item in sorted(carried):
            entry = {"spell": spell, "item": item}
            if target == DEST_HOME:
                entry["bind"] = True
            else:
                entry["to"] = positions[landing]
                # The Forever versions of the original devices are used from the bags.
                # Their EZ-Thro and SAF-T variants occupy a trinket slot.
                if items[item] == TRINKET:
                    entry["requiresEquip"] = True
            entry["cast"] = casts[cast_index[spell]]
            entries.append((names[spell], entry))
    entries.sort(key=lambda pair: (pair[1]["spell"], pair[1].get("item", 0)))
    return entries, unsourced

