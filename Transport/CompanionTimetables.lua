---@class SPFNamespace
local ns = select(2, ...)
if ns.broken then
	return
end

-- A departure aligns each provider's cycle with ours, even when phase zero differs.
-- Each row names the SPF dock, Voyager service and side, and Nauticus transport and platform.
local routes = {
	[241] = { 1, "boat-bootybay-ratchet", "b", 4, 1 },
	[285] = { 3, "zeppelin-orgrimmar-gromgol", "b", 2, 2 },
	[292] = { 5, "boat-menethil-theramore", "a", 6, 1 },
	[293] = { 7, "boat-auberdine-ruttheran", "b", 7, 1 },
	[301] = { 11, "zeppelin-undercity-gromgol", "b", 3, 2 },
	[302] = { 13, "zeppelin-orgrimmar-undercity", "a", 1, 1 },
	[303] = { 15, "boat-feathermoon", "a", 8, 1 },
	[11167] = { 9, "boat-menethil-southshore", "a", 5, 1 },
	[11391] = { 18, "boat-tanaris-powderfuse", "a", 14, 2 },
	[11398] = { 20, "airship-zephras-dalaran", "b", 13, 2 },
	-- Voyager models the Mulgore stop with a different dwell. Use the Nauticus departure there.
	[11457] = { 22, false, false, 12, 2 },
	[11616] = { 24, "boat-stormwind-auberdine", "b", 11, 2 },
}
-- Match Voyager's two-hour sighting lifetime for both companion feeds.
local MAX_AGE = 7200

local function Finite(value)
	return type(value) == "number" and math.abs(value) < math.huge
end

---@param api SPFVoyagerAPI
local function ReadVoyager(api, id, service, side)
	if api:GetAPIVersion() == 1 then
		local _, seconds, timed, _, route, age = api:GetNextArrival(service, side)
		if timed == true and route == "path-" .. id then
			-- Voyager rounds the last half-second before departure to zero.
			return seconds == 0 and 0.25 or seconds, age
		end
	end
end

---@param api SPFNauticus
local function ReadNauticus(api, id, platform)
	local period = api.rtts[id]
	local platforms = api.platforms[id]
	local stop = platforms and platforms[platform]
	if not (Finite(period) and period > 0 and stop and stop.index) then
		return
	end
	local synced = api:GetLastSync(id)
	local cycle = api:GetKnownCycle(id)
	local departure = api:GetCycleByIndex(id, stop.index)
	if Finite(synced) and Finite(cycle) and Finite(departure) then
		return (departure - cycle) % period, time() - synced
	end
end

---@return SPFCompanionAnchor?
local function Anchor(ok, seconds, age, stop, now, server, source)
	if ok and Finite(seconds) and seconds >= 0 and Finite(age) and age >= 0 and age <= MAX_AGE then
		local seen = server - age
		return { epoch = now + seconds * 1000 - stop.depart, seen = seen, expires = seen + MAX_AGE, source = source }
	end
end

local function Refresh()
	if InCombatLockdown() then
		return
	end
	local voyager, nauticus = VoyagerForeverAPI, NauticusClassic
	if not (voyager or nauticus) then
		return
	end
	local now, server = ns.NowMs(), GetServerTime()
	local anchors = {}
	for id, mapping in pairs(routes) do
		local dock, service, side, transport, platform = unpack(mapping)
		local route = ns.Routes[id]
		local stop = route and route.stops[1]
		if stop and stop.dock == dock then
			local fromVoyager, fromNauticus
			if voyager and service then
				local ok, seconds, age = pcall(ReadVoyager, voyager, id, service, side)
				fromVoyager = Anchor(ok, seconds, age, stop, now, server, "Voyager")
			end
			if nauticus then
				local ok, seconds, age = pcall(ReadNauticus, nauticus, transport, platform)
				fromNauticus = Anchor(ok, seconds, age, stop, now, server, "Nauticus")
			end
			anchors[id] = fromNauticus and ns.Model.Newer(fromNauticus, fromVoyager) and fromNauticus or fromVoyager
		end
	end
	ns.Timetable.SetCompanionAnchors(anchors)
end

ns.Init(function()
	ns.OnTravelTick(Refresh)
end)
