--- Archive checks and transaction used by the elevated organization pack helper.
local bit = require("bit")
local OrgProfile = require("core.lib.OrgProfile")
local OrgSources = require("core.lib.OrgSources")
local PackSource = require("core.lib.PackSource")
local PackUpdate = require("core.lib.PackUpdate")
local Updater = require("core.lib.Updater")
local M = { MAX_ENTRIES = 20000, MAX_EXPANDED = 1024 * 1024 * 1024 }

local folders = { extensions = true, assets = true, certs = true }

local function entry_path(name)
	if type(name) ~= "string" or #name > 1024 or name:sub(1, 1) == "/"
		or name:find('[\\:*?"<>|%c]') or name:find("//", 1, true) then return nil end
	local directory = name:sub(-1) == "/"
	local path = directory and name:sub(1, -2) or name
	local depth = 0
	for part in path:gmatch("[^/]+") do
		if part:match("[%. ]$") or PackUpdate.device_name(part) then return nil end
		depth = depth + 1
	end
	if depth == 0 or depth > 32 then return nil end
	return path, directory, depth
end

--- Validate names, types, collisions and declared expansion before any extraction.
function M.validate_listing(entries)
	if type(entries) ~= "table" or #entries < 1 or #entries > M.MAX_ENTRIES then return nil, "Invalid ZIP entry count" end
	local paths, total, count, profile = {}, 0, 0, false
	for _, entry in ipairs(entries) do
		if type(entry) ~= "table" then return nil, "Invalid ZIP entry" end
		local path, directory, depth = entry_path(entry.name)
		if not path then return nil, "Unsafe path in pack ZIP" end
		local attrs = entry.attrs
		if type(attrs) ~= "number" or attrs % 1 ~= 0 then return nil, "Missing ZIP entry attributes" end
		local mode = bit.band(bit.rshift(attrs, 16), 0xf000)
		if bit.band(attrs, 0x400) ~= 0 or (not directory and bit.band(attrs, 0x10) ~= 0)
			or (mode ~= 0 and mode ~= (directory and 0x4000 or 0x8000)) then
			return nil, "Links and special files are forbidden in pack ZIPs"
		end
		if not OrgProfile.valid_version(entry.size) or (directory and entry.size ~= 0) then return nil, "Invalid ZIP entry size" end
		total = total + entry.size
		if total > M.MAX_EXPANDED then return nil, "Pack ZIP expands beyond the size limit" end
		if path == "profile.json" and not directory then
			if entry.size < 1 or entry.size > PackUpdate.MAX_PROFILE then return nil, "Invalid profile.json size in pack ZIP" end
			profile = true
		elseif not folders[path:match("^[^/]+") or ""] or (depth == 1 and not directory) then
			return nil, "Unexpected top-level entry in pack ZIP"
		end
		local folded = entry.folded or entry.name:upper()
		if directory then folded = folded:sub(1, -2) end
		local existing = paths[folded]
		if existing and (existing ~= "implicit" or not directory) then return nil, "Duplicate path in pack ZIP" end
		if not existing then count = count + 1 end
		paths[folded] = directory and "directory" or "file"
		local parent = folded:match("^(.+)/[^/]+$")
		while parent do
			if paths[parent] == "file" then return nil, "File used as a directory in pack ZIP" end
			if not paths[parent] then count, paths[parent] = count + 1, "implicit" end
			parent = parent:match("^(.+)/[^/]+$")
		end
		if count > M.MAX_ENTRIES then return nil, "Too many paths in pack ZIP" end
	end
	if not profile then return nil, "Pack ZIP is missing profile.json" end
	return true
end

