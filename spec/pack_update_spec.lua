local cjson = require("cjson")
local OrgProfile = require("core.lib.OrgProfile")
local OrgSources = require("core.lib.OrgSources")
local PackInstall = require("core.lib.PackInstall")
local PackSource = require("core.lib.PackSource")
local PackUpdate = require("core.lib.PackUpdate")
local Path = require("core.platform.path")

local SOURCE = [[\\pack-server\tools\example]]

local function manifest(overrides)
	local data = { schema = 1, id = "example", version = 3, file = "example-3.zip", sha256 = ("A"):rep(64),
		size = 1024, min_lunar = "1.8.0", published_at = "2026-12-03T14:12:09.123Z" }
	for key, value in pairs(overrides or {}) do data[key] = value end
	return data
end

local function profile(source, version, trusted)
	return OrgProfile.validate({ schema = 1, id = "example", name = "Example", version = version,
		update = source and { source = source, ignored = true } or nil }, "example", { trusted = trusted })
end

describe("organization pack sources", function()
	it("only exposes updates from trusted installed profiles and defaults the version to zero", function()
		assert.equal(0, profile(nil, nil, true).version)
		assert.same({ source = SOURCE }, profile(SOURCE .. "\\", 3, true).update)
		assert.equal(3, profile(SOURCE, 3, true).version)
		assert.is_nil(profile(SOURCE, 3, false).update)
	end)
	it("validates version and the location without changing unknown-key handling", function()
		assert.equal("https://example.org:8443/packs", profile("HTTPS://example.org:8443/packs/", 3, true).update.source)
		for _, location in ipairs({ "", "http://example.org/packs", "file:///packs", [[C:\packs]], [[\\server]], [[\\?\C:\x]],
			[[\\server\\share]], [[\\server\share\..\x]], "https://", "https:///packs", "https://user@example.org/packs",
			"https://example.org/packs?token=x", "https://example.org/packs#fragment", "https://example.org:70000/packs" }) do
			assert.is_nil(PackSource.parse(location), location)
			assert.is_nil((profile(location, 3, true)), location)
		end
		assert.is_nil((profile(SOURCE, -1, true)))
		assert.is_nil((profile(SOURCE, 2.5, true)))
		assert.is_nil((profile(SOURCE, "3", true)))
	end)
end)

describe("organization pack manifest", function()
	it("pins id, filename, digest, size and compatibility metadata", function()
		assert.equal(("a"):rep(64), PackUpdate.validate_manifest(manifest(), "example").sha256)
		assert.is_nil((PackUpdate.validate_manifest(manifest(), "other")))
		for _, fields in ipairs({ { schema = "1" }, { id = "../bad" }, { id = "con" }, { version = "3" },
			{ version = 2.5 }, { file = "../example-3.zip" }, { file = "example-2.zip" }, { file = "C:example-3.zip" },
			{ sha256 = ("X"):rep(64) }, { sha256 = "a" }, { size = 0 }, { size = 1.5 },
			{ size = PackUpdate.MAX_ZIP + 1 }, { min_lunar = "latest" }, { published_at = "2026-02-29T00:00:00Z" } }) do
			assert.is_nil((PackUpdate.validate_manifest(manifest(fields))), cjson.encode(fields))
		end
	end)
	it("never downgrades, and checks min_lunar against the running core version", function()
		local body = cjson.encode(manifest())
		assert.equal("available", PackUpdate.evaluate(body, "example", 2, "1.10.0").status)
		assert.equal("available", PackUpdate.evaluate(body, nil, nil, "1.8").status)
		assert.equal("up_to_date", PackUpdate.evaluate(body, "example", 3, "1.8.0").status)
		assert.equal("up_to_date", PackUpdate.evaluate(body, "example", 4, "1.8.0").status)
		assert.equal("min_lunar", PackUpdate.evaluate(body, "example", 2, "1.7.0").code)
		assert.equal("unavailable", PackUpdate.evaluate("[1,2,3]", "example", 2, "1.9.0").status)
		assert.equal("unavailable", PackUpdate.evaluate("{", "example", 2, "1.9.0").status)
	end)
	it("settles a deferred check, preserves Windows access denial, and handles timeout and Linux", function()
		local finish, result
		local opts = { platform = "windows", installed_id = "example", backend = { read_manifest = function(_, folder, done)
			assert.equal(SOURCE, folder.location)
			finish = done
			return {}
		end } }
		local function check()
			result = nil
			return PackUpdate.check(SOURCE, 2, "1.8.0", opts, function(res) result = res end)
		end
		assert.is_table(check())
		assert.is_nil(result)
		finish(nil, "Access is denied", "access_denied")
		assert.same({ status = "unavailable", reason = "Access is denied", code = "access_denied", server = "pack-server" }, result)
		check()
		finish(nil, "Timed out", "timeout")
		assert.equal("timeout", result.code)
		assert.is_nil(result.server)
		check()
		finish(cjson.encode(manifest()))
		assert.equal("available", result.status)
		assert.is_false(result.bootstrap)
		assert.equal(SOURCE, result.source)
		opts.platform = "linux"
		check()
		assert.equal("unsupported", result.code)
	end)
end)

