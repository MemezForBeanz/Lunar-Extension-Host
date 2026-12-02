-- A website title saved into a person's own library becomes another copy of what is already
-- there: one show or film, with a file per source to choose from.
package.path = "./extensions/media-server/?.lua;" .. package.path
local Sources = require("libs.sources")
local Catalog = require("libs.catalog")
local Schema = require("libs.schema")
local sqlite = require("core.lib.sqlite")
local platform = require("core.platform")

describe("copies from several sources in one library", function()
	local db, path, catalog, manager, time

	before_each(function()
		time = 1000
		path = platform.path:join(platform.temp_dir(), "lunar_copies_" .. os.time() .. "_" .. math.random(1e9) .. ".sqlite3")
		db = assert(sqlite.open(path)); assert(Schema.migrate(db)); catalog = Catalog.new(db, function() return time end)
		manager = Sources.new({ catalog = catalog, now = function() return time end,
			http = function() error("no network in this spec") end,
			spawn = function() error("unexpected subprocess") end,
			get_secret = function() end, set_secret = function() return true end, delete_secret = function() end })
	end)
	after_each(function()
		if manager then manager:close() end
		if catalog then catalog:close() end
		if db then assert(db:close()) end
		if path then os.remove(path) end
	end)

	local function episode(n, title)
		return { key = "https://www.wco.tv/space-episode-" .. n, title = title or ("Episode " .. n), kind = "episode",
			show = "Space Show", season = 1, episode = n, url = "https://www.wco.tv/space-episode-" .. n,
			resolve = "webpage", source_id = "wco" }
	end
	local function save_series(library_id, items)
		manager.discovery.entry = function()
			return { key = "series", title = "Space Show", url = "https://www.wco.tv/anime/space-show", is_series = true },
				{ id = "wco", name = "WCO", kind = "website" }
		end
		manager.discovery.begin = function() return { id = "job" } end
		manager.discovery.poll = function() return { state = "ready", result = { items = items } } end
		local saved = assert(manager:importDiscovery("job", "series", library_id))
		manager:tick()
		return saved
	end
	local function match(work_id, external_id)
		assert(catalog:saveMetadata(work_id, { provider = "tvmaze", external_id = external_id, title = "Space Show!",
			source_url = "https://www.tvmaze.com/shows/" .. external_id }, time, time + 3600))
	end
	local function shows(library_id)
		local out = {}
		for _, row in ipairs(catalog:browse(library_id, { limit = 20 }).items) do
			if row.kind == "show" then out[#out + 1] = row end
		end
		return out
	end

	it("files a website series beside the show on disk and merges them once metadata names both", function()
		local tv = catalog:addLibrary("TV Shows", "show", "C:/media/tv")
		catalog:noteFile(tv.id, "Space Show!/S01E01.mkv", 100, 1, 1, { kind = "episode", show = "Space Show!", season = 1, episode = 1 })
		catalog:finishScan(tv.id, 1, time)
		local local_show = shows(tv.id)[1]
		catalog:saveProgress("owner", catalog:episodes(local_show.id, "owner")[1].episodes[1].id, 7000, 60000, time)

		local saved = save_series(tv.id, { episode(1, "Episode 1: Launch"), episode(2) })
		assert.equal(tv.id, saved.library_id)
		assert.equal(2, #shows(tv.id))   -- different spellings stay apart until a provider names them

		local web_show
		for _, row in ipairs(shows(tv.id)) do if row.id ~= local_show.id then web_show = row end end
		match(local_show.id, 42)
		match(web_show.id, 42)

		local merged = shows(tv.id)
		assert.equal(1, #merged)
		local seasons = catalog:episodes(merged[1].id, "owner")
		assert.equal(2, #seasons[1].episodes)
		local first, second = seasons[1].episodes[1], seasons[1].episodes[2]
		assert.same({ "Local file", "WCO" }, first.sources)
		assert.same({ "WCO" }, second.sources)
		assert.equal(7000, first.position_ms)
		assert.equal("Episode 1: Launch", first.title)

		local detail = catalog:item(first.id, "owner")
		assert.equal(2, #detail.files)
		assert.equal("Local file", detail.files[1].source_name)
		assert.equal("WCO", detail.files[2].source_name)

		-- A folder rescan never sees website copies, and must not call them missing.
		catalog:noteFile(tv.id, "Space Show!/S01E01.mkv", 100, 1, 2, { kind = "episode", show = "Space Show!", season = 1, episode = 1 })
		catalog:finishScan(tv.id, 2, time)
		assert.is_nil(catalog:item(first.id, "owner").files[2].missing_at)

		-- The series resyncs into the merged show rather than recreating its own.
		time = time + Sources.RESYNC_S + 1
		manager:tick(); manager:tick()
		assert.equal(1, #shows(tv.id))
		assert.equal(2, #catalog:item(first.id, "owner").files)
		assert.equal(2, #catalog:episodes(merged[1].id, "owner")[1].episodes)

		-- Removing the website source leaves the copy on disk and drops episodes only it had.
		assert.is_true(manager:remove(saved.source_id))
		local after = catalog:episodes(merged[1].id, "owner")
		assert.equal(1, #after[1].episodes)
		assert.same({ "Local file" }, after[1].episodes[1].sources)
	end)

	it("refuses a website's own library as the destination", function()
		local source = catalog:addSource("wco", "WCO", "{}", time)
		local library = catalog:sourceLibrary(source)
		manager.discovery.entry = function() return { key = "a", title = "A", url = "https://www.wco.tv/a" }, { id = "wco", name = "WCO" } end
		local saved, why = manager:importDiscovery("job", "a", library.id)
		assert.is_nil(saved); assert.matches("your own libraries", why)
	end)

	it("adds a website film without a year to the dated film of that name on disk", function()
		local films = catalog:addLibrary("Movies", "movie", "C:/media/movies")
		catalog:noteFile(films.id, "Arrival (2016)/Arrival.mkv", 100, 1, 1, { kind = "movie", title = "Arrival", year = 2016 })
		catalog:finishScan(films.id, 1, time)
		manager.discovery.entry = function()
			return { key = "https://kissanime.tv.in/anime/arrival", title = "Arrival", url = "https://kissanime.tv.in/anime/arrival/ep-1",
				resolve = "webpage", source_id = "kissanime", poster_url = "https://kissanime.tv.in/arrival.jpg" },
				{ id = "kissanime", name = "kissanime.tv.in" }
		end
		local saved = assert(manager:importDiscovery("job", "arrival", films.id))
		assert.equal(films.id, saved.library_id)
		local rows = catalog:browse(films.id, { limit = 20 }).items
		assert.equal(1, #rows)
		local detail = catalog:item(rows[1].id, "owner")
		assert.equal(2, #detail.files)
		assert.equal("kissanime.tv.in", detail.files[2].source_name)
	end)

	it("merges two matched films and keeps the work that was matched last", function()
		local films = catalog:addLibrary("Movies", "movie", "C:/media/movies")
		catalog:noteFile(films.id, "Heat (1995)/Heat.mkv", 100, 1, 1, { kind = "movie", title = "Heat", year = 1995 })
		catalog:noteFile(films.id, "Heat Directors Cut/Heat.mkv", 100, 1, 1, { kind = "movie", title = "Heat Directors Cut" })
		local rows = catalog:browse(films.id, { limit = 20 }).items
		assert.equal(2, #rows)
		for _, row in ipairs(rows) do
			assert(catalog:saveMetadata(row.id, { provider = "cinemeta", external_id = "tt0113277", title = "Heat", year = 1995,
				source_url = "https://www.imdb.com/title/tt0113277/" }, time, time + 3600))
		end
		local after = catalog:browse(films.id, { limit = 20 }).items
		assert.equal(1, #after)
		assert.equal(rows[2].id, after[1].id)
		assert.equal(2, #catalog:item(after[1].id, "owner").files)
	end)
end)
