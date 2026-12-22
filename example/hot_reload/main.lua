-- Hot reload of the script and every file it requires, including nested requires.
--
-- Run it:
--     ./antest example/hot_reload/main.lua
--
-- While the window is open, edit mid.lua or nested.lua and save. The require wrapper remembers
-- which module requires which: a changed file reloads that module and the modules that require it
-- (editing nested.lua reloads nested and mid, editing mid.lua reloads only mid), then main.lua runs
-- again and calls on_reload(). Editing only main.lua re-runs no module, so their state is kept
-- (and `ffi.cdef` in a module is never declared twice). Libraries embedded in the executable
-- (sysfs, dbus, ...) are loaded once and never reloaded.
--
-- Escape closes the window; SMOKE_FRAMES=N auto-exits after N frames.

local mid = require("mid")

state = state or { reloads = 0, frames = 0 }

function init()
    state.win = window.create({
        x = 120, y = 100, w = 640, h = 330,
        title = "hot reload (edit mid.lua or nested.lua)", ewmh_type = "normal", fps = 60,
    })
    state.title = font.load("sans", { size = 22, bold = true })
    state.body  = font.load("sans", { size = 17 })
    state.small = font.load("sans", { size = 15 })
    print("init: mid=" .. mid.value .. " nested=" .. mid.nested.value)
end

function on_reload()
    state.reloads = state.reloads + 1
    print(string.format("on_reload #%d: mid=%s nested=%s",
        state.reloads, mid.value, mid.nested.value))
end

function update(dt)
    state.frames = state.frames + 1
    if state.win and state.win:is_key_pressed("escape") then state.win:close() end
    local limit = tonumber(os.getenv("SMOKE_FRAMES") or "")
    if limit and state.frames >= limit then window.quit() end
end

function render()
    local w = state.win
    if not (w and w:is_open()) then return end

    local sw, sh = w:get_size()
    w:begin_drawing(0.07, 0.08, 0.11, 1)
        draw.rect(24, 24, sw - 48, sh - 48, 0.12, 0.14, 0.20, 1)
        draw.text(state.title, "Hot reload", 40, 38, "#e8ecff")
        draw.text(state.body, "mid.value        = " .. tostring(mid.value), 44, 102, "#9fc4ff")
        draw.text(state.body, "mid.nested.value = " .. tostring(mid.nested.value), 44, 134, "#9fc4ff")
        draw.text(state.body, "reloads          = " .. tostring(state.reloads), 44, 166, "#c8d3ec")
        draw.text_wrapped(state.small,
            "Edit mid.lua or nested.lua and save while this window is open. main.lua re-runs and on_reload() prints the fresh values. ESC closes.",
            44, 220, sw - 88, "#aab8d8")
    w:end_drawing()
end

function shutdown()
    if state.win then state.win:destroy() end
end
