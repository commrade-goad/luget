-- layout.lua: small immediate-mode layout solver (pure Lua, no FFI).
--
-- Box model: a box is { x, y, w, h, padding?, gap? }. Padding is either a number
-- or a table { left/l, right/r, top/t, bottom/b } or { x, y }.
--
-- Flex (row / column):
--   local layout = require("layout")
--   layout.begin_row{ x = 20, y = 20, w = 600, h = 64, gap = 8, padding = 10,
--                     align = "center", justify = "space-between" }
--   layout.item{ id = "title", w = 120, h = 32 }
--   layout.item{ id = "body",  grow = 1, h = 32 }
--   layout.item{ id = "close", w = 32, h = 32 }
--   local boxes = layout.end_layout(function(box) ... end)   -- callback is optional
--   -- boxes[1], boxes[2], ... and boxes.by_id["title"]
--
-- begin_row(opts) / begin_column(opts) options:
--   x, y, w, h    container rectangle (x/y default 0; w/h default to opts.win:get_size() when
--                 opts.win is given, otherwise 0)
--   gap           main-axis gap (number, or { x=, y= } table)
--   padding       number or table (see above)
--   align         cross-axis alignment for items: "stretch" (default), "start", "center", "end"
--   justify       main-axis alignment: "start" (default), "center", "end", "space-between"
--   win           optional window object used for default w/h
--
-- item{ ... } fields:
--   w, h          fixed size; along the cross axis an omitted size stretches when align="stretch"
--   grow          number >= 0; shares leftover main-axis space proportionally after gaps/fixed sizes
--   id            optional key copied to the resulting box and boxes.by_id[id]
--   align         optional per-item cross-axis alignment override
--   min_w/max_w, min_h/max_h   optional clamps applied to the box size
--   (any other fields are kept on box.spec)
--
-- Grid:
--   layout.begin_grid(4, 8, 12, { x = 20, y = 20, w = 600, h = 300, cell_h = 80 })
--   -- or: layout.begin_grid{ cols = 4, gap = 8, padding = 12,
--   --                       x = 20, y = 20, w = 600, h = 300, cell_h = 80 }
--   for _, name in ipairs(names) do layout.item{ id = name } end
--   local cells = layout.end_layout()
--
-- Grid options:
--   cols          number of columns (default 1)
--   gap           cell gap: number or { x=, y= } (or { col=, row= })
--   padding       number or table
--   x, y, w, h    container rectangle (w/h may come from opts.win:get_size())
--   cell_h/row_h  base row height; a row grows if one of its items has a larger h
--   item fields:  id, colspan (default 1), w, h, min_w/max_w, min_h/max_h,
--                 align ("stretch" default, "start", "center", "end"),
--                 valign ("stretch" default, "start", "center", "end")
--   A grid row with no cell_h/row_h and no item heights has height 0, so set one.
--
-- Hit testing (immediate mode):
--   layout.is_hovered(x, y, w, h [, win])           or layout.is_hovered(box [, win])
--   layout.is_clicked(x, y, w, h [, btn [, win]])   or layout.is_clicked(box [, btn [, win]])
-- `btn` defaults to "left". Without `win`, the engine's mouse.* helpers are used
-- (focused/active window). `is_clicked` is true on the frame the button is pressed
-- while the pointer is inside the rectangle.
--
-- Helper: layout.box(x, y, w, h [, padding [, gap]]) -> box
--         layout.inset(box [, padding]) -> inner box with padding removed

local M = {}

local stack = {}

local function num(v, default)
    if type(v) == "number" then return v end
    return default
end

local function clamp(v, lo, hi)
    if hi ~= nil and v > hi then v = hi end
    if lo ~= nil and v < lo then v = lo end
    return v
end

local function parse_padding(p)
    if type(p) == "number" then return p, p, p, p end
    if type(p) ~= "table" then return 0, 0, 0, 0 end
    local x = num(p.x, nil)
    if x == nil then x = num(p.horizontal, nil) end
    local y = num(p.y, nil)
    if y == nil then y = num(p.vertical, nil) end
    local l = num(p.left, nil);   if l == nil then l = num(p.l, x) end
    local r = num(p.right, nil);  if r == nil then r = num(p.r, x) end
    local t = num(p.top, nil);    if t == nil then t = num(p.t, y) end
    local b = num(p.bottom, nil); if b == nil then b = num(p.b, y) end
    return l or 0, t or 0, r or 0, b or 0
