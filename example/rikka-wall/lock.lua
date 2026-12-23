-- Lock screen sharing the wallpaper scene and non-workspace widgets with a centered password box.
-- Uses PAM (common-auth / common-account on Debian). Keeps the password in a zeroable FFI char[?]
-- buffer instead of a Lua string (or textbox) so bytes can be wiped immediately after use.
--
--   dbus-send --session --type=method_call --dest=org.rikka.Lock /org/rikka/Lock org.rikka.Lock.Lock
--   dbus-send --session --type=method_call --dest=org.freedesktop.ScreenSaver /org/freedesktop/ScreenSaver org.freedesktop.ScreenSaver.Lock
--   loginctl lock-session

local ffi = require("ffi")
local layout = require("layout")
local pam = require("pam")
local scene = require("scene")
local widgets = require("widgets")

local is_dbus_available, dbus_module = pcall(require, "dbus")
local is_logind_available, logind_module = pcall(require, "logind")

local PAM_AUTH_SERVICE = "common-auth"
local PAM_ACCOUNT_SERVICE = "common-account"
local LOCK_DBUS_NAME = "org.rikka.Lock"
local LOCK_DBUS_PATH = "/org/rikka/Lock"
local LOCK_DBUS_INTERFACE = "org.rikka.Lock"

local MAXIMUM_PASSWORD_BYTES = 255
local ERROR_DISPLAY_SECONDS = 3.0
local STACK_RAISE_INTERVAL_IN_SECONDS = 1.0
local SLEEP_LOCK_RELEASE_DELAY_IN_SECONDS = 0.5

local COLOR_ERROR = "#b3261e"

local GLASS_BLUR_SHADER_PATH = "shaders/glass_blur.glsl"
local GLASS_BLUR_RADIUS_IN_PIXELS = 6
local COLOR_BOX_BACKGROUND = "#ffffffea"

local PASSWORD_BOX_WIDTH_AT_REFERENCE = 440
local PASSWORD_BOX_PADDING_AT_REFERENCE = 20
local PASSWORD_BOX_ROW_GAP_AT_REFERENCE = 10
local PASSWORD_BOX_UNDERLINE_GAP_AT_REFERENCE = 8
local PASSWORD_BOX_BORDER_THICKNESS_AT_REFERENCE = 2
local PASSWORD_HEADER_FONT_SIZE_AT_REFERENCE = 30
local PASSWORD_FIELD_FONT_SIZE_AT_REFERENCE = 20
local PASSWORD_ERROR_FONT_SIZE_AT_REFERENCE = 18

-- Persists across hot reloads so reloading while locked never unlocks the session.
lock_screen_state = lock_screen_state or {
    views = {},
    is_locked = false,
    is_input_grabbed = false,
    password_buffer = ffi.new("char[?]", MAXIMUM_PASSWORD_BYTES + 1),
    password_byte_length = 0,
    is_checking_password = false,
    error_message = "",
    error_message_expire_time = 0,
    next_stack_raise_time = 0,
    popup_controller = nil,
    dbus_connection = nil,
    has_started_logind = false,
    sleep_delay_inhibitor = nil,
    sleep_inhibitor_release_time = nil,
    glass_blur_shader_handle = nil,
}
local state = lock_screen_state

local current_username = pam.user() or "?"
local M = {}

function M.is_locked()
    return state.is_locked
end

-- ============================================================
-- Password buffer (FFI bytes wiped with ffi.fill)
-- ============================================================

local function wipe_password_buffer()
    ffi.fill(state.password_buffer, MAXIMUM_PASSWORD_BYTES + 1, 0)
    state.password_byte_length = 0
end

local function append_utf8_bytes(text_bytes)
    for byte_index = 1, #text_bytes do
        if state.password_byte_length >= MAXIMUM_PASSWORD_BYTES then return end
        state.password_buffer[state.password_byte_length] = text_bytes:byte(byte_index)
        state.password_byte_length = state.password_byte_length + 1
    end
end

local function remove_last_utf8_character()
    while state.password_byte_length > 0 do
        state.password_byte_length = state.password_byte_length - 1
        local removed_byte = state.password_buffer[state.password_byte_length]
        state.password_buffer[state.password_byte_length] = 0
        if removed_byte < 0x80 or removed_byte >= 0xC0 then break end
    end
