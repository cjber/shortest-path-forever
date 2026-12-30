local secret = setmetatable({}, { __index = error, __tostring = error })
local env = setmetatable({
	canaccessvalue = function(value)
		return not rawequal(secret, value)
	end,
	UNKNOWN = "Unknown",
}, { __index = _G })
local ns = {
	core = dofile("tests/forever_core.lua").load(env, "ForeverCore", { "Core/SafeCall.lua" }),
	Portals = {},
	RetailPassages = {},
}
for _, file in ipairs({ "Locales/enUS", "Retail/Movement", "Transport/Model", "Journey/JourneySteps" }) do
	setfenv(assert(loadfile(file .. ".lua")), env)("ShortestPathForever", ns)
end
ns.FormatCountdown = ns.Model.FormatCountdown
local leg = { mode = "walk", travel = "fly", to = { label = "Orgrimmar" }, depart = 0, arrive = 6000 }
local rows = {}
ns.StepRows(rows, { legs = { leg } }, 1)
assert(rows[1].mode == "fly" and rows[1].action == "Fly to Orgrimmar")
assert(rows[1].time == "about 0:06" and ns.JourneyEstimated({ leg }, 1))

local doorway = { kind = "portal", label = "Mount Hyjal" }
leg.to = doorway
rows = {}
ns.StepRows(rows, { legs = { leg, { mode = "portal", to = doorway, depart = 6000, arrive = 11000 } } }, 1)
assert(rows[1].action == "Fly to the portal to Mount Hyjal", "fly to the entrance, not the other continent")

local name, icon = "Teleport: Stormwind", 123
env.C_Spell = {
	GetSpellName = function()
		return name
	end,
	GetSpellTexture = function()
		return icon
	end,
}
leg.mode, leg.travel, leg.teleport, leg.wait = "teleport", nil, { spell = 3561 }, 9000
rows = {}
ns.StepRows(rows, { legs = { leg } }, 1)
assert(rows[1].icon == icon and rows[1].action == "Cast " .. name and rows[1].time == "ready in 0:09 · 0:06")
name, icon = secret, secret
local action, mark = ns.TeleportAction(leg.teleport)
assert(action == "Cast Unknown" and not mark, "restricted spell data cannot enter tracker markup")
-- The Retail canvas has no taxi curves or walking-tour renderer.
setfenv(assert(loadfile("UI/Strokes.lua")), env)("ShortestPathForever", ns)
local strokes = ns.Strokes.New()
ns.Strokes.Map(
	strokes,
	{ { mode = "fly", points = { { map = 0, x = 0.2, y = 0.3 }, { map = 0, x = 0.8, y = 0.6 } } } },
	{
		mapID = 0,
		position = function(point)
			return point.x, point.y
		end,
		width = 1000,
		height = 1000,
		scale = 1,
		zoom = 1,
		current = 1,
		colors = { fly = "gold" },
	}
)
assert(
	strokes.n == 1 and strokes.x1[1] == 200 and strokes.y1[1] == -300 and strokes.x2[1] == 800 and strokes.y2[1] == -600,
	"a flight is a single straight segment"
)
print("retail_steps_spec: ok")