end

local function parse_gap(gap)
    if type(gap) == "table" then
        local x = num(gap.x, nil)
        if x == nil then x = num(gap.col, nil) end
        if x == nil then x = num(gap.horizontal, nil) end
        local y = num(gap.y, nil)
        if y == nil then y = num(gap.row, nil) end
        if y == nil then y = num(gap.vertical, nil) end
        if x == nil and y == nil then
            x = num(gap[1], 0)
            y = num(gap[2], x)
        end
        if x == nil then x = y end
        if y == nil then y = x end
        return x or 0, y or 0
    end
    local g = num(gap, 0)
    return g, g
end

local function resolve_bounds(opts)
    local x = num(opts.x, 0)
    local y = num(opts.y, 0)
    local w, h = opts.w, opts.h
    if (w == nil or h == nil) and opts.win and opts.win.get_size then
        local ww, wh = opts.win:get_size()
        if w == nil then w = ww end
        if h == nil then h = wh end
    end
    return x, y, num(w, 0), num(h, 0)
end

local function make_box(x, y, w, h, padding, gap)
    return {
        x = num(x, 0), y = num(y, 0), w = num(w, 0), h = num(h, 0),
        padding = padding or 0, gap = gap or 0,
    }
end

function M.box(x, y, w, h, padding, gap)
    return make_box(x, y, w, h, padding, gap)
end

function M.inset(box, padding)
    if type(box) ~= "table" then return make_box(0, 0, 0, 0) end
    local l, t, r, b = parse_padding(padding == nil and box.padding or padding)
    return make_box(
        num(box.x, 0) + l,
        num(box.y, 0) + t,
        math.max(0, num(box.w, 0) - l - r),
        math.max(0, num(box.h, 0) - t - b)
    )
end

local function solve_flex(is_row, opts, specs)
    local x, y, w, h = resolve_bounds(opts)
    local l, t, r, b = parse_padding(opts.padding)
    local ix, iy = x + l, y + t
    local iw = math.max(0, w - l - r)
    local ih = math.max(0, h - t - b)

    local gap_x, gap_y = parse_gap(opts.gap)
    local main_gap, main_size, cross_size, cross_origin, main_origin
    if is_row then
        main_gap, main_size, cross_size, cross_origin, main_origin = gap_x, iw, ih, iy, ix
    else
        main_gap, main_size, cross_size, cross_origin, main_origin = gap_y, ih, iw, ix, iy
    end

    local default_align = opts.align or "stretch"
    local justify = opts.justify or "start"

    local items = {}
    local total_base = 0
    local total_grow = 0

    for i, spec in ipairs(specs) do
        local align = spec.align or default_align
        local main, cross, min_main, max_main, min_cross, max_cross
        if is_row then
            main, cross = spec.w, spec.h
            min_main, max_main = spec.min_w, spec.max_w
            min_cross, max_cross = spec.min_h, spec.max_h
        else
            main, cross = spec.h, spec.w
            min_main, max_main = spec.min_h, spec.max_h
            min_cross, max_cross = spec.min_w, spec.max_w
        end

        main = num(main, 0)
        main = clamp(main, min_main, max_main)

        if cross == nil and align == "stretch" then
            cross = cross_size
        end
        cross = num(cross, 0)
        cross = clamp(cross, min_cross, max_cross)

        local grow = num(spec.grow, 0)
        if grow < 0 then grow = 0 end

        items[i] = {
            spec = spec, grow = grow, main = main, cross = cross, align = align,
            min_main = min_main, max_main = max_main,
            min_cross = min_cross, max_cross = max_cross,
        }
        total_base = total_base + main
        total_grow = total_grow + grow
    end

    local n = #items
    local base_gap = n > 1 and main_gap * (n - 1) or 0
    local free = main_size - total_base - base_gap
    if total_grow > 0 and free > 0 then
        for _, it in ipairs(items) do
            if it.grow > 0 then
                it.main = clamp(it.main + free * (it.grow / total_grow),
                    it.min_main, it.max_main)
            end
        end
    end

    local used_main = 0
    for _, it in ipairs(items) do used_main = used_main + it.main end
    local remaining = main_size - used_main - base_gap

    local offset = 0
    local spacing = main_gap
    if justify == "center" then
        offset = remaining / 2
    elseif justify == "end" then
        offset = remaining
    elseif justify == "space-between" then
        if n > 1 and remaining > 0 then
            spacing = main_gap + remaining / (n - 1)
        end
    end

    local cursor = main_origin + offset
    local boxes = { by_id = {} }
    for i, it in ipairs(items) do
        local spec = it.spec
        local cross_pos = cross_origin
        if it.align == "center" then
            cross_pos = cross_pos + (cross_size - it.cross) / 2
        elseif it.align == "end" then
            cross_pos = cross_pos + cross_size - it.cross
        end

        local bx, by, bw, bh
        if is_row then
            bx, by, bw, bh = cursor, cross_pos, it.main, it.cross
        else
            bx, by, bw, bh = cross_pos, cursor, it.cross, it.main
        end
        cursor = cursor + it.main + spacing

        local box = {
            x = bx, y = by, w = bw, h = bh,
            id = spec.id, spec = spec, index = i,
        }
        boxes[i] = box
        if spec.id ~= nil then boxes.by_id[spec.id] = box end
    end
    return boxes
