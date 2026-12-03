-- The desktop turns a title's files into copies a person can pick, like choosing a version.
package.path = "./extensions/media/?.lua;" .. package.path

local Client = require("libs.client")

describe("choosing between a title's copies", function()
	local detail = { files = {
		{ id = 7, is_remote = 1, source_name = "WCO" },
		{ id = 3, is_remote = 0, source_name = "Local file", streams = { { kind = "video", height = 1080 } } },
		{ id = 9, is_remote = 1, source_name = "kissanime.tv.in" },
		{ id = 11, is_remote = 1, source_name = "Gone", missing_at = 5 },
	} }

	it("lists files on disk first, then websites, and skips missing copies", function()
		local copies = Client.fileCopies(detail)
		assert.equal(3, #copies)
		assert.same({ 3, 7, 9 }, { copies[1].file_id, copies[2].file_id, copies[3].file_id })
		assert.is_false(copies[1].web); assert.is_true(copies[2].web)
		assert.equal("Local file", copies[1].source)
		assert.truthy(copies[1].quality)
	end)

	it("puts the preferred source first and keeps the rest as fallbacks", function()
		local copies = Client.fileCopies(detail, "kissanime.tv.in")
		assert.same({ 9, 3, 7 }, { copies[1].file_id, copies[2].file_id, copies[3].file_id })
	end)

	it("expands one title's copy into its files and leaves copies from other libraries alone", function()
		local item, other = { id = 1 }, { id = 2 }
		item.copy_list = { { item = item, source = "TV Shows" }, { item = other, source = "Old saved titles" } }
		Client.expandCopies(item, detail)
		assert.equal(4, #item.copy_list)
		assert.equal(3, item.copy_list[1].file_id)
		assert.equal(item, item.copy_list[3].item)
		assert.equal(other, item.copy_list[4].item)
	end)

	it("fills an item from the chosen file", function()
		local item = Client.applyDetail({}, detail, 9)
		assert.equal(9, item.file_id)
		assert.is_true(item.is_remote)
	end)
end)
