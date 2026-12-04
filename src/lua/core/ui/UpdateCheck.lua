--- Discover published GitHub releases, offer an update, and stage it before exit.
-- Checks run on the cooperative network scheduler. Downloads run as host-owned
-- jobs and must pass SHA-256 verification before the installer is launched.
-- @classmod core.ui.UpdateCheck
local Updater = require("core.lib.Updater")
local PackUpdate = require("core.lib.PackUpdate")
local PackSource = require("core.lib.PackSource")
local OrgSources = require("core.lib.OrgSources")
local log = require("core.lib.log").get("org-pack")
local UpdateCheck = {}
UpdateCheck.__index = UpdateCheck
UpdateCheck.POLL_INTERVAL = 6 * 60 * 60 * 1000

--- Construct with IUP, host, status_bar, app_title, app_version, installed,
-- platform and launch. Tests may inject request, download, open_release and exit.
function UpdateCheck.new(opts)
	return setmetatable({ _o = opts, _pack = opts.pack_api or PackUpdate, _exit = opts.exit or function() os.exit(0) end,
		_checking = false, _downloading = false, _announced = false }, UpdateCheck)
end

--- Attach the update icon and periodic background check.
function UpdateCheck:install()
	local o, sb = self._o, self._o.status_bar
	o.host:addStatusElement(sb:updateIcon():widget(), {
		persistent = true, position = 1, padding = 0,
		tooltip = "Check for Lunar and organization pack updates",
		on_click = function() self:checkNow() end,
	})
	if o.iup.timer then
		local check = self
		self._poll_timer = o.iup.timer({ time = UpdateCheck.POLL_INTERVAL })
		function self._poll_timer:action_cb() check:startup(); return o.iup.DEFAULT end
		self._poll_timer.run = "YES"
	end
end

--- Discover updates inside the host's network scheduler.
function UpdateCheck:check()
	local o = self._o
	return Updater.check({ app_version = o.app_version, installed = o.installed and o.installed() or {},
		platform = o.platform, request = o.request })
end

function UpdateCheck:_message(text)
	self._o.iup.Message(self._o.app_title, text)
end

function UpdateCheck:_launch(path)
	local called, ok, err = pcall(self._o.launch, path)
	if not called then err, ok = ok, nil end
	if not ok then
		self:_message("Unable to launch the update installer.\n\n" .. tostring(err))
		return
	end
	-- The verified MSI is staged locally; the detached installer waits for this
	-- process to leave before upgrading and reopening Lunar.
	self._exit()
end

