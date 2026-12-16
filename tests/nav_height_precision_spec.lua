-- A format 4 map can store one-yard base heights through its zstep header. This checks odd values survive the runtime
-- decoder unchanged, the compatible representation measured for the #1669 base precision defect.
local alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local function enc(value, width)
	local out = ""
	for _ = 1, width do
		local digit = value % 64 + 1
		out = alphabet:sub(digit, digit) .. out
		value = math.floor(value / 64)
	end
	return out
end
local function heights(values, cells, step)
	local at, items, last = {}, {}, 0
	for i = 0, cells - 1 do
		for j = 0, cells - 1 do
			local v = values[i * cells + j + 1] / step
			local pred = at[i .. "," .. (j - 1)] or at[(i - 1) .. "," .. j] or last
			at[i .. "," .. j], last = v, v
			items[#items + 1] = math.abs(v - pred) <= 23 and { "d", v - pred } or { "a", v }
		end
	end
	local out, n = {}, 1
	while n <= #items do
		if items[n][1] == "a" then
			out[#out + 1] = alphabet:sub(48, 48) .. enc(items[n][2] + 2048, 2)
			n = n + 1
		else
			local j = n + 1
			while j <= #items and items[j][1] == "d" and items[j][2] == items[n][2] do
				j = j + 1
			end
			out[#out + 1] = alphabet:sub(items[n][2] + 23 + 1, items[n][2] + 23 + 1)
			local repeat_ = j - n - 1
			while repeat_ > 0 do
				local take = math.min(repeat_, 16)
				out[#out + 1] = alphabet:sub(48 + take, 48 + take)
				repeat_ = repeat_ - take
			end
			n = j
		end
	end
	return table.concat(out)
end
-- One cluster of four ground cells (palette entry 256 = ground with no outgoing mask), with odd base heights.
local values = { 18, 19, 101, 102 }
_G.ShortestPathForeverPathData = {
	[0] = {
		format = 4,
		floorFormat = 1,
		cells = 2,
		cx0 = 0,
		cy0 = 0,
		nx = 1,
		ny = 1,
		swim = 3,
		zstep = 1,
		graph = {},
		grid = { alphabet:sub(2, 2) .. enc(256, 2) .. "AAAA" },
		height = { heights(values, 2, 1) },
		floor = {},
	},
}
local ns = {}
assert(loadfile("Routing/PathGrid.lua"))("ShortestPathForever", ns)
local Grid = ns.PathGrid
local st = assert(Grid.State(0))
assert(st.zstep == 1)
assert(Grid.grid(st, 0))
local z = assert(st.z[0])
for i = 1, #values do
	assert(z[i] == values[i], ("cell %d: expected %d, got %s"):format(i, values[i], tostring(z[i])))
end
print("nav_height_precision_spec: ok")
