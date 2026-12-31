---@class SPFNamespace
local ns = select(2, ...)

-- English phrases are the keys, so a phrase with no translation reads as English.
---@type table<string, string>
local L = setmetatable({}, {
	__index = function(_, key)
		return key
	end,
})
ns.L = L

L["/path clear - end the current journey"] = "/path clear - end the current journey"
L["/path resume <guide> - resume restedxp, guidelime, openxp, dugi or mountbound"] =
	"/path resume <guide> - resume restedxp, guidelime, openxp, dugi or mountbound"
L["stop guiding"] = "stop guiding"
L["guide this journey"] = "guide this journey"
L["show it on the map"] = "show it on the map"
L["That guide has no step to follow."] = "That guide has no step to follow."
L["Flight detour allowance"] = "Flight detour allowance"
L["How much extra time you are willing to spend to take a flight instead of walking."] =
	"How much extra time you are willing to spend to take a flight instead of walking."
L["%d min"] = "%d min"
L["Off-path tolerance"] = "Off-path tolerance"
L["How far you can stray from a walking path before a new one is searched."] =
	"How far you can stray from a walking path before a new one is searched."
L["Click to use %s"] = "Click to use %s"
L["Click to equip %s"] = "Click to equip %s"
L["Click to cast %s"] = "Click to cast %s"
L["The travel action will update after combat."] = "The travel action will update after combat."
L["Avoid this boat"] = "Avoid this boat"
L["Avoid this zeppelin"] = "Avoid this zeppelin"
L["Avoid this lift"] = "Avoid this lift"
L["Avoid this tram"] = "Avoid this tram"
L["Avoid this flight"] = "Avoid this flight"
L["Avoid this portal"] = "Avoid this portal"
L["Avoid this passage"] = "Avoid this passage"
L["Undo"] = "Undo"
L["Allow this transport again and find a new route."] = "Allow this transport again and find a new route."
L["Find a new route without this transport. You can clear avoided transport in Settings."] =
	"Find a new route without this transport. You can clear avoided transport in Settings."
L["No route remains without %s. Right-click to undo."] = "No route remains without %s. Right-click to undo."
L["Avoided transport"] = "Avoided transport"
L["Clear avoided transport"] = "Clear avoided transport"
L["Clear this character's avoided transport so the planner can use it again."] =
	"Clear this character's avoided transport so the planner can use it again."
L["%s-right-click the map to mark a road or wall for a report."] =
	"%s-right-click the map to mark a road or wall for a report."
L["Mark: road missing here"] = "Mark: road missing here"
L["Mark: wall here"] = "Mark: wall here"
L["%s-right-click this mark to remove it, copy the report or clear every mark."] =
	"%s-right-click this mark to remove it, copy the report or clear every mark."
L["Save this spot in the report to help fix the walking map."] =
	"Save this spot in the report to help fix the walking map."
L["This spot has no world coordinates. Choose another spot."] =
	"This spot has no world coordinates. Choose another spot."
L["Copy road and wall report"] = "Copy road and wall report"
L["Open the report so you can copy and paste it into a bug report."] =
	"Open the report so you can copy and paste it into a bug report."
L["Remove this mark"] = "Remove this mark"
L["Remove this mark from the map and report."] = "Remove this mark from the map and report."
L["Clear marks"] = "Clear marks"
L["Remove all saved road and wall marks from the map and report."] =
	"Remove all saved road and wall marks from the map and report."
L["Road and wall report"] = "Road and wall report"
L["Journey start: %s"] = "Journey start: %s"
L["Journey goal: %s"] = "Journey goal: %s"
L["Rides to spend less time walking through %s (level %s)"] = "Rides to spend less time walking through %s (level %s)"
L["Descend into %s"] = "Descend into %s"
L["Descend underground"] = "Descend underground"
L["Show minimap trail"] = "Show minimap trail"
L["Line style"] = "Line style"
L["Dotted"] = "Dotted"
L["Solid"] = "Solid"
L["Show the Nearby services map button"] = "Show the Nearby services map button"
L["Faction auction house"] = "Faction auction house"
L["Neutral auction house"] = "Neutral auction house"
L["A button on the world map. Left-click opens Nearby services; right-click chooses which services show on the map."] =
	"A button on the world map. Left-click opens Nearby services; right-click chooses which services show on the map."
L["Left-click to open Nearby services."] = "Left-click to open Nearby services."
L["Right-click to choose map services."] = "Right-click to choose map services."
L["Use TomTom's arrow"] = "Use TomTom's arrow"
L["With TomTom installed, point TomTom's arrow at each step instead of our arrow and the game's marker."] =
	"With TomTom installed, point TomTom's arrow at each step instead of our arrow and the game's marker."
L["Mailbox"] = "Mailbox"
L["Cooking fire"] = "Cooking fire"
L["A permanent fire for cooking recipes that need one."] = "A permanent fire for cooking recipes that need one."
L["Follow Mountbound guides"] = "Follow Mountbound guides"
L["Plan journeys to Mountbound's current guide step."] = "Plan journeys to Mountbound's current guide step."
L["Mountbound"] = "Mountbound"
L["Bearing only (not a route)"] = "Bearing only (not a route)"
L["Follow OpenXP guides"] = "Follow OpenXP guides"
L["OpenXP guide"] = "OpenXP guide"
L["Resume OpenXP guide"] = "Resume OpenXP guide"
L["Plan journeys to OpenXP's current guide step. OpenXP's arrow steps aside while ours draws."] =
	"Plan journeys to OpenXP's current guide step. OpenXP's arrow steps aside while ours draws."
L["Use engineering teleports"] = "Use engineering teleports"
L["Journeys can start with an engineering teleporter in your bags, cooldown counted."] =
	"Journeys can start with an engineering teleporter in your bags, cooldown counted."
L["Equip %s, then use it when ready"] = "Equip %s, then use it when ready"
L["A RestedXP route no longer drops while the guide moves to its next waypoint."] =
	"A RestedXP route no longer drops while the guide moves to its next waypoint."
L["Shortest Path"] = "Shortest Path"
L["Left-click: open settings"] = "Left-click: open settings"
L["Shift-click: resume the RestedXP guide"] = "Shift-click: resume the RestedXP guide"
L["Follow FojjiCore's /way"] = "Follow FojjiCore's /way"
L["While FojjiCore handles /way, each /way point it sets also starts a journey here. FojjiCore keeps its own arrow and waypoint list."] =
	"While FojjiCore handles /way, each /way point it sets also starts a journey here. FojjiCore keeps its own arrow and waypoint list."
L["FojjiCore waypoint"] = "FojjiCore waypoint"
L["Set with FojjiCore's /way."] = "Set with FojjiCore's /way."
L["Show ground trail"] = "Show ground trail"
L["Show lights along your outdoor walking route."] = "Show lights along your outdoor walking route."
L["/path trail - switch the ground trail on or off"] = "/path trail - switch the ground trail on or off"
L["Ground trail on"] = "Ground trail on"
L["Ground trail off"] = "Ground trail off"
L["Walking beside a sloped path no longer leaves the direction arrow pointing back at a bend you already passed."] =
	"Walking beside a sloped path no longer leaves the direction arrow pointing back at a bend you already passed."
L["Dim the arrow when facing away"] = "Dim the arrow when facing away"
L["Fades the arrow while the way to go is behind you. Off, it stays at full brightness."] =
	"Fades the arrow while the way to go is behind you. Off, it stays at full brightness."
