-- scripts/ui_fixtures_net.lua -- sample data for the Device Tool and Scan Tool pages, for
-- scripts/ui_fixtures.lua. Same rules as that file: dev builds only, never packaged, and
-- everything here is made up. Addresses come from the documentation range (RFC 5737) and
-- host names from example.test.
--
-- The Server and Review pages run for real against a canned server: the fixture stands in
-- for the host's HTTP and secrets, so what's on screen is what those pages really draw.
local cjson = require("cjson")
local M = {}

local SYSTEM = [[{"@odata.context":"/redfish/v1/$metadata#ComputerSystem.ComputerSystem","@odata.id":"/redfish/v1/Systems/1/","@odata.type":"#ComputerSystem.v1_17_0.ComputerSystem","Id":"1","Name":"Computer System","HostName":"bench-07.example.test","Manufacturer":"Example Corp","Model":"Example DL380 Gen11","SerialNumber":"EXAMPLE0042","SKU":"P00000-B21","PowerState":"On","BiosVersion":"U54 v2.10 (08/14/2026)","IndicatorLED":"Off","MemorySummary":{"TotalSystemMemoryGiB":512,"Status":{"HealthRollup":"OK"}},"ProcessorSummary":{"Count":2,"Model":"Example Xeon 6430","Status":{"HealthRollup":"OK"}},"Status":{"Health":"OK","State":"Enabled"},"Boot":{"BootSourceOverrideEnabled":"Disabled","BootSourceOverrideTarget":"None"},"Bios":{"@odata.id":"/redfish/v1/Systems/1/Bios/"},"EthernetInterfaces":{"@odata.id":"/redfish/v1/Systems/1/EthernetInterfaces/"},"LogServices":{"@odata.id":"/redfish/v1/Systems/1/LogServices/"},"Memory":{"@odata.id":"/redfish/v1/Systems/1/Memory/"},"NetworkInterfaces":{"@odata.id":"/redfish/v1/Systems/1/NetworkInterfaces/"},"Processors":{"@odata.id":"/redfish/v1/Systems/1/Processors/"},"SecureBoot":{"@odata.id":"/redfish/v1/Systems/1/SecureBoot/"},"Storage":{"@odata.id":"/redfish/v1/Systems/1/Storage/"},"Actions":{"#ComputerSystem.Reset":{"target":"/redfish/v1/Systems/1/Actions/ComputerSystem.Reset/","ResetType@Redfish.AllowableValues":["On","ForceOff","ForceRestart","Nmi","PushPowerButton"]}}}]]

-- forward: stands in for the host once the canned server below is defined
local stand_in

function M.device_tool(page)
	if os.getenv("LUNAR_FIXTURE_DEVICE_ACTIONS") then page.actions.flat_action(page.actions) end
	page.show({
		address = "192.0.2.10", user = "admin", generation = "Device 6",
		uri = "/redfish/v1/Systems/1/", body = SYSTEM, task = os.getenv("LUNAR_FIXTURE_DEVICE_TASK"),
		method = os.getenv("LUNAR_FIXTURE_DEVICE_METHOD"),
	})
end

local function item(path, state, reason)
	return { type = "item", id = path, state = state, reason = reason }
end

function M.scan(page)
	stand_in(rawget(_G, "LUNAR_DEV_SHELL").host)
	page.show({
		release = "675.30", share = [[\\share.example.test\OfficialComponents]],
		status = "Preview of 675.30 finished: 11 to scan, 3 skipped, 2 to review.",
		events = {
			item("firmware/ssa_675.30_ctrl.bin", "kept"),
			item("firmware/ssa_675.30_boot.bin", "kept"),
			item("firmware/ssa_675.30_cpld.bin", "kept"),
			item("drivers/smartpqi-2.1.30/smartpqi.ko", "kept"),
			item("drivers/smartpqi-2.1.30/smartpqi.sys", "kept"),
			item("tools/arcconf-4.21/arcconf", "kept"),
			item("tools/arcconf-4.21/arcconf.exe", "kept"),
			item("tools/ssacli-6.45/ssacli", "kept"),
			item("tools/ssacli-6.45/ssacli.exe", "kept"),
			item("tools/ssaducli-6.45/ssaducli", "kept"),
			item("sdk/maxview-4.21/maxview.jar", "kept"),
			item("docs/release_notes.pdf", "skipped", "documentation"),
			item("docs/readme.txt", "skipped", "documentation"),
			item("logs/build.log", "skipped", "build output"),
			item("firmware/ssa_675.30_new_ctrl", "unrecognized", "no matching project rule"),
			item("vendor/bundle.tar", "unrecognized", "no matching project rule"),
			{ type = "result", ok = true, summary = "11 to scan", data = {
				needs_review = { "firmware/ssa_675.30_new_ctrl", "vendor/bundle.tar" },
				inventory_sha256 = "fixture",
			} },
		},
	})
