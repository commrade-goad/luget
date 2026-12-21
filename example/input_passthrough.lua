-- Input passthrough / click-through windows.
--
-- `click_through = true` (same as `input = false`) gives a window an empty XShape input
-- region: it still draws, but pointer and keyboard events pass through to the window below.
-- Runtime methods:
--   win:set_click_through(bool)   win:set_input_enabled(bool)   win:is_input_enabled()
--   win:hide() / win:show()       (aliases: win:unmap() / win:map())
--
-- This example puts a click-through overlay on top of a normal window. Move and click over
-- the overlay: the base window keeps receiving the events (mouse readout and click count
-- update). SPACE toggles click-through, H hides/shows the overlay, ESC quits.

state = state or { frames = 0, clicks = 0, click_through = true, overlay_visible = true }

function init()
    state.title = font.load("sans", { size = 22, bold = true })
    state.body  = font.load("sans", { size = 16 })
    state.small = font.load("sans", { size = 14 })

    state.base = window.create({
        x = 100, y = 100, w = 620, h = 380,
        title = "base window (receives input)",
        ewmh_type = "normal", fps = 60,
    })
    state.overlay = window.create({
        x = 430, y = 210, w = 230, h = 190,
        title = "click-through overlay",
        override_redirect = true,
        click_through = true, -- empty input region; equivalent to input = false
        fps = 60,
    })

    state.click_through = true
    state.overlay_visible = true
    print("overlay created click-through; is_input_enabled =",
        tostring(state.overlay:is_input_enabled()))
end

function update(dt)
    state.frames = state.frames + 1
    local base = state.base
    local overlay = state.overlay

    if base and base:is_open() then
        if base:is_key_pressed("escape") then window.quit() end
        if base:is_mouse_pressed("left") then state.clicks = state.clicks + 1 end

        if base:is_key_pressed("space") then
            state.click_through = not state.click_through
            overlay:set_click_through(state.click_through)
            print("click_through =", tostring(state.click_through),
                "overlay is_input_enabled =", tostring(overlay:is_input_enabled()))
        end

        if base:is_key_pressed("h") then
            state.overlay_visible = not state.overlay_visible
            if state.overlay_visible then overlay:show() else overlay:hide() end
            print("overlay visible =", tostring(state.overlay_visible))
        end

        -- Keep the override-redirect overlay attached to the base client area.
        if overlay and state.overlay_visible then
            local bx, by = base:get_pos()
            local ox, oy = bx + 340, by + 130
            if state.overlay_x ~= ox or state.overlay_y ~= oy then
                state.overlay_x, state.overlay_y = ox, oy
                overlay:set_pos(ox, oy)
            end
        end
    else
        window.quit()
    end

    local limit = tonumber(os.getenv("SMOKE_FRAMES") or "")
    if limit and state.frames >= limit then window.quit() end
end

function render()
    local base = state.base
    if base and base:is_open() then
        local mx, my = base:get_mouse_pos()
        local sw, sh = base:get_size()
        base:begin_drawing(0.07, 0.08, 0.11, 1)
            draw.rect(24, 24, sw - 48, sh - 48, 0.12, 0.14, 0.20, 1)
            draw.text(state.title, "Input passthrough", 44, 44, "#e8ecff")
            draw.text(state.body, "Move and click over the overlay: this window still gets the events.", 44, 94, "#c8d3ec")
            draw.text(state.body, string.format("mouse: %d, %d    left clicks received: %d", mx, my, state.clicks),
                44, 134, "#9fc4ff")
            draw.text(state.body, "overlay is_input_enabled: " .. tostring(state.overlay:is_input_enabled()),
                44, 170, "#9fc4ff")
            draw.text(state.body, "overlay click-through: " .. tostring(state.click_through),
                44, 198, "#9fc4ff")
            draw.text(state.body, "SPACE  toggle click-through on the overlay", 44, 252, "#8fa3cc")
            draw.text(state.body, "H      hide / show the overlay (hide/unmap, show/map)", 44, 280, "#8fa3cc")
            draw.text(state.body, "ESC    quit", 44, 308, "#6f82a8")
        base:end_drawing()
    end

    local overlay = state.overlay
    if overlay and state.overlay_visible then
        local ow, oh = overlay:get_size()
        overlay:begin_drawing(0.72, 0.20, 0.15, 0.94)
            draw.rect(3, 3, ow - 6, oh - 6, 0.85, 0.32, 0.22, 0.9)
            draw.text(state.body, "overlay window", 16, 14, "#fff2ec")
            draw.text(state.small, "is_input_enabled = " .. tostring(overlay:is_input_enabled()),
                16, 46, "#ffe0d0")
            draw.text_wrapped(state.small,
                "With click-through on, the base window underneath keeps receiving the mouse; clicking here still increments its counter.",
                16, 78, ow - 32, "#ffeae2")
        overlay:end_drawing()
    end
end

function shutdown()
    if state.overlay then state.overlay:destroy() end
    if state.base then state.base:destroy() end
end
