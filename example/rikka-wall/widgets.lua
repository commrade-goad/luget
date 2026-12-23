-- The widgets the popup and the lock screen share: the awake pill, the workspaces, what is playing,
-- volume and brightness, with their hover glow, click, drag and scroll handling. The owner (popup.lua,
-- lock.lua) makes the windows and calls, per frame:
--
--   widgets.begin(view)          after view.win:begin_drawing and the scene: lays out for that window
--   widgets.draw{ workspaces = true }
--   widgets.update(views, dt)    from update(dt) while the windows are on screen: pointer, polling, easing
--   widgets.reset()              when they go away
--
-- `view` is { win = window, hits = {} }. The drawing helpers (rect, text, hit, glow, pill) are exported
-- for the owner's own bits (the popup's X, the lock screen's password box).
local scene = require("scene")
local mpris = require("mpris")
local brightness = require("brightness")
local idle_inhibit = require("idle_inhibit")

local INK, SOFT, FAINT, TRACK = scene.INK, scene.SOFT, scene.FAINT, scene.TRACK
local HIT = "#00000005"       -- barely visible: the pills and the X
local MONO, SERIF = scene.FONT_MONO, scene.FONT_SERIF
local EASE_SECONDS = 0.15
local GLOW_PAD = 24           -- screen pixels the hover glow reaches

local M = {}

widgets_state = widgets_state or {
    hover = nil, drag = nil, ease = {},
    ws = {}, vol = nil, bri = nil,
    pos = nil, art = {}, t = 0, next_poll = 0, next_pos = 0,
}
local P = widgets_state

local function clamp(v, lo, hi) return math.max(lo, math.min(hi, v)) end
M.clamp = clamp

local function cut(text, n)
    local chars, count = {}, 0
    for ch in (text or ""):gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        count = count + 1
        if count > n then return table.concat(chars, "", 1, n - 3) .. "..." end
        chars[count] = ch
    end
    return text or ""
end

local function clock(seconds)
    seconds = math.max(0, math.floor(seconds or 0))
    return string.format("%d:%02d", math.floor(seconds / 60), seconds % 60)
end

local function redraw() window.request_redraw() end

function M.init()
    P.glow = shader.load("shaders/glow.glsl")
    P.gray = shader.load("shaders/gray.glsl")
end

-- ============================================================
-- System state: volume and brightness are read while the popup is open
-- ============================================================

local SINK = "@DEFAULT_AUDIO_SINK@"

local function parse_volume(out)
    local level = out:match("Volume: ([%d%.]+)%s*%[?")
    if level and not out:find("front") then   -- wpctl: "Volume: 0.45 [MUTED]"
        return { level = tonumber(level), muted = out:find("MUTED") ~= nil }
    end
    local pct = out:match("(%d+)%%")          -- pactl: "... / 45% / ..." and "Mute: yes"
    if pct then return { level = tonumber(pct) / 100, muted = out:find("Mute: yes") ~= nil } end
end

local function refresh_volume()
    proc.exec("wpctl get-volume " .. SINK .. " 2>/dev/null || { pactl get-sink-volume @DEFAULT_SINK@; pactl get-sink-mute @DEFAULT_SINK@; } 2>/dev/null",
        { timeout = 2, queue = "volume-read" },
        function(out, code)
            local v = code == 0 and parse_volume(out) or nil
            if v ~= nil or P.vol ~= nil then P.vol = v or false end
            redraw()
        end)
end

local last_volume_sent
local function set_volume(level)
    level = clamp(level, 0, 1)
    P.vol = { level = level, muted = false }
    local pct = math.floor(level * 100 + 0.5)
    if pct == last_volume_sent then return end
    last_volume_sent = pct
    proc.exec(string.format("wpctl set-mute %s 0 2>/dev/null; wpctl set-volume %s %.2f 2>/dev/null || pactl set-sink-volume @DEFAULT_SINK@ %d%%",
        SINK, SINK, level, pct), { timeout = 2, queue = "volume-write" }, function() end)
end

local function toggle_mute()
    if P.vol then P.vol.muted = not P.vol.muted end
    proc.exec("wpctl set-mute " .. SINK .. " toggle 2>/dev/null || pactl set-sink-mute @DEFAULT_SINK@ toggle",
        { timeout = 2, queue = "volume-write" }, function() refresh_volume() end)
