---@type string, SPFNamespace
local _, ns = ...

if ns.broken then
	return
end

---@alias SPFNearbyIndexDone fun(itemNames: table, itemLevels: table, index: table, vendorItems: table)
---@alias SPFNearbyIndexFailed fun(error: any)
---@alias SPFNearbyIndexRun fun(read: table, context: table, done: SPFNearbyIndexDone, failed: SPFNearbyIndexFailed)
---@class SPFNearbyIndexContext
---@field Tiered table<string, boolean>
---@field VendorGroups SPFNearbyGroup[]
---@field Services table[]
---@field Roles SPFNearbyRolesAPI
---@field VendorKeys fun(itemID: integer, class: integer, subClass: integer): string[]
---@field Hostile? fun(world: SPFPoint): boolean whether a place there is in the other side's town
---@class SPFNearbyIndexAPI
---@field Assemble SPFNearbyIndexRun
local Index = {}
ns.NearbyIndex = Index

-- The QuestieDB read is large enough to yield between items, spawns and mailboxes. The parent module owns the
-- finished tables and group presentation; this module owns the producer and its frame-budgeted coroutine.
---@param read SPFNearbyQuestieRead
---@param context SPFNearbyIndexContext
---@param done SPFNearbyIndexDone
---@param failed SPFNearbyIndexFailed
function Index.Assemble(read, context, done, failed)
	local itemNames, itemLevels, index, vendorItems = {}, {}, {}, {}
	local co = coroutine.create(function()
		-- Every item QuestieDB says a vendor sells, with what this list groups it by.
		for itemID, item in pairs(read.items) do
			itemNames[itemID] = item.name
			local keys = context.VendorKeys(itemID, item.class, item.subClass)
			for _, npc in ipairs(item.vendors) do
				for _, key in ipairs(keys) do
					local byNpc = vendorItems[key]
					if not byNpc then
						byNpc = {}
						vendorItems[key] = byNpc
					end
					local items = byNpc[npc]
					if not items then
						items = {}
						byNpc[npc] = items
					end
					items[#items + 1] = itemID
				end
			end
			for _, key in ipairs(keys) do
				if context.Tiered[key] then
					itemLevels[itemID] = item.level or 0
				end
			end
			coroutine.yield()
		end
		local classIds = context.Roles.ClassTrainerIDs(rawget(_G, "TweaksForever"), true)
		local classID = context.Roles.PlayerClass()
		-- Every NPC the read kept, in each group its flags, its goods, its training and its role put it in.
		for id, row in pairs(read.npcs) do
			local keys = {}
			for _, service in ipairs(context.Services) do
				local flag = read.flags[service.flag]
				if
					type(flag) == "number"
					and bit.band(row.flags, flag) ~= 0
					and (service.neutral == nil or service.neutral == row.neutral)
				then
					keys[#keys + 1] = service.key
				end
			end
			for _, group in ipairs(context.VendorGroups) do
				if vendorItems[group.key] and vendorItems[group.key][id] then
					keys[#keys + 1] = group.key
				end
			end
			context.Roles.AddKeys(keys, id, classIds, classID)
			local skill = ns.ProfessionTrainers and ns.ProfessionTrainers[id]
			if skill then
				keys[#keys + 1] = "profession:" .. skill
			end
			if #keys > 0 then
				for _, spawn in ipairs(row.spawns) do
					local map, x, y = spawn[1], spawn[2], spawn[3]
					local world = ns.WorldPosition(map, x, y)
					if world then
						local place = {
							id = id,
							npc = id,
							name = row.name,
							title = row.title,
							map = map,
							x = x,
							y = y,
							world = world,
							hostile = context.Hostile and context.Hostile(world) or nil,
						}
						for _, key in ipairs(keys) do
							index[key] = index[key] or {}
							index[key][#index[key] + 1] = place
						end
					end
					coroutine.yield()
				end
			end
			coroutine.yield()
		end
		-- Static mailboxes need the zone projection owned by Core/PlanContext.lua. Partial consumers can omit that service.
		if ns.ZoneMap then
			for _, mailbox in ipairs(ns.Mailboxes or {}) do
				-- Mailboxes are continent world yards; the zone map under each gives the place its map position.
				local uiMap, position = ns.ZoneMap(mailbox.map, mailbox.x, mailbox.y)
				local x, y
				if position then
					x, y = position:GetXY()
				end
				local world = uiMap and ns.WorldPosition(uiMap, x, y)
				if world then
					local place = {
						id = mailbox.id,
						name = ns.L["Mailbox"],
						map = uiMap,
						x = x,
						y = y,
						world = world,
						hostile = context.Hostile and context.Hostile(world) or nil,
					}
					index.mailbox = index.mailbox or {}
					index.mailbox[#index.mailbox + 1] = place
				end
				coroutine.yield()
			end
		end
		-- Permanent cooking stations: static objects, one place per spawn, so each fire is its own pin and row. Their
		-- map and position are already this client's coordinates (UI/NearbyQuestie.lua asks QuestieDB for them), and
		-- WorldPosition converts them to continent yards without decoding underground walking maps.
		for _, id in ipairs(ns.CookingFires or {}) do
			local object = read.objects and read.objects[id]
			if object then
				for at, spawn in ipairs(object.spawns) do
					local map, x, y = spawn[1], spawn[2], spawn[3]
					local world = ns.WorldPosition(map, x, y)
					if world then
						local place = {
							id = id * 1000 + at,
							station = id,
							name = object.name,
							map = map,
							x = x,
							y = y,
							world = world,
							hostile = context.Hostile and context.Hostile(world) or nil,
						}
						index.cooking = index.cooking or {}
						index.cooking[#index.cooking + 1] = place
					end
					coroutine.yield()
				end
			end
		end
		-- A service the other side's town holds is offered only where this continent has none in a friendly town: its
		-- town makes the trip unsafe to take, whatever the NPC's own standing. A group with no friendly alternative
		-- keeps its hostile-town places, so the list can still name the only one there is.
		for key, places in pairs(index) do
			local friendly = {}
			for _, place in ipairs(places) do
				if not place.hostile then
					friendly[place.world.map] = true
				end
			end
			local kept = {}
			for _, place in ipairs(places) do
				if not place.hostile or not friendly[place.world.map] then
					kept[#kept + 1] = place
				end
			end
			index[key] = kept
			coroutine.yield()
		end
		done(itemNames, itemLevels, index, vendorItems)
	end)
	local function Pump()
		-- A large saved read takes only a few milliseconds of CPU, but waiting for Path.Busy can starve it
		-- for the whole login replan. Give the index its existing 1 ms slice independently of the planner's
		-- own frame budget, so both make progress without changing either budget.
		if InCombatLockdown() then
			C_Timer.After(0.1, Pump)
			return
		end
		local finish = debugprofilestop() + 1
		repeat
			local ok, err = coroutine.resume(co)
			if not ok then
				failed(err)
				return
			end
			if coroutine.status(co) == "dead" then
				return
			end
		until debugprofilestop() >= finish
		C_Timer.After(0, Pump)
	end
	C_Timer.After(0, Pump)
end
