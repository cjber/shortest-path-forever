---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- A map of a place under another one you can walk on: the height of its floor, the height at which the surface
-- over the city begins, and the height of the surface itself where a click on that map names it. A click on the
-- city's own map names the city floor under the spot, falling back to `floor` where the walking grid holds none
-- (#1660); a click on a map that lies over it names the surface above, since the same 2D spot there holds both
-- floors (#923). The Undercity's main floor is its flight master's (Data/Taxi.lua node 11), and the surface above
-- is the Ruins of Lordaeron, at the height of the three lift tops (Data/Transports.lua docks 1009, 1011 and 1013).
-- Ironforge's main floor is 502, with ledges above it and the mountain over the city higher still; a click on Dun
-- Morogh over it names no surface.
---@class SPFUnderground
---@field floor number
---@field ceiling number
---@field surface number?
---@field ledges boolean? floors stand above the main one, up to the ceiling
---@type table<number, SPFUnderground>
local UNDERGROUND = {
	[1455] = { floor = 502, ceiling = 545, ledges = true },
	[1458] = { floor = -43.1, ceiling = 55.718, surface = 55.718 },
}

-- The height of the NPC or quest object spawn nearest (x, y) on map, within radius yards, when it stands over or
-- under another walkable surface (Data/Heights.lua). QuestieDB's spawns have no height, so a journey to one ended on
-- the cheapest surface there: the hill over Azurelode Mine rather than the miners inside it. With this height the walk
-- ends on the spawn's own floor (Path.lua's snap); a spawn with one surface around it is not listed and needs none.
---@param map number
---@param x number
---@param y number
---@param radius number
---@return number?
function ns.SpawnHeight(map, x, y, radius)
	local heights = ns.SpawnHeights and ns.SpawnHeights[map]
	local st = heights and ns.PathGrid.State(map)
	if not st then
		return nil
	end
	-- A list is one Nav cluster's; the box's corners name every cluster it reaches, a radius being far below a tile.
	local best, gap, seen = nil, radius * radius, {}
	for _, dx in ipairs({ -radius, radius }) do
		for _, dy in ipairs({ -radius, radius }) do
			local k = ns.PathGrid.locate(st, x + dx, y + dy)
			if k and not seen[k] then
				seen[k] = true
				for sx, sy, sz in (heights[k + 1] or ""):gmatch("(%S+) (%S+) (%S+)") do
					local d = (tonumber(sx) - x) ^ 2 + (tonumber(sy) - y) ^ 2
					if d <= gap then
						best, gap = tonumber(sz), d
					end
				end
			end
		end
	end
	return best
end

-- The stack whose map covers a world position: the client puts the position on that map in [0, 1] when it does.
---@param continent number
---@param world Vector2DMixin
---@return SPFUnderground?
local function StackOver(continent, world)
	for id, stack in pairs(UNDERGROUND) do
		if stack.surface then
			local map, position = C_Map.GetMapPosFromWorldPos(continent, world, id)
			if map == id and position then
				local x, y = position:GetXY()
				if x >= 0 and x <= 1 and y >= 0 and y <= 1 then
					return stack
				end
			end
		end
	end
end

-- The city floor under a spot on an underground map, when the walking grid holds one (#1660). Deeper quarters sit
-- below the city's main floor (the Undercity's War Quarter and Apothecarium lie below the Trade Quarter ring), so
-- keeping one height for the whole map pulls those clicks onto an upper walkway. Walks outward ring by ring up to
-- PathGrid.SNAP cells, matching PathGrid.snap: the first ring with a dry surface below the city's ceiling decides,
-- keeping stack.floor when a floor is within ZTOL of it and otherwise taking the closest floor at most ZTOL above it,
-- or any floor under the ceiling where the city has ledges. Reads the cluster through Quiet so a click in a secure
-- hook never yields.
---@param continent number
---@param x number
---@param y number
---@param stack SPFUnderground
---@return number?
local function FloorAt(continent, x, y, stack)
	local Grid = ns.PathGrid
	local st = Grid and Grid.State(continent)
	if not st then
		return nil
	end
	local k, lc = Grid.locate(st, x, y)
	if not k or not lc then
		return nil
	end
	local values = Grid.Quiet(Grid.grid, st, k)
	local z, at = st.z[k], st.at[k]
	if not (values and z and at) then
		return nil
	end
	local C, ztol = st.C, Grid.ZTOL
	local over = stack.ceiling - ztol
	local top = stack.ledges and over or stack.floor + ztol
	local lx, ly = math.floor(lc / C), lc % C
	local best, gap, dry
	---@param node integer
	local function Consider(node)
		local v, h = values[node + 1], z[node + 1]
		if v and v ~= 0 and v ~= 2 and h and h < over then
			dry = true
			if h <= top then
				local d = math.abs(h - stack.floor)
				if not gap or d < gap then
					best, gap = h, d
				end
			end
		end
	end
	for r = 0, Grid.SNAP do
		for dx = -r, r do
			for dy = -r, r do
				local cx, cy = lx + dx, ly + dy
				if (dx == r or dx == -r or dy == r or dy == -r) and cx >= 0 and cy >= 0 and cx < C and cy < C then
					local cell = cx * C + cy
					Consider(cell)
					local node = at[-(cell + 1)]
					while node and at[node + 1] == cell do
						Consider(node)
						node = node + 1
					end
				end
			end
		end
		if best ~= nil and gap ~= nil then
			return gap <= ztol and stack.floor or best
		elseif dry then
			return nil
		end
	end
	return nil
end

---@param uiMapID integer
---@param x number
---@param y number
---@return SPFPoint? point, Vector2DMixin? world
local function Project(uiMapID, x, y)
	local continent, world = C_Map.GetWorldPosFromMapPos(uiMapID, CreateVector2D(x, y))
	if continent and world then
		local worldX, worldY = world:GetXY()
		return { map = continent, x = worldX, y = worldY }, world
	end
end

-- A map position in continent world yards, without resolving an underground floor: for callers like the Nearby
-- service index that only compare 2D positions and must not decode walking clusters while scanning spawns.
---@param uiMapID integer
---@param x number
---@param y number
---@return SPFPoint?
function ns.WorldPosition(uiMapID, x, y)
	local point = Project(uiMapID, x, y)
	return point
end

---@param uiMapID integer
---@param x number
---@param y number
---@return SPFPoint?
function ns.WorldPoint(uiMapID, x, y)
	local point, world = Project(uiMapID, x, y)
	if point and world then
		local own = UNDERGROUND[uiMapID]
		if own then
			point.z = FloorAt(point.map, point.x, point.y, own) or own.floor
		else
			local over = StackOver(point.map, world)
			point.z = over and over.surface
		end
		return point
	end
end