end

local function refresh_brightness()
    local pct = brightness.get()
    P.bri = pct and pct / 100 or false
end

local function set_brightness(level)
    level = clamp(level, 0.01, 1)
    P.bri = level
    brightness.set(level * 100)
end

local function toggle_awake()
    if P.hold then
        P.hold:release()
        P.hold = nil
    else
        P.hold = idle_inhibit.hold("rikka", "kept awake from the popup")
    end
    redraw()
end

-- ============================================================
-- Workspaces
-- ============================================================

function M.on_workspace_changed(state)
    local list = {}
    for i = 1, state.number or 0 do
        local count = 0
        for _, c in ipairs(state.clients or {}) do
            if c.desktop == i - 1 then count = count + 1 end
        end
        list[#list + 1] = {
            index = i - 1,
            name = (state.names and state.names[i]) or tostring(i),
            active = (state.current == i - 1),
            windows = count,
        }
    end
    P.ws = list
end

-- ============================================================
-- Album art
-- ============================================================

local function art_image(url)
    if not url or url == "" then return nil end
    local cached = P.art[url]
    if cached ~= nil then return cached or nil end
    local path = url:match("^file://(.*)$")
    local handle = false
    if path then
        path = path:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end)
        handle = image.load(path) or false
    end
    P.art[url] = handle    -- remote art (http) is not fetched: it shows no cover
    return handle or nil
end

-- ============================================================
-- Drawing. Everything is laid out in screen pixels and handed to draw.* as window fractions.
-- ============================================================

local V   -- the view being drawn: { win, f = frame, sw, sh, hits = {} }

local function rect(x, y, w, h, color) draw.rect(x / V.sw, y / V.sh, w / V.sw, h / V.sh, color) end

local function text(fnt, str, x, y, color, align)
    draw.text(fnt, str, x / V.sw, y / V.sh, color, { align = align })
end

