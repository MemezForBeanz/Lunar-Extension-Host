--- Thin Lua API for the native virtual row canvas and joined option control.
-- The C controls draw visible rows only. A virtual provider is called as
-- value(row_number, field_name), where field_name is TITLE, SECONDARY, IMAGE,
-- COLUMN1..6, ACTIONTEXT or PROGRESS (0 to 100, a line along the bottom of the row).
-- A row of `rows` can also have `badges`, a list of short words drawn in an outline before
-- its second line; `RowList.BADGES` says whether the host has them.
-- Row numbers are 1 based; VALUEPOS is 0 based.
--
-- `whole_rows` leaves out the row a longer list would cut at the bottom of its pane.
--
-- `row_height` is free, 20 to 400; from 44 up a row has a second line. `image_size` is "16"
-- or "WxH". `bits(row, w, h)` gives art rows raw pixels instead of a named image, as in
-- `core.ui.CellGrid`, and reserves the art slot on every row, so a missing image draws a tile
-- and titles stay in line.
--
-- `header` adds a band that stays put when rows scroll: `{ title = "Name", columns = { "Year",
-- "Size" }, sorted = { column = 0, descending = false } }`. A click calls
-- `on_sort(column, descending)`, column 0 being the title, and turns the arrow; re-sort the
-- rows there. Columns draw right to left from the last one with a width.
-- @module core.ui.RowList
local raw = require("iupraw")
--- Rows can carry `badges`. An extension checks it to say the same in words on an older host.
-- BADGE_FILL: a badge word given as "*Word" is drawn filled (`core.imgui.widgets.badge`)
-- COLUMN_SPANS: rows may carry `column1_spans`..`column6_spans` arrays of `{ text, role }`
-- COLUMN_SLOTS: a column of several spans gives each a fixed slot, an empty one included
local M = { BADGES = true, BADGE_FILL = true, COLUMN_SPANS = true, COLUMN_SLOTS = true }

local fields = { TITLE = "title", SECONDARY = "secondary", IMAGE = "image",
    COLUMN1 = "column1", COLUMN2 = "column2", COLUMN3 = "column3",
    COLUMN4 = "column4", COLUMN5 = "column5", COLUMN6 = "column6",
    ACTIONTEXT = "action", PROGRESS = "progress" }

local span_fields = {
    COLUMN1SPANS = "column1_spans", COLUMN2SPANS = "column2_spans", COLUMN3SPANS = "column3_spans",
    COLUMN4SPANS = "column4_spans", COLUMN5SPANS = "column5_spans", COLUMN6SPANS = "column6_spans",
}