end

-- The canned scan server --------------------------------------------------------------
local NOW = os.time()
local HOUR = 3600

local function log_lines()
	local lines = {}
	for i, text in ipairs({ "collect started", "found 16 items on the share", "packaged firmware.zip (41.2 MB)",
		"packaged tools.zip (63.0 MB)", "uploaded firmware.zip",
		"uploaded tools.zip", "firmware.zip scanned: 2 components, 0 critical",
		"tools.zip scanned: 6 components, 1 critical",
		"run finished" }) do
		lines[i] = cjson.encode({ ts = os.date("%H:%M:%S", NOW - 40 * 60 + i * 73), kind = "scancli", message = text })
	end
	return table.concat(lines, "\n")
end

local RUNS = {
	{ id = 42, trigger = "schedule", state = "ok", created_at = NOW - 40 * 60, finished_at = NOW - 19 * 60,
	  summary = "1 release scanned", releases = { "675.30" } },
	{ id = 41, trigger = "manual", state = "failed", created_at = NOW - 26 * HOUR, finished_at = NOW - 25 * HOUR,
	  summary = "upload failed", releases = { "675.30" } },
	{ id = 40, trigger = "schedule", state = "ok", created_at = NOW - 50 * HOUR, finished_at = NOW - 49 * HOUR,
	  summary = "1 release scanned", releases = { "675.20" } },
	{ id = 39, trigger = "schedule", state = "ok", created_at = NOW - 74 * HOUR, finished_at = NOW - 73 * HOUR,
	  summary = "1 release scanned", releases = { "675.10" } },
	{ id = 38, trigger = "manual", state = "abandoned", created_at = NOW - 98 * HOUR, finished_at = NOW - 97 * HOUR,
	  summary = "the server stopped during the run", releases = { "675.10" } },
}

-- Which vulnerabilities each component has open, worst first, as the review list names them:
-- `critical`, then `high`, `medium` and `low` of them. The server names every one up to 500, so a
-- component's counts are its names; libxml2 alone has more, and shows a list cut short.
local OPEN = {
	r1 = { "CVE-2026-0001", "CVE-2026-0002", "CVE-2026-0003", "BDSA-2026-0004", "CVE-2026-0005", "CVE-2026-0006",
		"CVE-2026-0070", "CVE-2026-0071", "CVE-2026-0072" },
	r2 = { "CVE-2026-0010", "CVE-2026-0011" }, r3 = { "CVE-2026-0020", "CVE-2026-0021", "CVE-2026-0022", "CVE-2026-0023" },
	r4 = { "CVE-2026-0003", "CVE-2026-0030", "CVE-2026-0031" }, r5 = { "CVE-2026-0040", "CVE-2026-0041" },
	r6 = { "CVE-2026-0050" }, r7 = { "CVE-2026-0060" },
}
for i = #OPEN.r5 + 1, 500 do OPEN.r5[i] = string.format("CVE-2025-%04d", 1000 + i) end

