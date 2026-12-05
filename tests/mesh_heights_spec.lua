-- tools/mesh_heights.lua on built tiles (tests/mesh_build.lua): ground with a balcony 20 yd over part of it. A spawn
-- on the balcony keeps its height, one on the ground needs none, spawns on both floors at one spot cancel, an idle
-- creature keeps its floor under its ID, a unit hovering over every floor and a spawn on no tile are left out.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local build = require("mesh_build")
local ns = env.load()

local ROW, COL, MAP = 40, 40, 21
local tile = build.tile(ROW, COL)
build.grid(tile, { x0 = 16, y0 = 16, n = 26, m = 26, s = 75 })
build.grid(tile, {
	x0 = 16 + 10 * 75,
	y0 = 16 + 10 * 75,
	n = 10,
	m = 10,
	s = 75,
	z = function()
		return 20
	end,
})
build.install(env, MAP, { [ROW * build.ROW + COL] = tile })

-- World yards of lattice step 16 + 15 k: whole yards, the balcony over k 50 to 100.
local function at(k)
	return (build.world(ROW, COL, 16 + 15 * k, 0))
end
local function spawn(kx, ky, z, npc, idle)
	return { MAP, npc or 0, at(kx), at(ky), z, idle or false }
end

local kept, idle, report = assert(loadfile("tools/mesh_heights.lua"))(ns, {
	spawn(75, 75, 21.3), -- on the balcony: its surface's height, not the spawn's
	spawn(120, 120, 0), -- ground with nothing over it
	spawn(60, 60, 0), -- ground under the balcony, where a heightless end already stands
	spawn(90, 90, 0), -- the ground and the balcony at one spot
	spawn(90, 90, 20),
	spawn(70, 80, 20, 5, true), -- an idle creature on the balcony
	spawn(120, 125, 60, 6, true), -- hovering 60 yd over the ground
	spawn(95, 60, 0, 7, true), -- one creature idle on both floors at one spot
	spawn(95, 60, 20, 7, true),
	spawn(125, 125, 0, 0, true), -- a quest object names no creature
	{ MAP, 8, at(75) + 600, at(75), 0, true }, -- on no tile
})

local function rows(list)
	local out = {}
	for _, row in ipairs(list) do
		out[#out + 1] = table.concat(row, " ")
	end
	table.sort(out)
	return table.concat(out, "; ")
end
local x = function(k)
	return math.floor(at(k))
end
assert(
	rows(kept) == rows({ { MAP, x(70), x(80), 20 }, { MAP, x(75), x(75), 20 } }),
	"heights on the balcony only, the shared spot cancelled: " .. rows(kept)
)
assert(rows(idle) == rows({ { MAP, 5, x(70), x(80), 20 } }), "one idle creature kept: " .. rows(idle))
assert(report.offTiles == 1 and report.standing == 1 and report.rounding == 0, "one off the tiles, one hovering")
print("mesh heights: balcony heights kept, ground left out, one spot on two floors cancelled, hovering left out")
