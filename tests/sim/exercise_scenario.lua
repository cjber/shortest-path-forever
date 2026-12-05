-- luacheck: read globals scenario
scenario(
	"every surface, in and out of combat and across a reload",
	{ addons = dofile("tests/sim/mesh_blocks.lua") },
	function(sim)
		sim:exercise()
	end
)