--- Derive every destination from the OS root and a validated pack id.
function M.plan(request, app_version, paths, system_dir)
	if type(request) ~= "table" or type(request.bootstrap) ~= "boolean" then return nil, "Invalid pack installation request" end
	local manifest, why = PackUpdate.validate_manifest(request.manifest)
	if not manifest then return nil, why end
	local order = Updater.compare(app_version, manifest.min_lunar)
	if not order or order < 0 then return nil, "Update Lunar first. This pack requires Lunar " .. manifest.min_lunar end
	local source = PackSource.parse(request.source)
	if not source then return nil, "Invalid pack source" end
	if request.bootstrap and request.install_origin ~= "manual"
		and (request.install_origin ~= "known_org" or not OrgSources.isKnownSource(manifest.id, source.location)) then
		return nil, "First installation requires a known organization source or a manual request"
	end
	if not system_dir then return nil, "The machine data directory is unavailable" end
	local root = paths:join(system_dir, "profiles")
	local id = manifest.id
	return { manifest = manifest, source = source.location, bootstrap = request.bootstrap,
		install_origin = request.install_origin, archive = request.archive,
		system = system_dir, root = root, live = paths:join(root, id), previous = paths:join(root, id .. ".previous"),
		stage = paths:join(root, id .. ".installing"), scratch = paths:join(root, "." .. id .. ".pack-stage"),
		lock = paths:join(root, "." .. id .. ".pack-lock") }
end

local function load_installed(p, fs)
	local ok, why = fs.secure_tree(p.live)
	if not ok then return nil, why end
	return fs.load(p.live, { trusted = true, dir_name = p.manifest.id })
end

local function clean(path, fs)
	if not fs.exists(path) then return true end
	return fs.remove_tree(path)
end

local function install(p, fs)
	-- Recover an interrupted swap before checking the installed version.
	if fs.exists(p.previous) then
		local ok, why = fs.secure_tree(p.previous)
		if not ok then return nil, why end
		if not fs.exists(p.live) then
			ok, why = fs.rename(p.previous, p.live)
		else
			ok, why = load_installed(p, fs)
			if ok then ok, why = fs.remove_tree(p.previous) end
		end
		if not ok then return nil, why end
	end
	local installed = fs.exists(p.live)
	if p.bootstrap then
		if installed then return nil, "This organization pack is already installed" end
	else
		if not installed then return nil, "The organization pack is no longer installed" end
		local profile, why = load_installed(p, fs)
		if not profile then return nil, why end
		if not profile.update or profile.update.source ~= p.source then return nil, "The installed pack source has changed" end
		if profile.version >= p.manifest.version then return nil, "The installed organization pack is already current" end
	end
	local ok, why = clean(p.stage, fs)
	if ok then ok, why = clean(p.scratch, fs) end
	if ok then ok, why = fs.mkdir(p.scratch) end
	if ok then ok, why = fs.mkdir(p.stage) end
	if not ok then return nil, why end
	local entries
	entries, why = fs.verify_archive(p)
	if not entries then return nil, why end
	ok, why = M.validate_listing(entries)
	if ok then ok, why = fs.extract(p) end
	if ok then ok, why = fs.secure_tree(p.stage) end
	if not ok then return nil, why end
	local profile
	profile, why = fs.load(p.stage, { trusted = true, dir_name = p.manifest.id })
	if not profile then return nil, why end
	if profile.version ~= p.manifest.version then return nil, "profile.json version does not match pack.json" end
	if installed then
		ok, why = fs.rename(p.live, p.previous)
		if not ok then return nil, why end
	end
	ok, why = fs.rename(p.stage, p.live)
	if not ok and installed then
		local restored, rollback_error = fs.rename(p.previous, p.live)
		if not restored then return nil, tostring(why) .. "\nPrevious pack was preserved: " .. tostring(rollback_error) end
	end
	if not ok then return nil, why end
	return clean(p.previous, fs)
end

function M.apply(p, fs)
	local ok, why = fs.secure(p.system)
	if not ok then return nil, why end
	if not fs.exists(p.root) then fs.mkdir(p.root) end
	ok, why = fs.secure(p.root)
	if not ok then return nil, why end
	local unlock
	unlock, why = fs.lock(p.lock)
	if not unlock then return nil, why end
	local called, installed, err = pcall(install, p, fs)
	local cleaned, clean_error = pcall(function()
		local a, aerr = clean(p.stage, fs)
		local b, berr = clean(p.scratch, fs)
		if not a or not b then error(aerr or berr, 0) end
	end)
	unlock()
	if not called then return nil, installed end
	if not installed then return nil, err end
	if not cleaned then return nil, clean_error end
	return true
end

return M
