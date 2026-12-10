---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- The fixed places' walked costs to the gate-graph nodes of their own tiles (Data/PlaceGates.lua): what a batch's end
-- search answers for a place, recorded by tools/bake_place_gates.lua from the runtime's own spread. A map's blob is
-- decoded on first use, a place key to four row tables in the order the bake writes them: the place to the node and
-- the node to the place, each dry then water walking. Only the hazard-free profile is baked; a hazard profile's spread
-- stays live, so its route keeps the search it has today.
---@class SPFPlaceGates
---@field Rows fun(map: number, key: string, waterWalking?: boolean, back?: boolean): table<integer, number[]>?
---@field Stale fun(map: number): boolean
---@field Places fun(map: number): table<string, table<integer, number[]>[]?>?
local Gates = {}
ns.PlaceGates = Gates
local T, Phase = ns.MeshTile, ns.MeshPhase
local floor, ldexp = math.floor, math.ldexp
local byte = string.byte

-- The format the reader understands: Routing/PlaceGates.lua describes the current one, and a bake that changes it moves
-- both.
local FORMAT = 1
local data = ns.PlaceGateData
if data then
	assert(data.format == FORMAT, "Data/PlaceGates.lua has another format than Routing/PlaceGates.lua reads")
end

-- A varint, as the bake writes it: seven bits a byte, low group first.
local function varint(text, i)
	local n, scale = 0, 1
	while true do
		local b = byte(text, i)
		i = i + 1
		n = n + (b % 128) * scale
		if b < 128 then
			return n, i
		end
		scale = scale * 128
	end
end

-- The double at i: sign 0, then the exponent and fraction bits, as tools/place_gates.lua writes them. ldexp only scales
-- by a power of two, so the value comes back exactly.
local function double(text, i)
	local b1, b2, b3, b4, b5, b6, b7, b8 = byte(text, i, i + 7)
	local sign = b1 >= 128 and -1 or 1
	local exponent = (b1 % 128) * 16 + floor(b2 / 16)
	local frac = (b2 % 16) * 2 ^ 48 + b3 * 2 ^ 40 + b4 * 2 ^ 32 + b5 * 2 ^ 24 + b6 * 2 ^ 16 + b7 * 2 ^ 8 + b8
	if exponent == 0 then
		return sign * ldexp(frac, -1074), i + 8
	end
	assert(exponent < 2047, "a place gate's value is not finite")
	return sign * ldexp(frac + 2 ^ 52, exponent - 1075), i + 8
end

-- A map's blob decoded: place key -> { forward dry, forward wet, back dry, back wet }, each node -> { cost, length }.
local function decode(map)
	local blob = data and data.rows[map]
	if not blob then
		return nil
	end
	local text = Phase.Whole("inflate", T.inflate, blob)
	assert(text, ("map %d's place rows do not inflate"):format(map))
	local i = 1
	local count
	count, i = varint(text, i)
	local places = {}
	for _ = 1, count do
		local size
		size, i = varint(text, i)
		local key = text:sub(i, i + size - 1)
		i = i + size
		local slots = {}
		for slot = 1, 4 do
			local rows = {}
			local nodes
			nodes, i = varint(text, i)
			for _ = 1, nodes do
				local node, cost, length
				node, i = varint(text, i)
				cost, i = double(text, i)
				length, i = double(text, i)
				rows[node] = { cost, length }
			end
			slots[slot] = rows
		end
		places[key] = slots
	end
	assert(i == #text + 1, ("map %d's place rows have trailing bytes"):format(map))
	return places
end

local decoded = {}

---Every fixed place baked for `map`, each to its four row tables; nil when the map was not baked.
---@param map number
---@return table<string, table<integer, number[]>[]?>?
function Gates.Places(map)
	local places = decoded[map]
	if places == nil then
		places = decode(map) or false
		decoded[map] = places
	end
	return places or nil
end

---Place `key`'s baked rows on `map`: node index -> { cost, length } in steps, the place to the node or, with `back`,
---the node to the place, dry or, with `waterWalking`, as the player walks on water. nil when the map or the place was
---not baked; a place the spread reached no node of has an empty table.
---@param map number
---@param key string
---@param waterWalking? boolean
---@param back? boolean
---@return table<integer, number[]>?
function Gates.Rows(map, key, waterWalking, back)
	local places = Gates.Places(map)
	local slots = places and places[key]
	return slots and slots[(back and 2 or 0) + (waterWalking and 1 or 0) + 1]
end

---Whether `map`'s baked rows came from another walking pack than the one loaded: a rebaked mesh leaves them stale, and
---the bake (or its spec) must run again. False when the map was not baked.
---@param map number
---@return boolean
function Gates.Stale(map)
	local baked = data and data.digest[map]
	if not baked then
		return false
	end
	local mesh = ShortestPathForeverMesh and ShortestPathForeverMesh[map]
	return not mesh or mesh.digest ~= baked
end
