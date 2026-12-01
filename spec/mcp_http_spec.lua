local Mcp = require("core.lib.Mcp")
local Transport = require("core.lib.McpTransport")
local Server = require("core.lib.HttpServer")
local Loop = require("core.lib.EventLoop")
local copas = require("core.lib.async").copas
local socket = require("socket")

describe("MCP HTTP transport", function()
	local server, loop, mcp
	before_each(function()
		server = Server.new({ host = "127.0.0.1", port = 0, tokens = { secret = "alice" } })
		loop = Loop.new({ max_wait = 0.005 })
		mcp = Mcp.new({ loop = loop, log = function() end })
		Transport.http(mcp, server)
		assert(server:start())
		assert(mcp:add({ name = "async", description = "Async", handler = function(_, call)
			loop:after(10, function() call.done({ caller = call.caller }) end)
		end }, {}, { id = "fixture", capabilities = { "mcp" } }))
	end)
	after_each(function() server:stop(); loop:close() end)
	local function request(method, body, extra, token)
		local response, problem
		copas.addthread(function()
			local conn = copas.wrap(assert(socket.tcp()))
			conn:settimeout(3)
			local ok, err = pcall(function()
				assert(conn:connect("127.0.0.1", server.port))
				assert(conn:send(method .. " /mcp HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\n"
					.. "Authorization: Bearer " .. (token or "secret") .. "\r\nContent-Length: " .. #body .. "\r\n" .. (extra or "") .. "\r\n" .. body))
				local status = assert(conn:receive("*l"))
				local headers = {}
				while true do
					local line = assert(conn:receive("*l"))
					if line == "" then break end
					local k, v = line:match("^([^:]+):%s*(.*)$"); headers[k:lower()] = v
				end
				local size = tonumber(headers["content-length"])
				response = { status = tonumber(status:match(" (%d+)")), headers = headers,
					body = size > 0 and assert(conn:receive(size)) or "" }
			end)
			conn:close()
			if not ok then problem = err end
		end)
		local deadline = socket.gettime() + 4
		while not response and not problem and socket.gettime() < deadline do loop:turn() end
		assert.is_nil(problem); assert.is_table(response)
		return response
	end
	it("authenticates, rejects cross-origin requests, and returns 405 for GET/DELETE", function()
		local body = '{"jsonrpc":"2.0","id":1,"method":"ping"}'
		assert.are.equal(401, request("POST", body, nil, "wrong").status)
		assert.are.equal(403, request("POST", body, "Origin: https://evil.example\r\n").status)
		assert.are.equal(200, request("POST", body, "Origin: http://127.0.0.1:" .. server.port .. "\r\n").status)
		for _, method in ipairs({ "GET", "DELETE" }) do assert.are.equal(405, request(method, "").status) end
	end)
	it("responds with JSON, accepts notifications without a body, and retains MCP parse errors", function()
		local res = request("POST", '{"jsonrpc":"2.0","id":1,"method":"tools/list"}')
		assert.are.equal(200, res.status)
		assert.are.equal("application/json", res.headers["content-type"])
		assert.are.equal("fixture_async", Mcp.decode(res.body).result.tools[1].name)
		res = request("POST", '{"jsonrpc":"2.0","method":"notifications/initialized"}')
		assert.are.equal(202, res.status); assert.are.equal("", res.body)
		res = request("POST", "{")
		assert.are.equal(200, res.status)
		assert.are.equal(-32700, Mcp.decode(res.body).error.code)
	end)
	it("defers async calls while the event loop keeps running", function()
		local res = request("POST", '{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"fixture_async"}}')
		assert.are.equal("alice", Mcp.decode(res.body).result.structuredContent.caller)
	end)
end)
