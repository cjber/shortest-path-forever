-- WFA-38's object-form hooksecurefunc policy, kept apart from execution taint.
--
-- The client writes an object hook with rawset, so the method slot stays secure and the taint gate passes it (the
-- live probe on WorldMapFrame.GetMapID in cjber/forever-core#1119). The client not reporting taint is not a licence
-- to hook Blizzard's widgets, so this ledger records each successful object hook whose immediate calling chunk is an
-- addon and classifies the receiver from its tracked creation provenance:
--
--   client       the receiver was created by client code (creator nil or false), so the hook is a WFA-38 violation,
--                even when a Blizzard template or an addon-owned parent surrounded its creation
--   addon        the receiver was created by an addon, so it is not Blizzard's Lua state and the hook is exempt
--   unsupported  the receiver has no tracked creation; the ledger does not guess
--
-- Names, templates, parents, method origins and unknown tables are never evidence of client ownership. The runner
-- asserts this for the repository's addon after every scenario and has no option to turn it off; a scenario that
-- checks another addon itself calls sim:expectNoDisallowedHooks(addon).
local M = {}

local function classify(widget, taint, target)
	if type(target) ~= "table" then
		return "unsupported", nil, "the receiver is not a table"
	end
	local creator
	if widget then
		creator = widget.creator or false
	elseif taint then
		creator = taint.tableCreator(target)
	end
	if creator == nil then
		return "unsupported", nil, "the receiver has no tracked creation provenance"
	end
	if creator == false then
		return "client", nil, "the receiver was created by client code"
	end
	return "addon", creator, "the receiver was created by addon " .. tostring(creator)
end

local function statusFor(kind)
	if kind == "client" then
		return "violation"
	elseif kind == "addon" then
		return "exempt"
	end
	return "unsupported"
end

local Ledger = {}
Ledger.__index = Ledger

function M.new(state, taint)
	return setmetatable({ entries = {}, state = state, taint = taint }, Ledger)
end

-- Records a successful object hook. A global string hook is allowed by WFA-38 and arrives with form = "global".
function Ledger:record(call)
	if call.form ~= "object" then
		return nil
	end
	local caller = call.caller
	if not caller or not caller.addon then
		return nil
	end
	local s = self.state[call.target]
	local kind, creator, reason = classify(s, self.taint, call.target)
	local entry = {
		addon = caller.addon,
		file = caller.source,
		line = caller.line,
		method = call.method,
		receiver = call.target,
		receiverCreator = creator,
		receiverId = s and s.id,
		receiverKind = kind,
		receiverName = s and s.name,
		receiverPath = self.taint and self.taint.tablePath(call.target) or nil,
		reason = reason,
		status = statusFor(kind),
	}
	self.entries[#self.entries + 1] = entry
	return entry
end

-- One addon's entries, or every entry when `addon` is nil.
function Ledger:list(addon)
	if not addon then
		return self.entries
	end
	local out = {}
	for _, entry in ipairs(self.entries) do
		if entry.addon == addon then
			out[#out + 1] = entry
		end
	end
	return out
end

local function describe(entry)
	local receiver = entry.receiverPath or entry.receiverName or "<table>"
	return string.format(
		"%s.%s hooked by %s at %s:%s (%s; %s)",
		receiver,
		tostring(entry.method),
		entry.addon,
		tostring(entry.file or "?"),
		tostring(entry.line or "?"),
		entry.status,
		entry.reason
	)
end
Ledger.describe = describe

-- Fails on a client-owned receiver (the WFA-38 violation) and on a receiver whose provenance cannot be proved. An
-- unsupported table is named as unsupported, never reported as either safe or a violation.
function Ledger:expectNoDisallowed(addon)
	local violations, unsupported = {}, {}
	for _, entry in ipairs(self:list(addon)) do
		if entry.status == "violation" then
			violations[#violations + 1] = describe(entry)
		elseif entry.status == "unsupported" then
			unsupported[#unsupported + 1] = describe(entry)
		end
	end
	if #violations == 0 and #unsupported == 0 then
		return
	end
	local lines = {}
	if #violations > 0 then
		lines[#lines + 1] = "object-form hooksecurefunc on client-owned receivers:"
		for _, line in ipairs(violations) do
			lines[#lines + 1] = "  " .. line
		end
	end
	if #unsupported > 0 then
		lines[#lines + 1] = "object-form hooksecurefunc receivers whose provenance is unsupported:"
		for _, line in ipairs(unsupported) do
			lines[#lines + 1] = "  " .. line
		end
	end
	error("hook policy (WFA-38):\n" .. table.concat(lines, "\n"), 3)
end

function M.install(sim)
	local ledger = M.new(sim.widgets.state, sim.taint)
	sim.hookPolicy = ledger
	sim.taint.onHook = function(call)
		ledger:record(call)
	end
	function sim.objectHooks(_, addon)
		return ledger:list(addon)
	end
	function sim.expectNoDisallowedHooks(_, addon)
		return ledger:expectNoDisallowed(addon)
	end
	return ledger
end

return M
