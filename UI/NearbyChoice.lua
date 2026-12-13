-- Choosing the provider a Nearby services row goes to (#1653). On this continent the row goes to the nearest few by
-- straight line, and the journey planner picks the cheapest of them. A group with no provider here goes to every
-- eligible one on the other continents, in a stable order by id, and the planner's own estimate picks the cheapest
-- of those.
---@type string, SPFNamespace
local _, ns = ...

if ns.broken then
	return
end
local L = ns.L

-- Stops the choice a click started, while it runs: a later click replaces it.
---@type fun()?
local stopTravel

---@class SPFNearbyChoiceAPI
---@field SHORTLIST integer
---@field Foreign fun(places: SPFNearbyPlace[], world: SPFPoint, kept: SPFKeeper): SPFNearbyPlace[]
---@field FirstForeign fun(places: SPFNearbyPlace[], world: SPFPoint, kept: SPFKeeper): SPFNearbyPlace?
---@field Travel fun(key: string, world: SPFPoint, query?: string, tier?: integer, whenIdle?: fun()): number
---@alias SPFKeeper fun(place: SPFNearbyPlace): boolean
local Choice = { SHORTLIST = 5 }
ns.NearbyChoice = Choice

---@param a SPFNearbyPlace
---@param b SPFNearbyPlace
---@return boolean
local function Before(a, b)
	if a.id ~= b.id then
		return a.id < b.id
	elseif a.world.map ~= b.world.map then
		return a.world.map < b.world.map
	elseif a.world.x ~= b.world.x then
		return a.world.x < b.world.x
	end
	return a.world.y < b.world.y
end

-- Every eligible place standing on another continent, in a stable order by id. Dungeon and raid doors stay out: their
-- section lists what is around you.
---@param places SPFNearbyPlace[]
---@param world SPFPoint
---@param kept SPFKeeper
---@return SPFNearbyPlace[]
function Choice.Foreign(places, world, kept)
	local list = {}
	for _, place in ipairs(places) do
		if not place.entrance and place.world.map ~= world.map and kept(place) then
			list[#list + 1] = place
		end
	end
	table.sort(list, Before)
	return list
end

-- The first eligible place on another continent (matching Foreign[1]) without allocating or sorting every candidate.
---@param places SPFNearbyPlace[]
---@param world SPFPoint
---@param kept SPFKeeper
---@return SPFNearbyPlace?
function Choice.FirstForeign(places, world, kept)
	local first
	for _, place in ipairs(places) do
		if not place.entrance and place.world.map ~= world.map and kept(place) then
			if not first or Before(place, first) then
				first = place
			end
		end
	end
	return first
end

-- Whether every candidate stands on another continent, so no straight-line nearest is an answer and only the
-- planner's estimate can choose.
---@param candidates SPFNearbyPlace[]
---@param world SPFPoint
---@return boolean
local function Away(candidates, world)
	for _, place in ipairs(candidates) do
		if place.world.map == world.map then
			return false
		end
	end
	return #candidates > 0
end

-- Where a click goes: the closest few by straight line, or every eligible provider abroad, then the cheapest of them
-- by the planner's own journey cost. A boat or flight can beat a shorter walk across the hills. Planned on the click,
-- so opening or refreshing a menu never starts a plan. When no route reaches any candidate abroad, or no provider is
-- eligible anywhere, say so on screen and start nothing. Returns the menu's response.
---@param key string
---@param world SPFPoint
---@param query? string
---@param tier? integer
---@param whenIdle? fun() runs when the click started no journey, so a panel can rank its rows again
---@return number
function Choice.Travel(key, world, query, tier, whenIdle)
	if stopTravel then
		stopTravel()
		stopTravel = nil
	end
	if ns.StopServiceRanking then
		ns.StopServiceRanking()
	end
	local services = ns.NearbyServices
	local function Done(place, notice)
		if place and services.Navigate(key, place) then
			return MenuResponse.CloseAll
		end
		if notice then
			ns.Notice(notice)
		end
		if whenIdle then
			whenIdle()
		end
		return MenuResponse.Open
	end
	local candidates = services.Shortlist(key, world, Choice.SHORTLIST, query, tier)
	if #candidates == 0 then
		return Done(nil, L["No way there from here."])
	end
	local away = Away(candidates, world)
	local map, x, y = services.PlayerUi()
	if not (ns.EstimateIn and map and x and y) then
		-- A group abroad has no nearest answer to fall back on, and its first place is arbitrary: start nothing.
		return Done(not away and candidates[1] or nil)
	end
	if not away and #candidates < 2 then
		return Done(candidates[1])
	end
	-- The choice's searches wait for a fight to end. Whatever the player picks or clears meanwhile is the newer
	-- request, and the choice then starts nothing.
	ns.PlayerPicked()
	local request = ns.PlayerRequests()
	local stop
	stop = ns.NearbyRank.Choose(candidates, map, x, y, function(place, reason)
		if stopTravel == stop then
			stopTravel = nil
		end
		if ns.PlayerRequests() ~= request then
			return
		end
		local target = place or (not away and candidates[1] or nil)
		Done(target, not target and reason == "unreachable" and L["No way there from here."] or nil)
	end)
	stopTravel = stop
	return MenuResponse.CloseAll
end