function UpdateCheck:_offer(result)
	local o = self._o
	local lines = {}
	if result.app_update then
		lines[#lines + 1] = string.format("Lunar: %s -> %s", o.app_version, result.latest)
	end
	if #result.extensions > 0 then
		lines[#lines + 1] = "Extensions:"
		for _, line in ipairs(result.extensions) do lines[#lines + 1] = "  - " .. line end
	end
	local windows = not o.platform or o.platform == "windows"
	local action = windows and "Download and Install" or "Open Downloads"
	local answer = o.iup.Alarm(o.app_title,
		"A published GitHub release is available.\n\n" .. table.concat(lines, "\n")
			.. (windows and "\n\nDownload, verify and install it now?" or "\n\nOpen the release downloads to update your installation?"),
		action, "Later")
	if answer ~= 1 then return end
	if not windows then
		local open = o.open_release or require("core.platform").open
		local ok, err = open(result.release_url)
		if not ok then self:_message("Unable to open the release downloads.\n\n" .. tostring(err)) end
		return
	end
	if self._staged and self._staged.version == result.latest then return self:_launch(self._staged.path) end
	self._downloading = true
	o.status_bar:startUpdateSpin()
	o.status_bar:setUpdateState("checking", "Downloading and verifying Lunar " .. result.latest)
	local finished = false
	local function done(path, err)
		if finished then return end
		finished, self._downloading = true, false
		o.status_bar:stopUpdateSpin()
		if not path then
			o.status_bar:setUpdateState("available")
			if err == "Cancelled" then return end
			self:_message("The update could not be downloaded and verified. Lunar will stay open.\n\n" .. tostring(err)
				.. "\n\nRelease downloads: " .. result.release_url)
			return
		end
		self._staged = { version = result.latest, path = path }
		o.status_bar:setUpdateState("ready")
		self:_launch(path)
	end
	local download = o.download or function(installer, callback)
		return require("core.lib.UpdateDownload").start({ host = o.host, installer = installer }, callback)
	end
	local called, job, err = pcall(download, result.installer, done)
	if not called then done(nil, job)
	elseif not job and not finished then done(nil, err) end
end

local function pack_label(name, version)
	return string.format("%s tools update available (v%.0f)", name, version)
end

function UpdateCheck:_packOptions(profile, expected_id)
	return { host = self._o.host, platform = self._o.platform, installed_id = profile and profile.id or expected_id }
end

function UpdateCheck:_getText(title, label, password, value)
	local o = self._o
	if o.get_text then return o.get_text(title, label, password, value) end
	return require("core.ui.NameDialog").show({ iup = o.iup, title = title, label = label, password = password,
		value = value, parent = o.host.dialog, notify_tree_change = function(widget) o.host:notifyTreeChange(widget) end })
end

function UpdateCheck:_setPackBusy(busy, message)
	local sb = self._o.status_bar
	self._downloading = busy
	if busy then
		sb:startUpdateSpin()
		sb:setUpdateState("checking", message)
	else
		sb:stopUpdateSpin()
		self:_render()
	end
end

function UpdateCheck:_packFailure(reason, quiet)
	if reason == "Cancelled" then return end
	if not quiet then return self:_message(reason) end
	log:warn(reason)
	self._pack_result = PackUpdate.unavailable(reason)
	self:_render()
end

function UpdateCheck:_connect(source, server, retry, quiet)
	local title = "Connect to " .. server
	local user = self:_getText(title, "Windows user name (for example, DOMAIN\\user)")
	if not user then return end
	local password = self:_getText(title, "Password saved in Windows Credential Manager", true)
	if not password then return end
	self:_setPackBusy(true, title)
	local function done(ok, reason)
		self:_setPackBusy(false)
		if ok then retry()
		elseif reason ~= "Cancelled" then self:_packFailure(title .. " failed.\n\n" .. tostring(reason), quiet) end
	end
	local called, job, err = pcall(self._pack.connect, source, user, password, self:_packOptions(), done)
	if not called then done(nil, job) elseif not job then done(nil, err) end
end

function UpdateCheck:_offerConnect(source, server, reason, retry, quiet)
	local message = quiet and "Sign in to check for organization tools for this PC." or tostring(reason)
	if self._o.iup.Alarm(self._o.app_title, message, "Connect to " .. server, "Later") == 1 then
		self:_connect(source, server, retry, quiet)
	end
end

local DECLINED_PACKS = "org_pack_declined_versions"

function UpdateCheck:_rememberDecline(manifest)
	local settings = self._o.settings
	if not settings then return end
	local declined = settings:get(DECLINED_PACKS)
	if type(declined) ~= "table" then declined = {} end
	local versions = declined[manifest.id]
	if type(versions) ~= "table" then versions = {} end
	versions[string.format("%.0f", manifest.version)] = true
	declined[manifest.id] = versions
	if not (settings:set(DECLINED_PACKS, declined) and settings:save()) then
		log:warn("Could not save the declined organization pack version")
	end
end

function UpdateCheck:_stagePack(result, quiet)
	local o = self._o
	self:_setPackBusy(true, "Downloading and verifying the organization pack")
	local function done(staged, reason, code)
		self:_setPackBusy(false)
		if not staged then
			local folder = PackSource.parse(result.source)
			if code == "access_denied" and folder and folder.server then
				if quiet then self:_packFailure(tostring(reason), true) end
				return self:_offerConnect(result.source, folder.server, reason, function() self:_stagePack(result, quiet) end, quiet)
			end
			if reason ~= "Cancelled" then
				self:_packFailure("Could not stage the organization pack.\n\n" .. tostring(reason), quiet)
			end
			return
		end
		if result.bootstrap then
			local known = result.install_origin == "known_org"
			local message = known and (staged.name .. " tools are available for this PC. Install them?\n\n"
				.. "Lunar restarts once after a Windows administrator prompt.")
				or string.format("Install %s (v%.0f) from\n%s\n\nLunar will restart and Windows will ask for administrator permission.",
					staged.name, result.manifest.version, result.source)
			local answer = o.iup.Alarm(o.app_title, message, known and "Install" or "Install and Restart", known and "Not now" or "Later")
			if answer ~= 1 then
				if known then self:_rememberDecline(result.manifest) end
				return self._pack.discard(staged)
			end
		end
		local called, ok, why = pcall(self._pack.launch, result, staged)
		if not called then why, ok = ok, nil end
		if not ok then
			self._pack.discard(staged)
			return self:_packFailure("Could not start the organization pack installer.\n\n" .. tostring(why), quiet)
		end
		self._exit()
	end
	local called, job, err = pcall(self._pack.stage, result, self:_packOptions(), done)
	if not called then done(nil, job) elseif not job then done(nil, err) end
end

function UpdateCheck:_offerPack(result)
	if result.bootstrap then return self:_stagePack(result) end
	local o = self._o
	if o.iup.Alarm(o.app_title, pack_label(result.name, result.manifest.version)
		.. "\n\nLunar will restart and Windows will ask for administrator permission.", "Install and Restart", "Later") == 1 then
		self:_stagePack(result)
	end
end

function UpdateCheck:_checkPack(source, profile, done, expected_id)
	local called, err = pcall(self._pack.check, source, profile and profile.version, self._o.app_version,
		self:_packOptions(profile, expected_id), done)
	if not called then done(PackUpdate.unavailable(tostring(err))) end
end

function UpdateCheck:_bootstrap(source)
	self:_setPackBusy(true, "Checking the organization pack source")
	self:_checkPack(source, nil, function(result)
		self:_setPackBusy(false)
		if result.status == "available" then
			result.install_origin = "manual"
			return self:_stagePack(result)
		end
		if result.server then return self:_offerConnect(source, result.server, result.reason, function() self:_bootstrap(source) end) end
		self:_message(result.reason)
	end)
end

function UpdateCheck:installPack()
	if self._checking or self._downloading then return end
	if self._o.platform and self._o.platform ~= "windows" then
		return self:_message("Organization pack installation is not supported yet on this platform")
	end
	local discovery = self._o.pack_discovery
	local suggested
	if discovery and not discovery.installed then
		local _, known = OrgSources.lookup(discovery.joined_domain)
		suggested = known
	end
	local source = self:_getText("Install organization pack", "UNC or HTTPS source folder", nil, suggested)
	if source then self:_bootstrap(source) end
end

function UpdateCheck:_render()
	local app, pack = self._app_result, self._pack_result
	local state = app and app.status or "current"
	local tip = app and app.error and ("Could not check GitHub for updates\n" .. app.error)
	if pack then
		local summary
		if pack.status == "available" then
			state = "available"
			summary = pack.bootstrap and "Organization pack available to install" or pack_label(pack.name, pack.manifest.version)
		elseif pack.status == "unavailable" then
			if state ~= "available" then state = "unavailable" end
			summary = pack.reason
		elseif state == "current" then
			summary = "Lunar and " .. pack.name .. " tools are up to date"
		end
		if summary then
			if app and app.status == "available" then tip = "Lunar " .. app.latest .. " update available" end
			tip = tip and (tip .. "\n\n" .. summary) or summary
		end
	end
	self._o.status_bar:setUpdateState(state, tip)
end

function UpdateCheck:_settle(result, pack, offer, discover)
	local o = self._o
	self._checking = false
	self._app_result, self._pack_result = result, pack
	o.status_bar:stopUpdateSpin()
	self:_render()
	local pack_available = pack and pack.status == "available"
	if pack_available and not pack.bootstrap and self._announced_pack ~= pack.manifest.version then
		self._announced_pack = pack.manifest.version
		pcall(function() o.host:notify({ title = "Update available", kind = "info", body = pack_label(pack.name, pack.manifest.version) }) end)
	end
	if result.status == "available" then
		if not self._announced then
			self._announced = true
			pcall(function() o.host:notify({ title = "Update available", kind = "info",
				body = "Lunar " .. result.latest .. " is available on GitHub. Click the update icon to update." }) end)
		end
	end
	if not offer then
		if not (discover and pack) then return end
		if pack_available then return self:_stagePack(pack, true) end
		self:_packFailure(tostring(pack.reason), true)
		if pack.server then
			self:_offerConnect(pack.source, pack.server, pack.reason, function() self:_begin(false, true) end, true)
		end
		return
	end
	local function connect() self:_connect(pack.source, pack.server, function() self:checkNow() end) end
	if result.status == "available" and (pack_available or (pack and pack.server)) then
		local label = pack_available and (pack.bootstrap and "Organization pack available to install"
			or pack_label(pack.name, pack.manifest.version)) or pack.reason
		local action = pack_available and "Organization Pack" or "Connect to " .. pack.server
		local answer = o.iup.Alarm(o.app_title, "Lunar " .. result.latest .. " update available\n\n" .. label, "Lunar", action, "Later")
		if answer == 1 then self:_offer(result)
		elseif answer == 2 and pack_available then self:_offerPack(pack)
		elseif answer == 2 then connect() end
	elseif result.status == "available" then self:_offer(result)
	elseif pack_available then self:_offerPack(pack)
	elseif pack and pack.server then self:_offerConnect(pack.source, pack.server, pack.reason, function() self:checkNow() end)
	elseif pack and pack.status == "unavailable" then self:_message(pack.reason) end
end

function UpdateCheck:_begin(offer, retry)
	if self._checking or self._downloading then return end
	self._checking = true
	local o = self._o
	o.status_bar:setUpdateState("checking")
	if offer then o.status_bar:startUpdateSpin() end
	local function run()
		local profile = o.pack_profile
		local source = profile and profile.trusted and profile.update and profile.update.source
		local decision, candidate
		if not source and o.pack_discovery and (offer or retry or not self._startup_pack_checked) then
			self._startup_pack_checked = true
			decision = { installed = o.pack_discovery.installed, policy = o.pack_discovery.policy,
				joined_domain = o.pack_discovery.joined_domain, requested = offer,
				declined = o.settings and o.settings:get(DECLINED_PACKS) }
			candidate = OrgSources.decide(decision)
			if candidate then source = candidate.source end
		end
		local app, pack, pack_done
		pack_done = not source
		local function settle() if app and pack_done then self:_settle(app, pack, offer, candidate ~= nil) end end
		if source then
			self:_checkPack(source, not candidate and profile or nil, function(result)
				pack, pack_done = result, true
				result.source = source
				if candidate and result.status == "available" then
					decision.manifest = result.manifest
					result.install_origin = "known_org"
					if not OrgSources.decide(decision) then pack = nil end
				elseif not candidate then
					result.name = profile.name
				end
				settle()
			end, candidate and candidate.id)
		end
		o.host:runAsync(function() return self:check() end, function(ok, result)
			app = ok and type(result) == "table" and result or { status = "unavailable", error = tostring(result) }
			settle()
		end)
	end
	-- Give the requested check's spinner a frame before starting network work.
	if offer and o.iup.timer then
		if not self._timer then
			local check = self
			self._timer = o.iup.timer({ time = 150 })
			function self._timer:action_cb() self.run = "NO"; check._run(); return o.iup.DEFAULT end
		end
		self._run = run
		self._timer.run = "YES"
	else
		run()
	end
end

--- Check for updates, offering first installation of a known pack on startup.
function UpdateCheck:startup() self:_begin(false) end
--- A check requested from the status icon or Check for Updates command.
function UpdateCheck:checkNow() self:_begin(true) end
return UpdateCheck
