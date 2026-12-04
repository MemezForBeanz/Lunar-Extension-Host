local HttpTokens = require("core.lib.HttpTokens")
local json = require("cjson")
local lfs = require("lfs")
local platform = require("core.platform")

describe("issued HTTP token store", function()
	local file, state
	local admin = { secret = "operator" }

	local function read()
		local stream = assert(io.open(file, "rb"))
		local data = stream:read("*a")
		stream:close()
		return data
	end

	local function hex(bytes)
		return (bytes:gsub(".", function(byte) return ("%02x"):format(byte:byte()) end))
	end

	before_each(function()
		state = platform.path:join(lfs.currentdir(), ".issued-token-spec-" .. hex(assert(platform.random_bytes(8))))
		file = platform.path:join(state, "http-tokens-issued.json")
	end)

	after_each(function()
		os.remove(file)
		lfs.rmdir(state)
	end)

	it("uses SHA-256 and persists only digests and metadata with private permissions", function()
		assert.equal("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", hex(assert(platform.sha256("abc"))))
		local store, warning = HttpTokens.openIssued(state, admin)
		assert.is_nil(warning)
		assert.same({}, store:list())
		local token = assert(store:issue("device-1", "enrollment"))
		assert.matches("^[0-9a-f]+$", token)
		assert.equal(64, #token)
		assert.equal("device-1", store:authenticate(token))
		local data = read()
		assert.is_nil(data:find(token, 1, true))
		local digest = hex(assert(platform.sha256(token)))
		local listed = store:list()
		assert.same({ { name = "device-1", issuer = "enrollment", issued_at = listed[1].issued_at,
			sha256 = digest } }, json.decode(data))
		assert.same({ { name = "device-1", issuer = "enrollment", issued_at = listed[1].issued_at } }, listed)
		assert.is_number(listed[1].issued_at)
		if not platform.is_windows then assert.equal("rw-------", lfs.attributes(file, "permissions")) end
		local reloaded, problem = HttpTokens.openIssued(state, admin)
		assert.is_nil(problem)
		assert.equal("device-1", reloaded:authenticate(token))
		assert.same(listed, reloaded:list())
		for entry in lfs.dir(state) do
			assert.truthy(entry == "." or entry == ".." or entry == "http-tokens-issued.json", entry)
		end
	end)

	it("validates names, reserves admin names, and replaces and revokes immediately", function()
		local store = HttpTokens.openIssued(state, admin)
		for _, name in ipairs({ "", "../invalid", "with spaces", ("a"):rep(65), "operator" }) do
			assert.is_nil((store:issue(name, "ext")))
		end
		local old = assert(store:issue("device.1_a", "ext"))
		local fresh = assert(store:issue("device.1_a", "other"))
		assert.is_nil(store:authenticate(old))
		assert.equal("device.1_a", store:authenticate(fresh))
		assert.equal("other", store:list()[1].issuer)
		assert.is_true(store:revoke("device.1_a"))
		assert.is_nil(store:authenticate(fresh))
		assert.is_false(store:revoke("device.1_a"))
		assert.equal("[]", read())
		assert.same({}, HttpTokens.openIssued(state, admin):list())
	end)

	it("refuses broken records and preserves the file for inspection", function()
		assert(platform.mkdirs(state))
		for i, data in ipairs({ "{", "{}", '[{"name":"device","sha256":"bad"}]' }) do
			assert(platform.write_private_file(file, data, ".tmp-" .. i))
			local store, warning = HttpTokens.openIssued(state, admin)
			assert.matches("disabled", warning)
			assert.is_nil(store:authenticate(("a"):rep(64)))
			assert.is_nil((store:issue("fresh", "ext")))
			assert.is_false(store:revoke("device"))
			assert.same({}, store:list())
			assert.equal(data, read())
		end
	end)

	it("keeps the previous credential when atomic replacement fails", function()
		local store = HttpTokens.openIssued(state, admin)
		local old = assert(store:issue("device", "ext"))
		local before = read()
		local blocked = platform.path:join(state, "blocked")
		assert(lfs.mkdir(blocked))
		store.path = blocked
		local fresh, err = store:issue("device", "ext")
		lfs.rmdir(blocked)
		assert.is_nil(fresh)
		assert.is_string(err)
		assert.equal(before, read())
		assert.equal("device", store:authenticate(old))
	end)

	it("refuses a store file whose permissions are inherited or too broad", function()
		assert(platform.mkdirs(state))
		local stream = assert(io.open(file, "wb"))
		assert(stream:write("[]"))
		assert(stream:close())
		if not platform.is_windows then assert(platform.set_mode(file, tonumber("644", 8))) end
		local store, warning = HttpTokens.openIssued(state, admin)
		assert.matches("disabled", warning)
		assert.is_nil((store:issue("fresh", "ext")))
	end)

	it("ignores persisted names now reserved by the admin file", function()
		local store = HttpTokens.openIssued(state, {})
		local claimed = assert(store:issue("operator", "ext"))
		local other = assert(store:issue("device", "ext"))
		local reloaded, warning = HttpTokens.openIssued(state, admin)
		assert.matches("reserved", warning)
		assert.is_nil(reloaded:authenticate(claimed))
		assert.equal("device", reloaded:authenticate(other))
		assert.same({ "device" }, { reloaded:list()[1].name })
		assert.equal(1, #reloaded:list())
	end)
end)
