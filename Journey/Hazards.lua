---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end
local L = ns.L

-- What a journey's walks keep away from: zones whose lowest level is well above yours (the idea is Ding!'s, by
-- Yendi) and the other faction's towns and capitals (Polestar's). A profile weights path choice: yards inside a
-- hazard count several times over while the route is chosen, but the walk's displayed time uses its real travel
-- cost. The zones and towns the journey starts and ends in are never avoided, though a hostile town there is still
-- named, and the walk straight to a goal inside a high-level zone pays for its yards in it (#1007).
local ROAD_DETOUR_MAX = 200
local FLIGHT_ALLOWANCE_MAX = 10
local LEVEL_GAP, LEVEL_CAP = 4, 10
local ZONE_CAP, TOWN_COST = 6, 6

-- A linear rise gives each level above the gap the same weight. The cap bounds the penalty for an unavoidable
-- crossing while making a much higher-level zone substantially more expensive than a marginal one. It also bounds
-- the search: a walking search settles every yard cheaper than its targets, so a 10x zone around a 1x one floods
-- the cheap ground; 6x keeps the journey bench's search time at the old flat 4x's and plans the same routes.
local function ZoneFactor(low, level)
	local gap = low - level
	if gap <= LEVEL_GAP then
		return nil
	end
	return 1 + (ZONE_CAP - 1) * (math.min(gap, LEVEL_CAP) - LEVEL_GAP) / (LEVEL_CAP - LEVEL_GAP)
end

-- A hostile town: around one of the other faction's flight masters with none of your own this near (a town both
-- sides share, like Booty Bay, has both). Its ground is the client's own town area around that flight master, where
-- Data/TownAreas.lua has one (the terrain the client calls Southshore), and a circle around it where it has not. A
-- walk is said to pass through one only nearer its middle: the search keeps the whole ground dear, but its walk may
-- still clip the edge.
local TOWN_RADIUS, SHARED, THROUGH = 150, 400, 100
-- Zone answers are kept per square of this many yards, and a hazard is sampled at most this far apart along a walk.
local CELL, STEP, SAMPLES = 64, 32, 32
-- A guard below or above its town is met only within its own few yards (Data/TownAreas.lua), which STEP can pass over.
local GUARD_STEP = 16
local KEEP = 50000

---@alias SPFGetZ fun(id: number): number?
---@class SPFHazards
---@field key string -- identifies the costs, for the searches' caches
-- On the entrance graph z values are node ids. Resolve them only where a town can charge the walk.
---@field Point fun(map: number, x: number, y: number, z?: number, heightOf?: SPFGetZ): number
-- Whether anything it charges for can lie in a box: the walking search's per-cluster test.
---@field Charged fun(map: number, minX: number, minY: number, maxX: number, maxY: number): boolean
---@field Chord fun(m:number, ax:number, ay:number, bx:number, by:number, az?:number, bz?:number, h?:SPFGetZ):number
---@field townCost number -- the largest factor a town can add to an entrance edge
---@field Near fun(map: number, minX: number, minY: number, maxX: number, maxY: number): boolean -- a town in the box
---@field TransportNear fun(map: number, x: number, y: number): boolean -- a dock or flight master within 200 yards
---@field ConnectorWalk fun(from: SPFPoint, to: SPFPoint): boolean -- a short walk next to a dock or flight master
-- The yards a walk into the goal is charged for entering the goal's high-level zone, on top of its own.
---@field Charge fun(map: number, ax: number, ay: number, bx: number, by: number): number
---@field goalZone? number -- the goal's high-level zone, charged on every walk into the goal
-- The mean factor along it; shares are its baked Hazards.Shares, when it has them.
---@field Segment fun(m:number, ax:number, ay:number, bx:number, by:number, s?:number[], az?:number, bz?:number):number
---@field roads? true -- Follow roads is on: walks prefer road cells (Path.lua)
---@field roadFactor? number -- cost of an off-road yard while choosing a walk, at least 1
---@field flightAllowance? number -- extra minutes a journey may spend to fly instead of walking
---@field zones table<number, number> -- [uiMap] = factor, for the avoided zones and hostile capitals
---@field cities table<number, boolean> -- every hostile capital, exempt ones included
---@field towns SPFHazardTown[] -- every hostile town, exempt ones included
---@class SPFHazardTown
---@field id number -- its flight master
---@field map number
---@field x number
---@field y number
---@field span? SPFTownHeight
---@field area? SPFTownArea -- the client's own ground for it (Data/TownAreas.lua), where it has one
---@field exempt? boolean -- the journey starts or ends in it
---@field x0 number -- the box its ground fits in, kept once per profile
---@field y0 number
---@field x1 number
---@field y1 number

