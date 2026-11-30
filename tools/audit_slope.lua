-- Walkability audit of the shipped walking maps: every outgoing base step whose stored heights rise faster than the
-- client's 50 degree slope allows. Heights are stored in zstep yards, so a rise within one quantum of the limit is
-- not counted. Usage: luajit tools/audit_slope.lua [map ...]   (default: every map Nav/Nav.xml lists)
-- SPF_SLOPE_LIST=1 prints every offending step.
local maps = {}
for i = 1, #arg do
	maps[#maps + 1] = tonumber(arg[i])
end
if #maps == 0 then
	for line in io.lines("Nav/Nav.xml") do
		local m = line:match('file="Nav(%d+)%.lua"')
		if m then
			maps[#maps + 1] = tonumber(m)
		end
	end
end
local source = assert(io.open("Routing/PathGrid.lua")):read("*a")
source = source
	.. "\nlocal function neighbour(st, k, node, gx, gy, dx, dy, water)"
	.. "\n\tlocal ks, ns2 = {}, {}"
	.. "\n\tif neighbours(st, k, node, gx, gy, dx, dy, water, ks, ns2) > 0 then return ks[1], ns2[1] end"
	.. "\nend"
	.. "\nns.StepCheck = { State = State, grid = grid, neighbour = neighbour, cellOf = cellOf }\n"
local TAN = math.tan(math.rad(50))
local total = 0
for _, map in ipairs(maps) do
	local ns = {}
	assert(loadfile("tools/load_nav.lua"))(map)
	assert(loadstring(source, "@Routing/PathGrid.lua"))("ShortestPathForever", ns)
	local P = ns.StepCheck
	ns.Path.cacheKB = 1e9
	local st = P.State(map)
	local C = st.C
	local clusters = st.GX / C * st.ny
	local steps, bad, worst, rows = 0, 0, 0, {}
	for k = 0, clusters - 1 do
		local val = P.grid(st, k)
		if val then
			local kx, ky = math.floor(k / st.ny) * C, (k % st.ny) * C
			for node = 0, #val - 1 do
				if val[node + 1] == 1 then
					local lc = P.cellOf(st, k, node)
					local gx, gy = kx + math.floor(lc / C), ky + lc % C
					for dx = -1, 1 do
						for dy = -1, 1 do
							if dx ~= 0 or dy ~= 0 then
								local tk, tn = P.neighbour(st, k, node, gx, gy, dx, dy, false)
								if tk and P.grid(st, tk) then
									steps = steps + 1
									local rise = st.z[tk][tn + 1] - st.z[k][node + 1]
									local run = math.sqrt(dx * dx + dy * dy) * st.cs
									local over = rise - run * TAN - st.zstep
									if over > 0 then
										bad = bad + 1
										worst = math.max(worst, math.deg(math.atan(rise / run)))
										rows[#rows + 1] = string.format("  (%.1f, %.1f) -> (%.1f, %.1f) rise %d over %.1f yd", st.x0 + (gx + 0.5) * st.cs, st.y0 + (gy + 0.5) * st.cs, st.x0 + (gx + dx + 0.5) * st.cs, st.y0 + (gy + dy + 0.5) * st.cs, rise, run)
									end
								end
							end
						end
					end
				end
			end
			if k % 64 == 63 then
				for c in pairs(st.val) do
					st.val[c], st.moves[c], st.z[c], st.at[c], st.links[c], st.linksIn[c] = nil, nil, nil, nil, nil, nil
				end
			end
		end
	end
	print(string.format("map %d: %d steps, %d steeper than 50 degrees beyond quantisation, worst %.0f deg", map, steps, bad, worst))
	if os.getenv("SPF_SLOPE_LIST") then
		for _, r in ipairs(rows) do
			print(r)
		end
	end
	total = total + bad
end
