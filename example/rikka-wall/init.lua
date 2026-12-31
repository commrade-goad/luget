-- Desktop wallpaper entrypoint for luget: subject shadow, clock/date/battery behind cutout,
-- and idle-driven rendering. Popup and lock screen share scene.lua and widgets.lua in pixel space.

local battery = require("battery")
local idle_inhibit = require("idle_inhibit")
local lock = require("lock")
local mpris = require("mpris")
local popup = require("popup")
local scene = require("scene")
local widgets = require("widgets")

local WALLPAPER_TARGET_FPS = 60
local MINUTE_WAKE_SLACK_IN_SECONDS = 0.05

wallpaper_state = wallpaper_state or {
    views = {},
    last_displayed_minute = nil,
    wallpaper_need_redraw = false,
}
local state = wallpaper_state

local function create_wallpaper_views()
    local monitors = monitor.get_all()
    if #monitors == 0 then return end

    for _, view in ipairs(state.views) do view.win:destroy() end
    state.views = {}
    for _, monitor_info in ipairs(monitors) do
        local wallpaper_window = window.create({
            monitor = monitor_info.name,
            layer = "background",
            fullscreen = true,
            keyboard = "none",
            click_through = true,
            coords = "pixels",
            namespace = "rikka-wallpaper",
            fps = WALLPAPER_TARGET_FPS,
            redraw_on_motion = false,
            opaque = true,
        })
        if wallpaper_window then
            state.views[#state.views + 1] = { win = wallpaper_window }
        end
    end
end

function init()
    scene.load()
    create_wallpaper_views()
    battery.start({
          on_change = function()
             state.wallpaper_need_redraw = true
             window.request_redraw()
          end
    })
    idle_inhibit.start({
        on_change = function() window.request_redraw() end,
        on_lock = lock.lock,
    })
    mpris.start({
        on_change = function()
            if popup.is_open() or lock.is_locked() then window.request_redraw() end
        end,
    })
    widgets.init()
    popup.start()
    lock.start({ popup_controller = popup })
    window.animate(false)
end

function on_monitors_changed()
    create_wallpaper_views()
    popup.on_monitors_changed()
    lock.on_monitors_changed()
    state.wallpaper_need_redraw = true
    window.request_redraw()
end

function on_workspace_changed()
    widgets.on_workspace_changed()
end

function update(delta_time_in_seconds)
    battery.update()
    idle_inhibit.update()
    mpris.update()
    popup.update(delta_time_in_seconds)
    lock.update(delta_time_in_seconds)

    local current_minute = os.date("%H:%M")
    if current_minute ~= state.last_displayed_minute then
       state.last_displayed_minute = current_minute
       state.wallpaper_need_redraw = true
       window.request_redraw()
    end
    window.wake_in(60 - (os.time() % 60) + MINUTE_WAKE_SLACK_IN_SECONDS)
end

local function draw_wallpaper_view(view)
    local frame = scene.compute_frame(view.win)
    if not frame then return true end
    if not view.win:begin_drawing(1, 1, 1, 1) then return false end
    scene.draw_back_layer(frame)
    scene.draw_front_layer(frame)
    view.win:end_drawing()
    return true
end

local function draw_wallpaper_views()
    local all_shown = true
    for _, view in ipairs(state.views) do
        all_shown = draw_wallpaper_view(view) and all_shown
    end
    -- A wallpaper that could not take a frame is drawn again later.
    state.wallpaper_need_redraw = not all_shown
end

function render()
    if lock.is_locked() then
        lock.render()
    elseif popup.is_open() then
        if state.wallpaper_need_redraw then draw_wallpaper_views() end
        popup.render()
    else
        draw_wallpaper_views()
    end
end

function shutdown()
    widgets.shutdown()
    popup.shutdown()
    lock.shutdown()
    mpris.stop()
    idle_inhibit.stop()
    battery.stop()
end