end

local function count_utf8_characters()
    local character_count = 0
    for byte_index = 0, state.password_byte_length - 1 do
        local byte_value = state.password_buffer[byte_index]
        if byte_value < 0x80 or byte_value >= 0xC0 then
            character_count = character_count + 1
        end
    end
    return character_count
end

local function unlock_session()
    state.is_locked = false
    wipe_password_buffer()
    for _, view in ipairs(state.views) do
        view.win:ungrab_input()
        view.win:destroy()
    end
    state.views = {}
    state.is_input_grabbed = false
    state.is_checking_password = false
    state.error_message = ""
    widgets.reset()
    window.request_redraw()
end

local function submit_password()
    if state.is_checking_password or state.password_byte_length == 0 then return end
    local forked_password_buffer = ffi.new("char[?]", state.password_byte_length + 1)
    ffi.copy(forked_password_buffer, state.password_buffer, state.password_byte_length)
    wipe_password_buffer()

    state.is_checking_password = true
    state.error_message = ""
    pam.start(
        current_username,
        forked_password_buffer,
        { service = PAM_AUTH_SERVICE, account_service = PAM_ACCOUNT_SERVICE },
        function(is_authenticated, failure_message)
            state.is_checking_password = false
            if is_authenticated then
                unlock_session()
            else
                state.error_message = (failure_message and failure_message ~= "")
                    and failure_message
                    or "Authentication failure"
                state.error_message_expire_time = window.get_time() + ERROR_DISPLAY_SECONDS
                window.request_redraw()
            end
        end
    )
    window.request_redraw()
end

-- ============================================================
-- Drawing (all pixel coordinates)
-- ============================================================

local function draw_password_box(frame)
    local ui_scale = frame.ui_scale_factor
    local box_width = scene.round_to_nearest_pixel(PASSWORD_BOX_WIDTH_AT_REFERENCE * ui_scale)
    local box_padding = scene.round_to_nearest_pixel(PASSWORD_BOX_PADDING_AT_REFERENCE * ui_scale)
    local row_gap = scene.round_to_nearest_pixel(PASSWORD_BOX_ROW_GAP_AT_REFERENCE * ui_scale)
    local underline_gap = scene.round_to_nearest_pixel(PASSWORD_BOX_UNDERLINE_GAP_AT_REFERENCE * ui_scale)
    local border_thickness = math.max(1, scene.round_to_nearest_pixel(PASSWORD_BOX_BORDER_THICKNESS_AT_REFERENCE * ui_scale))

    local header_font_size = PASSWORD_HEADER_FONT_SIZE_AT_REFERENCE * ui_scale
    local field_font_size = PASSWORD_FIELD_FONT_SIZE_AT_REFERENCE * ui_scale
    local error_font_size = PASSWORD_ERROR_FONT_SIZE_AT_REFERENCE * ui_scale
    local header_font = scene.get_font(scene.FONT_FAMILY_MONO, header_font_size)
    local field_font = scene.get_font(scene.FONT_FAMILY_MONO, field_font_size)
    local error_font = scene.get_font(scene.FONT_FAMILY_MONO, error_font_size)

    local header_height = scene.round_to_nearest_pixel(scene.measure_line_height(header_font, header_font_size))
    local field_height = scene.round_to_nearest_pixel(scene.measure_line_height(field_font, field_font_size))
    local box_height = box_padding * 2
        + header_height
        + row_gap
        + field_height
        + underline_gap
        + border_thickness

    local box_x = scene.round_to_nearest_pixel((frame.window_width_in_pixels - box_width) * 0.5)
    local box_y = scene.round_to_nearest_pixel((frame.window_height_in_pixels - box_height) * 0.5)

    widgets.draw_hover_glow("password-box", box_x, box_y, box_width, box_height)
    widgets.register_hit_region("password-box", box_x, box_y, box_width, box_height, {})

    layout.begin_column({
          x = box_x,
          y = box_y,
          w = box_width,
          h = box_height,
          padding = box_padding,
          gap = row_gap,
    })
    layout.item({ id = "header", h = header_height })
    layout.item({ id = "field", h = field_height + underline_gap + border_thickness })
    local box_rows = layout.end_layout()

    local header_box = box_rows.by_id.header
    local field_box = box_rows.by_id.field

    draw.push_clip(box_x, box_y, box_width, box_height)

    if state.glass_blur_shader_handle and frame.has_valid_wallpaper then
       shader.use(state.glass_blur_shader_handle)
       shader.set_texture(state.glass_blur_shader_handle, "tex", scene.get_wallpaper_image(), 0)
       shader.set_float(state.glass_blur_shader_handle, "radius_px", GLASS_BLUR_RADIUS_IN_PIXELS)
       draw.shader_rect(
          frame.wallpaper_draw_x,
          frame.wallpaper_draw_y,
          frame.wallpaper_draw_width,
          frame.wallpaper_draw_height
       )
       shader.reset()
    end
    draw.rect(box_x, box_y, box_width, box_height, COLOR_BOX_BACKGROUND)

    draw.text(header_font, current_username, header_box.x, header_box.y, widgets.COLOR_SOFT)

    if state.error_message ~= "" and window.get_time() < state.error_message_expire_time then
        draw.text(error_font, state.error_message, header_box.x + header_box.w, header_box.y, COLOR_ERROR, { align = "right" })
    end

    local character_count = count_utf8_characters()
    if character_count == 0 then
        local placeholder = state.is_checking_password and "checking..." or "password"
        draw.text(field_font, placeholder, field_box.x, field_box.y, widgets.COLOR_FAINT)
    else
        draw.text(field_font, string.rep("*", character_count), field_box.x, field_box.y, widgets.COLOR_INK)
    end

    draw.pop_clip()
