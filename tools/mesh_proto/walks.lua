-- Walks the reference pairs on the encoded crop and compares lengths:
--   luajit tools/mesh_proto/walks.lua DIR [limit]
-- DIR holds index.txt, the .b64 tiles and pairs.tsv; limit is Mesh.limit (resident tiles).
local dir, limit = arg[1], tonumber(arg[2])
local ns = {}
assert(loadfile("Routing/Mesh.lua"))("SPF", ns)
local Mesh = ns.Mesh
local encoding = assert(loadfile("tools/nav_encoding.lua"))()
if limit then
	Mesh.limit = limit
end
Mesh.source = function(row, col)
	local f = io.open(string.format("%s/0_%d_%d.b64", dir, row, col))
	if not f then
		return nil
	end
	local parts = {}
	for line in f:lines() do
		parts[#parts + 1] = assert(encoding.DecompressString(assert(encoding.DecodeBase64(line))))
	end
	f:close()
	return table.concat(parts)
end
local worst, total, n, missing, sum = 0, 0, 0, 0, 0
local worstLine
for line in io.lines(dir .. "/pairs.tsv") do
	local v = {}
	for w in line:gmatch("%S+") do
		v[#v + 1] = w
	end
	local a = { tonumber(v[1]), tonumber(v[2]), tonumber(v[3]) }
	local b = { tonumber(v[4]), tonumber(v[5]), tonumber(v[6]) }
	local t0 = os.clock()
	local walk = Mesh.Walk(a, b)
	local ms = (os.clock() - t0) * 1000
	local ref = tonumber(v[7])
	if walk and ref then
		local ratio = walk.length / ref
		print(string.format("ref %8.1f mesh %8.1f ratio %.4f tris %5d %6.0f ms resident %d", ref, walk.length, ratio, walk.triangles, ms, Mesh.Resident()))
		n, sum = n + 1, sum + ratio
		if math.abs(ratio - 1) > math.abs(worst - 1) then
			worst, worstLine = ratio, line
		end
	else
		missing = missing + 1
		print("mismatch", line, walk and walk.length, ms)
	end
end
print(string.format("pairs %d mean ratio %.4f worst %.4f missing %d heap %.0f KB", n, sum / n, worst, missing, collectgarbage("count")))
