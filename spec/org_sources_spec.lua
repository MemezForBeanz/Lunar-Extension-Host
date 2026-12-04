local Sources = require("core.lib.OrgSources")

describe("built-in organization pack discovery", function()
	local source = [[\\10.238.38.211\Users\HaydenP\Lunar-Host\packs\microchip]]

	it("matches joined DNS names case-insensitively at a label boundary", function()
		for _, name in ipairs({ "mchp-main.com", "MICROCHIP.COM", "corp.MicroChip.com.", "eng.us.mchp-main.com" }) do
			assert.same({ "microchip", source }, { Sources.lookup(name) })
		end
		for _, name in ipairs({ "MICROCHIP", "mymicrochip.com", "microchip.com.example", "a..microchip.com",
			".microchip.com", " microchip.com", "" }) do
			assert.is_nil(Sources.lookup(name))
		end
		assert.is_nil(Sources.lookup(nil))
	end)

	it("checks only for a matching org when the machine has no pack and policy permits it", function()
		local opts = { joined_domain = "mchp-main.com" }
		assert.same({ kind = "check", id = "microchip", source = source }, Sources.decide(opts))
		opts.installed = true
		assert.is_nil(Sources.decide(opts))
		opts.installed, opts.policy = false, { org_pack_auto_install = false }
		assert.is_nil(Sources.decide(opts))
		opts.policy = { profile = "different" }
		assert.is_nil(Sources.decide(opts))
		opts.policy.profile = "microchip"
		assert.equal("check", Sources.decide(opts).kind)
	end)

	it("pins the manifest id and suppresses only the declined version during startup", function()
		local opts = { joined_domain = "microchip.com", manifest = { id = "other", version = 3 },
			declined = { microchip = { ["3"] = true } } }
		assert.is_nil(Sources.decide(opts))
		opts.manifest.id = "microchip"
		assert.is_nil(Sources.decide(opts))
		opts.requested = true
		assert.equal("offer", Sources.decide(opts).kind)
		opts.requested, opts.manifest.version = false, 4
		assert.equal("offer", Sources.decide(opts).kind)
	end)
end)