end

local function draw_lock_view(view)
    local target_window = view.win
    local frame = widgets.begin_frame(view)
    if not frame then return end

    target_window:begin_drawing(1, 1, 1, 1)
    local below_scene_text_y = scene.draw_back_layer(frame)
    scene.draw_front_layer(frame)
    widgets.draw(below_scene_text_y, { show_workspaces = false, show_tray = false })
    draw_password_box(frame)
    target_window:end_drawing()
end

function M.render()
    if not state.is_locked then return end
    for _, view in ipairs(state.views) do
        draw_lock_view(view)
    end
end

-- ============================================================
-- Lock windows, input grabbing, and event handling
-- ============================================================

local function create_lock_views()
    for _, view in ipairs(state.views) do
        view.win:ungrab_input()
        view.win:destroy()
    end
    state.views = {}
    state.is_input_grabbed = false

    for _, monitor_info in ipairs(monitor.get_all()) do
        local lock_window = window.create({
            x = monitor_info.x,
            y = monitor_info.y,
            w = monitor_info.w,
            h = monitor_info.h,
            title = "lock " .. (monitor_info.name or monitor_info.id),
            wm_class = { "lock", "Rikka" },
            override_redirect = true,
            coords = "pixels",
        })
        if lock_window then
            lock_window:set_cursor("default")
            state.views[#state.views + 1] = { win = lock_window, hit_regions = {} }
        end
    end
end

local function attempt_input_grab()
    local primary_view = state.views[1]
    if not primary_view then return end
    primary_view.win:focus()
    state.is_input_grabbed = primary_view.win:grab_input()
end

function M.lock()
    if state.is_locked then return end
    if state.popup_controller and state.popup_controller.is_open() then
        state.popup_controller.close()
    end

    state.is_locked = true
    state.is_checking_password = false
    state.error_message = ""
    state.next_stack_raise_time = 0
    wipe_password_buffer()
    widgets.show()
    create_lock_views()
    for _, view in ipairs(state.views) do view.win:raise() end
    attempt_input_grab()
    window.request_redraw()
end

function M.on_monitors_changed()
    if not state.is_locked then return end
    create_lock_views()
    for _, view in ipairs(state.views) do view.win:raise() end
    attempt_input_grab()
end

function M.update_logind()
    local current_time = window.get_time()
    if state.sleep_inhibitor_release_time and current_time >= state.sleep_inhibitor_release_time then
        if state.sleep_delay_inhibitor then
            state.sleep_delay_inhibitor:release()
            state.sleep_delay_inhibitor = nil
        end
        state.sleep_inhibitor_release_time = nil
    end
    if state.has_started_logind and is_logind_available then
        logind_module.update()
    end
end

function M.update(delta_time_in_seconds)
    pam.update()
    M.update_logind()
    if not state.is_locked then return end

    local current_time = window.get_time()
    if current_time >= state.next_stack_raise_time then
        state.next_stack_raise_time = current_time + STACK_RAISE_INTERVAL_IN_SECONDS
        for _, view in ipairs(state.views) do view.win:raise() end
        if not state.is_input_grabbed then attempt_input_grab() end
    end

    local did_password_change = false
    for _, view in ipairs(state.views) do
        local target_window = view.win
        local typed_text = target_window:get_text()
        if typed_text ~= "" and not state.is_checking_password then
            append_utf8_bytes(typed_text)
            did_password_change = true
        end
        if target_window:is_key_pressed("backspace") or target_window:is_key_repeated("backspace") then
            remove_last_utf8_character()
            did_password_change = true
        end
        if target_window:is_key_pressed("u") and target_window:has_mod("ctrl") then
            wipe_password_buffer()
            did_password_change = true
        end
        if target_window:is_key_pressed("escape") then
            wipe_password_buffer()
            did_password_change = true
        end
        if target_window:is_key_pressed("return") or target_window:is_key_pressed("kp_enter") then
            submit_password()
        end
    end

    if did_password_change then
        state.error_message = ""
        window.request_redraw()
    end
    if state.error_message ~= "" then
        if current_time >= state.error_message_expire_time then
            state.error_message = ""
            window.request_redraw()
        else
            window.wake_in(math.max(0.05, state.error_message_expire_time - current_time))
        end
    end

    widgets.update(state.views, delta_time_in_seconds)
end

-- ============================================================
-- Startup and teardown
-- ============================================================

local function start_logind_integration()
    if state.has_started_logind or not is_logind_available then return end
    local did_start = logind_module.start({
        on_lock = M.lock,
        on_sleep = function()
            M.lock()
            state.sleep_inhibitor_release_time = window.get_time() + SLEEP_LOCK_RELEASE_DELAY_IN_SECONDS
            window.wake_in(SLEEP_LOCK_RELEASE_DELAY_IN_SECONDS + 0.1)
        end,
        on_resume = function()
            if not state.sleep_delay_inhibitor then
                state.sleep_delay_inhibitor = logind_module.inhibit_sleep("rikka-lock", "lock before suspend")
            end
        end,
    })
    if not did_start then return end
    state.has_started_logind = true
    state.sleep_delay_inhibitor = logind_module.inhibit_sleep("rikka-lock", "lock before suspend")
end

function M.start(options)
   options = options or {}
   state.glass_blur_shader_handle = shader.load(GLASS_BLUR_SHADER_PATH)
   state.popup_controller = options.popup_controller
   if state.popup_controller then
      state.popup_controller.should_block_open = M.is_locked
   end

   if not state.dbus_connection and is_dbus_available then
      local bus = dbus_module.connect("session")
      if bus and bus:request_name(LOCK_DBUS_NAME) then
         bus:on_method(LOCK_DBUS_PATH, LOCK_DBUS_INTERFACE, "Lock", function() M.lock() end)
         bus:on_method(LOCK_DBUS_PATH, LOCK_DBUS_INTERFACE, "IsLocked", function() return "b", state.is_locked end)
         state.dbus_connection = bus
      elseif bus then
         bus:close()
         io.stderr:write("lock: " .. LOCK_DBUS_NAME .. " is already owned by another process\n")
      end
   end
   start_logind_integration()
end

function M.shutdown()
    if state.sleep_delay_inhibitor then
        state.sleep_delay_inhibitor:release()
        state.sleep_delay_inhibitor = nil
    end
    if state.has_started_logind and is_logind_available then
        logind_module.stop()
        state.has_started_logind = false
    end
    if state.dbus_connection then
        state.dbus_connection:close()
        state.dbus_connection = nil
    end
end

return M
