--- Bundled worker entry points. Only --apply-org-pack is started with RunAs.
local cjson = require("cjson")
local lfs = require("lfs")
local platform = require("core.platform")
local PackInstall = require("core.lib.PackInstall")
local PackSource = require("core.lib.PackSource")
local PackWindows = require("core.lib.PackUpdateWindows")
local ProcessJob = require("core.lib.ProcessJob")
local win = require("core.platform.win32")
local M = {}

local function secure(path)
	local ok, why = platform.admin_only(path)
	if not ok then return nil, path .. " is not admin-only (" .. tostring(why) .. ")" end
	return true
end

local function protected_tree(path)
	local entries = {}
	local function walk(item)
		local ok, why = secure(item)
		if not ok then error(why, 0) end
		local mode = lfs.attributes(item, "mode")
		if mode ~= "directory" and mode ~= "file" then error("Unexpected file type in " .. item, 0) end
		entries[#entries + 1] = { path = item, mode = mode }
		if #entries > PackInstall.MAX_ENTRIES + 1 then error("Too many entries in " .. path, 0) end
		if mode == "directory" then
			for name in lfs.dir(item) do
				if name ~= "." and name ~= ".." then walk(platform.path:join(item, name)) end
			end
		end
	end
	local ok, why = pcall(walk, path)
	if not ok then return nil, why end
	return entries
end

local function remove_tree(path)
	local entries, why = protected_tree(path)
	if not entries then return nil, why end
	for i = #entries, 1, -1 do
		local entry = entries[i]
		local remove = entry.mode == "directory" and lfs.rmdir or os.remove
		local ok, err = remove(entry.path)
		if not ok then return nil, err end
	end
	return true
end

local function archive_job(plan)
	local data, err
	local opts, why = PackWindows.job_options(plan, 300, function(result, reason) data, err = result, reason end)
	if not opts then return nil, why end
	local job
	job, why = ProcessJob.start(opts)
	if not job then return nil, why end
	local sleep = require("socket").sleep
	while job:pump() do sleep(0.02) end
	return data, err
end

local function protected_archive(plan)
	return platform.path:join(plan.scratch, "pack.zip")
end

local fs = {
	secure = secure,
	secure_tree = protected_tree,
	-- Ask for one attribute: on Windows, lfs.symlinkattributes(path) with no
	-- request name raises for any path that exists.
	exists = function(path) return lfs.symlinkattributes(path, "mode") ~= nil end,
	mkdir = function(path)
		local ok, why = win.admin_mkdir(path)
		if not ok then return nil, why end
		return secure(path)
	end,
	lock = win.pack_install_lock,
	load = require("core.lib.OrgProfile").load,
	remove_tree = remove_tree,
	rename = os.rename,
	verify_archive = function(plan)
		local archive = protected_archive(plan)
		local data, why = archive_job({ op = "verify", staged = plan.archive, archive = archive,
			size = plan.manifest.size, sha256 = plan.manifest.sha256, entryLimit = PackInstall.MAX_ENTRIES })
		if not data then return nil, why end
		local ok
		ok, why = secure(archive)
		if not ok then return nil, why end
		return data.entries
	end,
	extract = function(plan)
		return archive_job({ op = "extract", archive = protected_archive(plan), dir = plan.stage })
	end,
}

-- File operations the elevated install uses, exposed for specs.
M._fs = fs

--- Install or update an organization pack, running elevated (`--apply-org-pack`).
-- Rebuilds every destination from the OS and the validated pack id; the payload
-- names the staged archive, manifest, publisher source and install origin.
-- @tparam string payload base64 JSON `{ manifest, archive, bootstrap, source, install_origin }`.
-- @treturn[1] boolean true when the pack was installed.
-- @treturn[2] nil
-- @treturn[2] string why it was refused or failed.
function M.apply(payload)
	if not platform.is_windows then return nil, "Organization pack installation is not supported yet on this platform" end
	if type(payload) ~= "string" or #payload > 16384 then return nil, "Invalid pack installation request" end
	local bytes = require("mime").unb64(payload)
	local ok, request = pcall(cjson.decode, bytes or "")
	if not ok or type(request) ~= "table" or not PackWindows.local_path(request.archive)
		or platform.path:basename(request.archive) ~= "pack.zip" or type(request.manifest) ~= "table"
		or type(request.manifest.version) ~= "string" or not request.manifest.version:match("^%d+$") then
		return nil, "Invalid pack installation request"
	end
	request.manifest.version = tonumber(request.manifest.version)
	local plan, why = PackInstall.plan(request, LUNAR_APP_VERSION, platform.path, platform.system_dir())
	if not plan then return nil, why end
	if not win.admin_file_owner() then return nil, "The installer requires administrator-owned files under Windows UAC" end
	return PackInstall.apply(plan, fs)
end

--- Sign in to a pack's UNC server (`--org-pack-login`) and save the credential.
-- Reads `{ source, user, password }` as JSON on stdin and prints one ProcessJob
-- result line.
-- @treturn number process exit code: 0 when signed in, 1 otherwise.
function M.login()
	local ok, data = pcall(cjson.decode, io.read("*a"))
	local folder = ok and type(data) == "table" and PackSource.parse(data.source)
	local signed_in, why
	if not folder or not folder.server then
		why = "A UNC source is required for Windows sign-in"
	else
		local Network = require("core.classes.host.Network")
		local host = { _secretStore = function() return platform end }
		signed_in, why = Network.networkLogin(host, folder.server, data.user, data.password, true, folder.location)
	end
	print(cjson.encode({ v = 1, type = "result", ok = signed_in == true, summary = why or "Signed in" }))
	return signed_in and 0 or 1
end

return M
