--- Nonblocking stdio and Streamable HTTP (JSON response mode) adapters.
-- @module core.lib.McpTransport
local Mcp = require("core.lib.Mcp")
local M = {}

function M.stdio(mcp, loop, read, write)
	local buffer, eof, pending = "", false, 0
	local timer
	local function line(text)
		pending = pending + 1
		local responded = false
		mcp:dispatch(text, "stdio", function(response)
			responded = true
			pending = pending - 1
			write(Mcp.encode(response) .. "\n")
		end)
		local ok, req = pcall(Mcp.decode, text)
		if not responded and ok and type(req) == "table" and req.id == nil then pending = pending - 1 end
	end
	timer = loop:every(10, function()
		if not eof then
			local chunk, ended = read()
			buffer, eof = buffer .. (chunk or ""), ended == true
			while true do
				local ending = buffer:find("\n", 1, true)
				if not ending then break end
				local text = buffer:sub(1, ending - 1):gsub("\r$", "")
				buffer = buffer:sub(ending + 1)
				if text ~= "" then line(text) end
			end
			if #buffer > 1048576 then buffer = ""; eof = true end
			if eof and buffer ~= "" then line(buffer); buffer = "" end
		end
		if eof and pending == 0 then timer:close(); loop:stop() end
	end)
	return timer
end

function M.http(mcp, server)
	local copas = require("core.lib.async").copas or require("copas")
	return server:route("POST", "/mcp", function(req)
		local expected = (server.tls and "https://" or "http://")
			.. (server.host:find(":", 1, true) and ("[" .. server.host .. "]") or server.host) .. ":" .. server.port
		if req.headers.origin and req.headers.origin ~= expected then
			return { status = 403, body = "origin rejected" }
		end
		local response
		mcp:dispatch(req.body, req.auth, function(value) response = value end)
		local ok, request = pcall(Mcp.decode, req.body)
		if not response and ok and type(request) == "table" and request.id == nil then
			return { status = 202, body = "" }
		end
		while not response do copas.sleep(0.01) end
		return { status = 200, body = Mcp.encode(response), headers = { ["Content-Type"] = "application/json" } }
	end, { raw_json = true })
end

return M
