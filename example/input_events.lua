-- Input state example: hover, pointer, clipboard, keyboard modifiers, key repeat and the
-- extended key-name aliases, plus a TextBox whose editing keys repeat while held.
--
-- Move the pointer into/out of the window and hold Backspace/Delete/Left/Right to see
-- `is_key_repeated` and repeated TextBox edits.

local TextBox = require("textbox")

state = state or { frames = 0, repeated = 0, pressed = 0 }

local ALIAS_KEYS = {
    "backspace", "delete", "insert", "home", "end",
    "pageup", "page_up", "pagedown", "page_down",
    "left", "right", "up", "down", "f12", "kp_enter",
}

function init()
    state.title = font.load("sans", { size = 22, bold = true })
    state.body  = font.load("sans", { size = 15 })
    state.small = font.load("sans", { size = 13 })
    state.win = window.create({
        x = 90, y = 90, w = 760, h = 500,
        namespace = "luget-input",
        keyboard = "on_demand",
        cursor = "text",
        fps = 60,
    })
    state.box = TextBox.new({
        font = state.body,
        text = "héllo world — hold arrows/backspace to repeat",
        max_length = 100,
    })
    state.last = "(press a key)"
end

function update(dt)
    state.frames = state.frames + 1
    local w = state.win
    if w and w:is_open() then
        if w:is_key_pressed("escape") then window.quit() end

        for _, key in ipairs(ALIAS_KEYS) do
            if w:is_key_repeated(key) then
                state.repeated = state.repeated + 1
                state.last = "repeat: " .. key
            end
            if w:is_key_pressed(key) then
                state.pressed = state.pressed + 1
                state.last = "press: " .. key
            end
        end
        if w:is_key_pressed("a") and w:has_mod("ctrl") then
            state.last = "ctrl+a via has_mod(\"ctrl\")"
        end
        state.both_mods = w:has_mod("shift", "ctrl")

        -- TextBox uses win:is_key_repeated for Backspace/Delete/Left/Right so holding
        -- an editing key keeps editing at the compositor's key-repeat rate.
        state.box:update(w)

        if w:is_mouse_pressed("left") then state.last = "click at " .. table.concat({ w:get_mouse_pos() }, ", ") end
        local wheel = w:get_mouse_wheel()
        if wheel ~= 0 then state.last = "wheel " .. wheel end

        if w:has_mod("ctrl") and w:is_key_pressed("c") then clipboard.set(state.box.text) end
        if w:has_mod("ctrl") and w:is_key_pressed("v") then state.box:insert(clipboard.get() or "") end
    elseif w then
        window.quit()
    end

    local limit = tonumber(os.getenv("SMOKE_FRAMES") or "")
    if limit and state.frames >= limit then window.quit() end
end

function render()
    local w = state.win
    if not (w and w:is_open()) then return end

    local sw, sh = w:get_size()
    local mx, my = w:get_mouse_pos()
    local hovered = w:is_hovered()

    local mods = {}
    for _, name in ipairs { "shift", "ctrl", "alt", "super" } do
        if w:has_mod(name) then mods[#mods + 1] = name end
    end

    w:begin_drawing(0.07, 0.08, 0.11, 1)
        draw.rect(20, 18, sw - 40, 64, 0.12, 0.14, 0.20, 1)
        draw.text(state.title, "input events", 36, 32, "#e8ecff")

        -- Hover indicator: changes when the pointer enters/leaves the window.
        draw.rect(36, 104, 220, 72,
            hovered and 0.20 or 0.12, hovered and 0.42 or 0.14, hovered and 0.70 or 0.20, 1)
        draw.text(state.body, "is_hovered = " .. tostring(hovered), 52, 128, "#e8ecff")

        draw.text(state.body, string.format("local mouse:  %d, %d", mx, my), 290, 108, "#b8c7e6")
        draw.text(state.body, "modifiers: " .. (#mods > 0 and table.concat(mods, "+") or "none") ..
            "    has_mod(\"shift\",\"ctrl\") = " .. tostring(state.both_mods),
            36, 190, "#9fc4ff")
        draw.text(state.body, string.format("key presses: %d   repeat frames: %d",
            state.pressed, state.repeated), 36, 220, "#9fc4ff")
        draw.text(state.body, state.last, 36, 250, "#ffd28a")

        draw.rect(36, 292, sw - 72, 46, 0.16, 0.18, 0.26, 1)
        draw.text(state.body, state.box.text, 50, 303, "#e8ecff")

        draw.text(state.small,
            "Hold Backspace / Delete / Left / Right: TextBox repeats edits and is_key_repeated() fires.",
            36, 360, "#8fa3cc")
        draw.text(state.small,
            "Aliases: backspace, delete, insert, home, end, pageup/page_up, pagedown/page_down,",
            36, 386, "#6f82a8")
        draw.text(state.small,
            "left, right, up, down, f12, kp_enter ...  has_mod(\"shift\"), has_mod(\"ctrl\",\"shift\")",
            36, 410, "#6f82a8")
        draw.text(state.small, "Ctrl+C copies the box, Ctrl+V pastes into it. ESC quits", 36, sh - 32, "#6f82a8")
    w:end_drawing()
end

function shutdown()
    if state.win then state.win:destroy() end
end
