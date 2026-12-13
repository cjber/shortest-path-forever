-- Only sealed rows have a replacement. Reachable, other and previously unseen records keep their matched level.
local path = ... or "tools/trail_provenance.tsv"
local corrections = { [0] = {}, [1] = {} }
for line in io.lines(path) do
	if line:sub(1, 1) ~= "#" then
		local map, cluster, key, status, evidence = line:match("^(%d+)\t(%d+)\t(%S+)\t(%a+)\t?(.*)$")
		assert(status == "reachable" or status == "other" or status == "sealed", "invalid trail provenance row")
		if status == "sealed" then
			local entries = corrections[tonumber(map)]
			local k = tonumber(cluster)
			entries[k] = entries[k] or {}
			local h, x, y = evidence:match("^(%S+)%s+(%S+)%s+(%S+)%s")
			entries[k][key] = { h = assert(tonumber(h)), x = assert(tonumber(x)), y = assert(tonumber(y)) }
		end
	end
end
return corrections
