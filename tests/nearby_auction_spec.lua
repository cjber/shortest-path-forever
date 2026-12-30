-- UI/NearbyQuestie.lua's auctioneers: the player's own faction house and the neutral one are separate rows, the other
-- faction's is never offered, and a side that becomes known later has the database read for it.
local fixture = dofile("tests/nearby_questie_fixture.lua")
local FLAGS, QuestieDB, Load = fixture.FLAGS, fixture.QuestieDB, fixture.Load

-- QuestieDB Forever 1.1.10 auctioneers, with fixture positions that put the neutral one closest.
do
	local lib = QuestieDB({ items = 0, npcs = 0 })
	local npcs = {
		[8719] = { "Auctioneer Fitch", "A", FLAGS.AUCTIONEER, n = 4 },
		[8673] = { "Auctioneer Thathung", "H", FLAGS.AUCTIONEER, n = 4 },
		[8661] = { "Auctioneer Beardo", "AH", FLAGS.AUCTIONEER, n = 4 },
	}
	lib.Npc.GetAllIds = function()
		return { 8719, 8673, 8661 }
	end
	lib.Npc.GetAll = function(id, fields)
		if fields[1] == "spawns" then
			return { { [12] = { { id == 8661 and 40 or 70, 60 } } }, n = 1 }
		end
		return npcs[id]
	end
	local db = {}
	local function Read(faction)
		local options = { lib = lib, db = db, faction = faction }
		local run = Load(options)
		run.Login()
		run.ns.NearbyServices.Request()
		run.Run(true)
		assert(run.ns.NearbyServices.State() == "ready" and #run.reported == 0)
		return run, options
	end
	local function Check(run, own)
		local services = run.ns.NearbyServices
		local sections = services.Sections(services.PlayerWorld(), "auction house")
		assert(
			#sections == 1 and #sections[1].rows == 2,
			"Nearby must list faction and neutral auction houses separately"
		)
		local faction, neutral = unpack(sections[1].rows)
		assert(faction.id == "auction" and faction.group.label == "Faction auction house" and faction.npc.id == own)
		assert(
			neutral.id == "auction:neutral"
				and neutral.group.label == "Neutral auction house"
				and neutral.npc.id == 8661
		)
		local index = services.Index()
		assert(#index.auction == 1 and #index[neutral.id] == 1, "neither row can offer the other faction's auctioneer")
		local picked
		services.Navigate = function(_, place)
			picked = place.id
			return true
		end
		run.env.SlashCmdList.SPFNEAR("auction")
		assert(picked == own, "the saved auction command picks the faction house even beside a neutral one")
		run.env.SlashCmdList.SPFNEAR(neutral.id)
		assert(picked == 8661, "the neutral row can be picked separately")
	end
	Check(Read("Alliance"), 8719)
	local saved = db.nearbyRead
	Check(Read("Alliance"), 8719)
	assert(db.nearbyRead == saved, "a saved read preserves both houses")
	saved.key = saved.key:gsub("services=%d+", "services=4")
	Check(Read("Alliance"), 8719)
	assert(db.nearbyRead ~= saved, "a read without auctioneer factions must be rebuilt")
	Check(Read("Horde"), 8673)
	local run, options = Read("Neutral")
	local index = run.ns.NearbyServices.Index()
	assert(not index.auction and #index["auction:neutral"] == 1, "an unknown faction must not get Horde auctioneers")
	-- The side becomes known: the next look lists its own house, with no reload.
	options.faction = "Horde"
	run.ns.NearbyServices.Request()
	run.Run(true)
	Check(run, 8673)
	-- A side that arrives between the start of a read and its first slice stays out of what is saved without one.
	options = { lib = lib, db = db, faction = "Neutral" }
	run = Load(options)
	db.nearbyRead = nil
	run.Login()
	run.ns.NearbyServices.Request()
	options.faction = "Alliance"
	run.Run(true)
	saved = db.nearbyRead
	assert(saved.key:find("faction=?", 1, true) and not saved.npcs[8719], "a saved read holds its own key's side")
	run.ns.NearbyServices.Request()
	run.Run(true)
	Check(run, 8719)
end
