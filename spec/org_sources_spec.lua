local Sources = require("core.lib.OrgSources")
local platform = require("core.platform")

local SOURCE = [[\\files.example.test\packs\example]]
local SID = "\1\4\0\0\0\0\0\5\21\0\0\0one-two-thre"

describe("organization pack discovery", function()
	local real = { lookup = Sources.lookup, joined = platform.joined_domain }
	after_each(function() Sources.lookup, platform.joined_domain = real.lookup, real.joined end)

	it("opens an entry only with the SID of the domain it was made for", function()
		local entry, why = Sources.seal(SID, "example", SOURCE)
		if not platform.aes_gcm then
			assert.is_nil(entry); assert.truthy(why)
			return
		end
		assert(entry, why)
		assert.same({ "example", SOURCE }, { Sources.lookup(SID, { entry }) })
		assert.is_nil(Sources.lookup(SID:sub(1, -2) .. "f", { entry }))
		assert.is_nil(Sources.lookup(nil, { entry }))
		assert.is_nil(Sources.lookup("", { entry }))
		-- nothing readable, a fresh nonce each time, and the same length whatever is inside
		local again = assert(Sources.seal(SID, "x", [[\\a\b]]))
		assert.equal(#entry, #again)
		assert.are_not.equal(entry, Sources.seal(SID, "example", SOURCE))
		-- a changed entry is refused, not half read
		local flipped = entry:sub(1, -2) .. (entry:sub(-1) == "0" and "1" or "0")
		assert.is_nil(Sources.lookup(SID, { flipped, "zz", "" }))
		assert.same({ "example", SOURCE }, { Sources.lookup(SID, { flipped, entry }) })
	end)

	it("accepts only the pack and source of the domain Windows reports", function()
		platform.joined_domain = function() return "corp.example.test", SID end
		Sources.lookup = function(sid) if sid == SID then return "example", SOURCE end end
		assert.is_true(Sources.isKnownSource("example", SOURCE))
		assert.is_false(Sources.isKnownSource("other", SOURCE))
		assert.is_false(Sources.isKnownSource("example", SOURCE .. "-elsewhere"))
		platform.joined_domain = function() return nil end
		assert.is_false(Sources.isKnownSource("example", SOURCE))
	end)

	it("checks only for a matching org when the machine has no pack and policy permits it", function()
		Sources.lookup = function(sid) if sid == SID then return "example", SOURCE end end
		assert.is_nil(Sources.decide({ domain_sid = "another" }))
		local opts = { domain_sid = SID }
		assert.same({ kind = "check", id = "example", source = SOURCE }, Sources.decide(opts))
		opts.installed = true
		assert.is_nil(Sources.decide(opts))
		opts.installed, opts.policy = false, { org_pack_auto_install = false }
		assert.is_nil(Sources.decide(opts))
		opts.policy = { profile = "different" }
		assert.is_nil(Sources.decide(opts))
		opts.policy.profile = "example"
		assert.equal("check", Sources.decide(opts).kind)
	end)

	it("pins the manifest id and suppresses only the declined version during startup", function()
		Sources.lookup = function() return "example", SOURCE end
		local opts = { domain_sid = SID, manifest = { id = "other", version = 3 },
			declined = { example = { ["3"] = true } } }
		assert.is_nil(Sources.decide(opts))
		opts.manifest.id = "example"
		assert.is_nil(Sources.decide(opts))
		opts.requested = true
		assert.equal("offer", Sources.decide(opts).kind)
		opts.requested, opts.manifest.version = false, 4
		assert.equal("offer", Sources.decide(opts).kind)
	end)
end)