---@class SPFHazardsModule
local Hazards = { ROAD_DETOUR_MAX = ROAD_DETOUR_MAX, FLIGHT_ALLOWANCE_MAX = FLIGHT_ALLOWANCE_MAX }
ns.Hazards = Hazards

-- The zone map under a world point, kept per CELL square: a search asks for thousands of points.
local zoneCells, zoneCount = {}, 0
-- Data/ZoneCells.lua holds the client's answer for every CELL square of the continents, as runs per column: reading
-- it costs a table lookup where C_Map costs several calls, and a first journey asks for about 20000 squares.
local baked = {}
---@return number|false|nil zone # false for no zone, nil off the baked grid
local function Baked(map, i, j)
	local grid = ns.ZoneCells and ns.ZoneCells[map]
	if not grid then
		return nil
	end
	local columns = baked[map]
	if not columns then
		columns = {}
		baked[map] = columns
	end
	local runs = columns[i]
	if runs == nil then
		local text = grid.columns[i - grid.i0 + 1]
		runs = false
		if text then
			-- "zone count zone count …" from row j0 up; zone 0 is no zone.
			runs = {}
			local at = grid.j0
			for zone, count in text:gmatch("(%d+) (%d+)") do
				at = at + tonumber(count)
				runs[#runs + 1], runs[#runs + 2] = at, tonumber(zone)
			end
		end
		columns[i] = runs
	end
	if not runs or j < grid.j0 then
		return nil
	end
	for k = 1, #runs, 2 do
		if j < runs[k] then
			return runs[k + 1] ~= 0 and runs[k + 1] or false
		end
	end
	return nil
end

---@param map number
---@param x number
---@param y number
---@return number?
local function ZoneAt(map, x, y)
	local key = (math.floor(x / CELL) + 1024) * 2048 + math.floor(y / CELL) + 1024
	local cells = zoneCells[map]
	if not cells then
		cells = {}
		zoneCells[map] = cells
	end
	local zone = cells[key]
	if zone == nil then
		if zoneCount >= KEEP then
			zoneCells, zoneCount, cells = { [map] = {} }, 0, {}
			zoneCells[map] = cells
		end
		zone = Baked(map, math.floor(x / CELL), math.floor(y / CELL))
		if zone == nil then
			local cx, cy = (math.floor(x / CELL) + 0.5) * CELL, (math.floor(y / CELL) + 0.5) * CELL
			zone = ns.ZoneMap(map, cx, cy) or false
		end
		cells[key], zoneCount = zone, zoneCount + 1
	end
	return zone or nil
end
Hazards.ZoneAt = ZoneAt

-- The level a profile plans for: the event's on a level-up, which UnitLevel can lag.
local levelSeen
---@return number
function Hazards.Level()
	local level = UnitLevel("player") or 1
	return math.max(level, levelSeen or 0)
end

local function Distance2(ax, ay, bx, by)
	return (ax - bx) ^ 2 + (ay - by) ^ 2
end

-- The share of a segment, from 0 to 1, inside a circle.
local function ShareInCircle(cx, cy, r, ax, ay, bx, by, t0, t1)
	local dx, dy, fx, fy = bx - ax, by - ay, ax - cx, ay - cy
	local a = dx * dx + dy * dy
	if a == 0 then
		return fx * fx + fy * fy <= r * r and t1 - t0 or 0
	end
	local b, c = 2 * (fx * dx + fy * dy), fx * fx + fy * fy - r * r
	local disc = b * b - 4 * a * c
	if disc <= 0 then
		return 0
	end
	local root = math.sqrt(disc)
	return math.max(0, math.min(t1, (-b + root) / (2 * a)) - math.max(t0, (-b - root) / (2 * a)))
end

-- A heightless point cannot rule out the town. Measured walks supply a surface even at a heightless player.
local function AtHeight(span, x, y, z, heightOf)
	if not span then
		return true
	end
	if heightOf and z then
		z = heightOf(z)
	end
	if not z or (z >= span.low and z <= span.high) then
		return true
	end
	if span.guards then
		for _, guard in ipairs(span.guards) do
			if z >= guard.low and z <= guard.high and Distance2(x, y, guard.x, guard.y) <= guard.radius ^ 2 then
				return true
			end
		end
	end
	return false
end

-- The interval of a straight segment within reach of the town.
local function HeightClip(span, az, bz)
	if not span or not az or not bz then
		return 0, 1
	end
	if az == bz then
		return 0, (az >= span.low and az <= span.high) and 1 or 0
	end
	local u, v = (span.low - az) / (bz - az), (span.high - az) / (bz - az)
	return math.max(0, math.min(u, v)), math.min(1, math.max(u, v))
end

-- A fixed walk stores only the share in the whole town. Its ends can rule out the town's height, but
-- a straight estimate passing near one isolated guard cannot place the actual walk beside that guard.
-- Only the two known landings can do that. The walking search checks guards along the measured route.
local function Reaches(span, ax, ay, bx, by, az, bz)
	if not (span and az and bz) or (math.max(az, bz) >= span.low and math.min(az, bz) <= span.high) then
		return true
	end
	return span.guards and (AtHeight(span, ax, ay, az) or AtHeight(span, bx, by, bz))
end

-- A town's ground from Data/TownAreas.lua: the 100/3-yard terrain chunks the client calls that town, kept once per
-- area as a set of cell numbers, x-major from the area's corner.
local TOWN_CELL = 100 / 3
local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local townCells = setmetatable({}, { __mode = "k" })
---@param area SPFTownArea
---@return table<number, boolean>
local function Cells(area)
	local cells = townCells[area]
	if not cells then
		cells = {}
		local cell = 0
		for symbol in area.cells:gmatch(".") do
			local value = (B64:find(symbol, 1, true) or 1) - 1
			for bit = 5, 0, -1 do
				if value >= 2 ^ bit then
					cells[cell] = true
					value = value - 2 ^ bit
				end
				cell = cell + 1
			end
		end
		townCells[area] = cells
	end
	return cells
end

-- Whether a world point is on a town's ground: its area's own chunk, or the fallback circle around its flight master.
---@param town SPFHazardTown
---@param map number
---@param x number
---@param y number
---@return boolean
local function InTown(town, map, x, y, z, heightOf, radius)
	if town.map ~= map then
		return false
	end
	local area = town.area
	if not area then
		return Distance2(x, y, town.x, town.y) <= (radius or TOWN_RADIUS) ^ 2 and AtHeight(town.span, x, y, z, heightOf)
	end
	local i, j = math.floor(x / TOWN_CELL) - area.i0, math.floor(y / TOWN_CELL) - area.j0
	if i < 0 or i >= area.w or j < 0 or j >= area.h then
		return false
	end
	return Cells(area)[i * area.h + j] == true and AtHeight(town.span, x, y, z, heightOf)
end

-- The box a town's ground fits in, which is all the walking search's per-cluster test needs.
---@param town SPFHazardTown
---@return number, number, number, number
local function TownBox(town)
	local area = town.area
	local x0, y0, x1, y1
	if not area then
		x0, y0, x1, y1 = town.x - TOWN_RADIUS, town.y - TOWN_RADIUS, town.x + TOWN_RADIUS, town.y + TOWN_RADIUS
	else
		x0, y0 = area.i0 * TOWN_CELL, area.j0 * TOWN_CELL
		x1, y1 = (area.i0 + area.w) * TOWN_CELL, (area.j0 + area.h) * TOWN_CELL
	end
	town.x0, town.y0, town.x1, town.y1 = x0, y0, x1, y1
	return x0, y0, x1, y1
end

-- The fractions t0, t1 along a segment at which its box enters and leaves a town's box. The callers have already
-- found the boxes overlap, so each axis' range meets [0, 1]; t0 may still lie beyond t1 where the segment passes the
-- town's box by a corner.
---@return number, number
local function TownClip(x0, y0, x1, y1, ax, ay, bx, by)
	local t0, t1 = 0, 1
	local dx, dy = bx - ax, by - ay
	if dx == 0 then
		if ax < x0 or ax > x1 then
			return 1, 0
		end
	else
		local u, v = (x0 - ax) / dx, (x1 - ax) / dx
		if u > v then
			u, v = v, u
		end
		t0, t1 = math.max(t0, u), math.min(t1, v)
	end
	if dy == 0 then
		if ay < y0 or ay > y1 then
			return 1, 0
		end
	else
		local u, v = (y0 - ay) / dy, (y1 - ay) / dy
		if u > v then
			u, v = v, u
		end
		t0, t1 = math.max(t0, u), math.min(t1, v)
	end
	return t0, t1
end

-- The share of a segment on a town's ground: exact for a circle, and sampled at the step a walk's hazards are for an
-- area, since a town's own chunks are square and not a shape a segment can be clipped against. Only the samples whose
-- midpoint can be on the ground are taken: a midpoint outside the town's box is off it, and the range is widened by
-- a sample either side so no boundary falls between two.
---@param town SPFHazardTown
---@return number
local function TownShare(town, map, ax, ay, bx, by, az, bz, heightOf)
	if town.map ~= map then
		return 0
	end
	if
		math.max(ax, bx) < town.x0
		or math.min(ax, bx) > town.x1
		or math.max(ay, by) < town.y0
		or math.min(ay, by) > town.y1
	then
		return 0
	end
	local t0, t1 = TownClip(town.x0, town.y0, town.x1, town.y1, ax, ay, bx, by)
	if t0 >= t1 then
		return 0
	end
	local span = town.span
	if heightOf and span then
		az, bz = heightOf(az), heightOf(bz)
	end
	-- Detached guards cover only part of the town, so check their height and position together at each sample.
	local localGuards = span and span.guards and az and bz
	if not localGuards then
		local firstZ, lastZ = HeightClip(span, az, bz)
		t0, t1 = math.max(t0, firstZ), math.min(t1, lastZ)
		if t0 >= t1 then
			return 0
		end
		if not town.area then
			return ShareInCircle(town.x, town.y, TOWN_RADIUS, ax, ay, bx, by, t0, t1)
		end
	end
	local step = localGuards and GUARD_STEP or STEP
	local samples = math.max(1, math.ceil(math.sqrt(Distance2(ax, ay, bx, by)) / step))
	local first = math.max(1, math.floor(t0 * samples + 0.5) - 1)
	local last = math.min(samples, math.ceil(t1 * samples + 0.5) + 1)
	local inside = 0
	for i = first, last do
		local t = (i - 0.5) / samples
		local z = localGuards and az + (bz - az) * t
		if t >= t0 and t <= t1 and InTown(town, map, ax + (bx - ax) * t, ay + (by - ay) * t, z) then
			inside = inside + 1
		end
	end
	return inside / samples
end

-- The part of a segment inside a zone's box, as the fractions t0 < t1 along it, or nil.
local function Clip(zone, map, ax, ay, bx, by)
	if zone.map ~= map then
		return nil
	end
	local t0, t1 = 0, 1
	for _, axis in ipairs({ { ax, bx - ax, zone.minX, zone.maxX }, { ay, by - ay, zone.minY, zone.maxY } }) do
		local from, delta, low, high = axis[1], axis[2], axis[3], axis[4]
		if delta == 0 then
			if from < low or from > high then
				return nil
			end
		else
			local u, v = (low - from) / delta, (high - from) / delta
			if u > v then
				u, v = v, u
			end
			t0, t1 = math.max(t0, u), math.min(t1, v)
			if t0 >= t1 then
				return nil
			end
		end
	end
	return t0, t1
end

-- The share of a straight walk in a zone: the part inside the zone's box, times the share of samples along that part
-- the zone holds. It depends on no profile, so Data/WalkZones.lua ships it for the baked walks.
local function ZoneShare(id, map, ax, ay, bx, by, length)
	local t0, t1 = Clip(ns.Zones[id], map, ax, ay, bx, by)
	if not t0 then
		return 0
	end
	local n = math.min(SAMPLES, math.max(1, math.ceil((t1 - t0) * length / CELL)))
	local inside = 0
	for i = 1, n do
		local t = t0 + (t1 - t0) * (i - 0.5) / n
		if ZoneAt(map, ax + (bx - ax) * t, ay + (by - ay) * t) == id then
			inside = inside + 1
		end
	end
	return (t1 - t0) * inside / n
end

-- The other faction's towns: its flight masters with none of yours within SHARED.
---@param faction string
---@return SPFHazardTown[]
local function HostileTowns(faction)
	local towns = {}
	for id, node in pairs(ns.TaxiNodes) do
		if node.faction and node.faction ~= faction then
			local shared = false
			for _, other in pairs(ns.TaxiNodes) do
				if
					other.map == node.map
					and other.faction == faction
					and Distance2(other.x, other.y, node.x, node.y) <= SHARED ^ 2
				then
					shared = true
					break
				end
			end
			if not shared then
				towns[#towns + 1] = { id = id, map = node.map, x = node.x, y = node.y }
			end
		end
	end
	table.sort(towns, function(a, b)
		return a.id < b.id
	end)
	return towns
end

-- Every share of a straight walk a profile can charge for, in order: each zone's as zone, share, and each town's
-- that either side can meet as -flight master, share. None depends on the profile, so tools/bake_walk_zones.lua
-- ships them for the baked walks, and Segment sums them instead of sampling the way.
local everyTown
---@return number[]
function Hazards.Shares(map, ax, ay, bx, by)
	local ids, shares = {}, {}
	for id in pairs(ns.Zones) do
		ids[#ids + 1] = id
	end
	table.sort(ids)
	local length = math.sqrt(Distance2(ax, ay, bx, by))
	for _, id in ipairs(ids) do
		local share = ZoneShare(id, map, ax, ay, bx, by, length)
		if share > 0 then
			shares[#shares + 1], shares[#shares + 2] = id, share
		end
	end
	if not everyTown then
		local seen = {}
		everyTown = {}
		for _, faction in ipairs({ "Alliance", "Horde" }) do
			for _, town in ipairs(HostileTowns(faction)) do
				if not seen[town.id] then
					seen[town.id] = true
					town.area = ns.TownAreas and ns.TownAreas[town.id]
					TownBox(town)
					everyTown[#everyTown + 1] = town
				end
			end
		end
		table.sort(everyTown, function(a, b)
			return a.id < b.id
		end)
	end
	for _, town in ipairs(everyTown) do
		local share = TownShare(town, map, ax, ay, bx, by)
		if share > 0 then
			shares[#shares + 1], shares[#shares + 2] = -town.id, share
		end
	end
	return shares
end

-- The radius in which a short walk can connect a dock or flight master to the walking network.
local CONNECTOR_RADIUS = 200

local function Inside(zone, map, x, y)
	return zone.map == map and x >= zone.minX and x <= zone.maxX and y >= zone.minY and y <= zone.maxY
end

-- The costs a journey from `from` to `goal` walks with, keeping away from nothing in the zone `here` stands in:
-- after a boat the origin may still be Menethil while the character walks Dustwallow, and the zone it is physically
-- inside must not be charged for it to escape (#895). The zone a transport lands the character in for the walk being
-- followed is exempt for that leg too, even before the character is there. Nothing is avoided where none of these
-- ends could ever mind it, but the profile always exists: the other faction's towns are on every continent.
---@param from SPFPoint
---@param goal SPFPoint
---@param here SPFPoint? where the character stands now, when it is not the origin
---@param landing SPFPoint? where the walk being followed starts, after a transport
---@return SPFHazards
function Hazards.Profile(from, goal, here, landing)
	local faction = UnitFactionGroup("player")
	local level = Hazards.Level()
	local heights = ns.TownHeights or {}
	local exempt, keys = {}, {}
	local goalZone, leaving = nil, {}
	local ends = { from, goal, here, landing }
	for i = 1, 4 do
		local point = ends[i]
		-- The point's own zone, not its cached square's: a goal just over a border is in the zone it is in.
		local zone = point and ns.ZoneMap(point.map, point.x, point.y, point.uiMapID)
		if point and zone and AtHeight(heights[zone], point.x, point.y, point.z or point.ground) then
			exempt[zone] = true
			if i == 2 then
				goalZone = zone
			else
				leaving[zone] = true
			end
		end
	end
	local zones, boxes, cities, ids = {}, {}, {}, {}
	local goalCharge, goalFactor = nil, 1
	for id, zone in pairs(ns.Zones) do
		local factor
		if zone.city then
			factor = faction and zone.city ~= faction and TOWN_COST
			cities[id] = factor and true or nil
		elseif ns.db.avoidHighZones then
			factor = ZoneFactor(zone.low, level)
		end
		if factor then
			if not exempt[id] then
				zones[id] = factor
				boxes[#boxes + 1] = zone
				ids[#ids + 1] = id
			elseif id == goalZone and not zone.city and not leaving[id] then
				-- Only a walk into the goal pays to enter the goal's zone. Walks to a departure or out of the zone
				-- stay exempt, so an escape can take the quickest way (#1007, #895).
				goalCharge, goalFactor = id, factor
			end
		end
	end
	table.sort(ids)
	for _, id in ipairs(ids) do
		keys[#keys + 1] = id .. "=" .. zones[id]
	end
	if goalCharge then
		keys[#keys + 1] = "goal" .. goalCharge .. "=" .. goalFactor
	end
	local towns, active, charged = {}, {}, {}
	local areas = ns.TownAreas or {}
	-- A hostile capital is named and charged once, by its zone, whether or not it has a flight master.
	for _, town in ipairs(faction and HostileTowns(faction) or {}) do
		if not cities[ZoneAt(town.map, town.x, town.y) or 0] then
			town.area = areas[town.id]
			town.span = heights[-town.id]
			TownBox(town)
			towns[#towns + 1] = town
		end
	end
	-- The town the journey starts or ends in is never avoided, though a walk through it is still named. Its ground is
	-- only charged where the walk enters a town it does not start or end in.
	for _, town in ipairs(towns) do
		for _, point in ipairs({ from, goal }) do
			if InTown(town, point.map, point.x, point.y, point.z or point.ground) then
				town.exempt = true
			end
		end
		if not town.exempt then
			active[#active + 1] = town
			charged[town.id] = true
			-- Its ground is the client's town area or, with none, a circle: different costs, so a different key.
			keys[#keys + 1] = "t" .. town.id .. (town.area and "a" or "")
		end
	end

	local function Point(map, x, y, z, heightOf)
		local factor = 1
		-- A zone can already cost as much as a town. Avoid reading entrance heights that cannot change the price.
		for _, zone in ipairs(boxes) do
			if Inside(zone, map, x, y) then
				local found = ZoneAt(map, x, y)
				if found and zones[found] and AtHeight(heights[found], x, y, z, heightOf) then
					factor = zones[found]
					if factor >= TOWN_COST then
						return factor
					end
				end
				break
			end
		end
		for _, town in ipairs(active) do
			if
				town.map == map
				and x >= town.x0
				and x <= town.x1
				and y >= town.y0
				and y <= town.y1
				and InTown(town, map, x, y, z, heightOf)
			then
				return TOWN_COST
			end
		end
		return factor
	end
	-- The mean factor of the towns along a segment: only the share of it inside each one counts extra.
	local function Chord(map, ax, ay, bx, by, az, bz, heightOf)
		local extra = 0
		for _, town in ipairs(active) do
			extra = extra + TownShare(town, map, ax, ay, bx, by, az, bz, heightOf) * (TOWN_COST - 1)
		end
		return 1 + extra
	end
	local function Near(map, minX, minY, maxX, maxY)
		for _, town in ipairs(active) do
			if town.map == map and town.x0 <= maxX and town.x1 >= minX and town.y0 <= maxY and town.y1 >= minY then
				return true
			end
		end
		return false
	end
	-- Whether anything the profile charges for can lie in a box: a walking search keeps its plain cell costs where none
	-- can, without reading a factor at every cell.
	local function Charged(map, minX, minY, maxX, maxY)
		for _, zone in ipairs(boxes) do
			if
				zone.map == map
				and zone.minX <= maxX
				and zone.maxX >= minX
				and zone.minY <= maxY
				and zone.maxY >= minY
			then
				return true
			end
		end
		return Near(map, minX, minY, maxX, maxY)
	end
	local function TransportNear(map, x, y)
		for _, node in pairs(ns.TaxiNodes) do
			if node.map == map and Distance2(x, y, node.x, node.y) <= CONNECTOR_RADIUS ^ 2 then
				return true
			end
		end
		for _, dock in pairs(ns.Docks or {}) do
			local point = dock.walk or dock
			if point.map == map and Distance2(x, y, point.x, point.y) <= CONNECTOR_RADIUS ^ 2 then
				return true
			end
		end
		return false
	end
	local function ConnectorWalk(start, target)
		if start.map ~= target.map then
			return false
		end
		local dx, dy = start.x - target.x, start.y - target.y
		return dx * dx + dy * dy <= CONNECTOR_RADIUS ^ 2
			and (TransportNear(start.map, start.x, start.y) or TransportNear(target.map, target.x, target.y))
	end
	-- The mean factor along a straight walk: what a walk baked without hazards costs here. A town counts the share of
	-- the walk inside it; a zone, the share of samples inside its map's box that the zone's map holds. shares, when
	-- given, are the walk's baked Hazards.Shares, which a first plan reads for thousands of walks instead of sampling.
	local function Segment(map, ax, ay, bx, by, shares, az, bz)
		local extra = 0
		if shares then
			for k = 1, #shares, 2 do
				local id = shares[k]
				local factor = id < 0 and charged[-id] and TOWN_COST or zones[id]
				if factor and Reaches(heights[id], ax, ay, bx, by, az, bz) then
					extra = extra + shares[k + 1] * (factor - 1)
				end
			end
			return 1 + extra
		end
		for _, town in ipairs(active) do
			if Reaches(town.span, ax, ay, bx, by, az, bz) then
				extra = extra + TownShare(town, map, ax, ay, bx, by) * (TOWN_COST - 1)
			end
		end
		local length = math.sqrt(Distance2(ax, ay, bx, by))
		for _, id in ipairs(ids) do
			if Reaches(heights[id], ax, ay, bx, by, az, bz) then
				extra = extra + ZoneShare(id, map, ax, ay, bx, by, length) * (zones[id] - 1)
			end
		end
		return 1 + extra
	end
	-- A saved percentage is an explicit cost tradeoff, not a hard limit on the whole walk's length.
	local detour = ns.db.roadDetour
	if type(detour) ~= "number" or detour ~= detour then
		detour = 50
	end
	local roadFactor = ns.db.followRoads and (1 + math.max(0, math.min(ROAD_DETOUR_MAX, detour)) / 100) or nil
	local allowance = ns.db.flightAllowance
	if type(allowance) ~= "number" or allowance ~= allowance then
		allowance = 0
	end
	allowance = math.max(0, math.min(FLIGHT_ALLOWANCE_MAX, allowance))
	-- How far the goal is from the zone's edge, the least a walk from outside has to cross: the first ring of 64-yard
	-- squares around the goal's own that holds another zone, less one ring. Read once, from the zone cells.
	local depth
	local function Depth()
		if not depth then
			local box = ns.Zones[goalCharge]
			local cx, cy = math.floor(goal.x / CELL), math.floor(goal.y / CELL)
			local last = math.ceil(math.max(box.maxX - box.minX, box.maxY - box.minY) / CELL) + 1
			local ring = 1
			while ring <= last do
				local found = false
				for i = -ring, ring do
					local edge = i == -ring or i == ring
					for j = -ring, ring, edge and 1 or 2 * ring do
						if ZoneAt(goal.map, (cx + i + 0.5) * CELL, (cy + j + 0.5) * CELL) ~= goalCharge then
							found = true
							break
						end
					end
					if found then
						break
					end
				end
				if found then
					break
				end
				ring = ring + 1
			end
			depth = (ring - 1) * CELL
		end
		return depth
	end
	-- A walk into the goal from inside its zone pays for the share of the way in it; one from outside pays for the
	-- ground between the edge and the goal, however it comes: the same for every ride that lands outside (#1300).
	local function Charge(map, ax, ay, bx, by)
		if not goalCharge then
			return 0
		end
		if ZoneAt(map, ax, ay) == goalCharge then
			local length = math.sqrt(Distance2(ax, ay, bx, by))
			return ZoneShare(goalCharge, map, ax, ay, bx, by, length) * (goalFactor - 1) * length
		end
		return Depth() * (goalFactor - 1)
	end
	return {
		-- Profiles with the same costs share cached searches across levels.
		key = (faction or "")
			.. ":"
			.. table.concat(keys, ",")
			.. (roadFactor and ":roads:" .. roadFactor or "")
			.. (allowance > 0 and ":flight:" .. allowance or ""),
		flightAllowance = allowance,
		Point = Point,
		Charged = Charged,
		townCost = TOWN_COST,
		Chord = Chord,
		Near = Near,
		TransportNear = TransportNear,
		ConnectorWalk = ConnectorWalk,
		Segment = Segment,
		Charge = Charge,
		goalZone = goalCharge,
		roads = ns.db.followRoads and true or nil,
		roadFactor = roadFactor,
		zones = zones,
		cities = cities,
		towns = towns,
	}
end

-- A town's name: its flight master's, without the zone after the comma.
local function TownName(town)
	return (ns.TaxiName(town.id):gsub(",.*$", ""))
end

local function ZoneName(id)
	local info = C_Map.GetMapInfo(id)
	return info and info.name or UNKNOWN
end

-- The hazards a walk's points pass through, in the order it meets them: hostile towns and capitals, exempt ones too,
-- and the zones the profile avoids. Each is { kind = "town"|"zone", id, name }.
---@param hazards SPFHazards
---@param points SPFPoint[]
---@return {kind: string, id: number, name: string}[]
local function Met(hazards, points)
	local met, seen = {}, {}
	local heights = ns.TownHeights or {}
	local function add(kind, id, name)
		local key = kind .. id
		if not seen[key] then
			seen[key] = true
			met[#met + 1] = { kind = kind, id = id, name = name() }
		end
	end
	for i = 2, #points do
		local a, b = points[i - 1], points[i]
		if a.map == b.map and not a.jump then
			local n = math.max(1, math.ceil(math.sqrt(Distance2(a.x, a.y, b.x, b.y)) / GUARD_STEP))
			local az, bz = a.z or a.ground, b.z or b.ground
			for step = 0, n do
				local x, y = a.x + (b.x - a.x) * step / n, a.y + (b.y - a.y) * step / n
				local z = az and bz and az + (bz - az) * step / n
				for _, town in ipairs(hazards.towns) do
					if InTown(town, a.map, x, y, z, nil, THROUGH) then
						add("town", town.id, function()
							return TownName(town)
						end)
					end
				end
				local zone = (next(hazards.zones) or next(hazards.cities)) and ZoneAt(a.map, x, y)
				if zone and (hazards.zones[zone] or hazards.cities[zone]) and AtHeight(heights[zone], x, y, z) then
					add(hazards.cities[zone] and "town" or "zone", zone, function()
						return ZoneName(zone)
					end)
				end
			end
		end
	end
	return met
end

-- A level range as the notes show it: "18-30".
local function Levels(id)
	local zone = ns.Zones[id]
	return zone.low == zone.high and tostring(zone.low) or zone.low .. "-" .. zone.high
end

-- The tracker's lines under a measured walk: each hostile town it passes ("Hostile town: Crossroads"), each zone far
-- above you it must cross, and each one the straight way would have crossed that it goes round.
---@param hazards SPFHazards?
---@param leg SPFLeg
---@param points SPFWalkPoints
---@return string[]?
function Hazards.Notes(hazards, leg, points)
	if not hazards or #points < 2 then
		return nil
	end
	local notes, walked = {}, {}
	for _, hazard in ipairs(Met(hazards, points)) do
		walked[hazard.kind .. hazard.id] = true
		if hazard.kind == "town" then
			notes[#notes + 1] = string.format(L["Hostile town: %s"], hazard.name)
		else
			notes[#notes + 1] = string.format(L["Crosses %s (level %s)"], hazard.name, Levels(hazard.id))
		end
	end
	for _, hazard in ipairs(Met(hazards, { leg.from, leg.to })) do
		if hazard.kind == "zone" and not walked["zone" .. hazard.id] then
			notes[#notes + 1] = string.format(L["Avoids %s (level %s)"], hazard.name, Levels(hazard.id))
		end
	end
	return #notes > 0 and notes or nil
end

-- The tracker's line when the charge on the goal's zone is what made the journey ride rather than walk straight there.
---@param hazards SPFHazards
---@return string
function Hazards.RideNote(hazards)
	local id = hazards.goalZone
	return string.format(L["Rides to spend less time walking through %s (level %s)"], ZoneName(id), Levels(id))
end

ns.Init(function()
	local events = CreateFrame("Frame")
	events:RegisterEvent("PLAYER_LEVEL_UP")
	events:SetScript("OnEvent", function(_, _, level)
		levelSeen = level
		-- A level-up can lower the costs of high-level zones.
		if ns.db.avoidHighZones and ns.HasJourney() then
			ns.TravelPolicyChanged()
		end
	end)
end)
