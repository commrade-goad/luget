-- Shared scene for the wallpaper, popup overlay, and lock screen:
-- wallpaper shadow, clock/date/battery stack, and foreground subject cutout.
-- Everything runs in pixel coordinates; wallpaper dimensions come from image.size().

local battery = require("battery")

local M = {}

local WALLPAPER_IMAGE_PATH = "wall-no-bg.png"
local SHADOW_SHADER_PATH = "shaders/shadow.glsl"
local SHADOW_BLUR_RADIUS_IN_PIXELS = 16

M.FONT_FAMILY_MONO = "New Heterodox Mono Plus"
M.FONT_FAMILY_SERIF = "Noto Serif"

M.COLOR_INK = "#262626"
M.COLOR_SOFT = "#3a3a3a"
M.COLOR_FAINT = "#9a9a9a"
M.COLOR_TRACK = "#26262622"
M.COLOR_WHITE = "#ffffff"
M.COLOR_HIT_SURFACE = "#00000004"

-- Reference layout metrics (scaled smoothly from the live window size).
local REFERENCE_WINDOW_HEIGHT_IN_PIXELS = 1080
local RIGHT_COLUMN_WIDTH_AT_REFERENCE = 480
local RIGHT_EDGE_MARGIN_AT_REFERENCE = 128
local TOP_EDGE_MARGIN_AT_REFERENCE = 36
local TOP_BAR_FONT_SIZE_AT_REFERENCE = 24
local TOP_BAR_PILL_VERTICAL_PADDING_AT_REFERENCE = 4
local TOP_BAR_TO_TRAY_GAP_AT_REFERENCE = 12
local TRAY_ICON_SIZE_AT_REFERENCE = 28

local CLOCK_FONT_SIZE_AT_REFERENCE = 300
local DATE_FONT_SIZE_AT_REFERENCE = 54
local BATTERY_FONT_SIZE_AT_REFERENCE = 24
local CLOCK_TO_DATE_GAP_AT_REFERENCE = 18
local DATE_TO_BATTERY_GAP_AT_REFERENCE = 6

scene_resource_state = scene_resource_state or {
    loaded_fonts_by_key = {},
    wallpaper_image_handle = nil,
    wallpaper_width_in_pixels = 0,
    wallpaper_height_in_pixels = 0,
    subject_shadow_shader_handle = nil,
}
local resources = scene_resource_state

function M.round_to_nearest_pixel(value)
    return math.floor(value + 0.5)
end

function M.get_font(font_family_name, font_size_in_pixels)
    local clamped_font_size = math.max(8, M.round_to_nearest_pixel(font_size_in_pixels))
    local cache_key = font_family_name .. ":" .. tostring(clamped_font_size)
    local cached_font = resources.loaded_fonts_by_key[cache_key]
    if not cached_font then
        cached_font = font.load(font_family_name, { size = clamped_font_size })
        resources.loaded_fonts_by_key[cache_key] = cached_font
    end
    return cached_font
end

function M.measure_line_height(font_handle, fallback_size_in_pixels)
    if font_handle then
        local _, _, line_height = font.metrics(font_handle)
        if line_height and line_height > 0 then return line_height end
    end
    return fallback_size_in_pixels * 1.2
end

function M.measure_ascent(font_handle, fallback_size_in_pixels)
    if font_handle then
        local ascent = font.metrics(font_handle)
        if ascent and ascent > 0 then return ascent end
    end
    return fallback_size_in_pixels
end

function M.measure_text_width(font_handle, text_string)
    if not font_handle or not text_string or text_string == "" then return 0 end
    local text_width = font.measure(font_handle, text_string)
    return text_width or 0
end

function M.get_wallpaper_image()
    return resources.wallpaper_image_handle
end

function M.load()
    local loaded_image_handle, loaded_width, loaded_height = image.load(WALLPAPER_IMAGE_PATH)
    resources.wallpaper_image_handle = loaded_image_handle
    if loaded_image_handle then
        local measured_width, measured_height = image.size(loaded_image_handle)
        resources.wallpaper_width_in_pixels = measured_width or loaded_width or 0
        resources.wallpaper_height_in_pixels = measured_height or loaded_height or 0
    else
        resources.wallpaper_width_in_pixels = 0
        resources.wallpaper_height_in_pixels = 0
    end
    resources.subject_shadow_shader_handle = shader.load(SHADOW_SHADER_PATH)
    for _, shadow in pairs(resources.shadow_buffers or {}) do buffer.destroy(shadow) end
    resources.shadow_buffers = {}
