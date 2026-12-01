-- Exercise the optional export probes with an SDL-shaped symbol table.
local file = assert(io.open("src/lua/core/imgui/backend/Native.lua", "r"))
local source = file:read("*a"); file:close()
local block = assert(source:match("(if pcall%(ffi.cdef, %[%[\nImDrawList %*lunar_ui_scene_begin.-)\n%-%- A sprite's vertices"))
local function probe(symbols)
    local B, calls = {}, {}
    local C = setmetatable(symbols, { __index = function(_, key) error("missing export: " .. key) end })
    local chunk = assert(loadstring(block))
    setfenv(chunk, { pcall = pcall, ffi = { cdef = function() end }, C = C, B = B, dl = "list" })
    chunk()
    return B, calls
end
describe("optional image quad export", function()
    it("supports rotated sprites without scene targets", function()
        local args
        local B = probe({ lunar_ui_image_quad = function(...) args = {...} end })
        assert.is_nil(B.scene_begin)
        B.image_quad(7, 1, 2, 3, 4, 5, 6, 7, 8)
        assert.same({"list", 7, 1, 2, 3, 4, 5, 6, 7, 8, 0xFFFFFFFF}, args)
    end)
    it("leaves the quad optional when its export is absent", function()
        local B = probe({})
        assert.is_nil(B.image_quad)
        assert.is_nil(B.scene_begin)
    end)
end)
