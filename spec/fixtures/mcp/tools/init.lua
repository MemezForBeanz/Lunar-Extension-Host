local M = {}
function M:register(ctx)
	assert(ctx:addTool({ name = "read", description = "Read fixture", handler = function(args, call)
		return { message = "hello", caller = call.caller, transport = ctx:mcpTransport() }
	end }, self))
	assert(ctx:addTool({ name = "write", description = "Write fixture", access = "write", handler = function() return "written" end }, self))
end
return M
