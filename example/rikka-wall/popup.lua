-- Full-screen overlay window per monitor showing the shared scene and interactive widgets.
-- Serves org.rikka.Popup (Toggle / Open / Close) on the session bus and stays unmapped while closed.

local scene = require("scene")
local widgets = require("widgets")

local is_systray_available, systray_module = pcall(require, "systray")
local is_dbus_available, dbus_module = pcall(require, "dbus")

local POPUP_DBUS_NAME = "org.rikka.Popup"
local POPUP_DBUS_PATH = "/org/rikka/Popup"
local POPUP_DBUS_INTERFACE = "org.rikka.Popup"
local VIGNETTE_SHADER_PATH = "shaders/vignette.glsl"

local CLOSE_BUTTON_MARGIN_AT_REFERENCE = 40
local CLOSE_BUTTON_SIZE_AT_REFERENCE = 64
local CLOSE_BUTTON_FONT_SIZE_AT_REFERENCE = 40

popup_overlay_state = popup_overlay_state or {
    views = {},
    is_open = false,
    vignette_shader_handle = nil,
    dbus_connection = nil,
}
local state = popup_overlay_state

local M = {}

local function draw_close_button(frame)
    local ui_scale = frame.ui_scale_factor
    local button_margin = scene.round_to_nearest_pixel(CLOSE_BUTTON_MARGIN_AT_REFERENCE * ui_scale)
    local button_size = scene.round_to_nearest_pixel(CLOSE_BUTTON_SIZE_AT_REFERENCE * ui_scale)
    local close_font = scene.get_font(scene.FONT_FAMILY_MONO, CLOSE_BUTTON_FONT_SIZE_AT_REFERENCE * ui_scale)
    local _, text_height = font.measure(close_font, "X")
    local text_y = button_margin + scene.round_to_nearest_pixel((button_size - (text_height or 0)) * 0.5)

    widgets.draw_hover_glow("close", button_margin, button_margin, button_size, button_size)
    draw.rect(button_margin, button_margin, button_size, button_size, widgets.COLOR_HIT_SURFACE)
    draw.text(close_font, "X", button_margin + button_size * 0.5, text_y, widgets.COLOR_INK, { align = "center" })
    widgets.register_hit_region("close", button_margin, button_margin, button_size, button_size, {
        on_click = function() M.close() end,
    })
end

local function draw_popup_view(view)
    local target_window = view.win
    local frame = widgets.begin_frame(view)
    if not frame then return end

    target_window:begin_drawing(0, 0, 0, 0)
    if state.vignette_shader_handle then
        shader.use(state.vignette_shader_handle)
        draw.shader_rect(0, 0, frame.window_width_in_pixels, frame.window_height_in_pixels)
        shader.reset()
    end

    local below_scene_text_y = scene.draw_back_layer(frame)
    scene.draw_front_layer(frame)
    draw_close_button(frame)
    widgets.draw(below_scene_text_y, { show_workspaces = true, show_tray = true })
    target_window:end_drawing()
end

function M.render()
    if not state.is_open then return end
    for _, view in ipairs(state.views) do
        draw_popup_view(view)
    end
end

function M.update(delta_time_in_seconds)
    if is_systray_available and systray_module.update then
        systray_module.update()
    end
    if not state.is_open then return end

    for _, view in ipairs(state.views) do
        if view.win:is_key_pressed("escape") then
            if widgets.is_menu_open() then
                widgets.close_menu()
            else
                M.close()
            end
            return
        end
    end
    widgets.update(state.views, delta_time_in_seconds)
end

local function create_popup_views()
    for _, view in ipairs(state.views) do view.win:destroy() end
    state.views = {}
    for _, monitor_info in ipairs(monitor.get_all()) do
        local popup_window = window.create({
            x = monitor_info.x,
            y = monitor_info.y,
            w = monitor_info.w,
            h = monitor_info.h,
            title = "popup " .. (monitor_info.name or monitor_info.id),
            wm_class = { "popup", "Rikka" },
            ewmh_type = "dialog",
            sticky = true,
            state = { "fullscreen", "above", "sticky", "skip_taskbar", "skip_pager" },
            coords = "pixels",
        })
        if popup_window then
            popup_window:set_cursor("default")
            state.views[#state.views + 1] = { win = popup_window, hit_regions = {} }
        end
    end
end

function M.is_open()
    return state.is_open
end

function M.open()
    if state.is_open then return end
    if M.should_block_open and M.should_block_open() then return end

    state.is_open = true
    widgets.show()
    if #state.views == 0 then
        create_popup_views()
    else
        for _, view in ipairs(state.views) do view.win:show() end
    end
    for _, view in ipairs(state.views) do view.win:raise() end
    if state.views[1] then state.views[1].win:focus() end
    window.request_redraw()
end

function M.close()
    if not state.is_open then return end
    state.is_open = false
    widgets.reset()
    for _, view in ipairs(state.views) do view.win:hide() end
    window.request_redraw()
end

function M.toggle()
    if state.is_open then M.close() else M.open() end
end

function M.on_monitors_changed()
    if #state.views == 0 then return end
    local was_open = state.is_open
    create_popup_views()
    if not was_open then
        for _, view in ipairs(state.views) do view.win:hide() end
    end
end

function M.start()
    state.vignette_shader_handle = shader.load(VIGNETTE_SHADER_PATH)

    if is_systray_available then
        systray_module.start({
            on_change = function()
                if state.is_open then window.request_redraw() end
            end,
        })
    end

    if state.dbus_connection or not is_dbus_available then return end
    local bus = dbus_module.connect("session")
    if not bus then return end
    if not bus:request_name(POPUP_DBUS_NAME) then
        bus:close()
        io.stderr:write("popup: " .. POPUP_DBUS_NAME .. " is already owned by another process\n")
        return
    end
    bus:on_method(POPUP_DBUS_PATH, POPUP_DBUS_INTERFACE, "Toggle", function() M.toggle() end)
    bus:on_method(POPUP_DBUS_PATH, POPUP_DBUS_INTERFACE, "Open", function() M.open() end)
    bus:on_method(POPUP_DBUS_PATH, POPUP_DBUS_INTERFACE, "Close", function() M.close() end)
    state.dbus_connection = bus
end

function M.shutdown()
    if is_systray_available then systray_module.stop() end
    if state.dbus_connection then
        state.dbus_connection:close()
        state.dbus_connection = nil
    end
end

return M
