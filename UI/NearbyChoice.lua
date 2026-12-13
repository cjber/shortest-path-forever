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

-- The same shortlist this continent uses: UI/Nearby.lua's Shortlist already ignores the limit for a foreign group.
local SHORTLIST = 5
-- Stops the choice a click started, while it runs: a later click replaces it.
---@type fun()?
local stopTravel

---@class SPFNearbyChoiceAPI
---@field Foreign fun(places: SPFNearbyPlace[], world: SPFPoint, kept: SPFKeeper): SPFNearbyPlace[]
---@field Away fun(candidates: SPFNearbyPlace[], world: SPFPoint): boolean
---@field Travel fun(key: string, world: SPFPoint, query?: string, tier?: integer): number
---@alias SPFKeeper fun(place: SPFNearbyPlace): boolean
local Choice = {}
ns.NearbyChoice = Choice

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
	table.sort(list, function(a, b)
		if a.id ~= b.id then
			return a.id < b.id
		elseif a.world.map ~= b.world.map then
			return a.world.map < b.world.map
		elseif a.world.x ~= b.world.x then
			return a.world.x < b.world.x
		end
		return a.world.y < b.world.y
	end)
	return list
end

-- Whether every candidate stands on another continent, so no straight-line nearest is an answer and only the
-- planner's estimate can choose.
---@param candidates SPFNearbyPlace[]
---@param world SPFPoint
---@return boolean
function Choice.Away(candidates, world)
	for _, place in ipairs(candidates) do
		if place.world.map == world.map then
			return false
		end
	end
	return #candidates > 0
end

-- A service button's response: one that starts a journey closes every menu, one that cannot keeps the menu open.
local function Pick(key, place)
	if ns.NearbyServices.Navigate(key, place) then
		return MenuResponse.CloseAll
	end
	return MenuResponse.Open
end

-- Where a click goes: the closest few by straight line, or every eligible provider abroad, then the cheapest of them
-- by the planner's own journey cost. A boat or flight can beat a shorter walk across the hills. Planned on the click,
-- so opening or refreshing a menu never starts a plan. When no route reaches any candidate abroad, say so on screen
-- and start nothing. Returns the menu's response.
---@param key string
---@param world SPFPoint
---@param query? string
---@param tier? integer
---@return number
function Choice.Travel(key, world, query, tier)
	if stopTravel then
		stopTravel()
		stopTravel = nil
	end
	if ns.StopServiceRanking then
		ns.StopServiceRanking()
	end
	local services = ns.NearbyServices
	local candidates = services.Shortlist(key, world, SHORTLIST, query, tier)
	local away = Choice.Away(candidates, world)
	local map, x, y = services.PlayerUi()
	if (not away and #candidates < 2) or not (ns.EstimateIn and map and x and y) then
		return Pick(key, candidates[1])
	end
	-- The choice's searches wait for a fight to end. Whatever the player picks or clears meanwhile is the newer
	-- request, and the choice then starts nothing.
	ns.PlayerPicked()
	local request = ns.PlayerRequests()
	local stop
	stop = ns.NearbyRank.Choose(candidates, map, x, y, function(place)
		if stopTravel == stop then
			stopTravel = nil
		end
		if ns.PlayerRequests() ~= request then
			return
		end
		if not place and away then
			ns.Notice(L["No way there from here."])
			return
		end
		services.Navigate(key, place or candidates[1])
	end)
	stopTravel = stop
	return MenuResponse.CloseAll
end
