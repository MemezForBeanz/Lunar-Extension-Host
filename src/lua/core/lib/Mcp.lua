--- Read-first MCP registry and JSON-RPC protocol, independent of transports.
-- @module core.lib.Mcp
local json = require("cjson").new()
json.decode_invalid_numbers(false)
local Manifest = require("core.lib.ExtensionManifest")
local M = {}
M.__index = M
local array = {}
local function arr(t) return setmetatable(t or {}, array) end
local function object(t)
	if type(t) ~= "table" or getmetatable(t) == array then return false end
	for k in pairs(t) do if type(k) ~= "string" then return false end end
	return true
end

-- cjson validates syntax and scalars; retain container shapes (including []),
-- which the vendored cjson otherwise collapses into ordinary Lua tables.
function M.decode(text)
	json.decode(text)
	local pos = 1
	local function ws() local _, e = text:find("^%s*", pos); pos = (e or pos - 1) + 1 end
	local value
	local function quoted()
		local start = pos
		pos = pos + 1
		while text:sub(pos, pos) ~= '"' do
			if text:sub(pos, pos) == "\\" then pos = pos + 1 end
			pos = pos + 1
		end
		pos = pos + 1
		return json.decode(text:sub(start, pos - 1))
	end
	value = function()
		ws()
		local c = text:sub(pos, pos)
		if c == '"' then return quoted() end
		if c == "{" or c == "[" then
			local isarray, t = c == "[", {}
			if isarray then arr(t) end
			pos = pos + 1; ws()
			local closing = isarray and "]" or "}"
			while text:sub(pos, pos) ~= closing do
				local k = #t + 1
				if not isarray then k = quoted(); ws(); pos = pos + 1 end
				t[k] = value(); ws()
				if text:sub(pos, pos) ~= "," then break end
				pos = pos + 1; ws()
			end
			pos = pos + 1
			return t
		end
		local start = pos
		while pos <= #text and not text:sub(pos, pos):match("[%s,%]%}]") do pos = pos + 1 end
		return json.decode(text:sub(start, pos - 1))
	end
	return value()
end

