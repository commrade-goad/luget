-- Idle notification (the `idle` module) and the org.freedesktop.ScreenSaver inhibit service.
-- Try:  gdbus call --session -d org.freedesktop.ScreenSaver -o /org/freedesktop/ScreenSaver \
--         -m org.freedesktop.ScreenSaver.Inhibit demo "testing"       (the lock drops when gdbus exits)
-- Space toggles an inhibitor held by this script.
local inhibit = require("idle_inhibit")

state = state or { status = "starting", holders = 0, idle = false }
local big, small

function init()
    big, small = font.load("sans", { size = 20 }), font.load("sans", { size = 14 })
    state.win = window.create({ w = 420, h = 160, namespace = "luget-idle" })
    local ok, err = inhibit.start{
        on_change = function(active, list) state.holders = #list end,
    }
    state.status = ok and "serving org.freedesktop.ScreenSaver" or ("not serving: " .. tostring(err))

    idle.watch(5,
        function() state.idle = true;  print("idle"); io.stdout:flush(); window.request_redraw() end,
        function() state.idle = false; print("active again"); io.stdout:flush(); window.request_redraw() end)
end

function update()
    inhibit.update()
    if state.win:is_key_pressed("space") then
        if state.held then
            state.held.release()
            state.held = nil
        else
            state.held = inhibit.hold("demo", "space")
        end
    end
    if state.win:is_key_pressed("escape") then window.quit() end
end

function render()
    local w = state.win
    w:begin_drawing(0.09, 0.1, 0.13, 1)
        draw.text(big, state.idle and "idle" or "active", 20, 20, "#e8ecff")
        draw.text(small, "inhibitors: " .. state.holders, 20, 60, "#9fc4ff")
        draw.text(small, state.status, 20, 90, "#8fa3cc")
    w:end_drawing()
end

function shutdown()
    inhibit.stop()
end
