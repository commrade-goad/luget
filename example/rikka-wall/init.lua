-- Desktop wallpaper entrypoint for luget: subject shadow, clock/date/battery behind cutout,
-- and idle-driven rendering. Popup and lock screen share scene.lua and widgets.lua in pixel space.

local battery = require("battery")
local idle_inhibit = require("idle_inhibit")
local lock = require("lock")
local mpris = require("mpris")
local popup = require("popup")
local scene = require("scene")
local widgets = require("widgets")

local WALLPAPER_TARGET_FPS = 15
local MINUTE_WAKE_SLACK_IN_SECONDS = 0.05

wallpaper_state = wallpaper_state or {
    views = {},
    last_displayed_minute = nil,
    wallpaper_need_redraw = false,
}
local state = wallpaper_state

local function create_wallpaper_views()
    for _, view in ipairs(state.views) do view.win:destroy() end
    state.views = {}
    for _, monitor_info in ipairs(monitor.get_all()) do
        local wallpaper_window = window.create({
            x = monitor_info.x,
            y = monitor_info.y,
            w = monitor_info.w,
            h = monitor_info.h,
            title = "wallpaper " .. (monitor_info.name or monitor_info.id),
            ewmh_type = "desktop",
            sticky = true,
            click_through = true,
            wm_input = false,
            coords = "pixels",
            fps = WALLPAPER_TARGET_FPS,
            override_redirect = true,
            keep_below = true,
        })
        if wallpaper_window then
            wallpaper_window:set_wm_class("wallpaper", "LuGetWP")
            wallpaper_window:lower()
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
    widgets.on_workspace_changed(workspace.state())
    window.animate(false)
end

function on_monitors_changed()
    create_wallpaper_views()
    popup.on_monitors_changed()
    lock.on_monitors_changed()
    state.wallpaper_need_redraw = true
    window.request_redraw()
end

function on_workspace_changed(workspace_snapshot)
    widgets.on_workspace_changed(workspace_snapshot)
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
    if not frame then return end
    view.win:begin_drawing(1, 1, 1, 1)
    scene.draw_back_layer(frame)
    scene.draw_front_layer(frame)
    view.win:end_drawing()
end

function render()
    if lock.is_locked() then
        lock.render()
    elseif popup.is_open() then
        if state.wallpaper_needs_redraw then
            for _, view in ipairs(state.views) do
                draw_wallpaper_view(view)
            end
            state.wallpaper_needs_redraw = false
        end
        popup.render()
    else
        for _, view in ipairs(state.views) do
            draw_wallpaper_view(view)
        end
        state.wallpaper_needs_redraw = false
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
