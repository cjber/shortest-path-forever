-- Audit directed base-to-base land steps in the packed format 4 maps.
-- Usage: luajit tools/audit_slope.lua [--check] [map ...]
-- SPF_SLOPE_LIST=1 prints the IDs of the offending edges.
local maps, check = {}, false
for i = 1, #arg do
	if arg[i] == "--check" then
		check = true
	else
		maps[#maps + 1] = assert(tonumber(arg[i]), "expected a map ID")
	end
end
if #maps == 0 then
	for line in io.lines("Nav/Nav.xml") do
		local m = line:match('file="Nav(%d+)%.lua"')
		if m then
			maps[#maps + 1] = tonumber(m)
		end
	end
end
assert(#maps > 0, "no maps to audit")

local selected, known = {}, {}
for _, map in ipairs(maps) do
	selected[map] = true
end
if check then
	for line in io.lines("tools/slope_known.txt") do
		if line ~= "" and not line:match("^#") then
			local map = assert(tonumber(line:match("^(%d+) %-?%d+ %-?%d+ [0-7] %d+$")), line)
			if selected[map] then
				assert(known[line] == nil, "duplicate known slope: " .. line)
				known[line] = true
			end
		end
	end
end

local file = assert(io.open("Routing/PathGrid.lua"))
local source = file:read("*a")
file:close()
source = source
	.. "\nns.StepCheck = { unpack = unpackField, grid = decodeDirectedGrid, heights = decodeHeights, dx = DX, dy = DY }\n"

local bit = require("bit")
local tanLimit = math.tan(math.rad(50))
local failed = false
local list = os.getenv("SPF_SLOPE_LIST")
for _, map in ipairs(maps) do
	local ns, env = {}, setmetatable({}, { __index = _G })
	assert(loadfile("tools/load_nav.lua"))(map, nil, env, true)
	local chunk = assert(loadstring(source, "@Routing/PathGrid.lua"))
	setfenv(chunk, env)
	chunk("ShortestPathForever", ns)
	local P = ns.StepCheck
	local data = assert(env.ShortestPathForeverPathData[map])
	assert(data.format == 4, "the base mask audit requires format 4")
	local C, ny = data.cells, data.ny
	local cs = 1600 / 3 / C
	local limits, runs = {}, {}
	for d = 0, 7 do
		runs[d] = math.sqrt(P.dx[d] ^ 2 + P.dy[d] ^ 2) * cs
		limits[d] = runs[d] * tanLimit + data.zstep
	end

	-- A step only reaches the current or an adjacent column. Keep those decoded grids while scanning.
	local decoded = {}
	local function column(x)
		if x < 0 or x >= data.nx then
			return {}
		end
		if not decoded[x] then
			local entries = {}
			for y = 0, ny - 1 do
				local k = x * ny + y + 1
				local grid = P.unpack(data, "grid", k)
				if data.packed.grid[k] then
					assert(grid, "cannot decompress base grid " .. k)
					local values, masks = P.grid(grid)
					local heights = {}
					local height = assert(P.unpack(data, "height", k), "cannot decompress base heights " .. k)
					P.heights({ C = C, zstep = data.zstep }, values, heights, height)
					entries[y] = { values = values, masks = masks, heights = heights }
				end
			end
			decoded[x] = entries
		end
		return decoded[x]
	end

	local steps, bad, worst = 0, 0, 0
	for x = 0, data.nx - 1 do
		local columns = { [-1] = column(x - 1), [0] = column(x), [1] = column(x + 1) }
		for y = 0, ny - 1 do
			local grid = columns[0][y]
			if grid then
				for i = 0, C * C - 1 do
					local mask = grid.masks[i + 1]
					if grid.values[i + 1] == 1 and mask ~= 0 then
						local gx, gy = math.floor(i / C), i % C
						for d = 0, 7 do
							if bit.band(mask, bit.lshift(1, d)) ~= 0 then
								local tx, ty = gx + P.dx[d], gy + P.dy[d]
								local target = columns[math.floor(tx / C)][y + math.floor(ty / C)]
								local j = tx % C * C + ty % C + 1
								if target and target.values[j] == 1 then
									steps = steps + 1
									local rise = target.heights[j] - grid.heights[i + 1]
									if rise > limits[d] then
										bad = bad + 1
										worst = math.max(worst, math.deg(math.atan(rise / runs[d])))
										local edge = string.format(
											"%d %d %d %d %d",
											map,
											(data.cx0 + x) * C + gx,
											(data.cy0 + y) * C + gy,
											d,
											rise
										)
										if list then
											print(edge)
										end
										if check and not known[edge] then
											io.stderr:write("New slope violation: ", edge, "\n")
											failed = true
										end
										known[edge] = nil
									end
								end
							end
						end
					end
				end
			end
		end
		decoded[x - 1] = nil
	end
	print(string.format("map %d: %d land base steps, %d over the slope limit, worst %.0f deg", map, steps, bad, worst))
end
for edge in pairs(known) do
	io.stderr:write("Remove resolved slope exception: ", edge, "\n")
	failed = true
end
if failed then
	os.exit(1)
end
