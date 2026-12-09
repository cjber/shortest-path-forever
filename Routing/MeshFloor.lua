---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- The player's floor on the walking mesh. The client gives no player height (UnitPosition's is a placeholder 0), so
-- where floors stack, a balcony over a street or a city's levels, the floor comes from the walk: the floor you are on
-- is the one your recent positions could have been walked along.
--
-- The candidates are the floors holding your position: its triangles, one floor per set joined across shared edges,
-- joins or gates. The height band (Band.lua) narrows them first; a band that holds none of them is no measurement and
-- every floor stays. The rest are weighed by the walk: each floor scores the number
-- of your last TRAIL positions it explains without a break, a position explained when a triangle holding it is reached
-- from one holding the position before, across triangles that meet the box around the two. The replay runs forward:
-- every triangle under you keeps the oldest position a walk reaches it from, so a re-check reads the scores without
-- walking the trail again (the same reach as walking the last TRAIL positions back from each floor).
--
-- The floor chosen follows the walk. A re-check, once every RECHECK seconds, keeps it while it ties for the best score;
-- a single floor that explains more replaces it on CONFIRM re-checks in a row. With no floor chosen, a single best is
-- taken at once. Nothing best on its own is doubt; on DOUBTS doubtful re-checks in a row a journey replans, where the
-- walk's start no longer leans on a floor (JourneySearch.Here).
-- Falling, the walk is weighed from where you took off to where you land: a floor that holds both was a jump on it, and
-- a chosen floor that holds no landing was fallen from.
-- Reading a tile never decodes: the tiles around you decode as a job under the planner's frame allowance
-- (Mesh.Decode), and a step waits for them.
---@class SPFMeshFloor
local Floor = {}
ns.Floor = Floor

local T = ns.MeshTile
local min, max, abs, sort = math.min, math.max, math.abs, table.sort

local TRAIL = 1000 -- walked positions a floor is weighed over (the brief: the last ~1000)
local RECHECK = 1 -- seconds between re-checks (the brief)
local CONFIRM = 2 -- re-checks in a row before a switch: the fewest that tell a lasting contradiction from one sample's
local DOUBTS = 2 -- doubtful re-checks in a row before a replan: the fewest that make doubt repeated
local NEAR = 8 -- yd from the last sample within which Height answers
local JUMP = 30 -- yd between samples: a hearth, teleport or loading screen; the floor is unknown again
local LIFT = 10 -- yd from a lift's landing, where the floor changes without moving
local FIRST_LIFT = 1001 -- Data/Transports.lua numbers lift and tram landings from here
local WATER = 2 -- triangle classes from here are water (docs/nav-format.md)

---@class SPFMeshFloorTrack
---@field tile table
---@field t number triangle holding the last position
---@field start number the oldest position a walk reaches it from
---@field cur boolean? on the chosen floor
---@field pend boolean? on the floor about to replace it
---@field group number? its floor among the tracks

-- The followed walk: map, last position on the ground in global steps (X, Y) and yards (x, y), positions walked (n),
-- the triangles under you (tracks), the re-check clock, the pending switch's count and the doubt count.
local here
-- Tiles a step reads, pinned in the tile cache while it does, and those the map lacks.
local held, absent = {}, {}
local decoding
-- A lift changes floor without moving you on the map, so at a landing the floor is the one you walked onto it on; with
-- none (a fresh start there), the floor you may stand on that a walk from one of the lift's stops reaches cheapest
-- (AtLift). A ride drops the height (Transport/Observer.lua).
---@class SPFMeshFloorLanding
---@field map number
---@field lift SPFDock[]|number the lift's stops, or the dock where it has fewer than two with a height
---@field z number?
---@field walked number? the height you walked onto the landing at
---@field rode true?
---@field wait true? its tile is on the way
---@field triangles string? the triangles under you the probe weighs
---@field probing true?
---@field candidates SPFPoint[]? one point per floor you may stand on
---@field jobs SPFPathJob[]? the walks from the stops, while they run
---@type SPFMeshFloorLanding?
local landing
-- Whether the login or reload's own loading screen has passed, and whether any position was sampled since load.
local loaded, sampled