-- Registers a clickable area for this frame; update() reads the areas of the last one. Later ones win.
local function hit(id, x, y, w, h, handlers)
    handlers.id, handlers.x, handlers.y, handlers.w, handlers.h = id, x, y, w, h
    V.hits[#V.hits + 1] = handlers
end

local function glow(id, x, y, w, h)
    local a = P.ease[id] or 0
    if a <= 0.004 then return end
    local g = P.glow
    shader.use(g)
    shader.set_float(g, "amount", a)
    shader.set_float(g, "pad_px", GLOW_PAD)
    draw.shader_rect((x - GLOW_PAD) / V.sw, (y - GLOW_PAD) / V.sh, (w + 2 * GLOW_PAD) / V.sw, (h + 2 * GLOW_PAD) / V.sh)
    shader.reset()
end

local function pill(id, right, y, str, dark, color, on_click)
    local f = V.f
    local fnt = scene.font(MONO, 24 * f.s)
    local tw, th = font.measure(fnt, str)
    local pad = 4 * f.s
    local w, h = tw + 2 * pad, th + 2 * pad
    local x = right - w
    glow(id, x, y, w, h)
    rect(x, y, w, h, dark and INK or HIT)
    text(fnt, str, x + pad, y + pad, color)
    hit(id, x, y, w, h, { click = on_click })
    return x
end

local function top_row(f, show_workspaces)
    local right = f.X(1792) * V.sw
    local y = f.Y(36) * V.sh
    local gap = 8 * f.s
    local awake = idle_inhibit.active()
    right = pill("awake", right, y, awake and " awake " or " idle ", awake, awake and "#ffffff" or FAINT, toggle_awake)
    local list = show_workspaces and P.ws or {}
    if #list > 0 then right = right - 16 * f.s end
    for i = #list, 1, -1 do
        local w = list[i]
        local color = w.active and "#ffffff" or (w.windows > 0 and SOFT or FAINT)
        right = pill("ws-" .. w.index, right - gap, y, " " .. w.name .. " ", w.active, color,
            function() workspace.switch(w.index) end)
    end
end

-- A labelled bar: click or drag to set it, scroll to nudge it, click the label for `toggle`.
local function slider(f, ypic, label, level, str, dim, set, toggle)
    local s = f.s
    local bx, bw = f.X(1424) * V.sw, 264 * s
    local y = f.Y(ypic) * V.sh
    local color = dim and FAINT or INK
    local fnt = scene.font(MONO, 22 * s)
    local lx, lw = f.X(1312) * V.sw, 104 * s

    glow("label-" .. label, lx, y - 6 * s, lw, 34 * s)
    text(fnt, label, lx, y, dim and FAINT or SOFT)
    glow("bar-" .. label, bx, y + 11 * s, bw, 4 * s)
    rect(bx, y + 11 * s, bw, 4 * s, TRACK)
    rect(bx, y + 11 * s, math.max(1, bw * clamp(level, 0, 1)), 4 * s, color)
    text(fnt, str, f.X(1792) * V.sw, y, dim and FAINT or SOFT, "right")

    local function nudge(wheel) set(clamp(level + wheel * 0.05, 0, 1)) end
    hit("bar-" .. label, bx - 8 * s, y - 6 * s, bw + 16 * s, 34 * s, {
        drag = function(mx) set(clamp((mx - bx) / bw, 0, 1)) end,
        scroll = nudge,
    })
    hit("label-" .. label, lx, y - 6 * s, lw, 34 * s, {
        click = toggle, scroll = nudge,
    })
end

local function volume(f)
    local v = P.vol
    if not v then return end
    slider(f, 784, "VOL", v.level, v.muted and "muted" or string.format("%d%%", v.level * 100 + 0.5), v.muted,
        set_volume, toggle_mute)
end

local function brightness_slider(f)
    local b = P.bri
    if not b then return end
    slider(f, 826, "BRI", b, string.format("%d%%", b * 100 + 0.5), false, set_brightness, nil)
end

local function media(f)
    local m = mpris.active()
    if not m then return end
    local s = f.s
    local md = m.metadata or {}
    local playing = m.status == "Playing"
    local length = (md.length or 0) / 1e6
    local right = f.X(1792) * V.sw
    local art = art_image(md.art_url)
    local text_right = art and f.X(1656) * V.sw or right

    if art then
        local x, y, size = f.X(1672) * V.sw, f.Y(548) * V.sh, 120 * s
        shader.use(P.gray)
        shader.set_texture(P.gray, "tex", art, 0)
        draw.shader_rect(x / V.sw, y / V.sh, size / V.sw, size / V.sh)
        shader.reset()
    end

    local title = (md.title and md.title ~= "") and md.title or m.identity or ""
    text(scene.font(SERIF, 32 * s), cut(title, 22), text_right, f.Y(548) * V.sh, INK, "right")
    if md.artist and md.artist ~= "" then
        text(scene.font(MONO, 20 * s), cut(md.artist, 28), text_right, f.Y(596) * V.sh, SOFT, "right")
    end
    local position = P.pos or 0
    text(scene.font(MONO, 18 * s),
        length > 0 and (clock(position) .. " / " .. clock(length)) or (m.status or ""):lower(),
        text_right, f.Y(632) * V.sh, FAINT, "right")

    local bx, bw, by = f.X(1312) * V.sw, 480 * s, f.Y(684) * V.sh
    local fraction = length > 0 and clamp(position / length, 0, 1) or 0
    glow("seek", bx, by, bw, 4 * s)
    rect(bx, by, bw, 4 * s, TRACK)
    rect(bx, by, math.max(1, bw * fraction), 4 * s, INK)
    hit("seek", bx, by - 10 * s, bw, 24 * s, {
        click = function(mx)
            if length > 0 and m.can_seek ~= false then
                mpris.set_position(clamp((mx - bx) / bw, 0, 1) * length * 1e6, m)
                P.pos = clamp((mx - bx) / bw, 0, 1) * length
            end
        end,
    })

    local buttons = {
        { "|<", m.can_go_previous, mpris.previous },
        { playing and "||" or ">", playing and m.can_pause or m.can_play, mpris.play_pause },
        { ">|", m.can_go_next, mpris.next },
    }
    local fnt = scene.font(MONO, 30 * s)
    for i, b in ipairs(buttons) do
        local x = f.X(1792 - 64 * (4 - i)) * V.sw
        local y = f.Y(698) * V.sh
        local id = "media-" .. i
        local enabled = b[2] ~= false
        if enabled then glow(id, x, y, 64 * s, 48 * s) end
        text(fnt, b[1], x + 32 * s, f.Y(704) * V.sh, enabled and INK or FAINT, "center")
        hit(id, x, y, 64 * s, 48 * s, { click = enabled and function() b[3](m) end or nil })
    end
end


function M.begin(view)
    local f = scene.frame(view.win)
    if not f then return nil end
    V = view
    V.f, V.sw, V.sh, V.hits = f, f.sw, f.sh, {}
    return f
end

local ok_systray, systray = pcall(require, "systray")

local function screen_pos(view, x, y)
    local wx, wy = view.win:get_pos()
    return math.floor(wx + x), math.floor(wy + y)
end

local function close_menu()
    P.menu = nil
    redraw()
end

local function open_menu(item, view, x, y)
    local tree = item:menu()
    if not tree then
        item:context_menu(screen_pos(view, x, y))
        return
    end
    P.menu = { item = item, win = view.win, tree = tree, open = {}, x = x, y = y }
    redraw()
end

local function tray(f)
    if not ok_systray then return end
    local view = V
    local size, gap = 28 * f.s, 10 * f.s
    local right = f.X(1792) * V.sw
    local y = f.Y(96) * V.sh

    local list = {}
    for _, item in ipairs(systray.items()) do
        if item.status ~= "Passive" then list[#list + 1] = item end
    end

    for i = #list, 1, -1 do
        local item = list[i]
        local x = right - size
        local id = "tray-" .. item.key
        glow(id, x, y, size, size)
        if item.icon then
            draw.image(item.icon, x / V.sw, y / V.sh, size / V.sw, size / V.sh)
        else
            rect(x, y, size, size, HIT)
            text(scene.font(MONO, 22 * f.s), (item.title or "?"):sub(1, 1):upper(), x + size / 2, y + 4 * f.s, SOFT, "center")
        end
        hit(id, x, y, size, size, {
            click = function(mx, my)
                if item.is_menu and item.has_menu then open_menu(item, view, x, y + size + 6 * f.s)
                else item:activate(screen_pos(view, mx, my)) end
            end,
            right = function(mx, my)
                if item.has_menu then open_menu(item, view, x, y + size + 6 * f.s)
                else item:context_menu(screen_pos(view, mx, my)) end
            end,
            middle = function(mx, my) item:secondary(screen_pos(view, mx, my)) end,
            scroll = function(d) item:scroll(d < 0 and 1 or -1) end,
        })
        right = x - gap
    end
end

local function draw_menu(f)
    local m = P.menu
    if not m or m.win ~= V.win then return end
    local s = f.s
    local fnt = scene.font(MONO, 15 * s)
    local rh = 26 * s
    local _, th = font.measure(fnt, "Ag")
    local ty = math.floor((rh - th) / 2 + 0.5)
    hit("menu-backdrop", 0, 0, V.sw, V.sh, { click = close_menu, right = close_menu })

    local entries = m.tree.children
    local x, y = m.x, m.y
    for level = 1, 8 do
        local width, height = 0, 8 * s
        for _, e in ipairs(entries) do
            if e.separator then
                height = height + 12 * s
            else
                width = math.max(width, (font.measure(fnt, e.label)))
                height = height + rh
            end
        end
        width = width + 44 * s
        x = clamp(x, 8 * s, V.sw - width - 8 * s)
        y = clamp(y, 8 * s, V.sh - height - 8 * s)
        rect(x - s, y - s, width + 2 * s, height + 2 * s, INK)
        rect(x, y, width, height, "#fffffff4")

        local opened, opened_y
        local row_y = y + 4 * s
        for _, e in ipairs(entries) do
            if e.separator then
                rect(x + 8 * s, row_y + 5 * s, width - 16 * s, math.max(1, s), TRACK)
                row_y = row_y + 12 * s
            else
                local id = "menu-" .. e.id
                if P.hover == id then
                    if e.submenu and e.enabled then
                        if m.open[level] ~= e.id then
                            m.open[level] = e.id
                            if #e.children == 0 then
                                local sub = m.item:menu(e.id, 1)
                                if sub then e.children = sub.children end
                            end
                            for i = level + 1, #m.open do m.open[i] = nil end
                        end
                    else
                        for i = level, #m.open do m.open[i] = nil end
                    end
                    rect(x + 2 * s, row_y, width - 4 * s, rh, "#00000014")
                end
                local color = e.enabled and INK or FAINT
                if e.toggle and e.checked then
                    text(fnt, e.toggle == "radio" and "\u{2022}" or "\u{2713}", x + 10 * s, row_y + ty, color)
                end
                text(fnt, e.label, x + 32 * s, row_y + ty, color)
                if e.submenu then text(fnt, ">", x + width - 18 * s, row_y + ty, color) end
                hit(id, x, row_y, width, rh, {
                    click = function()
                        if not e.enabled then return end
                        if e.submenu then
                            m.open[level] = e.id
                        else
                            m.item:menu_event(e.id)
                            close_menu()
                        end
                    end,
                })
                if m.open[level] == e.id then opened, opened_y = e, row_y end
                row_y = row_y + rh
            end
        end
        if not opened then break end
        entries = opened.children
        x, y = x + width, opened_y
    end
end

function M.menu_open() return P.menu ~= nil end
M.close_menu = close_menu

function M.draw(opts)
    opts = opts or {}
    local f = V.f
    top_row(f, opts.workspaces ~= false)
    if opts.tray then tray(f) end
    media(f)
    volume(f)
    brightness_slider(f)
    if opts.tray then draw_menu(f) end
end

M.rect, M.text, M.hit, M.glow, M.pill = rect, text, hit, glow, pill
M.INK, M.SOFT, M.FAINT, M.TRACK, M.HIT = INK, SOFT, FAINT, TRACK, HIT

-- ============================================================
-- Input and polling, once per wake-up while the windows are on screen
-- ============================================================

local function topmost(view, mx, my)
    for i = #view.hits, 1, -1 do
        local h = view.hits[i]
        if mx >= h.x and mx < h.x + h.w and my >= h.y and my < h.y + h.h then return h end
    end
end

function M.update(views, dt)
    P.t = P.t + dt

    local hover
    for _, view in ipairs(views) do
        local w = view.win
        local mx, my = w:get_mouse_pos()
        local h = w:is_hovered() and topmost(view, mx, my) or nil
        if h then hover = h.id end

        if h and w:is_mouse_pressed("left") then
            if h.click then h.click(mx, my) end
            if h.drag then P.drag = h; h.drag(mx) end
            redraw()
        end
        if h and h.right and w:is_mouse_pressed("right") then h.right(mx, my); redraw() end
        if h and h.middle and w:is_mouse_pressed("middle") then h.middle(mx, my); redraw() end
        if P.drag and w:is_mouse_down("left") then
            P.drag.drag(mx)
            redraw()
        end
        if P.drag and w:is_mouse_released("left") then P.drag = nil end

        local wheel = w:get_mouse_wheel()
        if wheel ~= 0 and h and h.scroll then h.scroll(-wheel); redraw() end
    end
    if P.drag and not hover and views[1] and not views[1].win:is_mouse_down("left") then P.drag = nil end
    P.hover = hover

    local moving = false
    local ids = {}
    for _, view in ipairs(views) do
        for _, h in ipairs(view.hits) do ids[h.id] = true end
    end
    for id in pairs(ids) do
        local cur = P.ease[id] or 0
        local target = (id == hover) and 1 or 0
        if cur ~= target then
            local step = dt / EASE_SECONDS
            cur = cur < target and math.min(target, cur + step) or math.max(target, cur - step)
            P.ease[id] = cur
            moving = true
        end
    end
    if moving then redraw() end
    window.animate(moving)

    if P.t >= P.next_poll then
        P.next_poll = P.t + 1
        refresh_volume()
        refresh_brightness()
    end
    local m = mpris.active()
    if m and m.status == "Playing" and P.t >= P.next_pos then
        P.next_pos = P.t + 0.5
        P.pos = mpris.position(m) or P.pos
        redraw()
    end
    window.wake_in(0.5)
end

function M.show()
    P.t, P.next_poll, P.next_pos = 0, 0, 0
    P.pos = nil
    local m = mpris.active()
    if m then P.pos = mpris.position(m) end
end

function M.reset()
    P.hover, P.drag, P.menu = nil, nil, nil
    window.animate(false)
end

return M
