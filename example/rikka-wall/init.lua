-- The rikka wallpaper for animation-engine: the picture, a soft shadow behind its subject, and the
-- clock, date and battery sitting between the two, so the subject stands in front of the time.
-- The popup (popup.lua) and the lock screen (lock.lua) are their own files, opened over D-Bus (see their
-- headers); they share the scene (scene.lua) and the widgets (widgets.lua) and only exist on screen
-- while they are open.
--
--   animation-engine rikka-wall/init.lua
--
-- The wallpaper windows are `desktop` type and click-through, so every click, scroll and key goes to
-- whatever is below. One window per monitor, drawn in normalized (0..1) coordinates, so a resize
-- reflows by itself. The loop is idle: a frame only when the minute changes, the battery changes, a
-- window is exposed, the monitors change or the popup is open.

local battery = require("battery")
local idle_inhibit = require("idle_inhibit")
local mpris = require("mpris")
local scene = require("scene")
local popup = require("popup")
local lock = require("lock")
local widgets = require("widgets")

state = state or { views = {} }

local function create_views()
    for _, v in ipairs(state.views) do v.win:destroy() end
    state.views = {}
    for _, m in ipairs(monitor.get_all()) do
        local win = window.create({
            x = m.x, y = m.y, w = m.w, h = m.h,
            title = "wallpaper " .. (m.name or m.id),
            ewmh_type = "desktop", sticky = true,
            click_through = true,     -- no input at all: everything passes through
            wm_input = false,         -- never takes keyboard focus
            coords = "normalized",
            fps = 15,
            override_redirect = true,
            keep_below = true,
        })
        if win then
          state.views[#state.views + 1] = { win = win }
          win:set_wm_class("wallpaper", "LuGetWP")
          win:lower()
        end
    end
end

function init()
    scene.load()
    create_views()
    battery.start{ on_change = function() window.request_redraw() end }
    idle_inhibit.start{
        on_change = function() window.request_redraw() end,
        on_lock = lock.lock,    -- org.freedesktop.ScreenSaver.Lock, for an idle daemon
    }
    mpris.start{ on_change = function() if popup.is_open() or lock.is_locked() then window.request_redraw() end end }
    widgets.init()
    popup.start()
    lock.start{ popup = popup }
    widgets.on_workspace_changed(workspace.state())
    window.animate(false)
end

function on_monitors_changed()
    create_views()
    popup.on_monitors_changed()
    lock.on_monitors_changed()
    window.request_redraw()
end

function on_workspace_changed(s)
    widgets.on_workspace_changed(s)
end

local last_minute
function update(dt)
    battery.update()
    idle_inhibit.update()
    mpris.update()
    popup.update(dt)
    lock.update(dt)
    local minute = os.date("%H:%M")
    if minute ~= last_minute then
        last_minute = minute
        window.request_redraw()
    end
    window.wake_in(60 - (os.time() % 60) + 0.05)
end

local function draw_view(view)
    local w = view.win
    local f = scene.frame(w)
    if not f then return end
    w:begin_drawing(1, 1, 1, 1)
    scene.draw_back(f)
    scene.draw_front(f)
    w:end_drawing()
end

function render()
    if lock.is_locked() then
        lock.render()
    elseif popup.is_open() then
        popup.render()
    else
        for _, v in ipairs(state.views) do draw_view(v) end
    end
end
