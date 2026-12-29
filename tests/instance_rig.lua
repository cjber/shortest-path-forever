-- An offline journey whose client can enter and leave instances, shared by the instance specs.
local function instanceRig(kind, mapID)
	local state = { kind = kind, id = mapID, reads = 0 }
	local function instanceInfo()
		state.reads = state.reads + 1
		return "Test Instance", state.kind, 0, "", 5, 0, false, state.id
	end
	local d = assert(loadfile("tests/journey_driver.lua"))(".", instanceInfo)
	local ns, env = d.ns, d.env
	d.load("UI/Looks.lua")
	d.load("Core/APIInput.lua")
	d.load("Core/APIStops.lua")
	d.load("Core/API.lua")
	d.load("Journey/Itinerary.lua")
	env.GetRealZoneText = function()
		return "Test Instance"
	end
	ns.PointGuideArrow = function(points, placeBend)
		d.arrowPoints = points
		if points and placeBend then
			placeBend(points[#points], false)
		end
	end
	local after, plans = {}, 0
	ns.Path.after = function(fn)
		after[#after + 1] = fn
	end
	local plan = ns.Planner.Plan
	ns.Planner.Plan = function(...)
		plans = plans + 1
		return plan(...)
	end
	local api = env.ShortestPathForever.API
	return d,
		ns,
		api,
		state,
		{
			plans = function()
				return plans
			end,
			resetPlans = function()
				plans = 0
			end,
			arrow = function()
				return d.arrowPoints
			end,
			run = function(seconds, tick)
				for _ = 1, math.floor(seconds / 0.1 + 0.5) do
					local due = after
					after = {}
					for _, fn in ipairs(due) do
						fn()
					end
					if tick then
						tick()
					end
					d.update(0.1)
				end
			end,
		}
end

return instanceRig
