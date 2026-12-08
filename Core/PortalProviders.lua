---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- Companion addons register custom one-way travel here, such as a quest teleport or a reusable shortcut. The planner
-- asks each provider on every plan for the routes this character can use now, so availability follows the quest state
-- the companion owns. A callback never breaks routing: it runs through the error journal, and every route it returns
-- is checked and copied before the planner sees it. The same answer, by value, gives the same table, so the planner's
-- topology and the estimate cache stay warm while the routes do not change.

---@class SPFPortalProviders
local Providers = {}
ns.PortalProviders = Providers

-- The most routes one plan takes from all providers together. A provider that answers with more is cut off rather
-- than allowed to make a plan's topology unbounded.
local MAX_ROUTES = 64
-- The travel seconds a portal or passage spends on a loading screen, the same allowance Data/Portals.lua ships.
local DEFAULT_SECONDS = 5
-- Only the portal modes that already have step words, tracker marks and travel records. A custom route is one of these.
local KINDS = { portal = true, passage = true }

---@type table<string, fun(): SPFAPIPortalRoute[]?>
local callbacks = {}
-- The accepted snapshot and the value key it was built from: an unchanged answer reuses the list itself.
---@type SPFPortal[]?
local snapshot
local snapshotKey

---@param value any
---@return boolean
local function Number(value)
	return canaccessvalue(value) and type(value) == "number" and value == value and math.abs(value) < math.huge
end

---@param id any
---@return boolean
local function ValidId(id)
	return canaccessvalue(id) and type(id) == "string" and id:find("%S") ~= nil
end

-- A world point or a uiMapID with its 0-1 fractions, as the rest of the public API names places. A world point is
-- what a companion reading the addon's own tables already holds; a uiMapID is what its map clicks give.
---@param raw any
---@return SPFPoint?
local function Point(raw)
	if not canaccessvalue(raw) or type(raw) ~= "table" then
		return nil
	end
	local Input = ns.APIInput
	if not Input then
		return nil
	end
	local uiMap = raw.uiMap
	local hasUiMap = canaccessvalue(uiMap) and uiMap ~= nil
	local map = hasUiMap and uiMap or raw.map
	if not canaccessvalue(uiMap) then
		return nil
	end
	local x, y, z = raw.x, raw.y, raw.z
	if not (Number(x) and Number(y) and (Number(z) or (canaccessvalue(z) and z == nil))) then
		return nil
	end
	if hasUiMap then
		return Input.Point(uiMap, x, y, z)
	end
	if x >= 0 and x <= 1 and y >= 0 and y <= 1 then
		local point = Input.Point(map, x, y, z)
		if point then
			return point
		end
		-- Eastern Kingdoms is world map 0, which is never a valid uiMapID.
		if Number(map) and map == 0 then
			local world = { map = 0, x = x, y = y }
			if z ~= nil then
				world.z = z
			end
			return world
		end
		return nil
	end
	-- World coordinates, not fractions: the continent map (0 = Eastern Kingdoms, 1 = Kalimdor, ...) and yards.
	if Number(map) and map >= 0 and map % 1 == 0 then
		local point = { map = map, x = x, y = y }
		if z ~= nil then
			point.z = z
		end
		return point
	end
end

-- A route's travel time in seconds: `seconds`, then `travel`, then `time`, else the shipped portal allowance.
---@param raw table
---@return number?
local function Seconds(raw)
	local value = raw.seconds
	if canaccessvalue(value) and value == nil then
		value = raw.travel
	end
	if canaccessvalue(value) and value == nil then
		value = raw.time
	end
	if canaccessvalue(value) and value == nil then
		return DEFAULT_SECONDS
	end
	if not Number(value) or value <= 0 then
		return nil
	end
	return value
end

