--- Bulk byte work: comparing long texts, scanning for non-ASCII bytes and byte arrays that
-- grow in the middle. The C library does it where there is an FFI; the Lua versions below
-- answer the same where there is none.
-- @module core.platform.bytes
local ok_ffi, ffi = pcall(require, "ffi")
local byte, floor, max, min = string.byte, math.floor, math.max, math.min

local M = {}

if not ok_ffi then
	function M.common_ends(a, b)
		local room, head, tail = min(#a, #b), 0, 0
		while head < room and byte(a, head + 1) == byte(b, head + 1) do head = head + 1 end
		room = room - head
		while tail < room and byte(a, #a - tail) == byte(b, #b - tail) do tail = tail + 1 end
		return head, tail
	end
	function M.find_high(s, i) return (s:find("[\128-\255]", i)) end
	function M.array() return {} end
	function M.fill(array, at, count, value) for i = at, at + count - 1 do array[i] = value end end
	function M.splice(array, _, len, at, removed, added)
		local delta = added - removed
		if delta > 0 then for i = len - 1, at + removed, -1 do array[i + delta] = array[i] end
		elseif delta < 0 then
			for i = at + removed, len - 1 do array[i + delta] = array[i] end
			for i = len + delta, len - 1 do array[i] = nil end
		end
		M.fill(array, at, added, 0)
		return array, 0
	end
	return M
end

ffi.cdef [[
int memcmp(const void *, const void *, size_t);
void *memmove(void *, const void *, size_t);
]]
local C, band = ffi.C, require("bit").band
local chars, words = ffi.typeof("const uint8_t *"), ffi.typeof("const int32_t *")
local array_type = ffi.typeof("uint8_t[?]")

--- How many bytes two strings share at the start, and then at the end (never overlapping).
function M.common_ends(a, b)
	local pa, pb, room = ffi.cast(chars, a), ffi.cast(chars, b), min(#a, #b)
	local head, step = 0, 65536
	while step >= 1 do
		while head + step <= room and C.memcmp(pa + head, pb + head, step) == 0 do head = head + step end
		step = step / 16
	end
	room = room - head
	local tail, ea, eb = 0, pa + #a, pb + #b
	step = 65536
	while step >= 1 do
		while tail + step <= room and C.memcmp(ea - tail - step, eb - tail - step, step) == 0 do tail = tail + step end
		step = step / 16
	end
	return head, tail
end

--- The index of the first byte >= 0x80 at or after index i, or nil (four bytes at a time).
function M.find_high(s, i)
	local n, p, from = #s, ffi.cast(words, s), i - 1
	while from % 4 ~= 0 and from < n do
		if byte(s, from + 1) >= 0x80 then return from + 1 end
		from = from + 1
	end
	local w, last = from / 4, floor(n / 4)
	while w < last and band(p[w], 0x80808080) == 0 do w = w + 1 end
	for k = max(from, w * 4) + 1, n do
		if byte(s, k) >= 0x80 then return k end
	end
	return nil
end

--- A zeroed byte array, indexed from 0.
function M.array(room) return array_type(room) end

--- Set `count` bytes from `at`.
function M.fill(array, at, count, value) ffi.fill(array + at, count, value) end

--- Replace `removed` of an array's `len` bytes at `at` with `added` zeros.
-- @treturn cdata the array, a larger one when it had no room
-- @treturn number its room
function M.splice(array, room, len, at, removed, added)
	local tail, need = at + removed, len + added - removed
	if need > room then
		room = max(need, room * 2)
		local grown = array_type(room)
		ffi.copy(grown, array, at)
		ffi.copy(grown + at + added, array + tail, len - tail)
		array = grown
	elseif added ~= removed then
		C.memmove(array + at + added, array + tail, len - tail)
	end
	ffi.fill(array + at, added)
	return array, room
end

return M
