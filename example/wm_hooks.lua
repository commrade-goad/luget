-- Window-manager hooks: cursors, input rectangles, WM_HINTS focusability, EWMH state,
-- desktops, stacking actions and a per-monitor strut.
--
-- The thin top bar is a dock window with `strut = { edge = "top", thickness = 28 }`:
-- omitting start/stop makes the strut span just the monitor containing the window.
-- It also sets `wm_input = false` (WM_HINTS.input), so it does not steal keyboard focus.
--
-- Main window keys:
--   C  cycle cursor shapes (and reset to the default cursor)
--   I  toggle input rectangles: only the top/bottom bands accept input, the middle
--      is click-through (clicks pass to whatever is underneath)
--   T  toggle WM_HINTS.input on this window (focusable / non-focus-stealing)
--   A  toggle _NET_WM_STATE_ABOVE
--   M  toggle _NET_WM_STATE_MAXIMIZED (VERT + HORZ)
--   D  toggle sticky _NET_WM_DESKTOP ("all") / return to the current workspace index
--   R  raise   L  lower   F  focus
--   P  toggle the bar's monitor-wide top strut
--   ESC quit

state = state or {
    frames = 0,
    cursor_index = 0,
    input_mode = "full",
    last_action = "",
}

local CURSORS = {
    "pointer", "text", "move", "crosshair", "wait",
    "ew-resize", "ns-resize", "help",
}

function init()
    state.title = font.load("sans", { size = 22, bold = true })
    state.body  = font.load("sans", { size = 15 })
    state.small = font.load("sans", { size = 13 })
    state.bar_font = font.load("sans", { size = 13 })

    local m = monitor.get_primary()
    local bar = window.create({
        monitor = m,
        x = 0, y = 0, w = m.w, h = 28,
        title = "wm hooks bar (monitor strut, wm_input = false)",
        ewmh_type = "dock",
        wm_input = false,
        strut = { edge = "top", thickness = 28 },
        fps = 30,
    })

    local w = window.create({
        x = 80, y = m.y + 80, w = 760, h = 500,
        title = "wm hooks",
        ewmh_type = "normal",
        fps = 30,
    })
    state.win = w
    state.bar = bar
    state.strut_on = true

    print(string.format("primary monitor: %s %dx%d+%d+%d", m.name, m.w, m.h, m.x, m.y))
    print("bar wm_input =", tostring(bar and bar:is_wm_input()), "states =",
        bar and table.concat(bar:get_states(), ",") or "")
    print("window states =", table.concat(w:get_states(), ","),
        "desktop =", tostring(w:get_desktop()), "wm_input =", tostring(w:is_wm_input()))
end

function update(dt)
    state.frames = state.frames + 1
    local w = state.win
    local bar = state.bar

    if w and w:is_open() then
        if w:is_key_pressed("escape") then window.quit() end

        if w:is_key_pressed("c") then
            state.cursor_index = state.cursor_index + 1
            if state.cursor_index > #CURSORS then
                state.cursor_index = 0
                w:set_cursor(nil) -- reset to the parent's default cursor
                state.last_action = "cursor reset (nil)"
            else
                local shape = CURSORS[state.cursor_index]
                w:set_cursor(shape)
                state.last_action = "cursor: " .. shape
            end
        end

        if w:is_key_pressed("i") then
            if state.input_mode == "full" then
                local sw, sh = w:get_size()
                w:set_input_rects({
                    { x = 0, y = 0, w = sw, h = 112 },
                    { x = 0, y = sh - 88, w = sw, h = 88 },
                })
                state.input_mode = "bands"
                state.last_action = "input rects: top + bottom bands only"
            else
                w:clear_input_rects()
                state.input_mode = "full"
                state.last_action = "input rects cleared (whole window)"
            end
        end

        if w:is_key_pressed("t") then
            local focusable = not w:is_wm_input()
            w:set_wm_input(focusable)
            state.last_action = "wm_input = " .. tostring(focusable)
        end

        if w:is_key_pressed("a") then
            local states = w:get_states()
            local above = false
            for _, s in ipairs(states) do if s == "above" then above = true end end
            w:set_state("above", not above)
            state.last_action = "toggle above -> " .. tostring(not above)
        end

        if w:is_key_pressed("m") then
            local states = w:get_states()
            local maximized = false
            for _, s in ipairs(states) do
                if s == "maximized_vert" or s == "maximized_horz" then maximized = true end
            end
            w:set_state("maximized", not maximized)
            state.last_action = "toggle maximized -> " .. tostring(not maximized)
        end

        if w:is_key_pressed("d") then
            if w:get_desktop() == "all" then
                local current = workspace.state().current or 0
                w:set_desktop(current)
                state.last_action = "desktop = " .. tostring(current)
            else
                w:set_desktop("all")
                state.last_action = "desktop = all (sticky)"
            end
        end

        if w:is_key_pressed("r") then w:raise();  state.last_action = "raise()" end
        if w:is_key_pressed("l") then w:lower();  state.last_action = "lower()" end
        if w:is_key_pressed("f") then w:focus();  state.last_action = "focus()" end

        if w:is_key_pressed("p") and bar then
            if state.strut_on == false then
                bar:set_strut("top", 28)
                state.strut_on = true
                state.last_action = "bar strut on (per-monitor span)"
            else
                bar:clear_strut()
                state.strut_on = false
                state.last_action = "bar strut cleared"
            end
        end
    elseif w then
        window.quit()
    end

    local limit = tonumber(os.getenv("SMOKE_FRAMES") or "")
    if limit and state.frames >= limit then window.quit() end
