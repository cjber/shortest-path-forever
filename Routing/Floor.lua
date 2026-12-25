---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- The player's floor. The client gives no player height (UnitPosition's is a placeholder 0), so a search from where
-- you stand starts from every surface near you and keeps the cheapest: under the Ruins of Lordaeron that is the
-- ruins, and on the Undercity's rings a walkway above you. Floor follows the surfaces you can be on as you move
-- instead: a surface stays a candidate while the walking map has a way from it to each new cell you reach, or is held
-- where it was last seen while the map has a hole at its height, and a cell with one surface settles it. Once the
-- candidates are one floor, Height gives its height and the search starts on it (Path.lua's snap takes the surface
-- nearest a height). Until then, and wherever it cannot tell, searches start as before.
-- Reading a cell never decodes: the clusters around you are decoded by a job under the walking search's frame budget
-- (Path.Decode) and kept while you are followed (Path.Pin).
---@class SPFFloor
local Floor = {}
ns.Floor = Floor

local Path, Grid = ns.Path, ns.PathGrid
local floor, max, min, abs, huge = math.floor, math.max, math.min, math.abs, math.huge

local SAME = 3 -- surfaces this close in height (yd) are one floor: the baker keeps floors at least this far apart
local NEAR = 8 -- yd from the last sample within which Height still answers: a second's run, about one cell
local JUMP = 30 -- yd since the last sample: a hearth, teleport, landing or loading screen; the floor is unknown again
local REACH = 6 -- cells between samples beyond which the step is a jump too
local STRIDE = 5 -- yd between the points of the trail kept in combat
local TRAIL = 200 -- points kept; a longer run in combat leaves the floor unknown
local CATCH_UP = 8 -- points of that trail weighed per sample after combat
local LIFT = 10 -- yd from a lift's landing, where its stops must be weighed separately from ordinary walking
local FIRST_LIFT = 1001 -- Data/Transports.lua numbers lift and tram landings from here

---@class SPFFloorSurface
---@field k number cluster
---@field node number node in the cluster
---@field z number height
---@field gx number global cell the surface was last seen on
---@field gy number
---@field held true? held where it was last seen, or a fresh start's neighbour: no way from it to you yet
---@field root number? the surface this one stepped on from, as k * 1048576 + node, once it has stepped

---@class SPFFloorState
---@field map number
---@field gx number global cell
---@field gy number
---@field x number last sample
---@field y number
---@field nodes SPFFloorSurface[] the surfaces you may be on
---@field gapX number? the cell a held floor last failed to reach
---@field gapY number?
---@field swam boolean whether you were swimming when the surfaces were weighed
---@field fell true? whether you were seen falling since

---@type SPFFloorState?
local here
-- A lift can move between floors at one map position. Use the floor you walked in on, or the cheapest walk
-- from a surface under you to a landing if you start there. A ride drops the height (Transport/Observer.lua).
---@class SPFFloorLanding
---@field map number
---@field lift number[]|number
---@field k number?
---@field cell number?
---@field z number?
---@field walked number?
---@field rode true?
---@field probing true?
---@field candidates SPFPoint[]?
---@field jobs SPFPathJob[]?
---@type SPFFloorLanding?
local landing
local decoding -- the queued Path.Decode job, one at a time
-- Where you went in combat, when no walking map work runs: Follow weighs it once combat ends, oldest point first.
---@class SPFFloorTrail
---@field map number
---@field [number] { x: number, y: number, falling: boolean, swimming: boolean }
---@type SPFFloorTrail?
local trail
-- The first PLAYER_ENTERING_WORLD after load is the login or reload itself, which keeps the floor saved at logout.
-- A later loading screen or portal drops it.
local loaded = false
-- The last Split answer, kept while the followed surfaces and the band it was asked with stay the same. The nodes
-- table is the key, not `here`: a range check narrows the surfaces in place on the same followed state.
local splitNodes, splitLo, splitHi, splitValue
-- What the last Follow call found: nil before any sample, "here" with the surfaces, "decode" while their clusters are
-- queued, or "off" where the floor is not followed by design (a lift landing, a taxi, no walking data, off the grid).
local followState
-- Whether anything has been sampled since load. A logout before the first sample keeps the unspent record.
local sampled = false

