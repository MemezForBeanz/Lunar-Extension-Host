local Mcp = require("core.lib.Mcp")
local Loop = require("core.lib.EventLoop")
local Host = require("core.classes.HostAPI")
local Transport = require("core.lib.McpTransport")

describe("MCP protocol and registry", function()
	local mcp, loop, clock, logs, owner, manifest
	before_each(function()
		clock, logs, owner = 0, {}, {}
		loop = Loop.new({ now = function() return clock end, sleep = function() end, async = false, jobs = false })
		mcp = Mcp.new({ loop = loop, version = "1.6.2", now = function() return clock end, log = function(v) logs[#logs + 1] = v end })
		manifest = { id = "fixture", capabilities = { "mcp" } }
	end)
	local function request(server, method, params)
		local response
		server:dispatch(Mcp.encode({ jsonrpc = "2.0", id = 1, method = method, params = params }), "alice", function(v) response = v end)
		return response
	end
	local function tool(server, own, man, handler, extra)
		local spec = extra or {}
		spec.name, spec.description, spec.handler = spec.name or "read", "Read fixture", handler or function() return { ok = true } end
		return server:add(spec, own, man)
	end
	it("negotiates supported versions and advertises tools", function()
		for _, version in ipairs({ "2025-06-18", "2025-03-26", "2024-11-05" }) do
			local res = request(mcp, "initialize", { protocolVersion = version }).result
			assert.are.equal(version, res.protocolVersion)
			assert.are.same({ name = "lunar", version = "1.6.2" }, res.serverInfo)
			assert.is_false(res.capabilities.tools.listChanged)
		end
		assert.are.equal("2025-06-18", request(mcp, "initialize", {}).result.protocolVersion)
		assert.are.equal('{"tools":[]}', Mcp.encode(request(mcp, "tools/list").result))
		assert.are.equal("{}", Mcp.encode(request(mcp, "ping").result))
	end)
	it("requires capability, validates names and schemas, refuses duplicates", function()
		assert.is_nil(tool(mcp, owner, { id = "bad" }))
		for _, name in ipairs({ "", "a.b", "a b", string.rep("a", 49) }) do
			assert.is_nil(tool(mcp, owner, manifest, nil, { name = name }))
		end
		assert.is_nil(tool(mcp, owner, { id = string.rep("x", 60), capabilities = { "mcp" } }))
		assert.is_nil(tool(mcp, owner, manifest, nil, { input_schema = { type = "array" } }))
		assert(tool(mcp, owner, manifest))
		assert.is_nil(tool(mcp, owner, manifest))
	end)
	it("lists schemas with object properties and hides writes until enabled", function()
		assert(tool(mcp, owner, manifest))
		assert(tool(mcp, owner, manifest, nil, { name = "write", access = "write" }))
		local tools = request(mcp, "tools/list").result.tools
		assert.are.equal(1, #tools)
		assert.matches('"properties":{}', Mcp.encode(tools), 1, true)
		assert.are.equal(-32602, request(mcp, "tools/call", { name = "fixture_write" }).error.code)
		mcp.write = true
		assert.are.equal(2, #request(mcp, "tools/list").result.tools)
		assert.is_true(request(mcp, "tools/call", { name = "fixture_write" }).result.structuredContent.ok)
		-- named callers only: "alice" (the specs' caller) is not one of them, then is
		mcp.write = { bob = true }
		assert.are.equal(1, #request(mcp, "tools/list").result.tools)
		assert.are.equal(-32602, request(mcp, "tools/call", { name = "fixture_write" }).error.code)
		mcp.write = { bob = true, alice = true }
		assert.are.equal(2, #request(mcp, "tools/list").result.tools)
	end)
	it("returns table and string content, caller identity, and safe audit metadata", function()
		assert(tool(mcp, owner, manifest, function(args, call)
			assert.are.equal("alice", call.caller)
			return { ok = true }
		end))
		local res = request(mcp, "tools/call", { name = "fixture_read", arguments = { secret = "DO_NOT_LOG" } }).result
		assert.are.equal('{"ok":true}', res.content[1].text)
		assert.is_true(res.structuredContent.ok)
		assert.is_false(res.isError)
		assert.is_nil(logs[1]:find("DO_NOT_LOG", 1, true))
		assert.are.equal("alice", Mcp.decode(logs[1]).caller)
	end)
	it("handles async completion, failure, double completion and timeout", function()
		local call
		assert(tool(mcp, owner, manifest, function(_, c) call = c end))
		local responses = {}
		local function invoke()
			mcp:dispatch('{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"fixture_read"}}', "stdio",
				function(v) responses[#responses + 1] = v end)
		end
		invoke(); assert.are.equal(0, #responses)
		call.done("done"); call.fail("late"); call.done("late")
		assert.are.equal(1, #responses)
		assert.are.equal("done", responses[1].result.content[1].text)
		invoke(); call.fail("unavailable")
		assert.is_true(responses[2].result.isError)
		invoke(); clock = 121; loop:turn(); call.done("late")
		assert.are.equal(3, #responses)
		assert.are.equal("timed out", responses[3].result.content[1].text)
	end)
	it("never sends Lua errors or stack traces to callers", function()
		assert(tool(mcp, owner, manifest, function() error("password=secret") end))
		local res = request(mcp, "tools/call", { name = "fixture_read" }).result
		assert.is_true(res.isError)
		assert.are.equal("tool handler failed", res.content[1].text)
	end)
	it("rejects malformed requests, batches, unknown methods and invalid top-level arguments", function()
		local function code(text)
			local response
			mcp:dispatch(text, "stdio", function(v) response = v end)
			return response.error.code
		end
		assert.are.equal(-32700, code("{"))
		assert.are.equal(-32700, code('{"jsonrpc":"2.0","id":NaN,"method":"ping"}'))
		assert.are.equal(-32600, code("[]"))
		assert.are.equal(-32600, code('{"jsonrpc":"1.0","method":"ping","id":1}'))
		assert.are.equal(-32601, request(mcp, "unknown").error.code)
		assert(tool(mcp, owner, manifest, nil, { input_schema = { type = "object", required = { "count" }, properties = {
			count = { type = "integer" }, options = { type = "object" }, values = { type = "array" } } } }))
		for _, args in ipairs({ '[]', 'null', '"x"', '{}', '{"count":"1"}', '{"count":1.5}', '{"count":1,"options":[]}', '{"count":1,"values":{}}' }) do
			assert.are.equal(-32602, code('{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"fixture_read","arguments":' .. args .. '}}'))
		end
		assert.is_false(request(mcp, "tools/call", { name = "fixture_read", arguments = { count = 1 } }).result.isError)
	end)
	it("removes owned tools through host unload and refuses foreign handles", function()
		local host = Host:new({ loop = loop, mcp = mcp })
		assert(host:registerExtension(owner, manifest))
		local handle = assert(host:addTool({ name = "read", description = "Read", handler = function() return "ok" end }, owner))
		assert.is_false(host:removeTool(handle, {}))
		host:removeOwned(owner)
		assert.are.equal(0, #request(mcp, "tools/list").result.tools)
	end)
	it("loads the fixture's owned tools and removes them on unload", function()
		local host = Host:new({ loop = loop, mcp = mcp, mode = "headless" })
		local manager = require("core.classes.ExtensionManager"):new({ { dir = "spec/fixtures/mcp", source = "test" } })
		assert.are.equal(1, manager:loadAll(host))
		assert.are.equal(1, #request(mcp, "tools/list").result.tools)
		mcp.write = true
		assert.are.equal(2, #request(mcp, "tools/list").result.tools)
		manager:shutdownAll()
		assert.are.equal(0, #request(mcp, "tools/list").result.tools)
	end)
	it("parses the transport flags and refuses ambiguous or unmounted transports", function()
		local headless = require("core.headless")
		local opts = assert(headless.parse_args({ "--mcp-stdio", "--mcp-write", "stdio" }))
		assert.is_true(opts.mcp_stdio); assert.are.same({ stdio = true }, opts.mcp_write)
		assert.are.same({ hayden = true, ci = true }, assert(headless.parse_args({ "--mcp", "--listen", "127.0.0.1:8470",
			"--mcp-write", "hayden,ci" })).mcp_write)
		assert.is_nil(headless.parse_args({ "--mcp-stdio", "--mcp-write" }))
		assert.is_true(assert(headless.parse_args({ "--mcp", "--listen", "127.0.0.1:8470" })).mcp)
		assert.is_nil(headless.parse_args({ "--mcp" }))
		assert.is_nil(headless.parse_args({ "--mcp-stdio", "--listen", "127.0.0.1:8470" }))
	end)
	it("drives fragmented stdio, notifications, async work and EOF without blocking", function()
		assert(tool(mcp, owner, manifest, function(_, call) loop:after(5, function() call.done("async") end) end))
		local chunks = { '{"jsonrpc":"2.0","method":"notifications/initialized"}\n{"jsonrpc":',
			'"2.0","id":3,"method":"tools/call","params":{"name":"fixture_read"}}\n' }
		local output, index = {}, 0
		Transport.stdio(mcp, loop, function() index = index + 1; return chunks[index], index > #chunks end,
			function(v) output[#output + 1] = Mcp.decode(v) end)
		for _ = 1, 6 do clock = clock + 0.02; loop:turn() end
		assert.are.equal(1, #output)
		assert.are.equal("async", output[1].result.content[1].text)
		assert.is_true(loop._stopped)
	end)
end)
