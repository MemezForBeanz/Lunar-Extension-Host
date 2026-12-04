local Sources = require("core.lib.OrgSources")

describe("built-in organization pack discovery", function()
	local source = [[\\server.example\packs\orga]]

	it("matches joined DNS names case-insensitively at a label boundary", function()
		for _, name in ipairs({ "corp.example", "orga.example", "corp.orga.example.", "eng.us.corp.example" }) do
			assert.same({ "orga", source }, { Sources.lookup(name) })
		end
		for _, name in ipairs({ "ORGA", "myorga.example", "orga.example.example", "a..orga.example",
			".orga.example", " orga.example", "" }) do
			assert.is_nil(Sources.lookup(name))
		end
		assert.is_nil(Sources.lookup(nil))
	end)

	it("checks only for a matching org when the machine has no pack and policy permits it", function()
		local opts = { joined_domain = "corp.example" }
		assert.same({ kind = "check", id = "orga", source = source }, Sources.decide(opts))
		opts.installed = true
		assert.is_nil(Sources.decide(opts))
		opts.installed, opts.policy = false, { org_pack_auto_install = false }
		assert.is_nil(Sources.decide(opts))
		opts.policy = { profile = "different" }
		assert.is_nil(Sources.decide(opts))
		opts.policy.profile = "orga"
		assert.equal("check", Sources.decide(opts).kind)
	end)

	it("pins the manifest id and suppresses only the declined version during startup", function()
		local opts = { joined_domain = "orga.example", manifest = { id = "other", version = 3 },
			declined = { orga = { ["3"] = true } } }
		assert.is_nil(Sources.decide(opts))
		opts.manifest.id = "orga"
		assert.is_nil(Sources.decide(opts))
		opts.requested = true
		assert.equal("offer", Sources.decide(opts).kind)
		opts.requested, opts.manifest.version = false, 4
		assert.equal("offer", Sources.decide(opts).kind)
	end)
end)
