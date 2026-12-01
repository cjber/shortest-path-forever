-- The spawns that stand on the walking mesh, with the height of the surface they stand on, decided by the runtime's own
-- rules (Routing/MeshTile.lua): Data/Heights.lua's rows and Data/IdleSpawns.lua's. tools/bake_mesh_heights.lua runs it
-- over a pack, tests/mesh_heights_spec.lua over built tiles.
-- Use: local kept, idle, report = assert(loadfile("tools/mesh_heights.lua"))(ns, spawns)
-- ns holds the mesh runtime with the tiles installed; spawns is a list of { map, npc, x, y, z, idle } (world yards; npc
-- the creature's ID, 0 for a quest object; idle true for a creature that stands at its spawn).
--
-- Every test runs at the rounded spot and height the data holds, as the reader will pass them:
-- - A spawn stands on the triangle MeshTile.Stand gives at its height; one standing on none (a unit hovering above any
--   floor) is left out, as is a spot whose rounded height stands on another triangle.
-- - kept, { map, x, y, z } per spot: where the spawns there stand on one triangle and a heightless end there
--   (MeshTile.Locate with no height) is placed on another, so a journey's goal needs the height to end on its floor.
-- - idle, { map, npc, x, y, z } per creature and spot, for each idle creature with an ID.
-- - Spawns at one spot (one creature's, for idle) on different triangles cancel: a height there would guess.
-- report counts the spawns on no tile, those standing on nothing, and the spots whose rounded height moves them.
local ns, spawns = ...
local T = ns.MeshTile
local TILE, STEPS = T.TILE, T.STEPS
local floor = math.floor

local function round(v)
	return floor(v + 0.5)
end

-- Spawns by tile, so each tile is read once.
local byTile, tiles = {}, {}
for _, s in ipairs(spawns) do
	local x, y = round(s[3]), round(s[4])
	local key = s[1] * 10000 + (31 - floor(x / TILE)) * 100 + 31 - floor(y / TILE)
	if not byTile[key] then
		byTile[key] = {}
		tiles[#tiles + 1] = key
	end
	table.insert(byTile[key], { map = s[1], npc = s[2], x = x, y = y, z = s[5], idle = s[6] })
end
table.sort(tiles)

local report = { offTiles = 0, standing = 0, rounding = 0 }
-- spot -> { t, z } or false where spawns on different triangles met; in first-seen order
local spots, spotOrder, idleSpots, idleOrder = {}, {}, {}, {}
local function remember(set, order, key, t, z, row)
	local seen = set[key]
	if seen == nil then
		set[key] = { t = t, z = z, row = row }
		order[#order + 1] = key
	elseif seen and seen.t ~= t then
		set[key] = false
	end
end

local heightless = {}
for _, key in ipairs(tiles) do
	local map, row, col = floor(key / 10000), floor(key / 100) % 100, key % 100
	local tile = T.Get(map, row, col)
	if tile then
		T.Prepare(tile)
	end
	for _, s in ipairs(byTile[key]) do
		if not tile then
			report.offTiles = report.offTiles + 1
		else
			local X, Y = s.x * STEPS, s.y * STEPS
			local t = T.Stand(tile, X, Y, s.z)
			if not t then
				report.standing = report.standing + 1
			else
				local z = round(T.Height(tile, t, X, Y))
				if T.Stand(tile, X, Y, z) ~= t then
					report.rounding = report.rounding + 1
				else
					local spot = map .. " " .. s.x .. " " .. s.y
					if heightless[spot] == nil then
						heightless[spot] = T.Locate(tile, X, Y)
					end
					remember(spots, spotOrder, spot, t, z, { map, s.x, s.y, z })
					if s.idle and s.npc > 0 then
						remember(idleSpots, idleOrder, spot .. " " .. s.npc, t, z, { map, s.npc, s.x, s.y, z })
					end
				end
			end
		end
	end
end

local kept, idle = {}, {}
for _, spot in ipairs(spotOrder) do
	local s = spots[spot]
	if s and s.t ~= heightless[spot] then
		kept[#kept + 1] = s.row
	end
end
for _, key in ipairs(idleOrder) do
	if idleSpots[key] then
		idle[#idle + 1] = idleSpots[key].row
	end
end
return kept, idle, report