end

function M.compute_frame(target_window)
    local window_width_in_pixels, window_height_in_pixels = target_window:get_size()
    if window_width_in_pixels <= 0 or window_height_in_pixels <= 0 then return nil end

    local minimum_horizontal_span_at_reference = RIGHT_COLUMN_WIDTH_AT_REFERENCE + RIGHT_EDGE_MARGIN_AT_REFERENCE * 2
    local height_scale_factor = window_height_in_pixels / REFERENCE_WINDOW_HEIGHT_IN_PIXELS
    local width_scale_factor = window_width_in_pixels / minimum_horizontal_span_at_reference
    local ui_scale_factor = math.min(height_scale_factor, width_scale_factor)

    local wallpaper_width = resources.wallpaper_width_in_pixels
    local wallpaper_height = resources.wallpaper_height_in_pixels
    local has_valid_wallpaper = resources.wallpaper_image_handle ~= nil
        and wallpaper_width > 0
        and wallpaper_height > 0

    local wallpaper_draw_x = 0
    local wallpaper_draw_y = 0
    local wallpaper_draw_width = 0
    local wallpaper_draw_height = 0
    if has_valid_wallpaper then
        local wallpaper_cover_scale = math.max(
            window_width_in_pixels / wallpaper_width,
            window_height_in_pixels / wallpaper_height
        )
        wallpaper_draw_width = wallpaper_width * wallpaper_cover_scale
        wallpaper_draw_height = wallpaper_height * wallpaper_cover_scale
        wallpaper_draw_x = (window_width_in_pixels - wallpaper_draw_width) * 0.5
        wallpaper_draw_y = (window_height_in_pixels - wallpaper_draw_height) * 0.5
    end

    local right_edge_margin = M.round_to_nearest_pixel(RIGHT_EDGE_MARGIN_AT_REFERENCE * ui_scale_factor)
    local top_edge_margin = M.round_to_nearest_pixel(TOP_EDGE_MARGIN_AT_REFERENCE * ui_scale_factor)
    local right_column_width = M.round_to_nearest_pixel(RIGHT_COLUMN_WIDTH_AT_REFERENCE * ui_scale_factor)
    local right_edge_x = window_width_in_pixels - right_edge_margin
    local right_column_x = right_edge_x - right_column_width

    local top_bar_font_size = TOP_BAR_FONT_SIZE_AT_REFERENCE * ui_scale_factor
    local top_bar_font = M.get_font(M.FONT_FAMILY_MONO, top_bar_font_size)
    local top_bar_vertical_padding = M.round_to_nearest_pixel(TOP_BAR_PILL_VERTICAL_PADDING_AT_REFERENCE * ui_scale_factor)
    local top_bar_height = M.round_to_nearest_pixel(M.measure_line_height(top_bar_font, top_bar_font_size)) + top_bar_vertical_padding * 2

    local tray_row_y = top_edge_margin + top_bar_height + M.round_to_nearest_pixel(TOP_BAR_TO_TRAY_GAP_AT_REFERENCE * ui_scale_factor)
    local tray_icon_size = M.round_to_nearest_pixel(TRAY_ICON_SIZE_AT_REFERENCE * ui_scale_factor)
    local clock_top_y = tray_row_y

    return {
        window_width_in_pixels = window_width_in_pixels,
        window_height_in_pixels = window_height_in_pixels,
        ui_scale_factor = ui_scale_factor,

        has_valid_wallpaper = has_valid_wallpaper,
        wallpaper_draw_x = wallpaper_draw_x,
        wallpaper_draw_y = wallpaper_draw_y,
        wallpaper_draw_width = wallpaper_draw_width,
        wallpaper_draw_height = wallpaper_draw_height,

        right_edge_x = right_edge_x,
        right_column_x = right_column_x,
        right_column_width = right_column_width,

        top_bar_y = top_edge_margin,
        top_bar_height = top_bar_height,
        top_bar_font = top_bar_font,
        top_bar_vertical_padding = top_bar_vertical_padding,

        tray_row_y = tray_row_y,
        tray_icon_size = tray_icon_size,

        clock_top_y = clock_top_y,
    }