end

local function solve_grid(opts, specs)
    local x, y, w, h = resolve_bounds(opts)
    local l, t, r, b = parse_padding(opts.padding)
    local ix, iy = x + l, y + t
    local iw = math.max(0, w - l - r)
    local ih = math.max(0, h - t - b)

    local cols = math.max(1, math.floor(num(opts.cols, 1)))
    local gx, gy = parse_gap(opts.gap)
    local cell_w = math.max(0, (iw - gx * (cols - 1)) / cols)

    local cells = {}
    local row, col = 0, 0
    local row_count = 0
    for i, spec in ipairs(specs) do
        local span = math.floor(num(spec.colspan, 1))
        if span < 1 then span = 1 end
        if span > cols then span = cols end
        if col > 0 and col + span > cols then
            row = row + 1
            col = 0
        end
        local span_w = cell_w * span + gx * (span - 1)
        cells[i] = {
            spec = spec, row = row, col = col, span = span,
            span_w = span_w, index = i,
        }
        if row + 1 > row_count then row_count = row + 1 end
        col = col + span
        if col >= cols then
            col = 0
            row = row + 1
        end
    end

    local base_row_h = num(opts.row_h, nil)
    if base_row_h == nil then base_row_h = num(opts.cell_h, 0) end
    local row_heights = {}
    for r = 1, row_count do row_heights[r] = base_row_h end
    for _, cell in ipairs(cells) do
        local ih_item = num(cell.spec.h, nil)
        if ih_item ~= nil then
            local idx = cell.row + 1
            if ih_item > row_heights[idx] then row_heights[idx] = ih_item end
        end
    end

    local row_y = {}
    local ycur = iy
    for r = 1, row_count do
        row_y[r] = ycur
        ycur = ycur + row_heights[r] + gy
    end

    local boxes = { by_id = {} }
    for i, cell in ipairs(cells) do
        local spec = cell.spec
        local row_h = row_heights[cell.row + 1]
        local cell_x = ix + cell.col * (cell_w + gx)

        local bw = spec.w
        if bw == nil then
            bw = cell.span_w
        else
            bw = clamp(bw, spec.min_w, spec.max_w)
        end
        local bh = spec.h
        if bh == nil then
            bh = row_h
        else
            bh = clamp(bh, spec.min_h, spec.max_h)
        end

        local halign = spec.align or opts.align or "stretch"
        local valign = spec.valign or opts.valign or "stretch"
        local bx = cell_x
        if halign == "center" then
            bx = bx + (cell.span_w - bw) / 2
        elseif halign == "end" then
            bx = bx + cell.span_w - bw
        end
        local by = row_y[cell.row + 1]
        if valign == "center" then
            by = by + (row_h - bh) / 2
        elseif valign == "end" then
            by = by + row_h - bh
        end

        local box = {
            x = bx, y = by, w = bw, h = bh,
            id = spec.id, spec = spec, index = i,
            row = cell.row + 1, col = cell.col + 1, colspan = cell.span,
        }
        boxes[i] = box
        if spec.id ~= nil then boxes.by_id[spec.id] = box end
    end
    return boxes
