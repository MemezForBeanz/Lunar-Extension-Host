local cjson = require("cjson")
local OrgSources = require("core.lib.OrgSources")
local UpdateCheck = require("core.ui.UpdateCheck")
local Updater = require("core.lib.Updater")

local function setup(opts)
	opts = opts or {}
	local log = { states = {}, toasts = 0, messages = {}, prompts = 0, downloads = 0, requests = 0 }
	local iup = {
		Alarm = function(_, message, first, second)
			log.prompts = log.prompts + 1
			log.alarm = { message, first, second }
			return opts.answer or 2
		end,
		Message = function(_, text) log.messages[#log.messages + 1] = text end,
	}
	local host = {
		runAsync = function(_, fn, cb)
			if opts.defer then log.run = function() cb(pcall(fn)) end else cb(pcall(fn)) end
		end,
		notify = function() log.toasts = log.toasts + 1 end,
		addStatusElement = function(_, _, spec) log.icon_click = spec.on_click end,
	}
	local bar = {
		setUpdateState = function(_, state, tip) log.states[#log.states + 1] = state; log.tip = tip end,
		startUpdateSpin = function() log.spinning = true end,
		stopUpdateSpin = function() log.spinning = false end,
		updateIcon = function() return { widget = function() return {} end } end,
	}
	local latest = opts.latest or "2.0.0"
	local check = UpdateCheck.new({ iup = iup, host = host, status_bar = bar, platform = opts.platform or "windows",
		pack_profile = opts.pack_profile, pack_api = opts.pack_api, get_text = opts.get_text,
		pack_discovery = opts.pack_discovery, settings = opts.settings,
		app_title = "Lunar", app_version = "1.9.8", installed = function() return {} end,
		request = function(req)
			log.requests = log.requests + 1
			if opts.unreachable then return nil, "offline" end
			if req.url == Updater.LATEST_METADATA then
				return { status = 200, body = cjson.encode({ version = latest, msi = "LunarExtensionHost-" .. latest .. ".msi" }) }
			end
			return { status = 200, body = string.rep("a", 64) .. "  LunarExtensionHost-" .. latest .. ".msi\n" }
		end,
		download = function(asset, done)
			log.downloads = log.downloads + 1
			if opts.download_throws then error("downloader exception") end
			log.asset = asset
			if opts.start_fails then return nil, "Could not start downloader" end
			log.download_done = done
			if not opts.defer_download then
				if opts.download_fails then done(nil, "SHA-256 mismatch") else done("C:\\cache\\update.msi") end
			end
			return {}
		end,
		launch = function(path)
			log.launched = path
			if opts.launch_fails then return nil, "denied" end
			return true
		end,
		open_release = function(url) log.opened = url; return true end,
		exit = function() log.exited = true end,
	})
	return check, log, iup
end

describe("UpdateCheck", function()
	it("reports unreachable GitHub with a useful tooltip", function()
		local check, log = setup({ unreachable = true })
		check:startup()
		assert.same({ "checking", "unavailable" }, log.states)
		assert.truthy(log.tip:find("offline", 1, true))
		assert.equal(0, log.toasts)
	end)
	it("is current when no published release is newer", function()
		local check, log = setup({ latest = "1.9.8" })
		check:startup()
		assert.same({ "checking", "current" }, log.states)
	end)
	it("announces once without prompting or downloading during background checks", function()
		local check, log = setup({ answer = 1 })
		check:startup(); check:startup()
		assert.equal(1, log.toasts)
		assert.equal(0, log.prompts)
		assert.equal(0, log.downloads)
	end)
	it("waits for explicit approval before downloading", function()
		local check, log = setup()
		check:checkNow()
		assert.equal(1, log.prompts)
		assert.equal(0, log.downloads)
		assert.is_nil(log.launched)
	end)
	it("only launches and exits after the staged installer has been verified", function()
		local check, log = setup({ answer = 1, defer_download = true })
		check:checkNow()
		assert.equal(1, log.downloads)
		assert.is_nil(log.launched)
		assert.is_nil(log.exited)
		assert.is_true(log.spinning)
		log.download_done("C:\\cache\\verified.msi")
		assert.equal("C:\\cache\\verified.msi", log.launched)
		assert.is_true(log.exited)
		assert.is_false(log.spinning)
		assert.equal("ready", log.states[#log.states])
	end)
	it("keeps Lunar open on checksum or download failure", function()
		local check, log = setup({ answer = 1, download_fails = true })
		check:checkNow()
		assert.is_nil(log.launched)
		assert.is_nil(log.exited)
		assert.equal("available", log.states[#log.states])
		assert.truthy(log.messages[1]:find("SHA-256 mismatch", 1, true))
	end)
	it("clears the busy state when the downloader cannot start", function()
		local check, log = setup({ answer = 1, start_fails = true })
		check:checkNow()
		assert.is_false(check._downloading)
		assert.is_false(log.spinning)
		assert.is_nil(log.exited)
	end)
	it("recovers if preparing a download throws", function()
		local check, log = setup({ answer = 1, download_throws = true })
		check:checkNow()
		assert.is_false(check._downloading)
		assert.is_false(log.spinning)
		assert.is_nil(log.exited)
		assert.truthy(log.messages[1]:find("downloader exception", 1, true))
	end)
	it("returns to available without an error dialog after cancellation", function()
		local check, log = setup({ answer = 1, defer_download = true })
		check:checkNow()
		log.download_done(nil, "Cancelled")
		assert.is_nil(log.launched)
		assert.is_nil(log.exited)
		assert.is_false(check._downloading)
		assert.equal(0, #log.messages)
		assert.equal("available", log.states[#log.states])
	end)
	it("keeps a verified download for retry if the relauncher cannot start", function()
		local check, log = setup({ answer = 1, launch_fails = true })
		check:checkNow(); check:checkNow()
		assert.equal(1, log.downloads)
		assert.is_nil(log.exited)
		assert.truthy(log.messages[1]:find("denied", 1, true))
	end)
	it("prevents overlapping checks and checks during downloads", function()
		local check, log = setup({ defer = true, answer = 1, defer_download = true })
		check:checkNow(); check:checkNow()
		assert.is_true(check._checking)
		log.run()
		local requests = log.requests
		check:checkNow(); check:startup()
		assert.equal(requests, log.requests)
		assert.equal(1, log.downloads)
	end)
	it("opens package downloads on Linux and leaves Lunar running", function()
		local check, log = setup({ answer = 1, platform = "linux" })
		check:checkNow()
		assert.equal(Updater.RELEASES .. "/tag/v2.0.0", log.opened)
		assert.equal(0, log.downloads)
		assert.is_nil(log.exited)
	end)
	it("wires the icon and repeats background checks every six hours", function()
		local check, log, iup = setup()
		local timers = {}
		function iup.timer(spec) timers[#timers + 1] = spec; return spec end
		check:install()
		assert.equal(21600000, timers[1].time)
		timers[1]:action_cb()
		assert.equal(0, log.prompts)
		log.icon_click()
		timers[2]:action_cb()
		assert.equal(1, log.prompts)
	end)
end)

describe("UpdateCheck organization packs", function()
	local source = [[\\server\share]]
	local profile = { id = "example", name = "Example", trusted = true, version = 2, update = { source = source } }
	local function available(bootstrap)
		return { status = "available", bootstrap = bootstrap, source = source, manifest = { version = 3 } }
	end
	it("reports a pack release alongside Lunar and deduplicates the background alert", function()
		local check, log = setup({ pack_profile = profile, defer = true, pack_api = { check = function(location, version, app, opts, done)
			assert.same({ source, 2, "1.9.8", "example" }, { location, version, app, opts.installed_id })
			done(available(false))
		end } })
		check:startup()
		assert.same({ "checking" }, log.states)
		log.run()
		assert.truthy(log.tip:find("Lunar 2.0.0 update available", 1, true))
		assert.truthy(log.tip:find("Example tools update available (v3)", 1, true))
		assert.equal(2, log.toasts)
		check:startup()
		log.run()
		assert.equal(2, log.toasts)
		assert.equal(0, log.prompts)
	end)
	it("skips checks for dev profiles", function()
		local calls = 0
		local check = setup({ pack_profile = { update = profile.update, trusted = false },
			pack_api = { check = function() calls = calls + 1 end } })
		check:startup()
		assert.equal(0, calls)
	end)
	it("offers Windows sign-in only on a requested check and retries after success", function()
		local reads, connects = 0, 0
		local check, log = setup({ latest = "1.9.8", answer = 1, pack_profile = profile,
			get_text = function(_, _, secret) return secret and "password" or "DOMAIN\\user" end,
			pack_api = {
				check = function(_, _, _, _, done)
					reads = reads + 1
					done(connects == 0 and { status = "unavailable", server = "server", reason = "Access denied" }
						or { status = "up_to_date" })
				end,
				connect = function(location, user, password, _, done)
					connects = connects + 1
					assert.same({ source, "DOMAIN\\user", "password" }, { location, user, password })
					done(true)
					return {}
				end,
			} })
		check:startup()
		assert.equal(0, log.prompts)
		check:checkNow()
		assert.equal(1, log.prompts)
		assert.equal(1, connects)
		assert.equal(3, reads)
	end)
	it("downloads a bootstrap candidate to read its profile, then launches only on approval", function()
		local launch, discard = 0, 0
		local api = {
			check = function(location, installed, _, _, done)
				assert.equal(source, location)
				assert.is_nil(installed)
				done(available(true))
			end,
			stage = function(_, _, done) done({ name = "Example", path = "pack.zip" }); return {} end,
			launch = function(result) assert.equal("manual", result.install_origin); launch = launch + 1; return true end,
			discard = function() discard = discard + 1 end,
		}
		local check, log = setup({ pack_api = api, get_text = function() return source end })
		check:installPack()
		assert.equal(1, log.prompts)
		assert.equal(1, discard)
		assert.equal(0, launch)
		check, log = setup({ pack_api = api, answer = 1, get_text = function() return source end })
		check:installPack()
		assert.equal(1, launch)
		assert.is_true(log.exited)
	end)

	it("finishes a pack download approved in a dialog the check itself opened", function()
		-- The check and the download are real jobs on the shared timer, which keeps
		-- ticking inside the approval dialog. The download must survive that.
		local ProcessJob = require("core.lib.ProcessJob")
		local fake_iup = { DEFAULT = -2, timer = function(t) return t end }
		local function job(done)
			local reads = 0
			local proc = { read = function() return nil end, kill = function() return true end, close = function() end,
				poll = function() reads = reads + 1; return reads > 2 and 0 or nil end }
			local started = assert(ProcessJob.start({ argv = { "tool" }, process = { spawn = function() return proc end }, on_exit = done }))
			started:attach_timer(fake_iup)
			return started
		end
		local launched
		local check, log, iup = setup({ latest = "1.9.8", pack_profile = profile, pack_api = {
			check = function(_, _, _, _, done) return job(function() done(available(false)) end) end,
			stage = function(_, _, done) return job(function() done({ name = "Example", path = "pack.zip" }) end) end,
			launch = function() launched = true; return true end,
		} })
		iup.Alarm = function()
			for _ = 1, 5 do ProcessJob.tick() end
			return 1
		end
		check:checkNow()
		for _ = 1, 20 do ProcessJob.tick() end
		assert.is_true(launched)
		assert.is_true(log.exited)
		assert.is_false(log.spinning)
		assert.equal(0, ProcessJob.active())
	end)

	it("checks and stages a known pack at first startup and saves Not now across launches", function()
		local id, known_source = "example", [[\\files.example.test\packs\example]]
		local lookup = OrgSources.lookup
		finally(function() OrgSources.lookup = lookup end)
		OrgSources.lookup = function(sid) if sid == "sid" then return id, known_source end end
		local data, saves, stages, discards = {}, 0, 0, 0
		local settings = {
			get = function(_, k) return data[k] end,
			set = function(_, k, v) data[k] = v; return true end,
			save = function() saves = saves + 1; return true end,
		}
		local opts = { latest = "1.9.8", settings = settings, pack_discovery = { domain_sid = "sid" },
			pack_api = {
				check = function(location, installed, _, options, done)
					assert.equal(known_source, location)
					assert.is_nil(installed)
					assert.equal(id, options.installed_id)
					done({ status = "available", bootstrap = true, manifest = { id = id, version = 3 } })
				end,
				stage = function(result, _, done)
					assert.equal("known_org", result.install_origin)
					stages = stages + 1
					done({ name = "Example", path = "pack.zip" })
					return {}
				end,
				discard = function() discards = discards + 1 end,
			} }
		local first, log = setup(opts)
		first:startup()
		assert.same({ "Example tools are available for this PC. Install them?\n\n"
			.. "Lunar restarts once after a Windows administrator prompt.", "Install", "Not now" }, log.alarm)
		assert.equal(1, saves)
		assert.equal(1, discards)
		local second, log2 = setup(opts)
		second:startup()
		assert.equal(0, log2.prompts)
		assert.equal(1, stages)
		second:checkNow()
		assert.equal(1, log2.prompts)
		assert.equal(2, stages)
	end)

	it("reports an unreachable known pack in the status tooltip without a startup dialog", function()
		local lookup = OrgSources.lookup
		finally(function() OrgSources.lookup = lookup end)
		OrgSources.lookup = function() return "example", [[\\files.example.test\packs\example]] end
		local check, log = setup({ latest = "1.9.8", pack_discovery = { domain_sid = "sid" },
			pack_api = { check = function(_, _, _, _, done) done({ status = "unavailable", reason = "Share offline" }) end } })
		check:startup()
		assert.same({}, log.messages)
		assert.equal(0, log.prompts)
		assert.truthy(log.tip:find("Share offline", 1, true))
	end)
end)
