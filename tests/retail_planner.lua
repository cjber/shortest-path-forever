-- Load just the planner stack in Retail TOC order for specs without a UI.
return function(env, ns)
	for _, path in ipairs(dofile("tests/toc_fields.lua").load("ShortestPathForever.toc", "retail").files) do
		if
			path:match("^Data/Retail/")
			or path:match("^Retail/")
			or path:match("^Routing/")
			or path == "Transport/Model.lua"
			or path == "Core/PlanContext.lua"
		then
			setfenv(assert(loadfile(path)), env)("ShortestPathForever", ns)
			if path == "Core/PlanContext.lua" then
				return
			end
		end
	end
	error("missing planning context")
end
