--- Talks to a Lunar Media Server and turns its answers into the model the pages show.
-- The mapping is pure, so it is covered by specs without a server. Only ids travel: a file
-- is played through a stream address, and this client never sees a path on the server.
-- @module libs.client

local cjson = require("cjson")
local artcache = require("libs.artcache")
local organize = require("libs.organize")

local M = {}
local Client = {}
Client.__index = Client

M.PAGE = 200

local RESOLUTIONS = { { 2000, "2160p" }, { 1000, "1080p" }, { 700, "720p" } }

local function resolution_of(height)
	if not height then return nil end
	for _, step in ipairs(RESOLUTIONS) do
		if height >= step[1] then return step[2] end
	end
	return height .. "p"
end

local CODECS = { h264 = "H.264", hevc = "HEVC", av1 = "AV1", vp9 = "VP9", vp8 = "VP8", mpeg2video = "MPEG-2",
	mpeg4 = "MPEG-4", aac = "AAC", ac3 = "AC3", eac3 = "E-AC3", dts = "DTS", truehd = "TrueHD", flac = "FLAC",
	opus = "Opus", mp3 = "MP3", vorbis = "Vorbis" }
local LAYOUTS = { [1] = "1.0", [2] = "2.0", [6] = "5.1", [8] = "7.1" }

--- A codec the way people write it.
-- @tparam string|nil codec ffprobe's name
-- @treturn string|nil
function M.codecName(codec)
	return codec and (CODECS[codec] or codec:upper()) or nil
end

--- An audio track the way people write it.
-- @tparam string|nil codec
-- @tparam number|nil channels
-- @treturn string|nil
function M.audioName(codec, channels)
	local name = M.codecName(codec)
	if not name then return nil end
	if not channels then return name end
	return name .. " " .. (LAYOUTS[channels] or (channels .. " ch"))
end

local function stream_of(file, kind)
	for _, stream in ipairs(file.streams or {}) do
		if stream.kind == kind then return stream end
	end
end

