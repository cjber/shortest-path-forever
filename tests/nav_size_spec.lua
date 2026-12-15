-- The walking maps ship inside the addon zip and load into every player's client, so a rebake must never grow them
-- past this cap unnoticed. A rebake that needs more room shrinks the maps instead.
local CAP = 30400000

local function size(path)
	local file = assert(io.open(path, "rb"))
	local bytes = file:seek("end")
	file:close()
	return bytes
end

local xml = assert(io.open("Nav/Nav.xml")):read("*a")
local total, files = size("Nav/Nav.xml"), 0
for name in xml:gmatch('<Script file="([^"]+)"/>') do
	total = total + size("Nav/" .. name)
	files = files + 1
end
assert(files > 0, "Nav/Nav.xml lists no walking maps")
assert(total <= CAP, string.format("Nav/ holds %d bytes, over the %d byte cap", total, CAP))
print(string.format("nav size: %d of %d bytes in %d maps", total, CAP, files))
