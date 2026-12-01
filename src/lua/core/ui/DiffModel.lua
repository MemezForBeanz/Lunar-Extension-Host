--- Presentation rows for a comparison. Source positions never include filler
-- or summary rows; consumers use the row maps to reach language services.
-- @module core.ui.DiffModel
local Diff = require("core.lib.Diff")
local Model = {}
Model.__index = Model

--- Construct a comparison from two texts.
function Model.new(left, right, mode)
	local self = setmetatable({ left = Diff.split(left), right = Diff.split(right), expanded = {}, mode = mode or "split" }, Model)
	self.hunks = Diff.lines(self.left, self.right)
	self.changes = {}
	for i, h in ipairs(self.hunks) do if h.kind ~= "equal" then self.changes[#self.changes + 1] = i end end
	self:rebuild()
	return self
end

--- Rebuild visible rows, retaining expansion state when the mode changes.
function Model:rebuild()
	self.rows, self.maps = {}, { left = {}, right = {} }
	local function add(row)
		self.rows[#self.rows + 1] = row
		for _, side in ipairs({ "left", "right" }) do if row[side] then self.maps[side][row[side]] = #self.rows end end
	end
	for id, h in ipairs(self.hunks) do
		local an, bn = h.a_to - h.a_from + 1, h.b_to - h.b_from + 1
		if h.kind == "equal" and an > 6 and not self.expanded[id] then
			for n = 0, 2 do add({ left = h.a_from + n, right = h.b_from + n, kind = "equal", hunk = id }) end
			add({ kind = "collapse", count = an - 6, hunk = id })
			for n = an - 3, an - 1 do add({ left = h.a_from + n, right = h.b_from + n, kind = "equal", hunk = id }) end
		elseif self.mode == "inline" and h.kind ~= "equal" then
			local words = {}
			for n = 0, math.min(an, bn) - 1 do words[n] = Diff.words(self.left[h.a_from + n], self.right[h.b_from + n]) end
			for n = 0, an - 1 do add({ left = h.a_from + n, kind = "delete", hunk = id, words = words[n] }) end
			for n = 0, bn - 1 do add({ right = h.b_from + n, kind = "insert", hunk = id, words = words[n] }) end
		else
			for n = 0, math.max(an, bn) - 1 do
				local row = { left = n < an and h.a_from + n or nil, right = n < bn and h.b_from + n or nil, kind = h.kind, hunk = id }
				if h.kind == "change" and row.left and row.right then row.words = Diff.words(self.left[row.left], self.right[row.right]) end
				add(row)
			end
		end
	end
end

--- Expand a summary row.
function Model:expand(id) self.expanded[id] = true; self:rebuild() end
--- Switch presentation without recomputing the comparison.
function Model:setMode(mode)
	assert(mode == "split" or mode == "inline", "Invalid diff mode")
	self.mode = mode
	self:rebuild()
end
--- Find the next/previous change from a visible row, wrapping at the ends.
function Model:next(row, delta)
	local positions = {}
	local last
	for i, item in ipairs(self.rows) do
		if item.kind ~= "equal" and item.kind ~= "collapse" and item.hunk ~= last then
			positions[#positions + 1], last = i, item.hunk
		end
	end
	if delta > 0 then
		for _, pos in ipairs(positions) do if pos > row then return pos end end
		return positions[1]
	end
	for i = #positions, 1, -1 do if positions[i] < row then return positions[i] end end
	return positions[#positions]
end
return Model
