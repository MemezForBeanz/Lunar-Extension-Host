--- Read administrator tokens and manage digests for extension-issued tokens.
-- @module core.lib.HttpTokens
local bit = require("bit")
local json = require("cjson")
local platform = require("core.platform")

-- The FFI is optional: without it (a platform with no C bindings) Windows still reads
-- the file, and elsewhere loading refuses, since the O_NOFOLLOW open and the owner check
-- need it and the file holds credentials.
local ok_ffi, ffi = pcall(require, "ffi")
if not ok_ffi then ffi = nil end
local windows = package.config:sub(1, 1) == "\\"
local M = {}

--- Check the ownership and permissions of an administrator token file on POSIX.
function M.validateAttributes(attr, uid)
	if not attr or attr.mode ~= "file" then return nil, "tokens file must be a regular file" end
	if attr.uid ~= 0 and attr.uid ~= uid then return nil, "tokens file must be owned by root or the running user" end
	if attr.permissions ~= "rw-------" and attr.permissions ~= "rw-r-----" then
		return nil, "tokens file permissions must be 0600 or 0640"
	end
	return true
end

--- Parse administrator token lines into a plaintext token-to-name map.
function M.parse(text)
	local tokens, names, count = {}, {}, 0
	for line in (text .. "\n"):gmatch("([^\n]*)\n") do
		if line:match("%S") then
			local name, token = line:match("^%s*([%w_.-]+)%s+(%S+)%s*$")
			if not name or #token > 4096 or token:find("%c") then return nil, "invalid tokens file line" end
			if tokens[token] or names[name] then return nil, "duplicate token or token name" end
			tokens[token], names[name], count = name, true, count + 1
		end
	end
	if count == 0 then return nil, "tokens file is empty" end
	return tokens
end

