--- Discover and stage updates from an organization pack's publisher.
local cjson = require("cjson")
local OrgProfile = require("core.lib.OrgProfile")
local PackSource = require("core.lib.PackSource")
local Updater = require("core.lib.Updater")
local platform = require("core.platform")

local M = { MAX_MANIFEST = 16 * 1024, MAX_ZIP = 512 * 1024 * 1024, MAX_PROFILE = 256 * 1024 }
local json = cjson.new()
json.decode_invalid_numbers(false)

local function timestamp(s)
	if type(s) ~= "string" then return false end
	local y, m, d, h, min, sec, zone = s:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)T(%d%d):(%d%d):(%d%d)(.+)$")
	if not y then return false end
	y, m, d, h, min, sec = tonumber(y), tonumber(m), tonumber(d), tonumber(h), tonumber(min), tonumber(sec)
	local days = ({ 31, y % 4 == 0 and (y % 100 ~= 0 or y % 400 == 0) and 29 or 28,
		31, 30, 31, 30, 31, 31, 30, 31, 30, 31 })[m]
	if not days or d < 1 or d > days or h > 23 or min > 59 or sec > 60 then return false end
	zone = zone:gsub("^%.%d+", "")
	if zone == "Z" then return true end
	local zh, zm = zone:match("^[+-](%d%d):(%d%d)$")
	return zh ~= nil and tonumber(zh) <= 23 and tonumber(zm) <= 59
end

function M.device_name(part)
	local stem = part:match("^[^.]+")
	stem = stem and stem:upper():gsub(" +$", "")
	if not stem then return false end
	return stem == "CON" or stem == "PRN" or stem == "AUX" or stem == "NUL"
		or stem:match("^COM[1-9]$") or stem:match("^LPT[1-9]$")
		or ((stem:sub(1, 3) == "COM" or stem:sub(1, 3) == "LPT")
			and ({ ["¹"] = true, ["²"] = true, ["³"] = true })[stem:sub(4)])
end

--- Validate a schema-1 manifest and return only fields this build uses.
function M.validate_manifest(data, installed_id)
	if type(data) ~= "table" or data.schema ~= 1 then return nil, "Unsupported pack.json schema" end
	if not OrgProfile.valid_id(data.id) or #data.id > 128 or M.device_name(data.id) then return nil, "Invalid pack id" end
	if installed_id and data.id ~= installed_id then return nil, "Pack id does not match the installed pack" end
	if not OrgProfile.valid_version(data.version) then return nil, "Invalid pack version" end
	if data.file ~= string.format("%s-%.0f.zip", data.id, data.version) then return nil, "Invalid pack filename" end
	if type(data.sha256) ~= "string" or #data.sha256 ~= 64 or data.sha256:find("[^%x]") then return nil, "Invalid pack SHA-256" end
	if not OrgProfile.valid_version(data.size) or data.size < 1 or data.size > M.MAX_ZIP then return nil, "Invalid pack size" end
	if not Updater.parse_version(data.min_lunar) then return nil, "Invalid minimum Lunar version" end
	if not timestamp(data.published_at) then return nil, "Invalid pack publication timestamp" end
	return { schema = 1, id = data.id, version = data.version, file = data.file, sha256 = data.sha256:lower(),
		size = data.size, min_lunar = data.min_lunar, published_at = data.published_at }
end

function M.unavailable(reason, code, server)
	return { status = "unavailable", reason = reason, code = code, server = server }
end

function M.evaluate(text, installed_id, installed_version, app_version)
	if type(text) ~= "string" or #text > M.MAX_MANIFEST then return M.unavailable("Invalid pack.json size") end
	local ok, data = pcall(json.decode, (text:gsub("^\239\187\191", "")))
	if not ok then return M.unavailable("Invalid pack.json JSON") end
	local manifest, why = M.validate_manifest(data, installed_id)
	if not manifest then return M.unavailable(why) end
	local version_order = Updater.compare(app_version, manifest.min_lunar)
	if not version_order then return M.unavailable("Invalid running Lunar version") end
	if installed_version ~= nil then
		if not OrgProfile.valid_version(installed_version) then return M.unavailable("Invalid installed pack version") end
		if manifest.version <= installed_version then return { status = "up_to_date" } end
	end
	if version_order < 0 then return M.unavailable("Update Lunar first. This pack requires Lunar " .. manifest.min_lunar, "min_lunar") end
	return { status = "available", manifest = manifest }
end

local function backend(opts)
	if (opts.platform or platform.os) ~= "windows" then return nil, "Organization pack updates are not supported yet on this platform" end
	return opts.backend or require("core.lib.PackUpdateWindows")
end

--- Start a check. `done` receives available, up_to_date, or unavailable.
-- `installed_version` is nil for a first install. Set `opts.installed_id` if
-- the publisher must provide a particular pack id.
function M.check(source, installed_version, app_version, opts, done)
	local transport, why = backend(opts)
	if not transport then return done(M.unavailable(why, "unsupported")) end
	local folder = PackSource.parse(source)
	if not folder then return done(M.unavailable("Enter a UNC or HTTPS source folder", "invalid_source")) end
	if installed_version ~= nil and not OrgProfile.valid_id(opts.installed_id) then
		return done(M.unavailable("Missing installed pack id"))
	end
	local job, err = transport.read_manifest(opts, folder, function(text, reason, code)
		if not text then return done(M.unavailable(reason, code, code == "access_denied" and folder.server or nil)) end
		local result = M.evaluate(text, opts.installed_id, installed_version, app_version)
		if result.status == "available" then
			result.source, result.bootstrap = folder.location, installed_version == nil
		end
		done(result)
	end)
	if not job then done(M.unavailable(err or "Could not start the pack check")) end
	return job
end

function M.stage(result, opts, done)
	local transport, why = backend(opts)
	if not transport then return nil, why end
	local folder = PackSource.parse(result.source)
	local manifest, err = M.validate_manifest(result.manifest)
	if not folder or not manifest then return nil, err or "Invalid pack source" end
	return transport.stage(opts, folder, manifest, done)
end

function M.connect(source, user, password, opts, done)
	local transport, why = backend(opts)
	if not transport then return nil, why end
	local folder = PackSource.parse(source)
	if not folder or not folder.server then return nil, "A UNC source is required for Windows sign-in" end
	return transport.connect(opts, folder, user, password, done)
end

function M.launch(result, staged)
	local transport, why = backend({})
	if not transport then return nil, why end
	return transport.launch(result, staged)
end

function M.discard(staged)
	local transport = backend({})
	if transport then transport.discard(staged) end
end

return M
