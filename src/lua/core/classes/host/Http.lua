--- HTTP routes owned by registered extensions.
-- @module core.classes.host.Http
local Manifest = require("core.lib.ExtensionManifest")
local M = {}

--- Register an HTTP route for an extension that declares the required capabilities.
function M.addRoute(self, method, path, handler, opts, owner)
	local manifest = self._manifest_by_owner[owner]
	if not manifest or not Manifest.hasCapability(manifest, "http") then
		return nil, "addRoute requires a registered owner with http capability"
	end
	if self._stopping then return nil, "host is stopping" end
	if not self._http_server then return nil, "HTTP server disabled" end
	if opts ~= nil and type(opts) ~= "table" then return nil, "route options must be a table" end
	local public = opts and opts.public
	local trusted = self._org_http_by_owner[owner]
	if public and (public ~= true or not (trusted and trusted.public)) then
		return nil, "extension routes cannot be public without trusted org pack http-public capability"
	end
	if type(path) ~= "string" or path:sub(1, 1) ~= "/" or path:find("[%%?#\\%z%c]") then
		return nil, "route path must start with / and contain no escapes, query or fragment"
	end
	for part in path:gmatch("[^/]+") do
		if part == "." or part == ".." then return nil, "route path cannot contain dot components" end
	end
	local ok, route = pcall(self._http_server.route, self._http_server, method,
		"/ext/" .. manifest.id .. path, handler, { public = public == true })
	if not ok then return nil, tostring(route) end
	local rec = self:_record(owner)
	rec.http_routes = rec.http_routes or {}
	rec.http_routes[route] = true
	return route
end

local function token_store(self, owner)
	local trusted = self._org_http_by_owner[owner]
	if self.mode ~= "headless" or not (trusted and trusted.tokens) then
		return nil, "HTTP token management requires a trusted org pack owner with http-tokens capability in headless mode"
	end
	if self._stopping then return nil, "host is stopping" end
	local store = self._http_server and self._http_server.issued_tokens
	if not store then return nil, "issued HTTP token store unavailable" end
	return store, trusted.issuer
end

--- Issue or replace a token for an authorized owner.
function M.issueToken(self, name, owner)
	local store, issuer = token_store(self, owner)
	if not store then return nil, issuer end
	return store:issue(name, issuer)
end

--- Revoke an issued token for an authorized owner.
function M.revokeToken(self, name, owner)
	local store = token_store(self, owner)
	return store ~= nil and store:revoke(name)
end

--- List issued token metadata for an authorized owner.
function M.listTokens(self, owner)
	local store = token_store(self, owner)
	return store and store:list() or {}
end

--- Build a file response for an extension with HTTP capability.
function M.fileResponse(self, root, relative, opts, owner)
	local manifest = self._manifest_by_owner[owner]
	if not manifest or not Manifest.hasCapability(manifest, "http") then
		return nil, "fileResponse requires a registered owner with http capability"
	end
	if self._stopping then return nil, "host is stopping" end
	local ok, response = pcall(require("core.lib.HttpServer").fileResponse, root, relative, opts)
	if not ok then return nil, tostring(response) end
	return response
end

--- Remove a route owned by the extension.
function M.removeRoute(self, handle, owner)
	local rec = self._owners[owner]
	if not rec or not rec.http_routes or not rec.http_routes[handle] then return false end
	rec.http_routes[handle] = nil
	return self._http_server:unroute(handle)
end

--- Remove every route registered by the extension.
function M.removeOwned(self, owner)
	local rec = self._owners[owner]
	for route in pairs(rec and rec.http_routes or {}) do M.removeRoute(self, route, owner) end
end

return M