function M.encode(value)
	local active = {}
	local function encode(v)
		if type(v) ~= "table" then return json.encode(v) end
		assert(not active[v], "circular result")
		active[v] = true
		local items, isarray = {}, getmetatable(v) == array or (#v > 0)
		if isarray then
			for _, item in ipairs(v) do items[#items + 1] = encode(item) end
		else
			for k, item in pairs(v) do items[#items + 1] = json.encode(tostring(k)) .. ":" .. encode(item) end
		end
		active[v] = nil
		return (isarray and "[" or "{") .. table.concat(items, ",") .. (isarray and "]" or "}")
	end
	return encode(value)
end

function M.new(opts)
	opts = opts or {}
	return setmetatable({ tools = {}, write = opts.write, loop = opts.loop,
		transport = opts.transport, version = opts.version or "dev",
		now = opts.now or require("socket").gettime, timeout = opts.timeout or 120,
		log = opts.log or function(message) require("core.lib.log").get("mcp"):info(message) end }, M)
end

--- May `caller` see and call write tools? `write` is `true` (everyone: specs and
-- embedders) or a set of caller names (`--mcp-write NAME,...`: token names, or "stdio").
function M:can_write(caller)
	if self.write == true then return true end
	return type(self.write) == "table" and caller ~= nil and self.write[caller] == true
end

function M:add(spec, owner, manifest)
	if not manifest or not Manifest.hasCapability(manifest, "mcp") then return nil, "addTool requires mcp capability" end
	if type(spec) ~= "table" or type(spec.name) ~= "string" or #spec.name == 0 or #spec.name > 48
		or not spec.name:match("^[A-Za-z0-9_-]+$") then return nil, "invalid tool name" end
	local name = manifest.id .. "_" .. spec.name
	if #name > 64 then return nil, "tool name exceeds 64 characters" end
	if self.tools[name] then return nil, "duplicate tool name" end
	if type(spec.description) ~= "string" or type(spec.handler) ~= "function" then return nil, "description and handler required" end
	local access = spec.access or "read"
	if access ~= "read" and access ~= "write" then return nil, "invalid access" end
	local schema = spec.input_schema or { type = "object", properties = {} }
	if not object(schema) or schema.type ~= "object" or (schema.properties and not object(schema.properties)) then
		return nil, "input_schema must describe an object"
	end
	if schema.required ~= nil then
		if type(schema.required) ~= "table" then return nil, "required must be an array" end
		for key, value in pairs(schema.required) do
			if type(key) ~= "number" or type(value) ~= "string" then return nil, "required must be an array of strings" end
		end
	end
	local ok, snapshot = pcall(function() return M.decode(M.encode(schema)) end)
	if not ok then return nil, "invalid input_schema" end
	local handle = { name = name, description = spec.description, schema = snapshot,
		access = access, handler = spec.handler, owner = owner }
	self.tools[name] = handle
	return handle
end

function M:remove(handle, owner)
	if type(handle) ~= "table" or handle.owner ~= owner or self.tools[handle.name] ~= handle then return false end
	self.tools[handle.name] = nil
	return true
end

function M:removeOwned(owner)
	for _, tool in pairs(self.tools) do if tool.owner == owner then self:remove(tool, owner) end end
end

local function matches(v, kind)
	if kind == "object" then return object(v) end
	if kind == "array" then return type(v) == "table" and (getmetatable(v) == array or #v > 0) end
	if kind == "null" then return v == json.null end
	if kind == "integer" then return type(v) == "number" and v % 1 == 0 end
	return type(v) == kind
end

function M:dispatch(text, caller, reply)
	local function err(id, code, message) reply({ jsonrpc = "2.0", id = id or json.null, error = { code = code, message = message } }) end
	local ok, req = pcall(M.decode, text)
	if not ok then err(nil, -32700, "parse error") return end
	if not object(req) or req.jsonrpc ~= "2.0" or type(req.method) ~= "string"
		or (req.id ~= nil and req.id ~= json.null and type(req.id) ~= "string" and type(req.id) ~= "number")
		or (req.params ~= nil and not object(req.params)) then err(nil, -32600, "invalid request") return end
	local notification = req.id == nil
	local function result(v) if not notification then reply({ jsonrpc = "2.0", id = req.id, result = v }) end end
	local function invalid(message) if not notification then err(req.id, -32602, message) end end
	local p = req.params or {}
	if req.method == "notifications/initialized" then result({}); return end
	if req.method == "initialize" then
		local versions = { ["2025-06-18"] = true, ["2025-03-26"] = true, ["2024-11-05"] = true }
		result({ protocolVersion = versions[p.protocolVersion] and p.protocolVersion or "2025-06-18",
			serverInfo = { name = "lunar", version = self.version }, capabilities = { tools = { listChanged = false } } })
	elseif req.method == "ping" then result({})
	elseif req.method == "tools/list" then
		local tools = arr()
		for _, tool in pairs(self.tools) do
			if tool.access == "read" or self:can_write(caller) then tools[#tools + 1] = { name = tool.name, description = tool.description, inputSchema = tool.schema } end
		end
		table.sort(tools, function(a, b) return a.name < b.name end)
		result({ tools = tools })
	elseif req.method == "tools/call" then
		local started, finished, timer = self.now(), false, nil
		local function audit(success)
			self.log(M.encode({ tool = type(p.name) == "string" and p.name or "-", caller = caller,
				duration = self.now() - started, outcome = success and "ok" or "error" }))
		end
		local tool = type(p.name) == "string" and self.tools[p.name]
		local function bad(message) audit(false); invalid(message) end
		if not tool or (tool.access == "write" and not self:can_write(caller)) then bad("unknown tool") return end
		local args = p.arguments == nil and {} or p.arguments
		if not object(args) then bad("arguments must be an object") return end
		for _, key in ipairs(tool.schema.required or {}) do
			if args[key] == nil then bad("missing required property: " .. tostring(key)) return end
		end
		for key, def in pairs(tool.schema.properties or {}) do
			if args[key] ~= nil and type(def) == "table" and def.type then
				local valid = false
				for _, kind in ipairs(type(def.type) == "table" and def.type or { def.type }) do if matches(args[key], kind) then valid = true end end
				if not valid then bad("wrong type for property: " .. key) return end
			end
		end
		local function finish(value, failed)
			if finished then return end
			finished = true
			if timer then timer:close() end
			local textvalue = value
			if not failed and type(value) == "table" then
				local encoded, data = pcall(M.encode, value)
				if encoded then textvalue = data else failed, textvalue = true, "invalid tool result" end
			elseif not failed and type(value) ~= "string" then failed, textvalue = true, "invalid tool result" end
			local response = { content = arr({ { type = "text", text = tostring(textvalue) } }), isError = failed == true }
			if not failed and type(value) == "table" then response.structuredContent = value end
			audit(not failed); result(response)
		end
		if self.loop then timer = self.loop:after(self.timeout * 1000, function() finish("timed out", true) end) end
		local call = { caller = caller, done = function(v) finish(v, false) end,
			fail = function(message) finish(type(message) == "string" and message or "tool failed", true) end }
		local success, value = pcall(tool.handler, args, call)
		if not success then
			-- Neither the client nor the log gets the message (it may carry a secret);
			-- the log gets where it was raised.
			local where = tostring(value):match("^(.-:%d+):") or "unknown location"
			pcall(function() require("core.lib.log").get("mcp"):warn(tool.name .. " raised an error at " .. where) end)
			finish("tool handler failed", true)
		elseif value ~= nil then finish(value, false) end
	else
		if not notification then err(req.id, -32601, "method not found") end
	end
end

return M
