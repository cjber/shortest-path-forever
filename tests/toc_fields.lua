-- Read the same metadata and ordered paths as the simulator, including game type conditions.
local Loader = dofile("tools/forever_sim/loader.lua")
local M = {}

function M.load(path, flavor)
	local file = assert(io.open(path, "rb"))
	local text = file:read("*a")
	file:close()
	return Loader.parseToc(text, flavor or "forever")
end

function M.read(path)
	return M.load(path).metadata
end

return M