local function entry(name, attrs, size)
	return { name = name, attrs = attrs or 0, size = size or 1 }
end

local function listing()
	return { entry("profile.json"), entry("extensions/plugin.lua"), entry("assets/", 0x41ed0000, 0), entry("certs/root.crt") }
end

describe("organization pack archive listing", function()
	it("accepts runtime files with either implicit or explicit directories", function()
		assert.is_true(PackInstall.validate_listing(listing()))
		local entries = listing()
		entries[#entries + 1] = entry("extensions/", 0, 0)
		assert.is_true(PackInstall.validate_listing(entries))
	end)
	it("rejects traversal, links, special files, off-contract entries and collisions", function()
		for _, bad in ipairs({ entry("/extensions/tool.lua"), entry("C:/extensions/tool.lua"), entry("extensions/../tool.lua"),
			entry("extensions\\tool.lua"), entry("extensions/./tool.lua"), entry("extensions/a.lua:stream"), entry("extensions/aux.lua"),
			entry("extensions/a./tool.lua"), entry("extensions/a\n.lua"), entry("extensions/link", 0xa1ff0000),
			entry("assets/link", 0x400), entry("extensions/pipe", 0x10000000), entry("policy.json"), entry(".git/config"),
			entry("extensions/PLUGIN.LUA"), entry("extensions/plugin.lua/tool.lua"), entry("assets", 0),
			entry("assets/big", 0, PackInstall.MAX_EXPANDED + 1) }) do
			local entries = listing()
			entries[#entries + 1] = bad
			assert.is_nil((PackInstall.validate_listing(entries)), bad.name)
		end
		assert.is_nil((PackInstall.validate_listing({ entry("assets/icon.svg") })))
	end)
end)

local function helper(bootstrap)
	local win = Path.new({ windows = true })
	local plan = assert(PackInstall.plan({ manifest = manifest(), bootstrap = bootstrap, source = SOURCE,
		install_origin = bootstrap and "manual" or nil,
		archive = [[C:\Cache\pack.zip]] }, "1.8.0", win, [[C:\ProgramData\Lunar Extension Host]]))
	local dirs, calls = { [plan.system] = true, [plan.root] = true }, {}
	if not bootstrap then dirs[plan.live] = true end
	local fs = {
		secure = function() return true end,
		secure_tree = function() return true end,
		exists = function(path) return dirs[path] end,
		lock = function() return function() calls[#calls + 1] = "unlock" end end,
		mkdir = function(path) dirs[path] = true; return true end,
		remove_tree = function(path) dirs[path] = nil; return true end,
		rename = function(from, to) dirs[from], dirs[to] = nil, true; return true end,
		verify_archive = function() calls[#calls + 1] = "verify"; return listing() end,
		extract = function() calls[#calls + 1] = "extract"; return true end,
		load = function(path, opts)
			assert.same({ trusted = true, dir_name = "example" }, opts)
			return { version = path == plan.live and 2 or 3, update = { source = SOURCE } }
		end,
	}
	return plan, fs, dirs, calls
end

describe("organization pack installation helper", function()
	it("verifies the exact built-in first-install source and accepts a manual source", function()
		local id, source = "example-org", [[\\files.example.test\packs\example-org]]
		local known = OrgSources.isKnownSource
		finally(function() OrgSources.isKnownSource = known end)
		OrgSources.isKnownSource = function(i, s) return i == id and s == source end
		local win = Path.new({ windows = true })
		local req = { manifest = manifest({ id = id, file = id .. "-3.zip" }), bootstrap = true,
			source = source, install_origin = "known_org" }
		local function plan() return PackInstall.plan(req, "1.9.0", win, [[C:\ProgramData\Lunar Extension Host]]) end
		assert.equal(source, assert(plan()).source)
		req.source = source .. "-elsewhere"
		assert.is_nil((plan()))
		req.source, req.manifest = source, manifest()
		assert.is_nil((plan()))
		req.source, req.install_origin = SOURCE, nil
		assert.is_nil((plan()))
		req.install_origin = "startup"
		assert.is_nil((plan()))
		req.install_origin = "manual"
		assert.equal(SOURCE, assert(plan()).source)
	end)
	it("plans destinations under profiles, checks compatibility and refuses unsafe ids", function()
		local plan = helper(true)
		assert.equal([[C:\ProgramData\Lunar Extension Host\profiles\example.installing]], plan.stage)
		assert.equal([[C:\ProgramData\Lunar Extension Host\profiles\example]], plan.live)
		local req = { manifest = manifest(), bootstrap = true, source = SOURCE }
		assert.is_nil((PackInstall.plan(req, "1.7.0")))
		req.manifest.id = "../example"
		assert.is_nil((PackInstall.plan(req, "1.8.0")))
	end)
	it("refuses a writable root before locking or reading the archive", function()
		local plan, fs, _, calls = helper(true)
		function fs.secure(path) return path ~= plan.root, "not admin-only" end
		assert.is_nil((PackInstall.apply(plan, fs)))
		assert.same({}, calls)
	end)
	it("validates a staged copy before swapping it in and deletes the previous copy afterwards", function()
		local plan, fs, dirs, calls = helper(false)
		assert.is_true(PackInstall.apply(plan, fs))
		assert.same({ "verify", "extract", "unlock" }, calls)
		assert.is_true(dirs[plan.live])
		assert.is_nil(dirs[plan.previous])
		assert.is_nil(dirs[plan.stage])
	end)
	it("preserves the active pack on a bad listing and restores it if the swap fails", function()
		local plan, fs, dirs, calls = helper(false)
		function fs.verify_archive() return { entry("policy.json") } end
		assert.is_nil((PackInstall.apply(plan, fs)))
		assert.same({ "unlock" }, calls)
		assert.is_true(dirs[plan.live])
		local next_plan, next_fs, next_dirs = helper(false)
		local rename = next_fs.rename
		function next_fs.rename(from, to)
			if from == next_plan.stage then return nil, "file locked" end
			return rename(from, to)
		end
		assert.same({ nil, "file locked" }, { PackInstall.apply(next_plan, next_fs) })
		assert.is_true(next_dirs[next_plan.live])
		assert.is_nil(next_dirs[next_plan.previous])
	end)
	it("refuses stale or wrong-source updates and bootstrap replacement", function()
		local plan, fs = helper(false)
		function fs.load() return { version = 3, update = { source = SOURCE } } end
		assert.is_nil((PackInstall.apply(plan, fs)))
		function fs.load() return { version = 1, update = { source = "https://example.org/other" } } end
		assert.is_nil((PackInstall.apply(plan, fs)))
		plan.bootstrap = true
		assert.is_nil((PackInstall.apply(plan, fs)))
	end)
end)

describe("elevated install file checks", function()
	it("reports existing folders and files without raising", function()
		-- lfs.symlinkattributes(path) with no request name raises on Windows for
		-- any existing path; that made every pack update fail.
		local fs = require("core.lib.PackUpdateHelper")._fs
		local dir = os.getenv("TEMP") or os.getenv("TMPDIR") or "/tmp"
		assert.is_true(fs.exists(dir))
		assert.is_true(fs.exists("spec/pack_update_spec.lua"))
		assert.is_false(fs.exists(dir .. "/lunar-no-such-path-" .. tostring(os.time())))
	end)
end)