end

function render()
    local w = state.win
    if w and w:is_open() then
        local sw, sh = w:get_size()
        local states = w:get_states()
        local state_text = #states > 0 and table.concat(states, ", ") or "(none)"
        local bands = state.input_mode == "bands"

        w:begin_drawing(0.07, 0.08, 0.11, 1)

        -- Show the clickable input bands when set_input_rects() is active.
        if bands then
            draw.rect(0, 0, sw, 112, 0.30, 0.55, 0.95, 0.10)
            draw.rect(0, sh - 88, sw, 88, 0.30, 0.55, 0.95, 0.10)
            draw.rect(0, 110, sw, 2, 0.45, 0.70, 1.0, 0.7)
            draw.rect(0, sh - 90, sw, 2, 0.45, 0.70, 1.0, 0.7)
        end

        draw.rect(20, 18, sw - 40, 76, 0.12, 0.14, 0.20, 1)
        draw.text(state.title, "window-manager hooks", 38, 30, "#e8ecff")
        draw.text(state.small,
            string.format("cursor cycle: %s   wm_input=%s   state=%s",
                #CURSORS > 0 and (state.cursor_index == 0 and "default" or CURSORS[state.cursor_index]) or "default",
                tostring(w:is_wm_input()), state_text),
            38, 64, "#9fc4ff")

        draw.text(state.body, "desktop: " .. tostring(w:get_desktop()) ..
            "   input: " .. (bands and "top/bottom bands (middle click-through)" or "whole window") ..
            "   hovered: " .. tostring(w:is_hovered()),
            38, 140, "#b8c7e6")
        draw.text(state.body, "last: " .. (state.last_action ~= "" and state.last_action or "-"),
            38, 170, "#ffd28a")

        draw.text(state.body, "C  cycle cursor (then default)       I  toggle input rectangles", 38, 226, "#8fa3cc")
        draw.text(state.body, "T  toggle WM_HINTS.input             A  toggle above", 38, 256, "#8fa3cc")
        draw.text(state.body, "M  toggle maximized                  D  toggle sticky desktop \"all\"", 38, 286, "#8fa3cc")
        draw.text(state.body, "R raise   L lower   F focus          P  toggle bar strut", 38, 316, "#8fa3cc")
        draw.text(state.body, "The top dock bar reserved a per-monitor top strut and does not take focus.", 38, 368, "#6f82a8")
        draw.text(state.body, "ESC quits", 38, sh - 44, "#6f82a8")

        w:end_drawing()
    end

    local bar = state.bar
    if bar and bar:is_open() then
        local bw, bh = bar:get_size()
        bar:begin_drawing(0.10, 0.12, 0.18, 1)
            draw.text(state.bar_font,
                string.format("wm hooks bar  |  strut %s  |  wm_input=%s  |  desktop=%s",
                    state.strut_on == false and "cleared" or "top 28px (monitor span)",
                    tostring(bar:is_wm_input()), tostring(bar:get_desktop())),
                14, math.max(4, math.floor((bh - 14) / 2)), "#c8d6f0")
        bar:end_drawing()
    end
end

function shutdown()
    if state.bar then state.bar:destroy() end
    if state.win then state.win:destroy() end
end
