--- Built-in publishers for a first organization pack installation.
-- @module core.lib.OrgSources
local M = {}

-- Kept private so callers cannot change the built-in source list.
local organizations = {
	{ id = "microchip", domains = { "mchp-main.com", "microchip.com" },
		source = [[\\10.238.38.211\Users\HaydenP\Lunar-Host\packs\microchip]] },
}

--- Look up a joined DNS domain, matching whole labels, and return its pack id and source.
-- @tparam string domain The DNS name of the machine's joined domain.
-- @treturn string|nil Pack id when known.
-- @treturn string|nil Publisher source when known.
function M.lookup(domain)
	if type(domain) ~= "string" then return nil end
	domain = domain:lower():gsub("%.$", "")
	if domain:find("[^a-z0-9.%-]") or domain:find("..", 1, true) or domain:sub(1, 1) == "." then return nil end
	for _, org in ipairs(organizations) do
		for _, suffix in ipairs(org.domains) do
			if domain == suffix or domain:sub(-#suffix - 1) == "." .. suffix then return org.id, org.source end
		end
	end
end

--- Check whether the source is built in for this pack id.
-- @tparam string id Pack id.
-- @tparam string source Normalized publisher source.
-- @treturn boolean
function M.isKnownSource(id, source)
	for _, org in ipairs(organizations) do
		if org.id == id and org.source == source then return true end
	end
	return false
end

--- Decide whether to check a publisher or offer its pack once a manifest is available.
-- @tparam table opts Machine installation status (`installed`), trusted `policy`,
--   `joined_domain`, `declined` versions keyed by pack id and decimal version,
--   optional `manifest` and `requested` for Check for Updates.
-- @treturn table|nil Action with `kind` ("check" or "offer"), `id` and `source`,
--   or nil when no action is due.
function M.decide(opts)
	local policy = opts.policy or {}
	if opts.installed or policy.org_pack_auto_install == false then return nil end
	local id, source = M.lookup(opts.joined_domain)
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
