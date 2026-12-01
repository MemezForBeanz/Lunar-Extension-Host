--- Line and intraline comparisons without UI or platform dependencies.
-- Patience anchors partition the input before recursion. Regions without a
-- unique common line become replacements; this bounds work even for entirely
-- different generated files, where a quadratic edit matrix is impractical.
-- @module core.lib.Diff
local Diff = {}

--- Split text, ignoring CRLF spelling but preserving a final newline as an
-- empty final line. An empty document has no lines.
function Diff.split(text)
	if text == "" then return {} end
	local out = {}
	for line in (text:gsub("\r\n", "\n") .. "\n"):gmatch("(.-)\n") do out[#out + 1] = line end
	return out
end

--- Return ordered hunks with kind equal/delete/insert/change and inclusive
-- one-based a_from/a_to and b_from/b_to. An absent side has to < from.
function Diff.lines(a, b)
	local hunks = {}
	local function emit(kind, af, at, bf, bt)
		if af > at and bf > bt then return end
		local last = hunks[#hunks]
		if last and last.kind == kind and last.a_to + 1 == af and last.b_to + 1 == bf then
			last.a_to, last.b_to = at, bt
		else hunks[#hunks + 1] = { kind = kind, a_from = af, a_to = at, b_from = bf, b_to = bt } end
	end
	local function compare(af, at, bf, bt, depth)
		local start_a, start_b = af, bf
		while af <= at and bf <= bt and a[af] == b[bf] do af, bf = af + 1, bf + 1 end
		emit("equal", start_a, af - 1, start_b, bf - 1)
		local end_a, end_b = at, bt
		while af <= at and bf <= bt and a[at] == b[bt] do at, bt = at - 1, bt - 1 end
		if af > at or bf > bt then
			emit(af > at and "insert" or "delete", af, at, bf, bt)
		else
			local ac, bc, positions = {}, {}, {}
			for i = af, at do ac[a[i]] = (ac[a[i]] or 0) + 1 end
			for i = bf, bt do bc[b[i]], positions[b[i]] = (bc[b[i]] or 0) + 1, i end
			local tails, nodes = {}, {}
			for i = af, at do
				if ac[a[i]] == 1 and bc[a[i]] == 1 then
					local j, lo, hi = positions[a[i]], 1, #tails
					while lo <= hi do
						local mid = math.floor((lo + hi) / 2)
						if tails[mid].b < j then lo = mid + 1 else hi = mid - 1 end
					end
					local node = { a = i, b = j, previous = tails[lo - 1] }
					tails[lo] = node
				end
			end
			local node = tails[#tails]
			while node do nodes[#nodes + 1], node = node, node.previous end
			if #nodes == 0 or depth > 64 then emit("change", af, at, bf, bt)
			else
				for i = #nodes, 1, -1 do
					local anchor = nodes[i]
					compare(af, anchor.a - 1, bf, anchor.b - 1, depth + 1)
					emit("equal", anchor.a, anchor.a, anchor.b, anchor.b)
					af, bf = anchor.a + 1, anchor.b + 1
				end
				compare(af, at, bf, bt, depth + 1)
			end
		end
		emit("equal", at + 1, end_a, bt + 1, end_b)
	end
	compare(1, #a, 1, #b, 0)
	return hunks
end

--- Changed word spans, zero-based byte offsets and lengths, separately per
-- side. Token boundaries preserve whitespace and punctuation for exact painting.
function Diff.words(a, b)
	local function tokens(text)
		local words, starts = {}, {}
		local pos = 1
		while pos <= #text do
			local token = text:match("^[%w_\128-\255]+", pos) or text:match("^%s+", pos) or text:sub(pos, pos)
			words[#words + 1], starts[#starts + 1] = token, pos - 1
			pos = pos + #token
		end
		starts[#words + 1] = #text
		return words, starts
	end
	local aw, ap = tokens(a)
	local bw, bp = tokens(b)
	local out = { left = {}, right = {} }
	for _, h in ipairs(Diff.lines(aw, bw)) do
		if h.kind ~= "equal" then
			if h.a_to >= h.a_from then out.left[#out.left + 1] = { start = ap[h.a_from], length = ap[h.a_to + 1] - ap[h.a_from] } end
			if h.b_to >= h.b_from then out.right[#out.right + 1] = { start = bp[h.b_from], length = bp[h.b_to + 1] - bp[h.b_from] } end
		end
	end
	return out
end

return Diff
