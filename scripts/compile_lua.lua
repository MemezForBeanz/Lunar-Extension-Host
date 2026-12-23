-- compile_lua.lua -- compile the embedded Lua modules to LuaJIT bytecode (run by embed_lua.py).
--
--   luajit scripts/compile_lua.lua <list> <out>
--
-- <list> has one "module name<TAB>file" per line. <out> receives, per module and in the same
-- order, its byte length on a line of its own followed by that many bytes. Line and variable
-- names are kept, so tracebacks read as they do from source.
local list, out = assert(io.open(arg[1], "rb")), assert(io.open(arg[2], "wb"))
for line in list:lines() do
	local name, path = line:gsub("\r$", ""):match("^([^\t]+)\t(.+)$")
	local f = assert(io.open(path, "rb"))
	-- as Python's text mode reads it: one newline form, whatever the checkout has
	local source = f:read("*a"):gsub("\r\n", "\n")
	f:close()
	local code = string.dump(assert(loadstring(source, "=" .. name)))
	out:write(#code, "\n", code)
end
list:close()
assert(out:close())