-- The floor saved when you last logged out, read at use time: Core.lua fills ns.charDB at ADDON_LOADED.
---@return { map: number, x: number, y: number, z: number, nav: string? }?
local function Saved()
	local record = ns.charDB and ns.charDB.floor
	if type(record) == "table" then
		return record
	end
end

-- Drop the floor saved for the next login: it is only a hint for the first sample, and a stale one after any move.
local function ClearSaved()
	if ns.charDB then
		ns.charDB.floor = nil
	end
end

-- One key per triangle across one map's tiles; Mesh.KEY is above any triangle index.
local function id(tile, t)
	return tile.key * ns.Mesh.KEY + t
end
Floor.TriangleKey = id -- tests/mesh_floor_spec.lua

local function release()
	for key, tile in pairs(held) do
		T.Unpin(tile)
		held[key] = nil
	end
end

---Stop following: the floor is unknown and the tiles kept for it can go. A floor saved at logout stays for the
---first sample after it.
local ClearLanding

function Floor.Forget()
	here = nil
	ClearLanding()
	release()
	-- Cleared in place: off the mesh this runs on every progress tick, which allocates nothing.
	for tid in pairs(absent) do
		absent[tid] = nil
	end
end

-- Tiles under the box [x0, x1] by [y0, y1] (yards) by key, and whether each one the map has is held.
local function cover(map, x0, y0, x1, y1)
	local keys, missing = {}, {}
	local r0, c0 = T.At(x1, y1)
	local r1, c1 = T.At(x0, y0)
	for row = r0, r1 do
		for col = c0, c1 do
			local key = row * T.ROW + col
			local tid = map * T.MAP + key
			keys[tid] = true
			if not held[tid] and not absent[tid] then
				missing[#missing + 1] = key
			end
		end
	end
	return keys, missing
end

local function request(map, keys)
	if decoding then
		return
	end
	-- The job may finish before Decode returns (a frame budget left over).
	decoding = true
	local job = ns.Mesh.Decode(map, keys, function(tiles)
		decoding = nil
		if not (tiles and (here and here.map == map or landing and landing.map == map)) then
			return
		end
		for _, key in ipairs(keys) do
			local tile = tiles[key]
			local tid = map * T.MAP + key
			if not tile then
				absent[tid] = true
			elseif not held[tid] then
				T.Pin(tile)
				held[tid] = tile
			end
		end
		-- Standing still, the travel clock may have stopped meanwhile: wake it to weigh the step now.
		if ns.WakeTravel then
			ns.WakeTravel()
		end
	end)
	decoding = decoding and job
end

local function get(map)
	return function(row, col)
		return held[map * T.MAP + row * T.ROW + col]
	end
end

---The tiles of `map` kept decoded and prepared for the floor (MeshTile.Prepare): get(row, col), nil for one not held.
---Readers outside a walk (Mesh.Sight) use them without decoding.
Floor.Held = get

-- The triangles holding (X, Y) reached from `sources`, in order, across triangles meeting the box: each keeps the
-- first source's start that reaches it, so sources taken oldest first give each its oldest start.
local function flood(sources, map, X, Y, x0, y0, x1, y1)
	local seen, reached, queue = {}, {}, {}
	local neighbour = get(map)
	local function visit(tile, u)
		local k = id(tile, u)
		if not seen[k] and T.Touches(tile, u, x0, y0, x1, y1) then
			seen[k] = true
			queue[#queue + 1] = tile
			queue[#queue + 1] = u
		end
	end
	for _, s in ipairs(sources) do
		local head = #queue + 1
		visit(s.tile, s.t)
		while queue[head] do
			local tile, t = queue[head], queue[head + 1]
			head = head + 2
			if T.Touches(tile, t, X, Y, X, Y) then
				reached[id(tile, t)] = { tile = tile, t = t, start = s.start }
			end
			for e = 0, 2 do
				T.Beyond(tile, t, e, neighbour, visit)
			end
		end
	end
	return reached
end

local function marked(tracks, field)
	local out = {}
	for _, s in ipairs(tracks) do
		if s[field] then
			out[#out + 1] = s
		end
	end
	return out
end

-- Numbers the tracks' floors: tracks joined across an edge, a join or a gate are one floor.
local function group(map, tracks)
	local byId, parent = {}, {}
	for i, s in ipairs(tracks) do
		byId[id(s.tile, s.t)], parent[i] = i, i
	end
	local function root(i)
		while parent[i] ~= i do
			i = parent[i]
		end
		return i
	end
	local neighbour = get(map)
	for i, s in ipairs(tracks) do
		for e = 0, 2 do
			T.Beyond(s.tile, s.t, e, neighbour, function(tile, u)
				local j = byId[id(tile, u)]
				if j then
					parent[root(j)] = root(i)
				end
			end)
		end
	end
	for i, s in ipairs(tracks) do
		s.group = root(i)
	end
end

-- The floors of the tracks with their score, height at the last position, water and marks.
local function floors(h)
	local list, byGroup = {}, {}
	for _, s in ipairs(h.tracks) do
		local f = byGroup[s.group]
		if not f then
			f = { start = s.start, z = T.Height(s.tile, s.t, h.X, h.Y), tracks = {} }
			byGroup[s.group] = f
			list[#list + 1] = f
		end
		f.tracks[#f.tracks + 1] = s
		f.start = min(f.start, s.start)
		f.water = f.water or T.class(s.tile, s.t) >= WATER
		f.cur = f.cur or s.cur
		f.pend = f.pend or s.pend
	end
	for _, f in ipairs(list) do
		f.score = min(h.n - f.start, TRAIL)
	end
	return list
end

local function mark(h, chosen, field)
	for _, s in ipairs(h.tracks) do
		s[field] = nil
	end
	for _, s in ipairs(chosen and chosen.tracks or {}) do
		s[field] = true
	end
end

local function choose(h, f)
	mark(h, f, "cur")
	mark(h, nil, "pend")
	h.confirmed, h.doubts, h.replanned = 0, 0, false
end

local function doubt(h)
	mark(h, nil, "pend")
	h.confirmed, h.doubts = 0, h.doubts + 1
	if h.doubts >= DOUBTS and not h.replanned then
		h.replanned = true
		if ns.HasJourney and ns.HasJourney() and ns.JourneySearch then
			ns.JourneySearch.Replan(ns.CurrentRide and ns.CurrentRide(), UnitOnTaxi("player"))
		end
	end
end

local function only(list, keep)
	local out = {}
	for _, f in ipairs(list) do
		if keep(f) then
			out[#out + 1] = f
		end
	end
	return out
end

local function recheck(h, followOnly)
	h.checked = GetTime()
	local list = floors(h)
	if #list == 0 then
		h.doubts, h.confirmed = 0, 0
		return
	end
	-- Swimming, you are on water: a fall into a lake, a swim under a pier.
	if IsSwimming and IsSwimming() then
		local wet = only(list, function(f)
			return f.water
		end)
		list = #wet > 0 and wet or list
	end
	if #list > 1 and ns.Band and not followOnly then
		local band = ns.Band.Measure(h.map, h.x, h.y)
		local inside = band and only(list, function(f)
			return ns.Band.Holds(band, f.z, T.HEIGHT_ERROR)
		end)
		list = inside and #inside > 0 and inside or list
	end
	if #list == 1 then
		return choose(h, list[1])
	end
	local best = 0
	for _, f in ipairs(list) do
		best = max(best, f.score)
	end
	local top = only(list, function(f)
		return f.score == best
	end)
	local kept = only(top, function(f)
		return f.cur
	end)
	if #kept == 1 then
		return choose(h, kept[1])
	end
	local chosen = #only(list, function(f)
		return f.cur
	end) > 0
	if #top == 1 and not chosen then
		return choose(h, top[1])
	end
	if #top > 1 then
		return doubt(h)
	end
	local challenger = top[1]
	h.confirmed = challenger.pend and h.confirmed + 1 or 1
	h.doubts = 0
	if h.confirmed >= CONFIRM then
		return choose(h, challenger)
	end
	mark(h, challenger, "pend")
end

-- The once-a-second re-check: timed work, as a journey's replan is.
Floor.Recheck = recheck

-- A lift changes floor without moving you on the map: the lift dock you stand by.
---@return number? dock
local function NearLift()
	if not ns.NearestDockSpot then
		return nil
	end
	local dock, yards = ns.NearestDockSpot()
	return dock and dock >= FIRST_LIFT and yards and yards <= LIFT and dock or nil
end

-- Runs on every progress tick, so with no landing it allocates nothing.
ClearLanding = function()
	if not landing then
		return
	end
	for _, job in ipairs(landing.jobs or {}) do
		ns.Path.Cancel(job)
	end
	landing = nil
end

-- Cars on one lift can share landings: the route-connected docks with a height, cached under each dock; false where
-- fewer than two.
local liftStops = {}
local function LiftStops(dock)
	if liftStops[dock] ~= nil then
		return liftStops[dock] or nil
	end
	local docks, changed = { [dock] = true }, true
	while changed do
		changed = false
		for _, route in pairs(ns.Routes or {}) do
			if route.kind == "lift" then
				for _, stop in ipairs(route.stops) do
					if docks[stop.dock] then
						for _, other in ipairs(route.stops) do
							if not docks[other.dock] then
								docks[other.dock], changed = true, true
							end
						end
						break
					end
				end
			end
		end
	end
	local ends = {}
	for other in pairs(docks) do
		local spot = ns.Docks and ns.Docks[other]
		if spot and spot.z then
			ends[#ends + 1] = spot
		end
	end
	for other in pairs(docks) do
		liftStops[other] = #ends >= 2 and ends or false
	end
	return liftStops[dock] or nil
end

-- The floors holding (x, y), one point each at its height, and a key naming the triangles under you: nil while the
-- tile is on the way. Only that tile stays held.
local function stacked(map, x, y, stops)
	local keys, missing = cover(map, x, y, x, y)
	if #missing > 0 then
		request(map, missing)
		if #select(2, cover(map, x, y, x, y)) > 0 then
			return nil
		end
	end
	for tid, tile in pairs(held) do
		if not keys[tid] then
			T.Unpin(tile)
			held[tid] = nil
		end
	end
	local row, col = T.At(x, y)
	local tile = held[map * T.MAP + row * T.ROW + col]
	local X, Y, tracks, ids = x * T.STEPS, y * T.STEPS, {}, {}
	local function add(t)
		tracks[#tracks + 1] = { tile = tile, t = t }
		ids[#ids + 1] = id(tile, t)
	end
	if tile then
		T.Stack(tile, X, Y, add)
	end
	group(map, tracks)
	local points, seen = {}, {}
	for _, s in ipairs(tracks) do
		if not seen[s.group] then
			seen[s.group] = true
			points[#points + 1] = { map = map, x = x, y = y, z = T.Height(s.tile, s.t, X, Y) }
		end
	end
	-- Off the mesh, on a lift's car or the gap beside it: at each stop's height, the floor nearest in space, where a
	-- walk's end at that height stands (MeshWalk's place).
	local under = {}
	for _, stop in ipairs(#points == 0 and tile and stops or {}) do
		local t = T.Locate(tile, X, Y, stop.z)
		if t and not under[t] then
			under[t] = true
			local nx, ny = T.Nearest(tile, t, X, Y)
			ids[#ids + 1] = id(tile, t)
			points[#points + 1] = { map = map, x = x, y = y, z = T.Height(tile, t, nx, ny) }
		end
	end
	sort(ids)
	return points, table.concat(ids, ",")
end

-- At a lift's landing: keep the floor you walked onto it on, or with none, weigh the floors you may stand on by the
-- walk from the lift's stops. A walk's target settles nearest first, so its radius bounds every walk still running:
-- the probe stops once none could win or tie, and a tie between floors leaves the height unknown.
local function AtLift(map, x, y, dock)
	local ends = LiftStops(dock)
	local lift = ends or dock
	local previous = landing
	if previous and (previous.map ~= map or previous.lift ~= lift) then
		previous = nil
	end
	if previous and previous.rode then
		return
	end
	local riding = ns.IsObservingRide and ns.IsObservingRide() == true
	if previous and previous.walked and not riding then
		return
	end
	local walked = not riding and Floor.Height(map, x, y) or nil
	local candidates, triangles
	if ends and not riding and not walked then
		candidates, triangles = stacked(map, x, y, ends)
		if previous and triangles and previous.triangles == triangles then
			return
		end
	else
		release()
	end
	ClearLanding()
	---@type SPFMeshFloorLanding
	local at = { map = map, lift = lift, z = walked, walked = walked, rode = riding or nil, triangles = triangles }
	landing = at
	if not (ends and not riding and not walked) then
		return
	end
	if not candidates then
		at.wait = true
		return
	end
	if #candidates == 0 then
		return
	end
	at.probing, at.candidates = true, candidates
	if #candidates == 1 then
		at.z = candidates[1].z
		return
	end
	local jobs = {}
	at.jobs = jobs
	local function Resolve()
		if landing ~= at or not at.jobs then
			return
		end
		local best, z, ties = math.huge, nil, 0
		for _, job in ipairs(jobs) do
			for i, cost in pairs(job.costs or {}) do
				if cost and cost < best then
					best, z, ties = cost, candidates[i].z, 1
				elseif cost and cost == best and candidates[i].z ~= z then
					ties = ties + 1
				end
			end
		end
		for _, job in ipairs(jobs) do
			if not job.done and (job.radius or 0) <= best then
				return
			end
		end
		for _, job in ipairs(jobs) do
			if not job.done then
				ns.Path.Cancel(job)
			end
		end
		at.jobs = nil
		at.z = ties == 1 and z or nil
		if ns.WakeTravel then
			ns.WakeTravel()
		end
	end
	for _, stop in ipairs(ends) do
		jobs[#jobs + 1] = ns.Path.FindMany(map, stop.walk or stop, candidates, Resolve, nil, true, Resolve)
	end
end

---A loading screen: the floor followed before it is not yours after. The first one after load is the login or reload
---itself, which keeps the floor saved at logout for its first sample.
function Floor.EnterWorld()
	if loaded then
		ClearSaved()
	end
	loaded = true
	Floor.Forget()
end

---Follow the player to (x, y) on map. Cheap: only tiles already decoded are read; missing tiles are queued for
---decoding and the step waits for them.
---@param map number
---@param x number
---@param y number
---@param followOnly? boolean skip the range checks (Band.Measure), for estimates that do not search terrain
function Floor.Sample(map, x, y, followOnly)
	-- Any sample spends the record's grace: a logout from here saves this floor or none, never the unspent old one.
	sampled = true
	if UnitOnTaxi("player") or not ns.Mesh.Has(map) then
		-- A taxi carries you to another floor without the walk following: the saved floor is not yours there.
		if UnitOnTaxi("player") then
			ClearSaved()
		end
		return Floor.Forget()
	end
	local dock = NearLift()
	if dock then
		-- A lift changes floor without moving you on the map: the saved floor from before the landing is not yours.
		ClearSaved()
		AtLift(map, x, y, dock)
		here = nil
		return
	end
	ClearLanding()
	local h = here
	if h and (h.map ~= map or h.x and (x - h.x) ^ 2 + (y - h.y) ^ 2 > JUMP ^ 2) then
		Floor.Forget()
		h = nil
	end
	if not h then
		h = { map = map, n = 0, tracks = {}, confirmed = 0, doubts = 0, replanned = false }
		here = h
	end
	local falling = IsFalling and IsFalling() and true or false
	-- In the air, and in combat, the floor is held: the next step on the ground is weighed from the last one, the
	-- takeoff of a jump or a fall.
	if falling or InCombatLockdown() then
		return
	end
	local X, Y = x * T.STEPS, y * T.STEPS
	-- Standing still, the same point floods to the same tracks over the same held tiles: only the recheck can be due,
	-- so a sample allocates nothing.
	if h.X == X and h.Y == Y then
		if h.lost or GetTime() - h.checked >= RECHECK then
			Floor.Recheck(h, followOnly)
		end
		return
	end
	local fx, fy = h.x or x, h.y or y
	local keys, missing = cover(map, min(fx, x), min(fy, y), max(fx, x), max(fy, y))
	if #missing > 0 then
		request(map, missing)
		missing = select(2, cover(map, min(fx, x), min(fy, y), max(fx, x), max(fy, y)))
		if #missing > 0 then
			return
		end
	end
	for tid, tile in pairs(held) do
		if not keys[tid] then
			T.Unpin(tile)
			held[tid] = nil
		end
	end
	local hx, hy = h.X or X, h.Y or Y
	local x0, y0, x1, y1 = min(hx, X), min(hy, Y), max(hx, X), max(hy, Y)
	local sources = {}
	for _, s in ipairs(h.tracks) do
		sources[#sources + 1] = s
	end
	sort(sources, function(a, b)
		return a.start < b.start
	end)
	local reached = flood(sources, map, X, Y, x0, y0, x1, y1)
	local cur = flood(marked(h.tracks, "cur"), map, X, Y, x0, y0, x1, y1)
	local pend = flood(marked(h.tracks, "pend"), map, X, Y, x0, y0, x1, y1)
	local lost = #marked(h.tracks, "cur") > 0 and next(cur) == nil
	h.n = h.n + 1
	local tracks = {}
	local function add(tile, t)
		local k = id(tile, t)
		if tracks[k] then
			return
		end
		local r = reached[k]
		tracks[k] = { tile = tile, t = t, start = r and r.start or h.n, cur = cur[k] and true, pend = pend[k] and true }
		tracks[#tracks + 1] = tracks[k]
	end
	local orow, ocol = T.At(x, y)
	local own = held[map * T.MAP + orow * T.ROW + ocol]
	if own then
		T.Stack(own, X, Y, function(t)
			add(own, t)
		end)
	end
	for _, r in pairs(reached) do
		add(r.tile, r.t)
	end
	local list = {}
	for _, s in ipairs(tracks) do
		list[#list + 1] = s
	end
	h.tracks, h.x, h.y, h.X, h.Y, h.lost = list, x, y, X, Y, lost
	group(map, list)
	local saved = h.n == 1 and Saved()
	if saved then
		-- The first sample after a login or reload: the client restores the exact position, so the floor saved at
		-- logout is yours when it is this map, this walking data and within NEAR. The record is spent either way.
		ClearSaved()
		if
			saved.map == map
			and saved.nav == (ns.NavVersion and ns.NavVersion())
			and (saved.x - x) ^ 2 + (saved.y - y) ^ 2 <= NEAR ^ 2
		then
			for _, f in ipairs(floors(h)) do
				if abs(f.z - saved.z) <= T.HEIGHT_ERROR then
					choose(h, f)
					break
				end
			end
		end
	end
	if lost or not h.checked or GetTime() - h.checked >= RECHECK then
		Floor.Recheck(h, followOnly)
	end
end

---Whether you stand at a lift's landing on map, and the height of the floor you walked onto it on, or the one the walk
---from the lift's stops reaches cheapest: nil while that walk runs, when neither is known, or a ride has moved you.
---@param map number
---@return boolean atLanding, number? z
function Floor.Landing(map)
	if landing and landing.map == map then
		return true, landing.z
	end
	return false, nil
end

---The height of the floor you are on at your last position on map, when it is chosen and (x, y) is within NEAR of
---that position; nil otherwise.
---@param map number
---@param x number
---@param y number
---@return number?
function Floor.Height(map, x, y)
	local h = here
	if not h or h.map ~= map or not h.X or (h.x - x) ^ 2 + (h.y - y) ^ 2 > NEAR ^ 2 then
		return nil
	end
	local chosen
	for _, s in ipairs(h.tracks) do
		if s.cur then
			if chosen and chosen.group ~= s.group then
				return nil
			end
			chosen = chosen or s
		end
	end
	return chosen and T.Height(chosen.tile, chosen.t, h.X, h.Y)
end

-- The floors you may be on at (x, y) on map: nil away from the last sample or not followed.
local function candidates(map, x, y)
	local h = here
	if not h or h.map ~= map or not h.X or #h.tracks == 0 or (h.x - x) ^ 2 + (h.y - y) ^ 2 > NEAR ^ 2 then
		return nil
	end
	return floors(h)
end

---The heights of the floors you may be on at (x, y) on map, a stored height's error either side, as a band (Band.lua's
---shape) a search from a point without a height narrows its surfaces to: nil away from the last sample or not
---followed. It holds while Height does not: two street floors a stall's step apart both left (#1511).
---@param map number
---@param x number
---@param y number
---@return SPFBand?
function Floor.Band(map, x, y)
	local list = candidates(map, x, y)
	if not list then
		return nil
	end
	local lo, hi = math.huge, -math.huge
	for _, f in ipairs(list) do
		lo, hi = min(lo, f.z), max(hi, f.z)
	end
	return { map = map, lo = lo - T.HEIGHT_ERROR, hi = hi + T.HEIGHT_ERROR, anchors = {} }
end

---Whether the floors you may be on here are more than one: floors with no way between them on the mesh, such as
---Stormwind's streets over the ground beneath the city. A band narrows them as Here does; a band holding none of them
---leaves them all. At a lift's landing the floors weighed are those under you (AtLift): true when none was resolved or
---the band rules it out. False also means the floor is not followed here by design (a landing you walked onto, a taxi,
---no mesh, an instance); nil means it is not known yet, such as a start waiting on its tiles or the landing's walks.
---@param map number
---@param x number
---@param y number
---@param band SPFBand?
---@return boolean? split
function Floor.Split(map, x, y, band)
	if IsInInstance and IsInInstance() or UnitOnTaxi("player") or not ns.Mesh.Has(map) then
		return false
	end
	if landing and landing.map == map and (landing.probing or landing.wait) then
		-- A newer range reading may select a single floor before the walks finish.
		if band and ns.Band then
			local inside = only(landing.candidates or {}, function(c)
				return ns.Band.Holds(band, c.z, T.HEIGHT_ERROR)
			end)
			if #inside == 1 then
				return false
			end
		end
		if landing.jobs or landing.wait then
			return nil
		end
		return landing.z == nil or band ~= nil and ns.Band ~= nil and not ns.Band.Holds(band, landing.z, T.HEIGHT_ERROR)
	end
	if landing then
		return false
	end
	local h = here
	if not (h and h.map == map and h.X) then
		-- Not sampled here yet, or its tiles are still on the way: not known yet.
		return nil
	end
	-- Off the mesh, or away from the last sample, there is no floor to tell apart.
	local list = candidates(map, x, y)
	if not list then
		return false
	end
	if band and ns.Band then
		local inside = only(list, function(f)
			return ns.Band.Holds(band, f.z, T.HEIGHT_ERROR)
		end)
		list = #inside > 0 and inside or list
	end
	return #list > 1
end

-- A chosen floor at logout is saved for the first sample after the next login or reload: the client restores the
-- exact position, and the walk alone cannot tell the street from the ground under the city there. Anything that can
-- change your floor without a position the walk follows drops it instead.
local function Save()
	-- Nothing has been sampled since load: the unspent floor saved for this first sample is still the only one known.
	if not sampled and Saved() then
		return
	end
	local x, y, _, map = ns.JourneyPosition()
	local record
	if
		x
		and y
		and map
		and not InCombatLockdown()
		and not (IsFalling and IsFalling())
		and not (IsSwimming and IsSwimming())
		and not UnitOnTaxi("player")
		and not IsInInstance()
		and not landing
		and not NearLift()
		and not (ns.IsObservingRide and ns.IsObservingRide())
	then
		local z = Floor.Height(map, x, y)
		if z then
			record = { map = map, x = x, y = y, z = z, nav = ns.NavVersion and ns.NavVersion() }
		end
	end
	if ns.charDB then
		ns.charDB.floor = record
	end
end

ns.Init(function()
	local events = CreateFrame("Frame")
	events:RegisterEvent("PLAYER_LOGOUT")
	events:SetScript("OnEvent", function(_, event)
		if event == "PLAYER_LOGOUT" then
			Save()
		end
	end)
end)

-- The floor is followed whenever you move, so a journey planned where floors stack starts on yours; during a journey
-- Journey.lua samples it.
if ns.OnTravelTick then
	ns.OnTravelTick(function()
		if ns.HasJourney and ns.HasJourney() then
			return
		end
		local x, y, _, map = ns.JourneyPosition()
		if x and y and map then
			Floor.Sample(map, x, y)
		else
			Floor.Forget()
		end
	end)
end