end

function M.begin_row(opts)
    assert(type(opts) == "table" or opts == nil, "layout.begin_row: expected an options table")
    local container = { kind = "row", opts = opts or {}, specs = {} }
    stack[#stack + 1] = container
    return container
end

function M.begin_column(opts)
    assert(type(opts) == "table" or opts == nil, "layout.begin_column: expected an options table")
    local container = { kind = "column", opts = opts or {}, specs = {} }
    stack[#stack + 1] = container
    return container
end

function M.begin_grid(...)
    local args = { ... }
    local opts
    if type(args[1]) == "table" then
        opts = args[1]
    else
        opts = {}
        opts.cols = args[1]
        if args[2] ~= nil then opts.gap = args[2] end
        if args[3] ~= nil then opts.padding = args[3] end
        if type(args[4]) == "table" then
            for k, v in pairs(args[4]) do opts[k] = v end
        end
    end
    local container = { kind = "grid", opts = opts, specs = {} }
    stack[#stack + 1] = container
    return container
end

function M.item(spec)
    assert(#stack > 0, "layout.item: no active layout (call begin_row/begin_column/begin_grid first)")
    assert(type(spec) == "table" or spec == nil, "layout.item: expected a table")
    local container = stack[#stack]
    local s = spec or {}
    container.specs[#container.specs + 1] = s
    return s
end

function M.end_layout(callback)
    assert(#stack > 0, "layout.end_layout: no active layout")
    local container = table.remove(stack)
    local boxes
    if container.kind == "row" then
        boxes = solve_flex(true, container.opts, container.specs)
    elseif container.kind == "column" then
        boxes = solve_flex(false, container.opts, container.specs)
    else
        boxes = solve_grid(container.opts, container.specs)
    end
    if callback then
        assert(type(callback) == "function", "layout.end_layout: callback must be a function")
        for i, box in ipairs(boxes) do
            callback(box, box.spec, i)
        end
    end
    return boxes
end

-- Hit testing -------------------------------------------------------------------------------------

local function mouse_pos(win)
    if win and win.get_mouse_pos then
        local x, y = win:get_mouse_pos()
        return num(x, 0), num(y, 0)
    end
    local m = rawget(_G, "mouse")
    if m and m.get_pos then
        local x, y = m.get_pos()
        return num(x, 0), num(y, 0)
    end
    return 0, 0
end

local function mouse_pressed(btn, win)
    if win and win.is_mouse_pressed then
        return win:is_mouse_pressed(btn) == true
    end
    local m = rawget(_G, "mouse")
    if m and m.is_pressed then
        return m.is_pressed(btn) == true
    end
    return false
end

local function rect_of(...)
    local a, b, c, d = ...
    if type(a) == "table" then
        return num(a.x, 0), num(a.y, 0), num(a.w, 0), num(a.h, 0)
    end
    return num(a, 0), num(b, 0), num(c, 0), num(d, 0)
end

function M.is_hovered(...)
    local a, b, c, d, e = ...
    local x, y, w, h
    local win
    if type(a) == "table" then
        x, y, w, h = rect_of(a)
        win = b
    else
        x, y, w, h = rect_of(a, b, c, d)
        win = e
    end
    local mx, my = mouse_pos(win)
    return mx >= x and mx < x + w and my >= y and my < y + h
end

function M.is_clicked(...)
    local a, b, c, d, e, f = ...
    local x, y, w, h, btn, win
    if type(a) == "table" then
        x, y, w, h = rect_of(a)
        if type(b) == "table" then
            win = b
        else
            btn = b
            win = c
        end
    else
        x, y, w, h = rect_of(a, b, c, d)
        if type(e) == "table" then
            win = e
        else
            btn = e
            win = f
        end
    end
    if type(btn) ~= "string" then btn = "left" end
    if not M.is_hovered(x, y, w, h, win) then return false end
    return mouse_pressed(btn, win)
end

return M