-- Cluster and local cell of global cell (gx, gy).
local function Cell(st, gx, gy)
	local C = st.C
	return floor(gx / C) * st.ny + floor(gy / C), (gx % C) * C + gy % C
end

-- Every surface of a decoded cell: the base surface, then its floors.
local function Surfaces(st, gx, gy)
	local k, lc = Cell(st, gx, gy)
	local val, z, at = st.val[k], st.z[k], st.at[k]
	local out = {}
	if not val then
		return out
	end
	if val[lc + 1] ~= 0 then
		out[1] = { k = k, node = lc, z = z[lc + 1], gx = gx, gy = gy }
	end
	local node = at[-(lc + 1)]
	while node and at[node + 1] == lc do
		out[#out + 1] = { k = k, node = node, z = z[node + 1], gx = gx, gy = gy }
		node = node + 1
	end
	return out
end

-- The surfaces of cell (gx, gy) the walking map reaches within reach steps from nodes at cell (ox, oy), staying in
-- the box around both cells. Water steps count: you may have swum. Every surface a step walks onto is followed, as
-- search() expands them (a ramp's link climbs beside a base step on the floor below), a step priced by a longer walk
-- too; a drop off a ledge counts only once you fell: walking, the client shows no fall, and a drop beside every walkway
-- would hold the floor below it too.
local function Step(st, nodes, ox, oy, gx, gy, reach, fell)
	local landK, landN, landC, landWalk = {}, {}, {}, {}
	local x0, x1, y0, y1 = min(ox, gx) - 1, max(ox, gx) + 1, min(oy, gy) - 1, max(oy, gy) + 1
	local seen, queue, found = {}, {}, {}
	for _, s in ipairs(nodes) do
		local id = s.k * 1048576 + s.node
		if not seen[id] then
			seen[id] = true
			queue[#queue + 1] = { s.k, s.node, ox, oy, 0 }
		end
	end
	local head = 1
	while queue[head] do
		local q = queue[head]
		local k, node, x, y, depth = q[1], q[2], q[3], q[4], q[5]
		head = head + 1
		if x == gx and y == gy then
			found[#found + 1] = { k = k, node = node, z = st.z[k][node + 1] }
		end
		if depth < reach then
			for dx = -1, 1 do
				for dy = -1, 1 do
					local nx, ny = x + dx, y + dy
					-- A ledge and its landing can quantize to the same cell on different floors.
					if nx >= x0 and nx <= x1 and ny >= y0 and ny <= y1 then
						for i = 1, Grid.neighbours(st, k, node, x, y, dx, dy, true, landK, landN, landC, nil, landWalk) do
							local tk, tn = landK[i], landN[i]
							local id = tk * 1048576 + tn
							if (fell or landC[i] == 0 or landWalk[i]) and not seen[id] then
								seen[id] = true
								queue[#queue + 1] = { tk, tn, nx, ny, depth + 1 }
							end
						end
					end
				end
			end
		end
	end
	return found
end

-- The floor saved when you last logged out, read at use time: Core.lua fills ns.charDB at ADDON_LOADED.
---@return SPFSavedFloor?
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

-- A lift changes floor without moving you on the map.
local function NearLift()
	if not ns.NearestDockSpot then
		return nil
	end
	local dock, yards = ns.NearestDockSpot()
	return dock and dock >= FIRST_LIFT and yards and yards <= LIFT and dock or nil
end

local function ClearLanding()
	if landing and landing.jobs then
		for _, job in ipairs(landing.jobs) do
			Path.Cancel(job)
		end
	end
	landing = nil
end

-- The followed floor and its cache are dropped; the floor saved at logout is not, since this also runs before the
-- first sample of a login and on a taxi, and only the first fresh sample spends the saved floor.
local function Reset()
	here, trail = nil, nil
	ClearLanding()
	followState = nil
	splitNodes, splitLo, splitHi, splitValue = nil, nil, nil, nil
	if Path and Path.Pin then
		Path.Pin()
	end
end

-- Decode the clusters a sample or Split needs, one job at a time; its callback wakes the travel clock to weigh the
-- step now, so a wait that found its clusters evicted does not stay unknown.
local function Decode(map, missing)
	if decoding or not (Path and Path.Decode) then
		return
	end
	decoding = Path.Decode(map, missing, function()
		decoding = nil
		if ns.WakeTravel then
			ns.WakeTravel()
		end
	end)
end

-- An isolated surface cannot walk onto another node. Keep border nodes and explicit links for the path search.
local function CanLeave(st, s)
	local C, x, y = st.C, s.gx, s.gy
	local lx, ly = x % C, y % C
	local links = st.links[s.k][s.node + 1]
	if lx == 0 or lx == C - 1 or ly == 0 or ly == C - 1 or (links and #links > 0) then
		return true
	end
	local landK, landN, landC = {}, {}, {}
	for dx = -1, 1 do
		for dy = -1, 1 do
			if Grid.neighbours(st, s.k, s.node, x, y, dx, dy, true, landK, landN, landC) > 0 then
				return true
			end
		end
	end
	return false
end

local function AtLift(map, x, y, dock)
	local ends = ns.Model.LiftStops(dock)
	local lift = ends or dock
	local previous = landing
	if previous and (previous.map ~= map or previous.lift ~= lift) then
		previous = nil
	end
	if previous and previous.rode then
		return
	end
	local riding = ns.IsObservingRide and ns.IsObservingRide() == true
	local walked = not riding and (previous and previous.walked or Floor.Height(map, x, y)) or nil
	if previous and previous.walked and not riding then
		return
	end
	local st = ends and not riding and not walked and Grid.State(map)
	local k, cell
	if st then
		k, cell = Grid.locate(st, x, y)
	end
	if previous and not riding and previous.k == k and previous.cell == cell then
		return
	end
	ClearLanding()
	---@type SPFFloorLanding
	local at = { map = map, lift = lift, k = k, cell = cell, z = walked, walked = walked, rode = riding or nil }
	landing = at
	if not (ends and st and k and cell) then
		Path.Pin()
		return
	end
	Path.Pin(map, { [k] = true })
	if not Grid.Ready(st, k) then
		landing = nil
		Decode(map, { k })
		return
	end
	local C = st.C
	local bx, by = floor(k / st.ny) * C, (k % st.ny) * C
	local gx, gy = bx + floor(cell / C), by + cell % C
	local surfaces = Surfaces(st, gx, gy)
	if #surfaces == 0 then
		local node = Grid.snap(st, k, cell, x, y)
		if not node then
			return
		end
		local snapped = Grid.cellOf(st, k, node)
		gx, gy = bx + floor(snapped / C), by + snapped % C
		surfaces = Surfaces(st, gx, gy)
		local sx, sy = Grid.spot(st, k, node)
		x, y = st.x0 + sx * st.cs, st.y0 + sy * st.cs
	end
	local stopNodes = {}
	for _, id in ipairs(ends) do
		local stop = ns.Docks[id]
		local point = stop.walk or stop
		local sk, sc = Grid.locate(st, point.x, point.y)
		if sk == k then
			local node = Grid.snap(st, k, sc, point.x, point.y, point.z)
			if node then
				stopNodes[node] = true
			end
		end
	end
	---@type SPFPoint[]
	local candidates = {}
	for _, surface in ipairs(surfaces) do
		if stopNodes[surface.node] or CanLeave(st, surface) then
			candidates[#candidates + 1] = { map = map, x = x, y = y, z = surface.z }
		end
	end
	if #candidates == 0 then
		return
	end
	at.probing = true
	at.candidates = candidates
	local jobs = {}
	at.jobs = jobs
	local function Resolve()
		if landing ~= at or not at.jobs then
			return
		end
		local best, low, high = huge, huge, -huge
		for _, job in ipairs(jobs) do
			for i, distance in pairs(job.costs or {}) do
				local z = candidates[i].z
				if distance and z and distance <= best then
					if distance < best then
						best, low, high = distance, z, z
					else
						low, high = min(low, z), max(high, z)
					end
				end
			end
		end
		-- The frontier is a lower bound on the remaining walks. Only keep searching while another surface
		-- could win or tie; a disconnected surface need not search the whole continent.
		for _, job in ipairs(jobs) do
			if not job.done and (job.radius or 0) <= best then
				return
			end
		end
		for _, job in ipairs(jobs) do
			if not job.done then
				Path.Cancel(job)
			end
		end
		at.jobs = nil
		at.z = best < huge and high - low <= SAME and high or nil
		if ns.WakeTravel then
			ns.WakeTravel()
		end
	end
	for _, id in ipairs(ends) do
		local stop = ns.Docks[id]
		jobs[#jobs + 1] = Path.FindMany(map, stop.walk or stop, candidates, Resolve, nil, true, Resolve)
	end
end

---Stop following: the floor is unknown and the clusters kept for it can go. A floor saved at logout stays for the
---first sample after it; a different map, walking version or cell leaves it unused there.
function Floor.Forget()
	Reset()
end

---A loading screen: the floor followed before it is not yours after. The first one after load is the login or reload
---itself, which keeps the floor saved at logout for its first sample.
function Floor.EnterWorld()
	if loaded then
		ClearSaved()
	end
	loaded = true
	Reset()
end

-- Step the followed surfaces to (x, y) on map from the walking map alone.
local function Weigh(map, x, y, falling, swimming)
	local st = Grid.State(map)
	if not st then
		Floor.Forget()
		followState = "off"
		return
	end
	local gx, gy = floor((x - st.x0) / st.cs), floor((y - st.y0) / st.cs)
	if gx < 0 or gy < 0 or gx >= st.GX or gy >= st.GY then
		Floor.Forget()
		followState = "off"
		return
	end
	local last = here
	-- A fall is kept until the next cell is weighed, so one seen in the air still counts at the landing, a sample or a
	-- decode later.
	if last and falling then
		last.fell = true
	end
	-- The same cell, or the gap cell a held floor already failed to reach: nothing new, unless you fell there or
	-- started or stopped swimming.
	if
		last
		and last.map == map
		and swimming == last.swam
		and ((last.gx == gx and last.gy == gy) or (last.gapX == gx and last.gapY == gy and not last.fell))
	then
		last.x, last.y = x, y
		followState = decoding and "decode" or "here"
		return
	end
	local steps = last and last.map == map and max(abs(gx - last.gx), abs(gy - last.gy))
	if not (last and steps) or steps > REACH or (x - last.x) ^ 2 + (y - last.y) ^ 2 > JUMP ^ 2 then
		last = nil
	end
	-- Every cluster the step reads: neighbour looks one cell past the box Step walks, from each surface's own cell.
	-- A fresh start also weighs the cells around you (below).
	local x0, x1, y0, y1 = gx - 1, gx + 1, gy - 1, gy + 1
	for _, s in ipairs(last and last.nodes or {}) do
		x0, x1, y0, y1 = min(x0, s.gx), max(x1, s.gx), min(y0, s.gy), max(y1, s.gy)
	end
	local keep, missing = {}, {}
	for cx = x0 - 2, x1 + 2 do
		for cy = y0 - 2, y1 + 2 do
			if cx >= 0 and cy >= 0 and cx < st.GX and cy < st.GY then
				local k = Cell(st, cx, cy)
				if not keep[k] then
					keep[k] = true
					if not Grid.Ready(st, k) then
						missing[#missing + 1] = k
					end
				end
			end
		end
	end
	Path.Pin(map, keep)
	if #missing > 0 then
		Decode(map, missing)
		-- The step waits for its clusters; a fresh start is unknown meanwhile.
		followState = "decode"
		if not last then
			here = nil
		end
		return
	end
	-- Swimming, you are on a water surface: a fall into water, a swim under a pier.
	local nodes
	if last and #last.nodes > 0 and not swimming then
		-- Each surface steps on its own, from the cell it was last seen on. One with no way on the walking map to this
		-- cell is a building or a street's edge the map has no surface for at that height, unless you fell: it is held
		-- where it was seen rather than ruled out, since beside Stormwind's streets the only surface such a cell holds is
		-- the ground under the city (#1046). Ruling the street out there would settle a fresh start on the ground under
		-- it. A held surface steps again from its own cell, so it settles on the way out; past REACH cells from that
		-- cell, or a JUMP between samples, it is gone. A jump in such a cell reads as a fall.
		-- After a fall only a surface you could have been on counts as a jump: a held one is a guess.
		local seen, held, moved = {}, {}, {}
		nodes = {}
		for _, s in ipairs(last.nodes) do
			local reach = max(abs(gx - s.gx), abs(gy - s.gy))
			if reach <= REACH and not (last.fell and s.held) then
				local found = Step(st, { s }, s.gx, s.gy, gx, gy, reach + 1, last.fell)
				local root = s.root or s.k * 1048576 + s.node
				if #found == 0 then
					s.held, s.root = true, root
					held[#held + 1] = s
				else
					moved[root] = true
				end
				for _, f in ipairs(found) do
					local id = f.k * 1048576 + f.node
					if not seen[id] then
						seen[id] = true
						f.gx, f.gy, f.root = gx, gy, root
						nodes[#nodes + 1] = f
					end
				end
			end
		end
		if #nodes == 0 then
			if not last.fell and #held > 0 then
				last.nodes, last.x, last.y, last.gapX, last.gapY = held, x, y, gx, gy
				followState = "here"
				return
			end
			nodes = Surfaces(st, gx, gy)
		elseif not last.fell then
			-- A held surface is a floor the map may lack. One that branched off a floor which stepped on, stairs beside a
			-- street, is not: the map shows that floor's way here. One on a floor of its own, the street over the ground
			-- under the city, stays held.
			for _, s in ipairs(held) do
				if not moved[s.root] then
					nodes[#nodes + 1] = s
				end
			end
		end
	else
		-- A fresh start holds every surface of the cells around you with no way into yours, as a step would: a cell
		-- beside a street can hold only the ground under it, and standing there you are as likely on the street.
		nodes = Surfaces(st, gx, gy)
		if not swimming then
			for cx = gx - 1, gx + 1 do
				for cy = gy - 1, gy + 1 do
					if (cx ~= gx or cy ~= gy) and cx >= 0 and cy >= 0 and cx < st.GX and cy < st.GY then
						for _, s in ipairs(Surfaces(st, cx, cy)) do
							if #Step(st, { s }, cx, cy, gx, gy, 2) == 0 then
								s.held = true
								nodes[#nodes + 1] = s
							end
						end
					end
				end
			end
		end
	end
	if not last and not swimming then
		-- The first sample after a login or reload: the client restores the exact position, so the floor saved at
		-- logout is yours when it is this map, this walking data and within the cell you stand in. Keep the fresh
		-- surfaces at its height, and the record is spent either way.
		local saved = Saved()
		if saved then
			ClearSaved()
			local nav = ns.NavVersion and ns.NavVersion()
			if saved.map == map and saved.nav == nav and (saved.x - x) ^ 2 + (saved.y - y) ^ 2 <= st.cs ^ 2 then
				local matched = {}
				for _, s in ipairs(nodes) do
					if abs(s.z - saved.z) <= SAME then
						matched[#matched + 1] = s
					end
				end
				if #matched > 0 then
					nodes = matched
				end
			end
		end
	end
	if swimming then
		local wet = {}
		for _, s in ipairs(nodes) do
			if st.val[s.k][s.node + 1] == 2 then
				wet[#wet + 1] = s
			end
		end
		if #wet > 0 then
			nodes = wet
		end
	end
	-- Still in the air, the fall is weighed again where you land; landed on a floor the map reaches, it was a jump.
	here = { map = map, gx = gx, gy = gy, x = x, y = y, nodes = nodes, swam = swimming, fell = falling or nil }
	followState = "here"
end

-- Keep where you are, to weigh once combat ends and the points before it are weighed.
local function Mark(map, x, y, falling, swimming)
	if trail and trail.map ~= map then
		here, trail = nil, nil
	end
	if not trail and not (here and here.map == map) then
		return
	end
	trail = trail or { map = map }
	local last = trail[#trail]
	if
		last
		and falling == last.falling
		and swimming == last.swimming
		and (x - last.x) ^ 2 + (y - last.y) ^ 2 < STRIDE ^ 2
	then
		return
	end
	if #trail == TRAIL then
		here, trail = nil, nil
		return
	end
	trail[#trail + 1] = { x = x, y = y, falling = falling, swimming = swimming }
end

-- Follow the player to (x, y) on map.
local function Follow(map, x, y)
	-- Any sample spends the record's grace: a logout from here saves this floor or none, never the unspent old one.
	sampled = true
	if not (Grid and Path and Path.HasData(map)) or UnitOnTaxi("player") then
		-- A taxi carries you to another floor without the walking map following: the saved floor is not yours there.
		if UnitOnTaxi("player") then
			ClearSaved()
		end
		Floor.Forget()
		followState = "off"
		return
	end
	local dock = NearLift()
	if dock then
		-- A lift changes floor without moving you on the map: the saved floor from before the landing is not yours.
		ClearSaved()
		AtLift(map, x, y, dock)
		here, trail = nil, nil
		followState = landing and "off" or "decode"
		return
	end
	ClearLanding()
	-- Falling or swimming is the client's evidence of a floor change the walking map cannot show.
	local falling = IsFalling and IsFalling() and true or false
	local swimming = IsSwimming and IsSwimming() and true or false
	if InCombatLockdown() then
		Mark(map, x, y, falling, swimming)
		followState = here and "here" or nil
		return
	end
	if trail then
		Mark(map, x, y, falling, swimming)
	end
	if trail then
		for _ = 1, min(CATCH_UP, #trail) do
			local point = trail[1]
			Weigh(map, point.x, point.y, point.falling, point.swimming)
			if followState ~= "here" then
				return
			end
			table.remove(trail, 1)
		end
		if #trail > 0 then
			followState = "decode"
			-- Standing still, the travel clock would stop before the rest is weighed.
			if ns.WakeTravel then
				ns.WakeTravel()
			end
			return
		end
		trail = nil
	end
	Weigh(map, x, y, falling, swimming)
end

-- The lowest and highest of the surfaces you may be on.
local function Spread(nodes)
	local low, high = huge, -huge
	for _, s in ipairs(nodes) do
		low, high = min(low, s.z), max(high, s.z)
	end
	return low, high
end

-- The surfaces of h a band holds. A band that holds none of them says the floors followed are wrong: the surfaces
-- of the cell you stand on inside it are taken instead, and with none there either it is no measurement.
---@param h SPFFloorState
---@param band SPFBand
---@return SPFFloorSurface[]
local function Inside(h, band)
	local Band = ns.Band
	local inside = {}
	for _, s in ipairs(h.nodes) do
		if Band.Holds(band, s.z) then
			inside[#inside + 1] = s
		end
	end
	if #inside > 0 then
		return inside
	end
	for _, s in ipairs(Surfaces(Grid.State(h.map), h.gx, h.gy)) do
		if Band.Holds(band, s.z) then
			inside[#inside + 1] = s
		end
	end
	return #inside > 0 and inside or h.nodes
end

---Follow the player to (x, y) on map. Cheap: only cells already decoded are read; missing clusters are queued for
---decoding and the step waits for them.
---@param map number
---@param x number
---@param y number
---@param followOnly? boolean skip the range checks, for estimates that do not search terrain
function Floor.Sample(map, x, y, followOnly)
	local before = here
	Follow(map, x, y)
	-- The walking map cannot tell apart two floors that run side by side, each with a way to every cell you reach:
	-- Stormwind's streets over the ground under the city hold both from a fresh start, a login or a reload there to the
	-- end of any walk in the Trade District (#1511). The range checks to the NPCs around you (Band.lua) are the
	-- client's evidence of your height: a surface outside the band they measure is one you are not on, and it stays
	-- ruled out as you walk on, after the NPC is out of range. Asked when a new cell is weighed and the surfaces lie on
	-- more than one floor, not on every tick in the same cell: a search measures again where you stand (Here). Not in
	-- combat, nor while the trail kept there is still being weighed.
	local h, Band = here, ns.Band
	if followOnly or trail or not (h and h ~= before and h.map == map and Band) or InCombatLockdown() then
		return
	end
	local low, high = Spread(h.nodes)
	if high - low <= SAME then
		return
	end
	local band = Band.Measure(map, x, y)
	if band then
		h.nodes = Inside(h, band)
	end
end

-- The surfaces followed, when they are the ones at (x, y) on map: not away from the last sample, nor while the points
-- walked in combat are still being weighed.
---@return SPFFloorState?
local function Current(map, x, y)
	local h = here
	if h and h.map == map and #h.nodes > 0 and (h.x - x) ^ 2 + (h.y - y) ^ 2 <= NEAR ^ 2 then
		return not (trail and followState == "decode") and h or nil
	end
end

---Whether you stand at a lift's landing on map and the height reached on foot or resolved by the walking search.
---@param map number
---@return boolean atLanding, number? z
function Floor.Landing(map)
	if landing and landing.map == map then
		return true, landing.z
	end
	return false, nil
end

---The height of the floor you are on at (x, y) on map, when it is known: nil while the surfaces you may be on lie on
---more than one floor, away from the last sample, or not followed.
---@param map number
---@param x number
---@param y number
---@return number?
function Floor.Height(map, x, y)
	local h = Current(map, x, y)
	if not h then
		return nil
	end
	local low, high = Spread(h.nodes)
	return high - low <= SAME and high or nil
end

---The heights of the surfaces you may be on at (x, y) on map, a floor's margin either side, as a band (Band.lua's
---shape) a search from a point without a height narrows its surfaces to: nil away from the last sample or not
---followed. It holds while Height does not: the ground under Stormwind is ruled out while two street surfaces a
---stall's step apart are both left (#1511).
---@param map number
---@param x number
---@param y number
---@return SPFBand?
function Floor.Band(map, x, y)
	local h = Current(map, x, y)
	if not h then
		return nil
	end
	local low, high = Spread(h.nodes)
	return { map = map, lo = low - SAME, hi = high + SAME, anchors = {} }
end

-- Whether the surfaces you may be on here are separated by more than a step: two floors with no way between them on
-- the walking map, such as Stormwind's streets over the ground beneath the city. A band narrows them as Here does;
-- a band holding none of them leaves them all. False also means the floor is not followed here by design (a taxi,
-- no walking data, off the grid, an instance); nil means it is not known yet, such as a fresh start
-- waiting on its decode or a candidate cluster that has to be decoded again.
---@param map number
---@param x number
---@param y number
---@param band SPFBand?
---@return boolean? split true when more than one group, false when one or not followed by design, nil while unknown
function Floor.Split(map, x, y, band)
	if IsInInstance and IsInInstance() then
		return false
	end
	if landing and landing.map == map and landing.probing then
		local Band = ns.Band
		if band and Band then
			-- A newer range reading may select a single floor even before the costs finish.
			local low, high = huge, -huge
			for _, candidate in ipairs(landing.candidates or {}) do
				if candidate.z and Band.Holds(band, candidate.z) then
					low, high = min(low, candidate.z), max(high, candidate.z)
				end
			end
			if low <= high and high - low <= SAME then
				return false
			end
		end
		if landing.jobs then
			return nil
		end
		return landing.z == nil or band ~= nil and Band ~= nil and not Band.Holds(band, landing.z)
	end
	if followState == "off" then
		return false
	end
	local h = Current(map, x, y)
	if not h then
		-- A fresh start waiting on its decode, or a held 'here' a decode is about to replace, is not known yet.
		if followState == "decode" or followState == nil then
			return nil
		end
		return false
	end
	local lo, hi = band and band.lo, band and band.hi
	local surfaces = h.nodes
	if splitNodes == surfaces and splitLo == lo and splitHi == hi then
		return splitValue
	end
	local function answer(value)
		splitNodes, splitLo, splitHi, splitValue = surfaces, lo, hi, value
		return value
	end
	local st = Grid.State(map)
	if not st then
		return answer(false)
	end
	local Band = ns.Band
	local list = {}
	if band and Band then
		for _, s in ipairs(h.nodes) do
			if Band.Holds(band, s.z) then
				list[#list + 1] = s
			end
		end
		if #list == 0 then
			list = h.nodes
		end
	else
		list = h.nodes
	end
	local seen, nodes = {}, {}
	for _, s in ipairs(list) do
		local id = s.k * 1048576 + s.node
		if not seen[id] then
			seen[id] = true
			nodes[#nodes + 1] = s
		end
	end
	if #nodes < 2 then
		return answer(false)
	end
	local missing, seenMissing = {}, {}
	for _, s in ipairs(nodes) do
		if not Grid.Ready(st, s.k) and not seenMissing[s.k] then
			seenMissing[s.k] = true
			missing[#missing + 1] = s.k
		end
	end
	if #missing > 0 then
		Decode(map, missing)
		return nil -- unknown until the clusters are decoded: do not cache a guess
	end
	local parent = {}
	for i = 1, #nodes do
		parent[i] = i
	end
	local function root(i)
		while parent[i] ~= i do
			parent[i] = parent[parent[i]]
			i = parent[i]
		end
		return i
	end
	for i = 1, #nodes do
		for j = i + 1, #nodes do
			local a, b = nodes[i], nodes[j]
			local way = false
			for _, f in ipairs(Step(st, { a }, a.gx, a.gy, b.gx, b.gy, REACH)) do
				if f.k == b.k and f.node == b.node then
					way = true
					break
				end
			end
			if not way then
				for _, f in ipairs(Step(st, { b }, b.gx, b.gy, a.gx, a.gy, REACH)) do
					if f.k == a.k and f.node == a.node then
						way = true
						break
					end
				end
			end
			if way then
				local ra, rb = root(i), root(j)
				if ra ~= rb then
					parent[ra] = rb
				end
			end
		end
	end
	local first = root(1)
	for i = 2, #nodes do
		if root(i) ~= first then
			return answer(true)
		end
	end
	return answer(false)
end

-- A settled floor at logout is saved for the first sample after the next login or reload: the client restores the
-- exact position, and the walking map alone cannot tell the street from the ground under the city there. Anything
-- that can change your floor without a position the walking map follows drops it instead.
local function Save()
	-- Nothing has been sampled since load: the unspent floor saved for this first sample is still the only one known.
	if not sampled and Saved() then
		return
	end
	local x, y, _, map = ns.JourneyPosition()
	---@type SPFSavedFloor?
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

-- The floor is followed whenever you move, indoors or out, so a journey planned where floors stack starts on yours:
-- Stormwind's streets over the open ground beneath the city, a pier over the water (#737). Outdoors floors stack on
-- nearly every walking-map tile, so there is no cheaper test than following. It keeps the one to four tiles around
-- you decoded, about 3 MB each in a city, as a journey's own frame (Journey.lua) does.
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
