--- Locations supported by organization pack publishers.
local M = {}

--- Parse a pack source: a UNC folder (`\\server\share\path`) or an HTTPS URL.
-- @tparam string value the source as written in profile.json or typed by the user.
-- @treturn[1] table `{ location, separator, server }` (`server` only for UNC), normalized
--   without a trailing separator.
-- @treturn[2] nil when the value is not a supported, well-formed source.
function M.parse(value)
	if type(value) ~= "string" or #value > 2048 or value:find("[%c]") then return nil end
	local server, folder = value:match("^\\\\([%w][%w.-]*)\\(.+)$")
	if server then
		folder = folder:gsub("\\$", "")
		if folder == "" or folder:sub(1, 1) == "\\" or folder:find('[/:*?"<>|]') or folder:find("\\\\", 1, true) then return nil end
		for part in folder:gmatch("[^\\]+") do
			if part:match("[%. ]$") then return nil end
		end
		return { location = "\\\\" .. server .. "\\" .. folder, server = server, separator = "\\" }
	end
	if value:sub(1, 8):lower() ~= "https://" or value:find("[%s\\?#]") then return nil end
	local authority = value:match("^........([^/]+)")
	if not authority or not (authority:match("^[%w][%w.-]*:?%d*$")
		or authority:match("^%[[%x:%.]+%]:?%d*$")) or authority:sub(-1) == ":" then return nil end
	local port = authority:match(":(%d+)$")
	if port and (tonumber(port) < 1 or tonumber(port) > 65535) then return nil end
	return { location = "https://" .. value:sub(9):gsub("/+$", ""), separator = "/" }
end

return M
