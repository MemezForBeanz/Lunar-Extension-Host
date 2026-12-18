--- Publishers offered for a first organization pack installation.
--
-- This file is public, so it names nobody. Each entry of `SEALED` is a pack id and its source,
-- encrypted with the SID of one Active Directory domain. Every PC joined to that domain has the SID
-- (a long random number that isn't in DNS or on any public page) and opens its own entry; to everyone
-- else the entry is noise. It is an address kept out of sight, not a credential: anyone inside the
-- domain can open it, and the share's own permissions still decide who can read the pack.
--
-- `scripts/seal-org-source.ps1` makes an entry, on a PC joined to the domain it is for.
-- @module core.lib.OrgSources
local cjson = require("cjson")
local platform = require("core.platform")
local M = {}

local SEALED = {
	"6e17e396bf9eb5fabc32b1ab1891d77005f5fca1be5abbb39ab78273c7d260e28ed3afaa16b295532315d5db3139040d4b647e04cae27a219fc67882d79c6b53d7a2d8e460ffe83d3e3ac4ed56c16dbd3146060570b2bce43fec61b1c81e22fb99efd1d78136d9978097e1b43d3d5bba4951a01e18992e0729f575f3bfda8d73966f678d4202dfd15d2c55c2177755dbc45d6f087fdd96f0af6cd1845383a23ae88a409ce9bef8222c215ff13849999f92390cdedc3e1decc4a45168a9ef28970d472de855901056da5412eb6a0658a34f51ecbe0f87ba219379ac8c072c8309cd698b124898334930461c701a7cc24eccbec5469a04c2b7c79435eff50242b8e2a5539e154f3c8b0930774beee564bf84982c3ce9cfe314fb9539e7",
}
local SIZE = 256   -- every entry is padded to this, so its length says nothing

local function key_for(sid) return platform.sha256("lunar-org-source-v1\0" .. sid) end

--- Encrypt one entry for the PCs of a domain.
-- @tparam string sid The domain's SID as raw bytes (`platform.joined_domain()`).
-- @tparam string id The pack's id.
-- @tparam string source Where the pack is published.
-- @treturn string|nil Hex text for `SEALED`.
-- @treturn string|nil Why not.
function M.seal(sid, id, source)
	local text = cjson.encode({ id = id, source = source })
	if #text > SIZE then return nil, "the source is too long" end
	local key, nonce = key_for(sid), platform.random_bytes(12)
	local data, tag
	if platform.aes_gcm and key and nonce then
		data, tag = platform.aes_gcm(key, nonce, text .. (" "):rep(SIZE - #text))
	end
	if not data then return nil, "encryption isn't available on this system" end
	return ((nonce .. tag .. data):gsub(".", function(c) return ("%02x"):format(c:byte()) end))
end

local function open(sid, entry)
	if not platform.aes_gcm or #entry ~= 2 * (28 + SIZE) or entry:find("%X") then return nil end
	local raw = entry:gsub("%x%x", function(h) return string.char(tonumber(h, 16)) end)
	local key = key_for(sid)
	local text = key and platform.aes_gcm(key, raw:sub(1, 12), raw:sub(29), raw:sub(13, 28))
	local ok, value = pcall(cjson.decode, text or "")
	if ok and type(value) == "table" and type(value.id) == "string" and type(value.source) == "string" then return value end
end

--- The pack this PC's domain publishes.
-- @tparam string|nil sid The joined domain's SID as raw bytes.
-- @tparam[opt] table entries Sealed entries, the built-in ones by default.
-- @treturn string|nil Pack id when known.
-- @treturn string|nil Publisher source when known.
function M.lookup(sid, entries)
	if type(sid) ~= "string" or sid == "" then return nil end
	for _, entry in ipairs(entries or SEALED) do
		local value = open(sid, entry)
		if value then return value.id, value.source end
	end
end

--- Check whether the source is the one this PC's domain publishes for this pack id.
-- Asks Windows for the domain itself: the elevated installer must not take the caller's word.
-- @tparam string id Pack id.
-- @tparam string source Normalized publisher source.
-- @treturn boolean
function M.isKnownSource(id, source)
	local _, sid = platform.joined_domain()
	local known_id, known_source = M.lookup(sid)
	return known_id ~= nil and known_id == id and known_source == source
end

--- Decide whether to check a publisher or offer its pack once a manifest is available.
-- @tparam table opts Machine installation status (`installed`), trusted `policy`,
--   `domain_sid`, `declined` versions keyed by pack id and decimal version,
--   optional `manifest` and `requested` for Check for Updates.
-- @treturn table|nil Action with `kind` ("check" or "offer"), `id` and `source`,
--   or nil when no action is due.
function M.decide(opts)
	local policy = opts.policy or {}
	if opts.installed or policy.org_pack_auto_install == false then return nil end
	local id, source = M.lookup(opts.domain_sid)
	if not id or (type(policy.profile) == "string" and policy.profile ~= id) then return nil end
	if not opts.manifest then return { kind = "check", id = id, source = source } end
	if opts.manifest.id ~= id then return nil end
	local versions = type(opts.declined) == "table" and opts.declined[id]
	if not opts.requested and type(versions) == "table" and versions[string.format("%.0f", opts.manifest.version)] == true then
		return nil
	end
	return { kind = "offer", id = id, source = source }
end

return M