end

local function format_battery_status_text()
    local battery_info = battery.read()
    if not battery_info or not battery_info.percent then return nil end
    local status_prefix = battery_info.status == "Charging" and "Charging " or "Battery "
    return status_prefix .. tostring(M.round_to_nearest_pixel(battery_info.percent)) .. "%"
end

-- The shadow is a 32-sample blur over the whole picture, too slow to redo on every frame, so it is
-- rendered once per window size.
local function shadow_buffer(frame)
    local shadow_shader = resources.subject_shadow_shader_handle
    if not frame.has_valid_wallpaper or not shadow_shader then return nil end

    local width, height = frame.window_width_in_pixels, frame.window_height_in_pixels
    local key = width .. "x" .. height
    local cached = resources.shadow_buffers[key]
    if cached then return cached end

    local shadow = buffer.create(width, height)
    if not shadow then return nil end
    buffer.begin(shadow)
    shader.use(shadow_shader)
    shader.set_texture(shadow_shader, "tex", resources.wallpaper_image_handle, 0)
    shader.set_float(shadow_shader, "radius_px", SHADOW_BLUR_RADIUS_IN_PIXELS)
    draw.shader_rect(
        frame.wallpaper_draw_x,
        frame.wallpaper_draw_y,
        frame.wallpaper_draw_width,
        frame.wallpaper_draw_height
    )
    shader.reset()
    buffer.finish()

    resources.shadow_buffers[key] = shadow
    return shadow
end

function M.draw_back_layer(frame)
    local shadow = shadow_buffer(frame)
    if shadow then
        buffer.draw(shadow, 0, 0, frame.window_width_in_pixels, frame.window_height_in_pixels)
    end

    local ui_scale_factor = frame.ui_scale_factor
    local clock_font_size = CLOCK_FONT_SIZE_AT_REFERENCE * ui_scale_factor
    local date_font_size = DATE_FONT_SIZE_AT_REFERENCE * ui_scale_factor
    local battery_font_size = BATTERY_FONT_SIZE_AT_REFERENCE * ui_scale_factor

    local clock_font = M.get_font(M.FONT_FAMILY_MONO, clock_font_size)
    local date_font = M.get_font(M.FONT_FAMILY_SERIF, date_font_size)
    local battery_font = M.get_font(M.FONT_FAMILY_MONO, battery_font_size)

    local current_y = frame.clock_top_y

    draw.text(clock_font, os.date("%H:%M"), frame.right_edge_x, current_y, M.COLOR_INK, { align = "right" })
    current_y = current_y
       + M.round_to_nearest_pixel(M.measure_ascent(clock_font, clock_font_size))
       + M.round_to_nearest_pixel(CLOCK_TO_DATE_GAP_AT_REFERENCE * ui_scale_factor)

    draw.text(date_font, os.date("%A, %d %B"), frame.right_edge_x, current_y, M.COLOR_SOFT, { align = "right" })
    current_y = current_y + M.round_to_nearest_pixel(M.measure_line_height(date_font, date_font_size))

    local battery_status_text = format_battery_status_text()
    if battery_status_text then
        current_y = current_y + M.round_to_nearest_pixel(DATE_TO_BATTERY_GAP_AT_REFERENCE * ui_scale_factor)
        draw.text(battery_font, battery_status_text, frame.right_edge_x, current_y, M.COLOR_SOFT, { align = "right" })
        current_y = current_y + M.round_to_nearest_pixel(M.measure_line_height(battery_font, battery_font_size))
    end

    return current_y
end

function M.draw_front_layer(frame)
    if not frame.has_valid_wallpaper then return end
    draw.image(
        resources.wallpaper_image_handle,
        frame.wallpaper_draw_x,
        frame.wallpaper_draw_y,
        frame.wallpaper_draw_width,
        frame.wallpaper_draw_height
    )
end

return M
