-- scripts/seal_org_source.lua -- see seal-org-source.ps1, which runs it.
package.path = "src/lua/?.lua;" .. package.path
local OrgSources = require("core.lib.OrgSources")
local id, source = assert(os.getenv("LUNAR_SEAL_ID")), assert(os.getenv("LUNAR_SEAL_SOURCE"))
assert(require("core.lib.OrgProfile").valid_id(id), "not a pack id: " .. id)
local parsed = assert(require("core.lib.PackSource").parse(source))
local domain, sid = require("core.platform").joined_domain()
assert(domain and sid, "this PC isn't joined to an Active Directory domain")
local entry = assert(OrgSources.seal(sid, id, parsed.location))
local got_id, got_source = OrgSources.lookup(sid, { entry })
assert(got_id == id and got_source == parsed.location, "the entry doesn't open again")
io.write(entry, "\n")