local function review_item(id, component, version, source, sev, match, status)
	local names, rated, st = {}, {}, status or "NEW"
	local critical, high, medium, low = sev[1] or 0, sev[2] or 0, sev[3] or 0, sev[4] or 0
	for i, n in ipairs(OPEN[id] or {}) do
		names[n] = st
		rated[n] = i <= critical and "CRITICAL" or i <= critical + high and "HIGH" or i <= critical + high + medium and "MEDIUM" or "LOW"
	end
	local open = critical + high + medium + low
	local function from(which)
		return (source == which or source == "both") and { open_vulns = names, open_severity = rated, open = open,
			open_vulns_truncated = open > #(OPEN[id] or {}) or nil } or nil
	end
	local hub = from("hub")
	if hub then hub.files = { "tools/" .. component .. "/lib" .. component .. ".so" } end
	return { id = id, component = component, version = version, source = source, kind = match and "match" or "vuln",
		match_type = match, counts = { critical = critical, high = high, medium = medium, low = low },
		statuses = { [st] = open }, open = open, hub = hub, scan = from("scan") }
end

local REVIEWS = {
	review_item("r1", "openssl", "1.1.1k", "both", { 2, 4, 2, 1 }),
	review_item("r2", "zlib", "1.3.1", "both", { 0, 0, 1, 1 }, nil, "IGNORED"),
	review_item("r3", "busybox", "1.33.0", "scan", { 1, 0, 2, 1 }),
	review_item("r4", "curl", "7.79.1", "both", { 0, 3 }),
	review_item("r5", "libxml2", "2.9.10", "hub", { 0, 2, 400, 210 }),
	review_item("r6", "sqlite", "3.34.0", "hub", { 0, 1 }),
	review_item("r7", "expat", "2.2.9", "scan", { 0, 1 }),
	review_item("r8", "libarchive", "3.5.1", "scan", {}, "UNKNOWN_VERSION"),
	review_item("r9", "vendor-blob", "", "scan", {}, "UNMATCHED"),
}

local function review_detail(id)
	local found = REVIEWS[1]
	for _, r in ipairs(REVIEWS) do if r.id == id then found = r end end
	return { item = found, refreshing = false,
		hub = {
			vulnerabilities = {
				{ name = "CVE-2026-0001", severity = "CRITICAL", score = 9.8, status = "NEW", cwe = 787,
				  description = "A buffer overflow in the X.509 name parser lets a crafted certificate write past the end of a heap buffer.",
				  solution = "Upgrade to 1.1.1w or later." },
				{ name = "CVE-2026-0002", severity = "CRITICAL", score = 9.1, status = "NEW", cwe = 125,
				  description = "An out-of-bounds read in the record layer." },
				{ name = "CVE-2026-0003", severity = "HIGH", score = 7.5, status = "NEW",
				  description = "A denial of service through crafted ASN.1 input." },
				{ name = "BDSA-2026-0004", severity = "HIGH", score = 7.4, status = "NEW",
				  description = "A timing side channel in RSA decryption." },
			},
			upgrade_guidance = {
				short_term = { version = "1.1.1w", remaining_risk = { critical = 0, high = 1, medium = 3, low = 2 } },
				long_term = { version = "3.0.13", remaining_risk = { critical = 0, high = 0, medium = 0, low = 1 } },
			},
			files = { "tools/ssacli-6.45/libcrypto.so.1.1", "tools/arcconf-4.21/libssl.so.1.1" },
		},
		scan = { scans = { { product_id = 1042, scan = "tools.zip", verdict = "vulnerable", latest_version = "3.0.13",
			detected_versions = { "1.1.1k" }, objects = { "tools/ssacli-6.45/libcrypto.so.1.1" },
			vulnerabilities = { { cve = "CVE-2026-0001", severity = "CRITICAL", score = 9.8, triaged = false, exact = true,
				summary = "Buffer overflow in the X.509 name parser" } } } } },
	}
end

-- The SR's components, one in every state.
local function component(id, name, version, state, license, sev, projects, extra)
	local where, open = {}, 0
	for i, p in ipairs(projects) do where[i] = { project = p, state = state, files = 2 + i, match_types = { "FILE_EXACT" } } end
	for _, n in pairs(sev or {}) do open = open + n end
	local out = { id = id, component = name, version = version, state = state, license = license, license_family = "PERMISSIVE",
		policy = "NOT_IN_VIOLATION", counts = sev, open = open, projects = where, attention = {}, released_on = "2025-03-01T00:00:00Z" }
	for k, v in pairs(extra or {}) do out[k] = v end
	return out
end
local PROJECTS = { "tools-binaries", "tools-linux", "tools-windows" }
local COMPONENTS = {
	component("k1", "openssl", "1.1.1k", "included", "OpenSSL", { critical = 2, high = 4, medium = 2, low = 1 }, PROJECTS),
	component("k2", "busybox", "1.33.0", "scan_only", "GPL-2.0", { critical = 1, medium = 2, low = 1 }, {},
		{ attention = { "not_in_hub" }, scan = { open = 4, objects = 3, releases = { "675.30" }, products = { 1042 } } }),
	component("k3", "curl", "7.79.1", "included", "curl", { high = 3, low = 1 }, { "tools-linux" },
		{ attention = { "policy" }, policy = "IN_VIOLATION" }),
	component("k4", "zlib", "1.3.1", "ignored", "Zlib", { medium = 1, low = 1 }, { "tools-binaries" },
		{ scan = { open = 2, objects = 4, releases = { "675.30" }, products = { 1042 } } }),
	component("k8", "libxml2", "2.9.10", "included", "MIT", { high = 2, medium = 400, low = 210 }, { "tools-binaries" }),
	component("k9", "sqlite", "3.34.0", "included", "Public Domain", { medium = 1 }, { "tools-linux" }),
	component("k10", "expat", "2.2.9", "scan_only", "MIT", { high = 1 }, {},
		{ attention = { "not_in_hub" }, scan = { open = 1, objects = 1, releases = { "675.30" }, products = { 1042 } } }),
	component("k5", "jquery", "3.7.1", "included", "MIT", {}, PROJECTS),
	component("k6", "vkthread", "2.0.3", "ignored", "MIT", {}, PROJECTS),
	component("k7", "Feather Icons", "4.28.0", "snippet", nil, nil, { "tools-linux", "tools-windows" }),
}
local function components()
	local projects = {}
	for i, p in ipairs(PROJECTS) do
		projects[i] = { project = p, state = "ok", included = 1, errors = {}, href = "https://hub.example.com/api/projects/a" .. i .. "/versions/b1" }
	end
	return { items = COMPONENTS, projects = projects, scan = { state = "ok" }, partial = false, refreshing = false,
		cached_at = NOW - 3 * 60, totals = { states = { included = 5, ignored = 2, snippet = 1, scan_only = 2 },
			-- what counts: the ignored zlib's two are left out
			severity = { critical = 3, high = 10, medium = 406, low = 213 }, vulnerable = 5, needs_attention = 3,
			policy_violations = 1, snippets_unnamed = 0 } }
end
-- What the Hub knows of a component, as many of each severity as its counts say. curl's other Hub
-- project counts three more than the review list names. A component only SCAN found has none here.
local HUB_VULNS = { k1 = {
	{ name = "CVE-2026-0001", severity = "critical", score = 9.8, description = "A buffer overflow in the X.509 name parser." },
	{ name = "CVE-2026-0002", severity = "critical", score = 9.1, description = "An out-of-bounds read in the record layer." },
	{ name = "CVE-2026-0003", severity = "high", score = 7.5, description = "A denial of service through crafted ASN.1 input." },
	{ name = "BDSA-2026-0004", severity = "high", score = 7.4, description = "A timing side channel in RSA decryption." },
	{ name = "CVE-2026-0005", severity = "high", score = 7.2, description = "A use after free when a session is resumed." },
	{ name = "CVE-2026-0006", severity = "high", score = 7.1, description = "A null pointer dereference in PKCS#7 parsing." },
	{ name = "CVE-2026-0070", severity = "medium", score = 5.9, description = "A certificate check accepts an expired intermediate." },
	{ name = "CVE-2026-0071", severity = "medium", score = 5.5, description = "CPU consumption in the checksum routines when the length is attacker controlled." },
	{ name = "CVE-2026-0072", severity = "low", score = 3.1, description = "A buffer overflow in a demonstration utility. The library itself isn't affected." },
}, k3 = {
	{ name = "CVE-2026-0003", severity = "high", score = 7.5, description = "A denial of service through crafted ASN.1 input." },
	{ name = "CVE-2026-0030", severity = "high", score = 7.4, description = "A redirect can send a credential to another host." },
	{ name = "CVE-2026-0031", severity = "high", score = 7.1, description = "A heap overflow in the SOCKS5 handshake with a long host name." },
	{ name = "CVE-2026-0032", severity = "medium", score = 5.9, description = "A cookie can outlive the path it was set for." },
	{ name = "CVE-2026-0033", severity = "medium", score = 5.3, description = "A reused connection can ignore a changed TLS option." },
	{ name = "CVE-2026-0034", severity = "low", score = 3.7, description = "A double free when a protocol is disabled at run time." },
}, k4 = {
	{ name = "CVE-2026-0010", severity = "medium", score = 5.5, description = "CPU consumption in the checksum routines when the length is attacker controlled." },
	{ name = "CVE-2026-0011", severity = "low", score = 3.1, description = "A buffer overflow in a demonstration utility. The library itself isn't affected." },
} }
-- What only SCAN has for busybox, as its scan names it.
local BUSYBOX = {
	{ cve = "CVE-2026-0020", severity = "CRITICAL", score = 9.8, exact = true, summary = "A command injection in a shell built-in" },
	{ cve = "CVE-2026-0021", severity = "MEDIUM", score = 6.1, exact = true, summary = "An out-of-bounds read while unpacking an archive" },
	{ cve = "CVE-2026-0022", severity = "MEDIUM", score = 5.5, exact = true, summary = "A crash on a malformed awk program" },
	{ cve = "CVE-2026-0023", severity = "LOW", score = 3.3, exact = true, summary = "A terminal escape sequence in a file name" },
}
local function component_detail(id)
	local found = HUB_VULNS[id] or {}
	return { item = { id = id }, errors = {}, refreshing = false, total_vulnerabilities = #found, vulnerabilities = found,
		comments = id == "k4" and { { text = "Only the demonstration utility is affected, and we don't build it.", user = "reviewer",
			at = "2026-01-12T21:06:11Z", project = "tools-binaries" } } or {},
		scan = id == "k2" and { scans = { { product_id = 1042, scan = "tools.zip", vulnerabilities = BUSYBOX } } } or nil,
		upgrade_guidance = id == "k1" and { short_term = { version = "1.1.1w" }, long_term = { version = "3.0.13" } } or nil,
		files = { { project = "tools-binaries", path = "/bin/ssacli" }, { project = "tools-binaries", path = "/bin/ssaducli" } } }
end

local function route(path, url)
	if path == "/health" then
		return { ok = true, busy = false, next_run_at = NOW + 5 * HOUR, poll_hours = 6, dry_run = false,
			last_listing = { at = NOW - HOUR, summary = "4 release(s), 3 settled" },
			scan_token = true, hub_token = true, awaiting_approval = { "675.40" }, waiting = { "675.50" } }
	elseif path == "/imports" then
		return { imports = {
			{ id = 7, release = "675.20", hub_version = "SR4.2.4", state = "ok", dry_run = false, created_at = NOW - 9 * 86400,
			  finished_at = NOW - 9 * 86400 + 300 },
			{ id = 8, release = "675.30", hub_version = "SR4.2.4", state = "ok", dry_run = true, created_at = NOW - 2 * HOUR },
		} }
	elseif path == "/imports/7" then
		-- the record of a finished import: what each scan it sent held
		local function part(name, version, zip) return { name = name, version = version, zip = zip, state = "resolved" } end
		return { id = 7, release = "675.20", hub_version = "SR4.2.4", state = "ok", dry_run = false, result = {
			hub_project = "tools-binaries", hub_version = "SR4.2.4",
			zips = { { zip = "tools.zip", code_location = "scan/675.20/tools.zip" }, { zip = "firmware.zip", code_location = "scan/675.20/firmware.zip" } },
			components = { part("openssl", "1.1.1k", "tools.zip"), part("busybox", "1.33.0", "tools.zip"), part("curl", "7.79.1", "tools.zip"),
				part("expat", "2.2.9", "tools.zip"), part("libpng", "1.6.37", "tools.zip"), part("lz4", "1.9.3", "tools.zip"),
				part("FreeRTOS", "10.4.3", "firmware.zip"), part("lwIP", "2.1.2", "firmware.zip") } } }
	elseif path == "/decisions" then
		local all = {
			{ id = 11, kind = "vuln", subject = "CVE-2026-0003", component = "curl", component_version = "7.79.1",
			  hub_version = "SR4.2.4", status = "not_affected", reviewer = "reviewer", write_state = "needs_role",
			  justification = "The vulnerable parser is not compiled into our build.", created_at = NOW - 86400 },
			{ id = 12, kind = "vuln", subject = "CVE-2026-0050", component = "sqlite", component_version = "3.34.0",
			  hub_version = "SR4.2.4", status = "patched", reviewer = "reviewer", write_state = "written",
			  justification = "Backported the upstream fix.", created_at = NOW - 86400 },
			{ id = 5, kind = "vuln", subject = "CVE-2026-0010", component = "zlib", component_version = "1.3.1",
			  hub_version = "SR4.2.3", status = "not_affected", reviewer = "reviewer", write_state = "written",
			  justification = "Inflate path unused in firmware.", created_at = NOW - 40 * 86400 },
		}
		local sr, list = url:match("hub_version=([%w%.]+)"), {}
		for _, d in ipairs(all) do if not sr or d.hub_version == sr then list[#list + 1] = d end end
		return { decisions = list }
	elseif path == "/signoff" then
		return { hub_version = "SR4.2.4", clear = false, reason = "reviews or approvals remain",
			-- every open vulnerability of the review list, named or not, less the two with a decision
			remaining = { vulnerabilities = 630, matches = 2, releases_awaiting = 1 }, signoffs = {} }
	elseif path == "/rules" then
		return { source = "server", sha256 = "3f2a9c0d1e7b44aa", text = "{}",
			history = { { id = 3, reviewer = "reviewer", note = "Skip the new docs folder", created_at = NOW - 5 * 86400 } } }
	elseif path == "/releases/675.40/diff" then
		-- the reasons and the inventory lines as schedule.diff writes them
		return { release = "675.40", previous = "675.30",
			reasons = { "new inventory paths or decisions", "unrecognized items need review" },
			added = { "tools/arcconf-4.22/arcconf.sig", "vendor/bundle.tar" }, removed = { "docs/readme.txt" },
			changed = { "firmware/ssa_675.40_ctrl.bin" }, unchanged = 12, needs_review = { "vendor/bundle.tar" },
			previous_text = "kept\tfirmware/ssa_#_ctrl.bin\nskipped\tdocs/readme.txt",
			current_text = "kept\tfirmware/ssa_#_ctrl.bin\nkept\ttools/arcconf-#/arcconf.sig\nunrecognized\tvendor/bundle.tar",
			inventory_sha256 = "fixture" }
	elseif path == "/releases" then
		return { releases = {
			{ release = "675.30", state = "done", done_run = 42, summary = "2 zips" },
			{ release = "675.20", state = "done", done_run = 40, summary = "2 zips" },
			{ release = "675.10", state = "dry_ok", summary = "dry run" },
		}, on_share = { { release = "675.40", settled = false }, { release = "675.30", settled = true },
			{ release = "675.20", settled = true }, { release = "675.10", settled = true } }, settling = { "675.40" } }
	elseif path == "/runs" then
		return { runs = RUNS }
	elseif path == "/hub-versions" then
		return { versions = { { name = "SR4.2.4", phase = "RELEASED" }, { name = "SR4.2.3", phase = "RELEASED" },
			{ name = "SR4.3.0", phase = "DEVELOPMENT" } }, refreshing = false }
	elseif path == "/components" then
		return components()
	elseif path == "/reviews" then
		return { items = REVIEWS, cached_at = NOW - 3 * 60, refreshing = false }
	end
	local part = path:match("^/components/(.+)$")
	if part then return component_detail(part) end
	local review = path:match("^/reviews/(.+)$")
	if review then return review_detail(review) end
	if path:match("/log/") then return nil, log_lines() end
	local run = tonumber(path:match("^/runs/(%d+)$"))
	for _, r in ipairs(RUNS) do
		if r.id == run then
			local out = {}
			for k, v in pairs(r) do out[k] = v end
			out.releases = {}
			for i, name in ipairs(r.releases) do
				out.releases[i] = { release = name, state = r.state, summary = r.summary }
			end
			return out
		end
	end
	return {}
end

-- Pages keep calling the host after a fixture has run, so these stay in place.
stand_in = function(host)
	if host.fixture_server then return end
	host.fixture_server = true
	host.getSecret = function() return "fixture" end
	host.http = function(_, req, callback)
		local data, raw = route(req.url:match("/ext/scantool(/[^?]*)"), req.url)
		callback({ status = 200, headers = {}, body = raw or cjson.encode(data) })
	end
end

function M.server(page)
	stand_in(rawget(_G, "LUNAR_DEV_SHELL").host)
	page.refresh()
end

function M.review(page)
	stand_in(rawget(_G, "LUNAR_DEV_SHELL").host)
	page.refresh()
end

return M