--- One copy per file of a title: its files on disk first, then each website it was saved from.
-- @tparam table detail the server's item answer
-- @tparam[opt] string prefer a source name to put first
-- @treturn table entries with `file_id`, `source`, `web`, `quality`, `health`
function M.fileCopies(detail, prefer)
	local local_copies, web_copies = {}, {}
	for _, file in ipairs(detail.files or {}) do
		if file.missing_at == nil then
			local web = file.is_remote == 1 or file.is_remote == true
			local video = stream_of(file, "video")
			local entry = { file_id = file.id, web = web, health = "ok",
				source = type(file.source_name) == "string" and file.source_name or (web and "Web" or "Local file"),
				quality = video and resolution_of(video.height) or nil }
			local list = web and web_copies or local_copies
			list[#list + 1] = entry
		end
	end
	local out, rest = {}, {}
	for _, list in ipairs({ local_copies, web_copies }) do
		for _, entry in ipairs(list) do
			local target = (prefer == nil or entry.source == prefer) and out or rest
			target[#target + 1] = entry
		end
	end
	for _, entry in ipairs(rest) do out[#out + 1] = entry end
	return out
end

--- Show a title's files as its copies, so a person can pick one. Copies the item already has
-- in other libraries stay where they are.
-- @tparam table item
-- @tparam table detail the server's answer for this item
function M.expandCopies(item, detail)
	local files = M.fileCopies(detail)
	-- One available copy still names its file, so an offline file is never picked instead.
	if #files == 0 then return end
	local out = {}
	for _, entry in ipairs(item.copy_list or { { item = item } }) do
		if (entry.item or item) == item and entry.file_id == nil then
			for _, copy in ipairs(files) do copy.item = item; out[#out + 1] = copy end
		else
			out[#out + 1] = entry
		end
	end
	item.copy_list = out
end

--- Fill an item with what one of its files says: `file_id`'s, or the first.
-- @tparam table item a library item
-- @tparam table detail the server's item answer
-- @tparam[opt] number file_id
-- @treturn table the same item
function M.applyDetail(item, detail, file_id)
	local file = (detail.files or {})[1]
	for _, candidate in ipairs(detail.files or {}) do
		if file_id ~= nil and candidate.id == file_id then file = candidate end
	end
	item.file_id = file and file.id or nil
	item.offline = file ~= nil and file.missing_at ~= nil
	local position = detail.progress and detail.progress.position_ms or 0
	if type(detail.remote) == "table" then
		item.source_id, item.source_url = detail.remote.source_id, detail.remote.source_url
		item.attribution, item.stream_urls = detail.remote.attribution, detail.remote.stream_urls
		item.site_metadata = detail.remote.site_metadata
	end
	if file then
		local remote = file.remote
		if type(remote) == "string" then
			local ok, decoded = pcall(cjson.decode, remote)
			remote = ok and decoded or nil
		end
		if type(remote) == "table" then
			item.source_id = remote.source_id
			item.source_url = remote.source_url
			item.attribution = remote.attribution
			item.site_metadata = remote.site_metadata
			item.stream_urls = remote.stream_urls or remote.alternatives
		end
		local video, audio = stream_of(file, "video"), stream_of(file, "audio")
		item.resolution = video and resolution_of(video.height) or nil
		item.codec = video and M.codecName(video.codec) or nil
		item.dynamic = video and (video.hdr == 1 and "HDR" or "SDR") or nil
		item.audio = audio and M.audioName(audio.codec, audio.channels) or nil
		item.bitrate = file.bitrate and file.bitrate / 1000000 or nil
		item.size_gb = file.size and file.size / 1073741824 or nil
		item.minutes = file.duration_ms and math.floor(file.duration_ms / 60000) or nil
		item.path = file.rel_path
		item.is_remote = file.is_remote == 1
		item.problem = file.probe_error
		if file.duration_ms and file.duration_ms > 0 then item.progress = position / file.duration_ms end
	end
	item.position_ms = position
	if detail.progress and detail.progress.watched == 1 then item.progress = 1 end
	if detail.people then item.people = detail.people end
	if detail.genres then item.genres = detail.genres end
	item.studio, item.content_rating, item.metadata = detail.studio, detail.content_rating, detail.metadata
	if detail.rating then item.rating = detail.rating end
	return item
end

local function text_or_nil(value)
	return type(value) == "string" and value or nil
end

local function number_or_nil(value)
	return type(value) == "number" and value or nil
end

-- SQLite joins a list with commas.
local function list_of(text)
	local out = {}
	for entry in tostring(type(text) == "string" and text or ""):gmatch("[^,]+") do out[#out + 1] = entry end
	return out
end

local function added_text(seconds)
	return seconds and os.date("!%Y-%m-%d", seconds) or ""
end

--- Build the page model from a server's libraries.
-- @tparam table libraries the libraries, each with `items` from its pages
-- @tparam table status the server's status answer
-- @tparam[opt] table continuing the server's continue-watching items
-- @tparam[opt] table collections the server's collections
-- @treturn table a model with `sources`, `films`, `shows`, `continuing` and `server`
function M.modelFrom(libraries, status, continuing, collections, source_rows, attention)
	local by_id = {}
	local model = { films = {}, shows = {}, continuing = {}, sample = false,
		sources = { { id = "home", title = "Home", icon = "home" } } }
	local film_count, show_count = 0, 0
	local everything = {}
	for _, library in ipairs(libraries) do
		for _, raw in ipairs(library.items or {}) do
			local item = { id = raw.id, kind = raw.kind, title = raw.title, year = raw.year or 0,
				added = added_text(raw.added_at), progress = 0, sources = { library.name }, web = library.source_id ~= nil,
				art_urls = { poster = text_or_nil(raw.poster_url), backdrop = text_or_nil(raw.backdrop_url) },
				seasons = number_or_nil(raw.seasons) or 0, episodes = number_or_nil(raw.episodes) or 0,
				unwatched = number_or_nil(raw.unwatched) or 0,
				art = artcache.kinds(raw.art), overview = text_or_nil(raw.overview), genres = list_of(raw.genres),
				codec = M.codecName(text_or_nil(raw.vcodec)), resolution = resolution_of(number_or_nil(raw.height)),
				dynamic = raw.hdr == 1 and "HDR" or (type(raw.height) == "number" and "SDR" or nil) }
			local remote = raw.remote
			if type(remote) == "string" then
				local ok, decoded = pcall(cjson.decode, remote)
				remote = ok and decoded or nil
			end
			if type(remote) == "table" then
				item.source_id, item.source_url = remote.source_id, remote.source_url
				item.attribution, item.stream_urls = remote.attribution, remote.stream_urls or remote.alternatives
				item.site_metadata = remote.site_metadata
			end
			if raw.watched == 1 then item.progress = 1 end
			if type(raw.duration_ms) == "number" then item.minutes = math.floor(raw.duration_ms / 60000) end
			by_id[item.id] = item
			if item.art.poster then item.art_urls.poster = nil end
			if item.art.backdrop then item.art_urls.backdrop = nil end
			if item.art_urls.poster then item.art.poster = true end
			if item.art_urls.backdrop then item.art.backdrop = true end
			everything[#everything + 1] = item
		end
	end
	-- Local libraries come first, so a title's first copy is the one on this server.
	table.sort(everything, function(a, b)
		if a.web ~= b.web then return b.web end
		return a.id < b.id
	end)
	for _, item in ipairs(organize.merge(everything)) do
		item.copy_list = {}
		for i, copy in ipairs(item.copies) do
			item.copy_list[i] = { item = copy, source = copy.sources[1], web = copy.web, health = "ok" }
			by_id[copy.id] = item   -- progress on any copy belongs to the one card
		end
		if item.kind == "show" then
			show_count = show_count + 1
			model.shows[show_count] = item
		else
			film_count = film_count + 1
			model.films[film_count] = item
		end
	end
	for _, raw in ipairs(continuing or {}) do
		local item = by_id[raw.id]
		if item then
			item.position_ms = raw.position_ms
			if type(raw.duration_ms) == "number" and raw.duration_ms > 0 then
				item.progress = raw.position_ms / raw.duration_ms
			end
			model.continuing[#model.continuing + 1] = item
		end
	end
	model.sources[2] = { id = "films", title = "Films", icon = "video", count = film_count }
	model.sources[3] = { id = "shows", title = "Shows", icon = "screen", count = show_count }
	model.collections = collections or {}
	model.origins = M.originsFrom(libraries, source_rows)
	model.scanning = status.scanning
	model.libraries = libraries
	model.attention = attention or {}
	model.server = {
		name = "Connected", version = "0.1.0", analysis = status.analysis or "off", files = status.files or 0,
		missing = status.missing or 0, analysing = status.analysing or 0, failed = status.failed or 0, sessions = {},
	}
	model.server.metadata, model.server.runtime = status.metadata, status.runtime
	return model
end

--- What a desktop player using libmpv can decode without help.
M.CAPABILITIES = {
	containers = { "matroska", "mov", "mp4", "avi", "mpegts", "webm" },
	video = { "h264", "hevc", "av1", "vp9", "vp8", "mpeg2video", "mpeg4" },
	audio = { "aac", "ac3", "eac3", "dts", "truehd", "flac", "opus", "mp3", "vorbis" },
	subtitles = { "subrip", "ass", "webvtt", "hdmv_pgs_subtitle", "dvd_subtitle" },
	hdr = true,
}

--- Create a client.
-- @tparam function http `http(request, callback)`, normally `ctx:http` bound to its owner
-- @tparam string base server address, such as `https://host:8421`
-- @tparam string token bearer token
function M.new(http, base, token)
	return setmetatable({ http = http, base = base:gsub("/+$", ""), token = token }, Client)
end

function Client:_url(path)
	return self.base .. "/ext/media-server" .. path
end

function Client:_request(method, path, body, done)
	self.http({
		url = self:_url(path), method = method, json = body, timeout = 15,
		headers = { Authorization = "Bearer " .. self.token },
	}, function(response, err)
		if not response then return done(nil, err or "no answer from the server") end
		if not response.ok then
			local decoded, problem = pcall(cjson.decode, response.body or "")
			return done(nil, decoded and type(problem) == "table" and type(problem.error) == "string" and problem.error
				or ("the server answered " .. tostring(response.status)))
		end
		if response.status == 204 then return done({}) end
		local ok, data = pcall(cjson.decode, response.body or "")
		if not ok then return done(nil, "the server's answer could not be read") end
		done(data)
	end)
end

--- The address of a file's bytes.
function Client:streamUrl(file_id)
	return self:_url("/v1/files/" .. file_id .. "/stream")
end

--- The header a player must send with `streamUrl`.
function Client:authHeader()
	return "Authorization: Bearer " .. self.token
end

function Client:_all_items(library, after, done)
	local path = "/v1/libraries/" .. library.id .. "/items?limit=" .. M.PAGE
	if after then
		path = path .. "&after_key=" .. tostring(after.after_key):gsub("[^%w%-_.~]", function(c)
			return string.format("%%%02X", c:byte())
		end) .. "&after_id=" .. after.after_id
	end
	self:_request("GET", path, nil, function(page, err)
		if not page then return done(err) end
		for _, item in ipairs(page.items or {}) do library.items[#library.items + 1] = item end
		if page.next and page.next ~= cjson.null then return self:_all_items(library, page.next, done) end
		done()
	end)
end

--- Fetch everything the pages need.
-- @tparam function done `done(model)` or `done(nil, why)`
function Client:load(done)
	self:_request("GET", "/v1/status", nil, function(status, err)
		if not status then return done(nil, err) end
		self:_request("GET", "/v1/libraries", nil, function(answer, why)
			if not answer then return done(nil, why) end
			local libraries, index = answer.libraries or {}, 0
			local function next_library()
				index = index + 1
				local library = libraries[index]
				if not library then
					return self:_request("GET", "/v1/continue", nil, function(resume)
						self:_request("GET", "/v1/collections", nil, function(saved)
							self:_request("GET", "/v1/sources", nil, function(found)
								self:attention(function(problems, problem)
									local model = M.modelFrom(libraries, status, resume and resume.items, M.collectionsFrom(saved),
										found and found.sources, problems)
									model.attention_error = problem
									done(model)
								end)
							end)
						end)
					end)
				end
				library.items = {}
				self:_all_items(library, nil, function(problem)
					if problem then return done(nil, problem) end
					next_library()
				end)
			end
			next_library()
		end)
	end)
end

local ORIGIN_ICONS = { jellyfin = "network--4", archive = "globe", m3u = "catalog", feed = "catalog", index = "folder", torrent = "share" }

--- Where a combined library comes from, for the rail.
-- @tparam table libraries
-- @tparam table|nil rows the server's sources
-- @treturn table
function M.originsFrom(libraries, rows)
	local by_library = {}
	for _, source in ipairs(rows or {}) do
		if source.library_id then by_library[source.library_id] = source end
	end
	local out = {}
	for _, library in ipairs(libraries) do
		local source = by_library[library.id]
		out[#out + 1] = { id = "l" .. tostring(library.id), name = library.name, items = #(library.items or {}),
			icon = source and (ORIGIN_ICONS[source.kind] or "globe") or "data--base", status = source and source.status or "ok",
			error = source and text_or_nil(source.error), provider_name = source and source.provider_name or "Folder on this server",
			source_id = source and source.id, rules = { rules = { { field = "source", value = library.name } } } }
	end
	return out
end

--- Turn the server's episodes into seasons.
-- @tparam table answer
-- @treturn table
function M.seasonsFrom(answer)
	local seasons = {}
	for _, raw in ipairs(answer.seasons or {}) do
		local season = { number = raw.season, title = raw.title, episodes = {} }
		for i, entry in ipairs(raw.episodes or {}) do
			local minutes = number_or_nil(entry.duration_ms)
			local position = number_or_nil(entry.position_ms) or 0
			season.episodes[i] = { id = entry.id, kind = "episode", title = entry.title, season = raw.season,
				episode = entry.episode, minutes = minutes and math.floor(minutes / 60000) or nil,
				progress = entry.watched == 1 and 1 or (minutes and minutes > 0 and position / minutes or 0),
				position_ms = position, sources = type(entry.sources) == "table" and entry.sources or {} }
		end
		seasons[#seasons + 1] = season
	end
	return seasons
end

--- Turn the server's collections into what the rail shows.
-- @tparam table|nil answer the server's reply
-- @treturn table
function M.collectionsFrom(answer)
	local out = {}
	for _, raw in ipairs(answer and answer.collections or {}) do
		local rules
		if type(raw.rules) == "string" then
			local ok, decoded = pcall(cjson.decode, raw.rules)
			if ok and type(decoded) == "table" then rules = decoded end
		end
		out[#out + 1] = { id = raw.id, name = raw.name, icon = text_or_nil(raw.icon) or (rules and "filter" or "bookmark"),
			rules = rules, items = raw.items }
	end
	return out
end

--- Save a collection.
function Client:saveCollection(entry, done)
	self:_request("POST", "/v1/collections", { name = entry.name, icon = entry.icon, rules = entry.rules,
		items = entry.items }, done)
end

--- The provider database.
function Client:providers(done)
	self:_request("GET", "/v1/providers", nil, function(answer) done(answer and answer.providers or {}) end)
end

function Client:discover(body, done) self:_request("POST", "/v1/discover", body, done) end
function Client:metadataStatus(done) self:_request("GET", "/v1/metadata", nil, done) end
function Client:configureMetadata(token, done)
	self:_request("POST", "/v1/metadata/configure", { token = token }, done)
end
function Client:status(done) self:_request("GET", "/v1/status", nil, done) end
function Client:refreshMetadata(work_id, done) self:_request("POST", "/v1/metadata/refresh", { work_id = work_id }, done) end
function Client:searchMetadata(work_id, query, done) self:_request("POST", "/v1/items/" .. tostring(work_id) .. "/metadata/search", { query = query }, done) end
function Client:matchMetadata(work_id, external_id, done) self:_request("POST", "/v1/items/" .. tostring(work_id) .. "/metadata/match", { external_id = external_id }, done) end
function Client:metadataJob(id, done) self:_request("GET", "/v1/metadata/jobs/" .. tostring(id), nil, done) end
function Client:applyMetadata(work_id,facts,done) self:_request('POST','/v1/items/'..tostring(work_id)..'/metadata/apply',facts,done) end
function Client:discovery(id, done) self:_request("GET", "/v1/discover/" .. tostring(id), nil, done) end
function Client:importDiscovery(id, key, done, library_id)
	self:_request("POST", "/v1/discover/" .. tostring(id) .. "/import", { key = key, library_id = library_id }, done)
end
function Client:downloadDiscovery(id, key, library_id, done)
	self:_request("POST", "/v1/discover/" .. tostring(id) .. "/download",
		{ key = key, library_id = library_id }, done)
end
function Client:downloads(done)
	self:_request("GET", "/v1/downloads", nil, function(answer, why)
		done(answer and answer.downloads or {}, why)
	end)
end
function Client:cancelDownload(id, done)
	self:_request("POST", "/v1/downloads/" .. tostring(id) .. "/cancel", {}, done)
end
function Client:retryDownload(id, done)
	self:_request("POST", "/v1/downloads/" .. tostring(id) .. "/retry", {}, done)
end

--- Add a source.
function Client:addSource(body, done)
	self:_request("POST", "/v1/sources", body, done)
end

function Client:syncSource(id)
	self:_request("POST", "/v1/sources/" .. id .. "/sync", {}, function() end)
end

function Client:removeSource(id, done)
	self:_request("DELETE", "/v1/sources/" .. id, nil, done)
end

--- Ask how to play a remote file. `done(answer)`; an answer with `pending` means ask again.
function Client:open(file_id, done)
	self.http({ url = self:_url("/v1/files/" .. file_id .. "/open"), method = "POST", json = {}, timeout = 15,
		headers = { Authorization = "Bearer " .. self.token } }, function(response, err)
		if not response then return done({ error = err or "no answer from the server" }) end
		if response.status == 202 then return done({ pending = true }) end
		local ok, data = pcall(cjson.decode, response.body or "")
		if not ok then return done({ error = "the server's answer could not be read" }) end
		done(data)
	end)
end

--- Fetch one picture's bytes.
-- @tparam number id
-- @tparam string kind `poster` or `backdrop`
-- @tparam function done `done(bytes)`, nil on failure
function Client:art(id, kind, done)
	self.http({
		url = self:_url("/v1/items/" .. id .. "/art/" .. kind), method = "GET", timeout = 30,
		headers = { Authorization = "Bearer " .. self.token },
	}, function(response)
		done(response and response.ok and response.body or nil)
	end)
end

--- Fetch a show's seasons and episodes.
-- @tparam number id
-- @tparam function done `done(seasons)` or `done(nil, why)`
function Client:episodes(id, done)
	self:_request("GET", "/v1/items/" .. id .. "/episodes", nil, function(answer, why)
		if not answer then return done(nil, why) end
		done(M.seasonsFrom(answer))
	end)
end

--- Say whether something has been watched.
function Client:mark(id, watched)
	self:_request("POST", "/v1/items/" .. id .. "/watched", { watched = watched }, function() end)
end

--- Fetch a picture from a source's own address.
function Client:artFrom(url, done, referer)
	self.http({ url = url, method = "GET", timeout = 30, max_bytes = 8 * 1024 * 1024,
		headers = referer and { Referer = referer } or nil }, function(response)
		done(response and response.ok and response.body or nil)
	end)
end

--- Fetch one item's detail.
function Client:detail(id, done)
	self:_request("GET", "/v1/items/" .. id, nil, done)
end

--- Ask how a file reaches this client, or a device described by `capabilities`.
function Client:decision(file_id, done, capabilities)
	self:_request("POST", "/v1/files/" .. file_id .. "/decision", { capabilities = capabilities or M.CAPABILITIES }, done)
end

--- Save a resume point. Failures are ignored: the next save carries a newer position.
function Client:saveProgress(id, position_ms, duration_ms)
	self:_request("POST", "/v1/items/" .. id .. "/progress",
		{ position_ms = position_ms, duration_ms = duration_ms }, function() end)
end

--- Fetch current repair problems.
function Client:attention(done)
	self:_request("GET", "/v1/attention", nil, function(answer, why)
		done(answer and answer.problems or {}, why)
	end)
end

--- Only accept the repair routes the desktop understands.
function Client:repair(action, done)
	local path = action and action.path or ""
	if not (path:match("^/v1/libraries/%d+/scan$") or path:match("^/v1/sources/%d+/sync$")
		or path:match("^/v1/files/%d+/analyse$") or path:match("^/v1/items/%d+/frame$")) then
		return done(nil, "unknown repair action")
	end
	self:_request("POST", path, {}, done)
end
return M
