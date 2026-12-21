-- Window object methods: position, size, lifetime/time, title, EWMH class and struts.
--
-- `win` is the value returned by window.create; methods use `:` like `win:set_pos(x, y)`.
-- Escape closes the window (or set SMOKE_FRAMES=N to auto-exit after N frames).

state = state or { frames = 0 }

function init()
    local w = window.create({
        x = 140, y = 100, w = 620, h = 360,
        title = "window methods", ewmh_type = "normal", fps = 60,
    })
    state.win = w
    state.title = font.load("sans", { size = 22, bold = true })
    state.body  = font.load("sans", { size = 16 })
    state.start = w:get_time()

    -- Position is in root/window pixels for get_pos/set_pos.
    local x, y = w:get_pos()
    print(string.format("initial pos: %d,%d", x, y))
    w:set_pos(x + 40, y + 30)
    x, y = w:get_pos()
    print(string.format("after set_pos: %d,%d", x, y))

    -- WM hints: class, strut reservation and title can be changed after creation.
    w:set_wm_class("window-methods", "WindowMethods") -- set_wmclass(...) is an alias
    w:set_title("window methods (moved)")
    w:set_strut("top", 24)   -- reserve 24px on the top edge (useful for bars/docks)
    w:clear_strut()          -- remove the reservation

    print("methods:",
        "get_pos", type(w.get_pos),
        "set_pos", type(w.set_pos),
        "get_size", type(w.get_size),
        "set_size", type(w.set_size),
        "get_time", type(w.get_time),
        "set_title", type(w.set_title),
        "set_wm_class", type(w.set_wm_class),
        "set_wmclass", type(w.set_wmclass),
        "set_strut", type(w.set_strut),
        "clear_strut", type(w.clear_strut))
end

function update(dt)
    state.frames = state.frames + 1
    if state.win and state.win:is_key_pressed("escape") then window.quit() end
    local limit = tonumber(os.getenv("SMOKE_FRAMES") or "")
    if limit and state.frames >= limit then window.quit() end
end

function render()
    local w = state.win
    if not (w and w:is_open()) then return end

    local x, y = w:get_pos()
    local sw, sh = w:get_size()
    local elapsed = w:get_time() - state.start

    w:begin_drawing(0.07, 0.08, 0.11, 1)
        draw.rect(24, 24, sw - 48, sh - 48, 0.12, 0.14, 0.20, 1)
        draw.text(state.title, "Window methods", 44, 44, "#e8ecff")
        draw.text(state.body, string.format("win:get_pos() / set_pos()  ->  %d, %d", x, y), 44, 100, "#aab8d8")
        draw.text(state.body, string.format("win:get_size() / set_size() ->  %d x %d", sw, sh), 44, 130, "#aab8d8")
        draw.text(state.body, string.format("win:get_time() since start ->  %.2f s", elapsed), 44, 160, "#aab8d8")
        draw.text(state.body, "win:set_title(), set_wm_class() / set_wmclass()", 44, 200, "#aab8d8")
        draw.text(state.body, "win:set_strut(\"top\", 24) / clear_strut()", 44, 230, "#aab8d8")
        draw.text(state.body, "win:set_coords() / get_coords(), set_resizable() / is_resizable()", 44, 260, "#8fa3cc")
        draw.text(state.body, "ESC quits", 44, 300, "#6f82a8")
    w:end_drawing()
end

function shutdown()
    if state.win then state.win:destroy() end
end
