---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- The planner's open labels (Routing/Planner.lua) as a binary heap of label ids. Equal scores are ordered by the place
-- they reach, then the mode that reached it, then the label's arrival state and time, so the order edges became known
-- never decides which equal route wins.
---@class SPFLabelHeap
---@field labels SPFLabels
---@field items number[]
local LabelHeap = {}
ns.LabelHeap = LabelHeap

local floor = math.floor

-- Whether label a comes first, both ids into `labels`.
local function Before(labels, a, b)
	local ka, kb = labels.key[a], labels.key[b]
	if ka ~= kb then
		return ka < kb
	end
	local na, nb = labels.node[a], labels.node[b]
	if na ~= nb then
		return na < nb
	end
	local ma = labels.edge[a] and labels.edge[a].mode or ""
	local mb = labels.edge[b] and labels.edge[b].mode or ""
	if ma ~= mb then
		return ma < mb
	end
	local sa, sb = labels.state[a], labels.state[b]
	if sa ~= sb then
		return sa < sb
	end
	return labels.time[a] < labels.time[b]
end

---Adds label `id`.
---@param id number
function LabelHeap:push(id)
	local items, at = self.items, #self.items + 1
	while at > 1 do
		local parent = floor(at / 2)
		if not Before(self.labels, id, items[parent]) then
			break
		end
		items[at], at = items[parent], parent
	end
	items[at] = id
end

---Removes and returns the first label.
---@return number? id
function LabelHeap:pop()
	local items = self.items
	local first, last = items[1], table.remove(items)
	if #items > 0 then
		local at = 1
		while at * 2 <= #items do
			local child = at * 2
			if child < #items and Before(self.labels, items[child + 1], items[child]) then
				child = child + 1
			end
			if not Before(self.labels, items[child], last) then
				break
			end
			items[at], at = items[child], child
		end
		items[at] = last
	end
	return first
end

---How many labels are waiting.
---@return number
function LabelHeap:size()
	return #self.items
end

---A heap over `labels` (SPFLabels), empty until labels are pushed.
---@param labels SPFLabels
---@return SPFLabelHeap
function LabelHeap.New(labels)
	---@type SPFLabelHeap
	local heap = setmetatable({ labels = labels, items = {} }, { __index = LabelHeap })
	return heap
end