local function encode_spans(spans)
    if type(spans) ~= "table" or #spans == 0 then return nil end
    -- an empty span keeps its place (the column's fixed slots line its letters up down the
    -- list); a column with no text at all has no spans
    local out, any = {}, false
    for _, span in ipairs(spans) do
        if type(span) == "table" and span.text then
            local text = tostring(span.text)
            out[#out + 1] = tostring(span.role or "muted") .. ":" .. text
            if text ~= "" then any = true end
        end
    end
    return any and table.concat(out, "|") or nil
end

--- Create a row canvas.
-- @tparam userdata iup
-- @tparam[opt] table opts `rows` or `value` and `count`, `row_height`, `whole_rows`, `image_size`, `bits`,
-- `header`, `empty_title`, `empty_hint`, `column_widths`, `column_align` (`{ [3] = "LEFT" }` for
-- text columns; numbers stay right aligned), `role`, and the `on_*` callbacks
-- @treturn table `widget`, `setRows`, `setProvider`, `setEmpty`, `select`, `selected`, `setSort`
function M.new(iup, opts)
    opts = opts or {}
    local raw_api = opts.raw or raw
    local widget = raw_api.flatrows()
    iup.SetAttribute(widget, "THEMEROLE", opts.role or "flatrows")
    iup.SetAttribute(widget, "ROWHEIGHT", tostring(opts.row_height or 32))
    if opts.image_size then iup.SetAttribute(widget, "IMAGESIZE", tostring(opts.image_size)) end
    iup.SetAttribute(widget, "FLATSCROLLBAR", "VERTICAL")
    if opts.whole_rows then iup.SetAttribute(widget, "WHOLEROWS", "YES") end
    iup.SetAttribute(widget, "EMPTYTITLE", opts.empty_title or "Nothing here yet")
    iup.SetAttribute(widget, "EMPTYHINT", opts.empty_hint or "")
    for i, align in pairs(opts.column_align or {}) do
        iup.SetAttribute(widget, "COLUMN" .. i .. "ALIGN", align)
    end
    for i = 1, 6 do
        iup.SetAttribute(widget, "COLUMN" .. i .. "WIDTH", tostring((opts.column_widths or {})[i] or 0))
    end
    local function set_sort(column, descending)
        iup.SetAttribute(widget, "SORTED", column and "YES" or "NO")
        iup.SetAttribute(widget, "SORTCOLUMN", tostring(column or 0))
        iup.SetAttribute(widget, "SORTDIR", descending and "DESC" or "ASC")
    end
    local sort_column, sort_descending
    if opts.header then
        iup.SetAttribute(widget, "HEADERTITLE", opts.header.title or "")
        for i, label in ipairs(opts.header.columns or {}) do
            iup.SetAttribute(widget, "HEADER" .. i, label)
        end
        local sorted = opts.header.sorted
        if sorted then sort_column, sort_descending = sorted.column or 0, sorted.descending or false end
        set_sort(sort_column, sort_descending)
        iup.SetAttribute(widget, "HEADER", "YES")
    end
    local rows = opts.rows or {}
    -- only a list that has badges is asked for them: a `value` provider knows the other fields
    local function set_badges()
        local any = false
        for _, row in ipairs(rows) do any = any or row.badges ~= nil end
        iup.SetAttribute(widget, "BADGES", any and "YES" or "NO")
    end
    set_badges()
    local value = opts.value
    local state_icons, state_images = {}, {}
    raw_api.bindrows(widget, {
        value = function(pos, field)
            if field == "IMAGE" and state_images[pos] then return state_images[pos] end
            if value then return value(pos, field) end
            local row = rows[pos]
            if field == "BADGES" then return row and row.badges and table.concat(row.badges, "|") or nil end
            local span_key = span_fields[field]
            if span_key then return row and encode_spans(row[span_key]) or nil end
            return row and row[fields[field]] or nil
        end,
        action = opts.on_select,
        part = opts.on_part,
        activate = opts.on_activate,
        context = opts.on_context,
        changed = opts.on_change,
        bits = opts.bits,
        header = function(column)
            sort_descending = column == sort_column and not sort_descending
            sort_column = column
            set_sort(sort_column, sort_descending)
            if opts.on_sort then opts.on_sort(column, sort_descending) end
        end,
    })
    iup.SetAttribute(widget, "COUNT", tostring(opts.count or #rows))
    local api = { widget = widget }
    -- Bound a table to its content instead of sending metadata to the far edge
    -- of a maximised page. The layout can still shrink it in a narrow pane.
    function api:setContentWidth(title_width)
        local width = title_width
        for _, col in ipairs(opts.column_widths or {}) do width = width + col end
        iup.SetAttribute(widget, "MAXSIZE", tostring(width) .. "x")
    end
    if opts.title_width then api:setContentWidth(opts.title_width) end
    --- Change only a row's status glyph; unchanged rows retain their cached frame.
    function api:setState(pos, state, progress)
        local icon = state_icons[pos]
        if not icon then
            icon = require("core.ui.StateIcon").new(iup, { kind = "row", size = tonumber(opts.image_size) or 16,
                visible = function()
                    local size = iup.GetAttribute(widget, "RASTERSIZE") or ""
                    local height = tonumber(size:match("x(%d+)$")) or 0
                    local scroll = tonumber(iup.GetAttribute(widget, "POSY")) or 0
                    local row_height = opts.row_height or 32
                    local first = math.floor(scroll / row_height) + 1
                    local last = math.floor((scroll + height) / row_height) + 1
                    local R = package.loaded["core.imgui.Runtime"]
                    return R and R.isVisible(widget) and height > 0 and pos >= first and pos <= last
                end,
                paint = function(path, role)
                    local V = require("core.ui.VectorIcon")
                    if not V.available then return end
                    state_images[pos] = V.imageHandle(iup, { path = path, size = tonumber(opts.image_size) or 16,
                        color = V.roleColor(role) })
                    iup.Update(widget)
                end })
            state_icons[pos] = icon
        end
        icon:set(state, {progress=progress})
    end
    function api:destroyStateIcons()
        for _, icon in pairs(state_icons) do icon:destroy() end
        state_icons, state_images = {}, {}
    end
    --- Show a sort without a click. A nil column clears the arrow.
    function api:setSort(column, descending)
        sort_column, sort_descending = column, descending or false
        set_sort(sort_column, sort_descending)
    end
    function api:setRows(next_rows, keep_states)
        if keep_states then
            -- A model refresh must not restart unchanged rows' state transitions.
            for pos, icon in pairs(state_icons) do
                if pos > #(next_rows or {}) then
                    icon:destroy()
                    state_icons[pos], state_images[pos] = nil, nil
                end
            end
        else self:destroyStateIcons() end
        rows = next_rows or {}
        value = nil
        set_badges()
        iup.SetAttribute(widget, "COUNT", tostring(#rows))
        iup.Update(widget)
    end
    function api:setProvider(count, fn)
        self:destroyStateIcons()
        value = fn
        rows = {}
        set_badges()
        iup.SetAttribute(widget, "COUNT", tostring(count or 0))
        iup.Update(widget)
    end
    function api:setEmpty(title, hint)
        iup.SetAttribute(widget, "EMPTYTITLE", title or "")
        iup.SetAttribute(widget, "EMPTYHINT", hint or "")
        iup.Update(widget)
    end
    function api:select(pos) iup.SetAttribute(widget, "VALUE", tostring(pos or 0)) end
    function api:selected() return tonumber(iup.GetAttribute(widget, "VALUE")) or 0 end
    return api
end

--- Create a joined option control of two to five labels.
-- @tparam userdata iup
-- @tparam[opt] table opts `labels`, `value_pos`, `on_change`, `role`
-- @return the IUP handle
function M.segmented(iup, opts)
    opts = opts or {}
    local labels = opts.labels or { "First", "Second" }
    assert(#labels >= 2 and #labels <= 5, "segmented needs 2 to 5 labels")
    local widget = raw.flatsegmented()
    iup.SetAttribute(widget, "THEMEROLE", opts.role or "flatsegmented")
    iup.SetAttribute(widget, "COUNT", tostring(#labels))
    for i, label in ipairs(labels) do iup.SetAttributeId(widget, "TITLE", i-1, label) end
    iup.SetAttribute(widget, "VALUEPOS", tostring(opts.value_pos or 0))
    raw.bindsegmented(widget, { changed = opts.on_change })
    return widget
end

return M
