-- Routing/Mesh.lua on the Stranglethorn/Duskwood crop against tools/nav_reference.py's Detour-faithful walks.
-- Needs MESH_CROP, a directory written by tools/mesh_proto/encode.py (the .b64 tiles) and tools/mesh_proto/reference.py
-- (pairs.tsv); without it the spec has nothing to read and says so.
local dir = os.getenv("MESH_CROP")
if not dir then
	print("mesh crop: MESH_CROP is not set, skipped")
	return
end
local ns = {}
assert(loadfile("Routing/Mesh.lua"))("SPF", ns)
local Mesh = ns.Mesh
local encoding = assert(loadfile("tools/nav_encoding.lua"))()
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

local walked, sum, lo, hi = 0, 0, math.huge, 0
for line in io.lines(dir .. "/pairs.tsv") do
	local v = {}
	for w in line:gmatch("%S+") do
		v[#v + 1] = w
	end
	local a = { tonumber(v[1]), tonumber(v[2]), tonumber(v[3]) }
	local b = { tonumber(v[4]), tonumber(v[5]), tonumber(v[6]) }
	local ref = tonumber(v[7])
	local walk = Mesh.Walk(a, b)
	if ref then
		assert(walk, "the reference walks " .. line .. " and the mesh does not")
		local ratio = walk.length / ref
		-- Both search portal middles then pull the string, over different corridors: the mesh's triangles give it a
		-- finer corridor, so it may come out shorter or a few percent longer.
		assert(ratio > 0.96 and ratio < 1.05, string.format("%s: mesh %.1f against reference %.1f", line, walk.length, ref))
		walked, sum, lo, hi = walked + 1, sum + ratio, math.min(lo, ratio), math.max(hi, ratio)
	else
		assert(walk == nil, "the reference has no walk for " .. line .. " and the mesh does")
	end
end
assert(walked > 10, "enough reference walks")
print(string.format("mesh crop: %d walks within %.3f to %.3f of the reference (mean %.4f): ok", walked, lo, hi, sum / walked))