-- One returned route as a planner portal, or nil when any required field is missing or malformed.
---@param raw any
---@return SPFPortal?
local function Portal(raw)
	if not canaccessvalue(raw) or type(raw) ~= "table" then
		return nil
	end
	local name = raw.name
	if not (canaccessvalue(name) and type(name) == "string" and name:find("%S")) then
		return nil
	end
	local from, to = Point(raw.from), Point(raw.to)
	if not (from and to) then
		return nil
	end
	local kind = raw.kind
	if canaccessvalue(kind) and kind == nil then
		kind = "portal"
	end
	if not (canaccessvalue(kind) and type(kind) == "string" and KINDS[kind]) then
		return nil
	end
	local seconds = Seconds(raw)
	if not seconds then
		return nil
	end
	return { name = name, kind = kind, from = from, to = to, seconds = seconds, custom = true }
end

-- The signature of a normalized route, so an unchanged answer can reuse the snapshot and every table in it.
---@param id string
---@param portal SPFPortal
---@return string
local function Key(id, portal)
	local from, to = portal.from, portal.to
	return table.concat({
		id,
		portal.name,
		portal.kind,
		from.map,
		from.x,
		from.y,
		from.z or "",
		to.map,
		to.x,
		to.y,
		to.z or "",
		portal.seconds,
	}, "\30")
end

---@return string[]
local function SortedIDs()
	local ids = {}
	for id in pairs(callbacks) do
		ids[#ids + 1] = id
	end
	table.sort(ids)
	return ids
end

-- One provider's answer, in isolation: a thrown callback is recorded and treated as no routes, as is anything that is
-- not a list. Nothing it returns is trusted or kept as it was.
---@param id string
---@param callback fun(): SPFAPIPortalRoute[]?
---@return any
local function Ask(id, callback)
	local ok, routes
	if ns.core and ns.core.SafeCall then
		ok, routes = ns.core.SafeCall("portal provider " .. id, callback)
	else
		ok, routes = pcall(callback)
	end
	if not (ok and canaccessvalue(routes) and type(routes) == "table") then
		return nil
	end
	return routes
end

-- Registers a provider under `id`, replacing any callback already registered there. Returns a function that removes
-- this registration, safe to call twice and inert once the id has been registered again.
---@param id any
---@param callback any
---@return fun()?
function Providers.Register(id, callback)
	if not (ValidId(id) and canaccessvalue(callback) and type(callback) == "function") then
		return nil
	end
	callbacks[id] = callback
	local active = true
	return function()
		if not active then
			return
		end
		active = false
		if callbacks[id] == callback then
			callbacks[id] = nil
		end
	end
end

-- One provider's answer as portals and their keys. The whole read is guarded at the caller: a table whose metatable
-- throws while it is read is no routes, not a broken plan.
---@param id string
---@param routes table
---@param portals SPFPortal[]
---@param keys string[]
local function Collect(id, routes, portals, keys)
	for index = 1, #routes do
		if #portals >= MAX_ROUTES then
			return
		end
		local portal = Portal(routes[index])
		if portal then
			portals[#portals + 1] = portal
			keys[#keys + 1] = Key(id, portal)
		end
	end
end

-- The routes every provider offers now, normalized and stable by value: the same answer returns the same table, and
-- no answer returns nil without building anything.
---@return SPFPortal[]?
function Providers.Snapshot()
	if not next(callbacks) then
		snapshot, snapshotKey = nil, nil
		return nil
	end
	local portals, keys = {}, {}
	for _, id in ipairs(SortedIDs()) do
		local routes = Ask(id, callbacks[id])
		if routes then
			local offered, offeredKeys = {}, {}
			local ok, err = pcall(Collect, id, routes, offered, offeredKeys)
			if ok then
				for index, portal in ipairs(offered) do
					if #portals >= MAX_ROUTES then
						break
					end
					portals[#portals + 1] = portal
					keys[#keys + 1] = offeredKeys[index]
				end
			elseif ns.core and ns.core.RecordError then
				ns.core.RecordError("portal provider " .. id, err)
			end
		end
		if #portals >= MAX_ROUTES then
			break
		end
	end
	if #portals == 0 then
		snapshot, snapshotKey = nil, nil
		return nil
	end
	local key = table.concat(keys, "\31")
	if key ~= snapshotKey then
		snapshot, snapshotKey = portals, key
	end
	return snapshot
end