--- Read and validate the administrator token file.
function M.load(path)
	if type(path) ~= "string" or path == "" or path:find("\0", 1, true) then return nil, "tokens file path required" end
	local text
	if not windows and not ffi then
		return nil, "tokens file checks are unavailable on this platform (no FFI)"
	end
	if windows then
		local f, err = io.open(path, "rb")
		if not f then return nil, err end
		text = f:read(65537) or ""
		f:close()
	else
		-- One declaration per pcall: core.platform.posix declares open/read/close
		-- too, and LuaJIT refuses to redefine a C symbol.
		for _, decl in ipairs({ "int open(const char *, int, ...);", "int close(int);",
			"long read(int, void *, unsigned long);", "unsigned int getuid(void);" }) do
			pcall(ffi.cdef, decl)
		end
		-- O_NOFOLLOW and O_NONBLOCK: refuse symlinks and never hang on a FIFO.
		local flags = ffi.os == "Linux" and (131072 + 2048 + 524288) or (256 + 4)
		local fd = ffi.C.open(path, flags)
		if fd < 0 then return nil, "cannot open tokens file " .. path end
		local attr = require("lfs").attributes((ffi.os == "Linux" and "/proc/self/fd/" or "/dev/fd/") .. fd)
		local ok, err = M.validateAttributes(attr, tonumber(ffi.C.getuid()))
		if not ok then ffi.C.close(fd) return nil, path .. ": " .. tostring(err) end
		local buffer, chunks, size = ffi.new("char[4096]"), {}, 0
		while size <= 65536 do
			local n = tonumber(ffi.C.read(fd, buffer, 4096))
			if n < 0 then ffi.C.close(fd) return nil, "cannot read tokens file " .. path end
			if n == 0 then break end
			size = size + n
			chunks[#chunks + 1] = ffi.string(buffer, n)
		end
		ffi.C.close(fd)
		text = table.concat(chunks)
	end
	if #text > 65536 then return nil, "tokens file exceeds 64 KiB" end
	return M.parse(text)
end

--- Compare two credentials without returning early on a mismatched byte.
-- @tparam string a First credential.
-- @tparam string b Second credential.
-- @treturn boolean
function M.equal(a, b)
	local diff = bit.bxor(#a, #b)
	for i = 1, math.max(#a, #b) do
		diff = bit.bor(diff, bit.bxor(a:byte(i) or 0, b:byte(i) or 0))
	end
	return diff == 0
end

local Issued = {}
Issued.__index = Issued
local MAX_ISSUED_BYTES = 1024 * 1024
local ISSUED_FILENAME = "http-tokens-issued.json"

local function hex(bytes)
	return (bytes:gsub(".", function(byte) return string.format("%02x", byte:byte()) end))
end

local function valid_name(name)
	return type(name) == "string" and #name <= 64 and name:match("^[%w_.-]+$") ~= nil
end

local function valid_digest(digest)
	return type(digest) == "string" and #digest == 64 and digest:match("^%x+$") ~= nil
end

local function ordered(entries)
	local result = {}
	for _, entry in pairs(entries) do result[#result + 1] = entry end
	table.sort(result, function(a, b) return a.name < b.name end)
	return result
end

local function read_entries(path)
	local text, err = platform.read_private_file(path, MAX_ISSUED_BYTES)
	if not text then return err == nil and {} or nil, err end
	local ok, data = pcall(json.decode, text)
	if not ok or type(data) ~= "table" or not text:match("^%s*%[") then return nil, "invalid JSON array" end
	local entries, digests = {}, {}
	for i, entry in ipairs(data) do
		local when = type(entry) == "table" and entry.issued_at
		if type(when) ~= "number" or when < 0 or when >= math.huge or when % 1 ~= 0
			or not valid_name(entry.name) or entries[entry.name] or not valid_digest(entry.sha256)
			or type(entry.issuer) ~= "string" or entry.issuer == "" then
			return nil, "invalid issued token record " .. i
		end
		local digest = entry.sha256:lower()
		if digests[digest] then return nil, "duplicate issued token digest" end
		digests[digest] = true
		entries[entry.name] = { name = entry.name, sha256 = digest, issued_at = when, issuer = entry.issuer }
	end
	return entries
end

--- Open the issued-token store. A missing file starts an empty store.
-- An unreadable or invalid file disables issued credentials and is left in place.
-- @tparam string state_dir Headless state directory.
-- @tparam table admin Administrator token-to-name map.
-- @treturn table Store.
-- @treturn string|nil Cause of an unavailable store or warning about a reserved name.
function M.openIssued(state_dir, admin)
	local path = platform.path
	if not path:is_absolute(state_dir) then state_dir = path:join(require("lfs").currentdir(), state_dir) end
	local filename = path:join(state_dir, ISSUED_FILENAME)
	local entries, err = read_entries(filename)
	local reserved = {}
	for _, name in pairs(admin) do reserved[name] = true end
	local self = setmetatable({ dir = state_dir, path = filename, entries = entries, reserved = reserved }, Issued)
	if not entries then return self, "issued HTTP token store disabled: " .. err end
	local collision
	for name in pairs(reserved) do
		if entries[name] then
			entries[name] = nil
			collision = "ignored issued HTTP tokens whose names are reserved by the administrator token file"
		end
	end
	return self, collision
end

local function save(self, name, entry)
	local next_entries = {}
	for key, current in pairs(self.entries) do next_entries[key] = current end
	next_entries[name] = entry
	local records = ordered(next_entries)
	local data = #records == 0 and "[]" or json.encode(records)
	if #data > MAX_ISSUED_BYTES then return nil, "issued HTTP token store size limit exceeded" end
	local random = platform.random_bytes(16)
	if not random then return nil, "system random source unavailable" end
	local ok, err = platform.mkdirs(self.dir)
	if not ok then return nil, err end
	ok, err = platform.write_private_file(self.path, data, ".tmp-" .. hex(random))
	if not ok then return nil, err end
	self.entries = next_entries
	return true
end

--- Issue or replace a named token. Returns the plaintext once, after saving its digest.
-- @tparam string name Token name.
-- @tparam string issuer Extension id.
-- @treturn string|nil Token.
-- @treturn string|nil Error.
function Issued:issue(name, issuer)
	if not self.entries then return nil, "issued HTTP token store unavailable" end
	if not valid_name(name) then return nil, "token name must have 1 to 64 letters, digits, underscores, dots or hyphens" end
	if self.reserved[name] then return nil, "token name is reserved by the administrator token file" end
	if type(issuer) ~= "string" or issuer == "" then return nil, "issuing extension id required" end
	local bytes = platform.random_bytes(32)
	if not bytes then return nil, "system random source unavailable" end
	local token = hex(bytes)
	local digest = platform.sha256(token)
	if not digest then return nil, "SHA-256 unavailable" end
	local ok, err = save(self, name, { name = name, sha256 = hex(digest), issued_at = os.time(), issuer = issuer })
	if ok then return token end
	return nil, err
end

--- Revoke an issued token immediately after saving. Returns whether it was removed.
-- @tparam string name Token name.
-- @treturn boolean
function Issued:revoke(name)
	if not self.entries or not valid_name(name) or not self.entries[name] then return false end
	return save(self, name, nil) == true
end

--- List issued token metadata in name order.
-- @treturn table Records with name, issued_at and issuer only.
function Issued:list()
	local result = {}
	for i, entry in ipairs(ordered(self.entries or {})) do
		result[i] = { name = entry.name, issued_at = entry.issued_at, issuer = entry.issuer }
	end
	return result
end

--- Resolve a supplied bearer credential against every issued digest.
-- @tparam string supplied Supplied bearer credential.
-- @treturn string|nil Token name on a match.
function Issued:authenticate(supplied)
	if not self.entries or not next(self.entries) or not valid_digest(supplied) then return nil end
	local digest = platform.sha256(supplied)
	if not digest then return nil end
	local hash, name = hex(digest)
	for _, entry in pairs(self.entries) do
		if M.equal(entry.sha256, hash) then name = entry.name end
	end
	return name
end

return M
