-- Idle tracking (xss.lua) and the org.freedesktop.ScreenSaver inhibit service (idle_inhibit.lua).
-- Try:  gdbus call --session -d org.freedesktop.ScreenSaver -o /org/freedesktop/ScreenSaver \
--         -m org.freedesktop.ScreenSaver.Inhibit demo "testing"       (the lock drops when gdbus exits)
local xss = require("xss")
local inhibit = require("idle_inhibit")

local state = { idle = 0, status = "starting" }
local big, small

function init()
    big, small = font.load("sans", { size = 20 }), font.load("sans", { size = 14 })
    win = window.create({ w = 420, h = 160, title = "idle", ewmh_type = "normal" })
    local ok, err = inhibit.start{
        on_change = function(active, list) state.holders = #list end,
    }
    state.status = ok and "serving org.freedesktop.ScreenSaver" or ("not serving: " .. tostring(err))

    xss.watch{
        after = 10, poll = 1,
        on_idle   = function(s) print(("idle for %.0fs"):format(s)) end,
        on_active = function()  print("active again") end,
    }
    window.wake_in(1)
end

function update(dt)
    xss.update()
    inhibit.update()
    local idle = xss.idle()
    if idle and math.floor(idle) ~= state.idle then state.idle = math.floor(idle); window.request_redraw() end
end

function render()
    win:begin_drawing(0.1, 0.11, 0.14, 1)
    draw.text(big, "idle: " .. state.idle .. " s", 16, 16, "#ffffff")
    draw.text(small, "inhibitors: " .. (state.holders or 0) .. (inhibit.active() and "  (screen stays on)" or ""), 16, 52, "#9fe0b0")
    draw.text(small, state.status, 16, 80, "#8890a0")
    win:end_drawing()
end
