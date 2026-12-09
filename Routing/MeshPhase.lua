---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- Where the walks' time goes, for /path phases: milliseconds by phase, and the longest stretch of each that no slice
-- could split (between two deadline checks, or one inflate). One phase runs at a time: Enter switches to `name` and
-- returns the phase it left, which the caller enters again after. The pumps enter a job's phase for its slice and keep
-- it across the yield, so time between slices counts nowhere.
---@class SPFMeshPhase
---@field ms table<string, number> milliseconds by phase
---@field most table<string, number> the longest unsplit stretch by phase
---@field runs table<string, integer> times each phase was entered
---@field jobs table<string, number> milliseconds by walk job kind (Routing/MeshQueue.lua), whatever phases it ran
local Phase = { ms = {}, most = {}, runs = {}, jobs = {} }
ns.MeshPhase = Phase
local phase, since

-- The clock is MeshTile's, read at call time so a spec's fake clock times the phases too.
local function clock()
	return ns.MeshTile.clock()
end

---@param name string?
---@return string? was
function Phase.Enter(name)
	local now, was = clock(), phase
	if was then
		Phase.ms[was] = (Phase.ms[was] or 0) + now - since
	end
	if name and name ~= was then
		Phase.runs[name] = (Phase.runs[name] or 0) + 1
	end
	phase, since = name, now
	return was
end

---Records an unsplit stretch of `ms` in `name`, or in the current phase.
---@param ms number
---@param name string?
function Phase.Stretch(ms, name)
	name = name or phase
	if name and ms > (Phase.most[name] or 0) then
		Phase.most[name] = ms
	end
end

---Times fn(...) as phase `name` and records it as one unsplit stretch: a native call such as the client's inflate.
function Phase.Whole(name, fn, ...)
	local start = clock()
	local was = Phase.Enter(name)
	local result = fn(...)
	Phase.Enter(was)
	Phase.Stretch(clock() - start, name)
	return result
end

function Phase.Reset()
	Phase.ms, Phase.most, Phase.runs, Phase.jobs = {}, {}, {}, {}
end
