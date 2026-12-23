-- Shared interactive widgets used by popup.lua and lock.lua:
-- workspace pills, awake toggle, systray + dbusmenu, MPRIS media controls, volume (pipewire),
-- and brightness sliders. Everything uses pixel coordinates and embedded luget helpers.

local brightness = require("brightness")
local idle_inhibit = require("idle_inhibit")
local layout = require("layout")
local mpris = require("mpris")
local pipewire = require("pipewire")
local scene = require("scene")
local utf8 = require("utf8")

local is_systray_available, systray_module = pcall(require, "systray")

local M = {}

local COLOR_INK = scene.COLOR_INK
local COLOR_SOFT = scene.COLOR_SOFT
local COLOR_FAINT = scene.COLOR_FAINT
local COLOR_TRACK = scene.COLOR_TRACK
local COLOR_WHITE = scene.COLOR_WHITE
local COLOR_HIT_SURFACE = scene.COLOR_HIT_SURFACE
local COLOR_MENU_BACKGROUND = "#fffffff4"
local COLOR_MENU_HOVER_BACKGROUND = "#00000014"

local FONT_MONO = scene.FONT_FAMILY_MONO
local FONT_SERIF = scene.FONT_FAMILY_SERIF

local GLOW_SHADER_PATH = "shaders/glow.glsl"
local GRAYSCALE_SHADER_PATH = "shaders/gray.glsl"

local HOVER_EASE_DURATION_IN_SECONDS = 0.15
local HOVER_GLOW_PADDING_IN_PIXELS = 24
local HOVER_GLOW_VISIBILITY_THRESHOLD = 0.004

local SYSTEM_POLL_INTERVAL_IN_SECONDS = 1.0
local MEDIA_POSITION_POLL_INTERVAL_IN_SECONDS = 0.5
local IDLE_WAKE_INTERVAL_IN_SECONDS = 0.5

local VOLUME_SCROLL_STEP = 0.05
local BRIGHTNESS_SCROLL_STEP_PERCENT = 5
local MINIMUM_BRIGHTNESS_RATIO = 0.01
local PIPEWIRE_POLL_INTERVAL_IN_SECONDS = 5

local SECTION_GAP_AT_REFERENCE = 30
local SMALL_ELEMENT_GAP_AT_REFERENCE = 10
local PILL_GAP_AT_REFERENCE = 8
local PILL_HORIZONTAL_PADDING_AT_REFERENCE = 14
local WORKSPACE_TO_AWAKE_EXTRA_GAP_AT_REFERENCE = 16

local TRAY_ICON_GAP_AT_REFERENCE = 10
local TRAY_FALLBACK_FONT_SIZE_AT_REFERENCE = 16
local TRAY_MENU_GAP_AT_REFERENCE = 6

local MENU_FONT_SIZE_AT_REFERENCE = 15
local MENU_VERTICAL_PADDING_AT_REFERENCE = 4
local MENU_HORIZONTAL_PADDING_AT_REFERENCE = 8
local MENU_OUTER_PADDING_AT_REFERENCE = 4
local MENU_SEPARATOR_HEIGHT_AT_REFERENCE = 12
local MENU_SCREEN_MARGIN_AT_REFERENCE = 8
local MENU_MAX_SUBMENU_DEPTH = 8
local MENU_BORDER_THICKNESS_AT_REFERENCE = 1

local ALBUM_ART_SIZE_AT_REFERENCE = 120
local ALBUM_ART_GAP_AT_REFERENCE = 16
local MEDIA_TITLE_FONT_SIZE_AT_REFERENCE = 32
local MEDIA_ARTIST_FONT_SIZE_AT_REFERENCE = 20
local MEDIA_CLOCK_FONT_SIZE_AT_REFERENCE = 18
local MEDIA_TEXT_LINE_GAP_AT_REFERENCE = 6
local MEDIA_SEEK_BAR_THICKNESS_AT_REFERENCE = 4
local MEDIA_SEEK_HIT_HEIGHT_AT_REFERENCE = 24
local MEDIA_BUTTON_WIDTH_AT_REFERENCE = 64
local MEDIA_BUTTON_HEIGHT_AT_REFERENCE = 48
local MEDIA_BUTTON_FONT_SIZE_AT_REFERENCE = 30

local SLIDER_FONT_SIZE_AT_REFERENCE = 22
local SLIDER_ROW_HEIGHT_AT_REFERENCE = 34
local SLIDER_ROW_GAP_AT_REFERENCE = 8
local SLIDER_COLUMN_GAP_AT_REFERENCE = 8
local SLIDER_BAR_THICKNESS_AT_REFERENCE = 4
local SLIDER_HIT_HORIZONTAL_PADDING_AT_REFERENCE = 8
local SLIDER_MINIMUM_LABEL_PADDING_AT_REFERENCE = 8

local GLYPH_RADIO_DOT = utf8.char(0x2022)
local GLYPH_CHECKMARK = utf8.char(0x2713)

shared_widgets_state = shared_widgets_state or {
    hovered_region_id = nil,
    active_drag_region = nil,
    active_drag_window = nil,
    hover_ease_by_id = {},
    workspaces = {},
    brightness_ratio = nil,
    media_position_in_seconds = nil,
    album_art_cache_by_url = {},
    idle_inhibitor_hold = nil,
    active_menu = nil,
    glow_shader_handle = nil,
    grayscale_shader_handle = nil,
    has_active_views = false,
    is_pipewire_started = false,
    elapsed_seconds = 0,
    next_system_poll_time = 0,
    next_media_position_poll_time = 0,
}
local state = shared_widgets_state

local current_view = nil

local function clamp_number(value, minimum_value, maximum_value)
    return math.max(minimum_value, math.min(maximum_value, value))
end
M.clamp = clamp_number

local function request_redraw()
    window.request_redraw()
end

local function format_media_clock(total_seconds)
    local clamped_seconds = math.max(0, math.floor(total_seconds or 0))
    return string.format("%d:%02d", math.floor(clamped_seconds / 60), clamped_seconds % 60)
end

local function truncate_text_to_width(font_handle, text_string, maximum_width_in_pixels)
    text_string = text_string or ""
    if text_string == "" or maximum_width_in_pixels <= 0 then return "" end
    if scene.measure_text_width(font_handle, text_string) <= maximum_width_in_pixels then
        return text_string
    end

    local ellipsis_text = "..."
    local ellipsis_width = scene.measure_text_width(font_handle, ellipsis_text)
    if ellipsis_width >= maximum_width_in_pixels then return "" end

    local available_width = maximum_width_in_pixels - ellipsis_width
    local total_characters = utf8.len(text_string)
    local low_index = 0
    local high_index = total_characters
    while low_index < high_index do
        local middle_index = math.floor((low_index + high_index + 1) * 0.5)
        local candidate_prefix = utf8.sub(text_string, 1, middle_index)
        if scene.measure_text_width(font_handle, candidate_prefix) <= available_width then
            low_index = middle_index
        else
            high_index = middle_index - 1
        end
    end
    return utf8.sub(text_string, 1, low_index) .. ellipsis_text
end

local function draw_centered_text(font_handle, text_string, box, color)
    local _, text_height = font.measure(font_handle, text_string)
    local vertical_offset = scene.round_to_nearest_pixel((box.h - (text_height or 0)) * 0.5)
    draw.text(font_handle, text_string, box.x + box.w * 0.5, box.y + vertical_offset, color, { align = "center" })
end

local function window_point_to_screen_point(view, local_x, local_y)
    local window_x, window_y = view.win:get_pos()
    return math.floor(window_x + local_x), math.floor(window_y + local_y)
end

-- ============================================================
-- Lifecycle and system modules
-- ============================================================

function M.init()
    state.glow_shader_handle = shader.load(GLOW_SHADER_PATH)
    state.grayscale_shader_handle = shader.load(GRAYSCALE_SHADER_PATH)
    if not state.is_pipewire_started then
        pipewire.start({
            events = true,
            poll = PIPEWIRE_POLL_INTERVAL_IN_SECONDS,
            on_change = function()
                if state.has_active_views then request_redraw() end
            end,
        })
        state.is_pipewire_started = true
    end
end

function M.shutdown()
    if state.idle_inhibitor_hold then
        state.idle_inhibitor_hold:release()
        state.idle_inhibitor_hold = nil
    end
    if state.is_pipewire_started then
        pipewire.stop()
        state.is_pipewire_started = false
    end
end

local function refresh_brightness_state()
    local percent = brightness.get()
    state.brightness_ratio = percent and (percent / 100) or nil
end

local function set_brightness_ratio(target_ratio)
    local clamped_ratio = clamp_number(target_ratio, MINIMUM_BRIGHTNESS_RATIO, 1)
    state.brightness_ratio = clamped_ratio
    brightness.set(clamped_ratio * 100)
end

local function toggle_awake_inhibitor()
    if state.idle_inhibitor_hold then
        state.idle_inhibitor_hold:release()
        state.idle_inhibitor_hold = nil
    else
        state.idle_inhibitor_hold = idle_inhibit.hold("rikka", "kept awake from the popup")
    end
    request_redraw()
end

function M.on_workspace_changed(workspace_snapshot)
    local workspace_entries = {}
    local desktop_count = workspace_snapshot.number or 0
    for desktop_number = 1, desktop_count do
        local desktop_index = desktop_number - 1
        local window_count = 0
        for _, client_info in ipairs(workspace_snapshot.clients or {}) do
            if client_info.desktop == desktop_index then window_count = window_count + 1 end
        end
        local desktop_name = (workspace_snapshot.names and workspace_snapshot.names[desktop_number])
            or tostring(desktop_number)
        workspace_entries[#workspace_entries + 1] = {
            index = desktop_index,
            name = desktop_name,
            is_active = workspace_snapshot.current == desktop_index,
            window_count = window_count,
        }
    end
    state.workspaces = workspace_entries
end

local function load_album_art_image(art_url)
    if not art_url or art_url == "" then return nil end
    local cached_handle = state.album_art_cache_by_url[art_url]
    if cached_handle ~= nil then return cached_handle or nil end

    local local_file_path = art_url:match("^file://(.*)$")
    local image_handle = false
    if local_file_path then
        local decoded_path = local_file_path:gsub("%%(%x%x)", function(hex_byte)
            return string.char(tonumber(hex_byte, 16))
        end)
        image_handle = image.load(decoded_path) or false
    end
    state.album_art_cache_by_url[art_url] = image_handle
    return image_handle or nil
end

-- ============================================================
-- Drawing and hit-region helpers (all pixel coordinates)
-- ============================================================

local function register_hit_region(region_id, x, y, width, height, handlers)
    handlers.id = region_id
    handlers.x = x
    handlers.y = y
    handlers.w = width
    handlers.h = height
    current_view.hit_regions[#current_view.hit_regions + 1] = handlers
end

local function draw_hover_glow(region_id, x, y, width, height)
    local ease_amount = state.hover_ease_by_id[region_id] or 0
    if ease_amount <= HOVER_GLOW_VISIBILITY_THRESHOLD or not state.glow_shader_handle then return end
    shader.use(state.glow_shader_handle)
    shader.set_float(state.glow_shader_handle, "amount", ease_amount)
    shader.set_float(state.glow_shader_handle, "pad_px", HOVER_GLOW_PADDING_IN_PIXELS)
    draw.shader_rect(
        x - HOVER_GLOW_PADDING_IN_PIXELS,
        y - HOVER_GLOW_PADDING_IN_PIXELS,
        width + HOVER_GLOW_PADDING_IN_PIXELS * 2,
        height + HOVER_GLOW_PADDING_IN_PIXELS * 2
    )
    shader.reset()
end

local function close_tray_menu()
    state.active_menu = nil
    request_redraw()
end

local function open_tray_menu(tray_item, view, menu_origin_x, menu_origin_y)
    local menu_tree = tray_item:menu()
    if not menu_tree then
        tray_item:context_menu(window_point_to_screen_point(view, menu_origin_x, menu_origin_y))
        return
    end
    state.active_menu = {
        tray_item = tray_item,
        owner_window = view.win,
        root_tree = menu_tree,
        open_submenu_id_by_level = {},
        origin_x = menu_origin_x,
        origin_y = menu_origin_y,
    }
    request_redraw()
end

local function ensure_submenu_loaded(active_menu, menu_entry)
    if menu_entry.submenu_loaded or #menu_entry.children > 0 then return end
    menu_entry.submenu_loaded = true
    local fetched_submenu = active_menu.tray_item:menu(menu_entry.id, 1)
    if fetched_submenu and fetched_submenu.children then
        menu_entry.children = fetched_submenu.children
    end
end

-- ============================================================
-- Individual widget sections
-- ============================================================

local function draw_top_bar_row(frame, should_show_workspaces)
    local ui_scale = frame.ui_scale_factor
    local pill_font = frame.top_bar_font
    local pill_gap = scene.round_to_nearest_pixel(PILL_GAP_AT_REFERENCE * ui_scale)
    local pill_horizontal_padding = scene.round_to_nearest_pixel(PILL_HORIZONTAL_PADDING_AT_REFERENCE * ui_scale)
    local extra_gap_before_awake = scene.round_to_nearest_pixel(WORKSPACE_TO_AWAKE_EXTRA_GAP_AT_REFERENCE * ui_scale)

    local pill_descriptors = {}
    local workspace_list = should_show_workspaces and state.workspaces or {}
    for _, workspace_entry in ipairs(workspace_list) do
        local text_color = workspace_entry.is_active and COLOR_WHITE
            or (workspace_entry.window_count > 0 and COLOR_SOFT or COLOR_FAINT)
        pill_descriptors[#pill_descriptors + 1] = {
            id = "ws-" .. tostring(workspace_entry.index),
            label = workspace_entry.name,
            is_dark = workspace_entry.is_active,
            text_color = text_color,
            on_click = function() workspace.switch(workspace_entry.index) end,
        }
    end

    if #workspace_list > 0 then
        local spacer_width = math.max(0, extra_gap_before_awake - pill_gap)
        pill_descriptors[#pill_descriptors + 1] = { is_spacer = true, width = spacer_width }
    end

    local is_awake_active = idle_inhibit.active()
    pill_descriptors[#pill_descriptors + 1] = {
        id = "awake",
        label = is_awake_active and "awake" or "idle",
        is_dark = is_awake_active,
        text_color = is_awake_active and COLOR_WHITE or COLOR_FAINT,
        on_click = toggle_awake_inhibitor,
    }

    layout.begin_row({
        x = frame.right_column_x,
        y = frame.top_bar_y,
        w = frame.right_column_width,
        h = frame.top_bar_height,
        gap = pill_gap,
        justify = "end",
        align = "center",
    })
    for descriptor_index, descriptor in ipairs(pill_descriptors) do
        if descriptor.is_spacer then
            layout.item({ w = descriptor.width, h = frame.top_bar_height })
        else
            local pill_width = scene.measure_text_width(pill_font, descriptor.label) + pill_horizontal_padding * 2
            layout.item({ id = descriptor_index, w = pill_width, h = frame.top_bar_height })
        end
    end
    local laid_out_boxes = layout.end_layout()

    for descriptor_index, descriptor in ipairs(pill_descriptors) do
        if not descriptor.is_spacer then
            local box = laid_out_boxes.by_id[descriptor_index]
            draw_hover_glow(descriptor.id, box.x, box.y, box.w, box.h)
            draw.rect(box.x, box.y, box.w, box.h, descriptor.is_dark and COLOR_INK or COLOR_HIT_SURFACE)
            draw_centered_text(pill_font, descriptor.label, box, descriptor.text_color)
            register_hit_region(descriptor.id, box.x, box.y, box.w, box.h, {
                on_click = descriptor.on_click,
            })
        end
    end
end

local function draw_tray_row(frame)
    if not is_systray_available then return end
    local visible_items = {}
    for _, tray_item in ipairs(systray_module.items()) do
        if tray_item.status ~= "Passive" then
            visible_items[#visible_items + 1] = tray_item
        end
    end
    if #visible_items == 0 then return end

    local ui_scale = frame.ui_scale_factor
    local icon_size = frame.tray_icon_size
    local icon_gap = scene.round_to_nearest_pixel(TRAY_ICON_GAP_AT_REFERENCE * ui_scale)
    local menu_vertical_offset = scene.round_to_nearest_pixel(TRAY_MENU_GAP_AT_REFERENCE * ui_scale)
    local fallback_font = scene.get_font(FONT_MONO, TRAY_FALLBACK_FONT_SIZE_AT_REFERENCE * ui_scale)
    local owning_view = current_view

    layout.begin_row({
        x = frame.right_column_x,
        y = frame.tray_row_y,
        w = frame.right_column_width,
        h = icon_size,
        gap = icon_gap,
        justify = "end",
        align = "center",
    })
    for item_index = 1, #visible_items do
        layout.item({ id = item_index, w = icon_size, h = icon_size })
    end
    local icon_boxes = layout.end_layout()

    for item_index, tray_item in ipairs(visible_items) do
        local box = icon_boxes.by_id[item_index]
        local region_id = "tray-" .. tray_item.key
        draw_hover_glow(region_id, box.x, box.y, box.w, box.h)
        if tray_item.icon then
            draw.image(tray_item.icon, box.x, box.y, box.w, box.h)
        else
            local fallback_letter = (tray_item.title or "?"):sub(1, 1):upper()
            draw.rect(box.x, box.y, box.w, box.h, COLOR_HIT_SURFACE)
            draw_centered_text(fallback_font, fallback_letter, box, COLOR_SOFT)
        end
        register_hit_region(region_id, box.x, box.y, box.w, box.h, {
            on_click = function(mouse_x, mouse_y)
                if tray_item.is_menu and tray_item.has_menu then
                    open_tray_menu(tray_item, owning_view, box.x, box.y + box.h + menu_vertical_offset)
                else
                    tray_item:activate(window_point_to_screen_point(owning_view, mouse_x, mouse_y))
                end
            end,
            on_right_click = function(mouse_x, mouse_y)
                if tray_item.has_menu then
                    open_tray_menu(tray_item, owning_view, box.x, box.y + box.h + menu_vertical_offset)
                else
                    tray_item:context_menu(window_point_to_screen_point(owning_view, mouse_x, mouse_y))
                end
            end,
            on_middle_click = function(mouse_x, mouse_y)
                tray_item:secondary(window_point_to_screen_point(owning_view, mouse_x, mouse_y))
            end,
            on_scroll = function(wheel_step)
                tray_item:scroll(wheel_step < 0 and 1 or -1)
            end,
        })
    end
end

local function draw_media_section(frame, start_y)
    local active_player = mpris.active()
    if not active_player then return start_y end

    local ui_scale = frame.ui_scale_factor
    local metadata = active_player.metadata or {}
    local is_playing = active_player.status == "Playing"
    local track_length_in_seconds = (metadata.length or 0) / 1e6
    local album_art_handle = load_album_art_image(metadata.art_url)

    local album_art_size = scene.round_to_nearest_pixel(ALBUM_ART_SIZE_AT_REFERENCE * ui_scale)
    local album_art_gap = scene.round_to_nearest_pixel(ALBUM_ART_GAP_AT_REFERENCE * ui_scale)
    local small_gap = scene.round_to_nearest_pixel(SMALL_ELEMENT_GAP_AT_REFERENCE * ui_scale)
    local line_gap = scene.round_to_nearest_pixel(MEDIA_TEXT_LINE_GAP_AT_REFERENCE * ui_scale)

    local title_font_size = MEDIA_TITLE_FONT_SIZE_AT_REFERENCE * ui_scale
    local artist_font_size = MEDIA_ARTIST_FONT_SIZE_AT_REFERENCE * ui_scale
    local clock_font_size = MEDIA_CLOCK_FONT_SIZE_AT_REFERENCE * ui_scale
    local title_font = scene.get_font(FONT_SERIF, title_font_size)
    local artist_font = scene.get_font(FONT_MONO, artist_font_size)
    local clock_font = scene.get_font(FONT_MONO, clock_font_size)

    local title_line_height = scene.round_to_nearest_pixel(scene.measure_line_height(title_font, title_font_size))
    local artist_line_height = scene.round_to_nearest_pixel(scene.measure_line_height(artist_font, artist_font_size))
    local clock_line_height = scene.round_to_nearest_pixel(scene.measure_line_height(clock_font, clock_font_size))
    local has_artist = metadata.artist and metadata.artist ~= ""

    local text_stack_height = title_line_height
        + (has_artist and (line_gap + artist_line_height) or 0)
        + line_gap + clock_line_height
    local info_row_height = album_art_handle and math.max(album_art_size, text_stack_height) or text_stack_height

    local seek_hit_height = scene.round_to_nearest_pixel(MEDIA_SEEK_HIT_HEIGHT_AT_REFERENCE * ui_scale)
    local button_width = scene.round_to_nearest_pixel(MEDIA_BUTTON_WIDTH_AT_REFERENCE * ui_scale)
    local button_height = scene.round_to_nearest_pixel(MEDIA_BUTTON_HEIGHT_AT_REFERENCE * ui_scale)
    local seek_bar_thickness = math.max(1, scene.round_to_nearest_pixel(MEDIA_SEEK_BAR_THICKNESS_AT_REFERENCE * ui_scale))

    layout.begin_column({
        x = frame.right_column_x,
        y = start_y,
        w = frame.right_column_width,
        gap = small_gap,
    })
    layout.item({ id = "info", h = info_row_height })
    layout.item({ id = "seek", h = seek_hit_height })
    layout.item({ id = "buttons", h = button_height })
    local section_boxes = layout.end_layout()

    local info_box = section_boxes.by_id.info
    layout.begin_row({
        x = info_box.x,
        y = info_box.y,
        w = info_box.w,
        h = info_box.h,
        gap = album_art_gap,
        align = "start",
    })
    layout.item({ id = "text", grow = 1, h = info_box.h })
    if album_art_handle then
        layout.item({ id = "art", w = album_art_size, h = album_art_size })
    end
    local info_boxes = layout.end_layout()

    if album_art_handle and state.grayscale_shader_handle then
       local art_box = info_boxes.by_id.art
       local art_width, art_height = image.size(album_art_handle)

       local draw_x, draw_y = art_box.x, art_box.y
       local draw_width, draw_height = art_box.w, art_box.h
       if art_width and art_height and art_width > 0 and art_height > 0 then
          local cover_scale = math.max(art_box.w / art_width, art_box.h / art_height)
          draw_width = art_width * cover_scale
          draw_height = art_height * cover_scale
          draw_x = art_box.x + (art_box.w - draw_width) * 0.5
          draw_y = art_box.y + (art_box.h - draw_height) * 0.5
       end

       draw.push_clip(art_box.x, art_box.y, art_box.w, art_box.h)
       shader.use(state.grayscale_shader_handle)
       shader.set_texture(state.grayscale_shader_handle, "tex", album_art_handle, 0)
       draw.shader_rect(draw_x, draw_y, draw_width, draw_height)
       shader.reset()
       draw.pop_clip()
    end

    local text_box = info_boxes.by_id.text
    local text_right_x = text_box.x + text_box.w
    local current_text_y = text_box.y

    local raw_title = (metadata.title and metadata.title ~= "") and metadata.title or active_player.identity or ""
    draw.text(title_font, truncate_text_to_width(title_font, raw_title, text_box.w), text_right_x, current_text_y, COLOR_INK, { align = "right" })
    current_text_y = current_text_y + title_line_height + line_gap

    if has_artist then
        draw.text(artist_font, truncate_text_to_width(artist_font, metadata.artist, text_box.w), text_right_x, current_text_y, COLOR_SOFT, { align = "right" })
        current_text_y = current_text_y + artist_line_height + line_gap
    end

    local current_position = state.media_position_in_seconds or 0
    local clock_text = track_length_in_seconds > 0
        and (format_media_clock(current_position) .. " / " .. format_media_clock(track_length_in_seconds))
        or (active_player.status or ""):lower()
    draw.text(clock_font, clock_text, text_right_x, current_text_y, COLOR_FAINT, { align = "right" })

    local seek_box = section_boxes.by_id.seek
    local seek_bar_y = seek_box.y + scene.round_to_nearest_pixel((seek_box.h - seek_bar_thickness) * 0.5)
    local progress_fraction = track_length_in_seconds > 0
        and clamp_number(current_position / track_length_in_seconds, 0, 1)
        or 0
    draw_hover_glow("seek", seek_box.x, seek_bar_y, seek_box.w, seek_bar_thickness)
    draw.rect(seek_box.x, seek_bar_y, seek_box.w, seek_bar_thickness, COLOR_TRACK)
    draw.rect(seek_box.x, seek_bar_y, math.max(1, seek_box.w * progress_fraction), seek_bar_thickness, COLOR_INK)
    register_hit_region("seek", seek_box.x, seek_box.y, seek_box.w, seek_box.h, {
        on_click = function(mouse_x)
            if track_length_in_seconds > 0 and active_player.can_seek ~= false then
                local clicked_fraction = clamp_number((mouse_x - seek_box.x) / seek_box.w, 0, 1)
                mpris.set_position(clicked_fraction * track_length_in_seconds * 1e6, active_player)
                state.media_position_in_seconds = clicked_fraction * track_length_in_seconds
            end
        end,
    })

    local buttons_box = section_boxes.by_id.buttons
    local button_font = scene.get_font(FONT_MONO, MEDIA_BUTTON_FONT_SIZE_AT_REFERENCE * ui_scale)
    local transport_buttons = {
        { label = "|<", is_enabled = active_player.can_go_previous ~= false, action = mpris.previous },
        {
            label = is_playing and "||" or ">",
            is_enabled = (is_playing and active_player.can_pause or active_player.can_play) ~= false,
            action = mpris.play_pause,
        },
        { label = ">|", is_enabled = active_player.can_go_next ~= false, action = mpris.next },
    }
    layout.begin_row({
        x = buttons_box.x,
        y = buttons_box.y,
        w = buttons_box.w,
        h = buttons_box.h,
        gap = 0,
        justify = "end",
        align = "center",
    })
    for button_index = 1, #transport_buttons do
        layout.item({ id = button_index, w = button_width, h = button_height })
    end
    local button_boxes = layout.end_layout()

    for button_index, button_spec in ipairs(transport_buttons) do
        local box = button_boxes.by_id[button_index]
        local region_id = "media-" .. tostring(button_index)
        if button_spec.is_enabled then draw_hover_glow(region_id, box.x, box.y, box.w, box.h) end
        draw_centered_text(button_font, button_spec.label, box, button_spec.is_enabled and COLOR_INK or COLOR_FAINT)
        register_hit_region(region_id, box.x, box.y, box.w, box.h, {
            on_click = button_spec.is_enabled and function() button_spec.action(active_player) end or nil,
        })
    end

    return buttons_box.y + buttons_box.h
end

local function draw_labeled_slider(frame, row_y, label_text, normalized_level, value_text, is_dimmed, on_set, on_toggle, on_scroll)
    local ui_scale = frame.ui_scale_factor
    local slider_font_size = SLIDER_FONT_SIZE_AT_REFERENCE * ui_scale
    local slider_font = scene.get_font(FONT_MONO, slider_font_size)
    local text_height = scene.measure_line_height(slider_font, slider_font_size)
    local row_height = math.max(scene.round_to_nearest_pixel(SLIDER_ROW_HEIGHT_AT_REFERENCE * ui_scale), scene.round_to_nearest_pixel(text_height))
    local column_gap = scene.round_to_nearest_pixel(SLIDER_COLUMN_GAP_AT_REFERENCE * ui_scale)
    local bar_thickness = math.max(1, scene.round_to_nearest_pixel(SLIDER_BAR_THICKNESS_AT_REFERENCE * ui_scale))
    local hit_pad_x = scene.round_to_nearest_pixel(SLIDER_HIT_HORIZONTAL_PADDING_AT_REFERENCE * ui_scale)
    local label_pad = scene.round_to_nearest_pixel(SLIDER_MINIMUM_LABEL_PADDING_AT_REFERENCE * ui_scale)

    local widest_label_width = math.max(
        scene.measure_text_width(slider_font, "VOL"),
        scene.measure_text_width(slider_font, "BRI")
    ) + label_pad
    local widest_value_width = math.max(
        scene.measure_text_width(slider_font, "muted"),
        scene.measure_text_width(slider_font, "100%")
    ) + label_pad

    layout.begin_row({
        x = frame.right_column_x,
        y = row_y,
        w = frame.right_column_width,
        h = row_height,
        gap = column_gap,
        align = "center",
    })
    layout.item({ id = "label", w = widest_label_width, h = row_height })
    layout.item({ id = "bar", grow = 1, h = row_height })
    layout.item({ id = "value", w = widest_value_width, h = row_height })
    local row_boxes = layout.end_layout()

    local label_box = row_boxes.by_id.label
    local bar_box = row_boxes.by_id.bar
    local value_box = row_boxes.by_id.value

    local text_y = row_y + scene.round_to_nearest_pixel((row_height - text_height) * 0.5)
    local bar_y = row_y + scene.round_to_nearest_pixel((row_height - bar_thickness) * 0.5)
    local label_color = is_dimmed and COLOR_FAINT or COLOR_SOFT
    local fill_color = is_dimmed and COLOR_FAINT or COLOR_INK
    local label_region_id = "label-" .. label_text
    local bar_region_id = "bar-" .. label_text

    draw_hover_glow(label_region_id, label_box.x, label_box.y, label_box.w, label_box.h)
    draw.text(slider_font, label_text, label_box.x, text_y, label_color)

    draw_hover_glow(bar_region_id, bar_box.x, bar_y, bar_box.w, bar_thickness)
    draw.rect(bar_box.x, bar_y, bar_box.w, bar_thickness, COLOR_TRACK)
    draw.rect(bar_box.x, bar_y, math.max(1, bar_box.w * clamp_number(normalized_level, 0, 1)), bar_thickness, fill_color)

    draw.text(slider_font, value_text, value_box.x + value_box.w, text_y, label_color, { align = "right" })

    register_hit_region(bar_region_id, bar_box.x - hit_pad_x, bar_box.y, bar_box.w + hit_pad_x * 2, bar_box.h, {
        on_drag = function(mouse_x)
            on_set(clamp_number((mouse_x - bar_box.x) / bar_box.w, 0, 1))
        end,
        on_scroll = on_scroll,
    })
    register_hit_region(label_region_id, label_box.x, label_box.y, label_box.w, label_box.h, {
        on_click = on_toggle,
        on_scroll = on_scroll,
    })

    return row_y + row_height
end

local function draw_system_sliders(frame, start_y)
    local row_gap = scene.round_to_nearest_pixel(SLIDER_ROW_GAP_AT_REFERENCE * frame.ui_scale_factor)
    local current_y = start_y

    local sink_state = pipewire.get("sink")
    if sink_state then
        local value_text = sink_state.muted and "muted" or (tostring(sink_state.percent) .. "%")
        current_y = draw_labeled_slider(
            frame,
            current_y,
            "VOL",
            sink_state.volume,
            value_text,
            sink_state.muted,
            function(target_level)
                pipewire.set_volume(target_level, { unmute = true })
            end,
            function()
                pipewire.toggle_mute()
            end,
            function(wheel_step)
                pipewire.set_volume(clamp_number(sink_state.volume + wheel_step * VOLUME_SCROLL_STEP, 0, 1), { unmute = true })
            end
        ) + row_gap
    end

    if state.brightness_ratio ~= nil then
        local brightness_percent = scene.round_to_nearest_pixel(state.brightness_ratio * 100)
        draw_labeled_slider(
            frame,
            current_y,
            "BRI",
            state.brightness_ratio,
            tostring(brightness_percent) .. "%",
            false,
            set_brightness_ratio,
            nil,
            function(wheel_step)
                brightness.adjust(wheel_step * BRIGHTNESS_SCROLL_STEP_PERCENT)
                refresh_brightness_state()
            end
        )
    end
end

local function draw_tray_menu(frame)
    local active_menu = state.active_menu
    if not active_menu or active_menu.owner_window ~= current_view.win then return end

    local ui_scale = frame.ui_scale_factor
    local menu_font_size = MENU_FONT_SIZE_AT_REFERENCE * ui_scale
    local menu_font = scene.get_font(FONT_MONO, menu_font_size)
    local measured_line_height = scene.measure_line_height(menu_font, menu_font_size)
    local row_vertical_padding = scene.round_to_nearest_pixel(MENU_VERTICAL_PADDING_AT_REFERENCE * ui_scale)
    local row_horizontal_padding = scene.round_to_nearest_pixel(MENU_HORIZONTAL_PADDING_AT_REFERENCE * ui_scale)
    local outer_padding = scene.round_to_nearest_pixel(MENU_OUTER_PADDING_AT_REFERENCE * ui_scale)
    local row_height = scene.round_to_nearest_pixel(measured_line_height) + row_vertical_padding * 2
    local text_offset_y = scene.round_to_nearest_pixel((row_height - measured_line_height) * 0.5)
    local separator_height = scene.round_to_nearest_pixel(MENU_SEPARATOR_HEIGHT_AT_REFERENCE * ui_scale)
    local screen_margin = scene.round_to_nearest_pixel(MENU_SCREEN_MARGIN_AT_REFERENCE * ui_scale)
    local border_thickness = math.max(1, scene.round_to_nearest_pixel(MENU_BORDER_THICKNESS_AT_REFERENCE * ui_scale))

    local left_gutter_width = row_horizontal_padding * 2 + scene.measure_text_width(menu_font, GLYPH_CHECKMARK)
    local right_gutter_width = row_horizontal_padding * 2 + scene.measure_text_width(menu_font, ">")

    register_hit_region("menu-backdrop", 0, 0, frame.window_width_in_pixels, frame.window_height_in_pixels, {
        on_click = close_tray_menu,
        on_right_click = close_tray_menu,
    })

    local entries = active_menu.root_tree.children or {}
    local panel_x = active_menu.origin_x
    local panel_y = active_menu.origin_y

    for depth_level = 1, MENU_MAX_SUBMENU_DEPTH do
        local widest_label_width = 0
        local panel_height = outer_padding * 2
        for _, menu_entry in ipairs(entries) do
            if menu_entry.separator then
                panel_height = panel_height + separator_height
            else
                widest_label_width = math.max(widest_label_width, scene.measure_text_width(menu_font, menu_entry.label))
                panel_height = panel_height + row_height
            end
        end

        local panel_width = left_gutter_width + widest_label_width + right_gutter_width
        panel_x = clamp_number(panel_x, screen_margin, math.max(screen_margin, frame.window_width_in_pixels - panel_width - screen_margin))
        panel_y = clamp_number(panel_y, screen_margin, math.max(screen_margin, frame.window_height_in_pixels - panel_height - screen_margin))

        draw.rect(panel_x, panel_y, panel_width, panel_height, COLOR_MENU_BACKGROUND)
        draw.rect_outline(panel_x, panel_y, panel_width, panel_height, border_thickness, COLOR_INK)

        local opened_entry = nil
        local opened_entry_y = panel_y
        local row_y = panel_y + outer_padding

        for _, menu_entry in ipairs(entries) do
            if menu_entry.separator then
                local line_y = row_y + scene.round_to_nearest_pixel(separator_height * 0.5)
                draw.rect(panel_x + row_horizontal_padding, line_y, panel_width - row_horizontal_padding * 2, border_thickness, COLOR_TRACK)
                row_y = row_y + separator_height
            else
                local region_id = "menu-" .. tostring(menu_entry.id)
                if state.hovered_region_id == region_id then
                    if menu_entry.submenu and menu_entry.enabled then
                        if active_menu.open_submenu_id_by_level[depth_level] ~= menu_entry.id then
                            active_menu.open_submenu_id_by_level[depth_level] = menu_entry.id
                            ensure_submenu_loaded(active_menu, menu_entry)
                            for deeper_level = depth_level + 1, #active_menu.open_submenu_id_by_level do
                                active_menu.open_submenu_id_by_level[deeper_level] = nil
                            end
                        end
                    else
                        for deeper_level = depth_level, #active_menu.open_submenu_id_by_level do
                            active_menu.open_submenu_id_by_level[deeper_level] = nil
                        end
                    end
                    draw.rect(panel_x + border_thickness * 2, row_y, panel_width - border_thickness * 4, row_height, COLOR_MENU_HOVER_BACKGROUND)
                end

                local row_text_color = menu_entry.enabled and COLOR_INK or COLOR_FAINT
                if menu_entry.toggle and menu_entry.checked then
                    local glyph = menu_entry.toggle == "radio" and GLYPH_RADIO_DOT or GLYPH_CHECKMARK
                    draw.text(menu_font, glyph, panel_x + row_horizontal_padding, row_y + text_offset_y, row_text_color)
                end
                draw.text(menu_font, menu_entry.label, panel_x + left_gutter_width, row_y + text_offset_y, row_text_color)
                if menu_entry.submenu then
                    local arrow_x = panel_x + panel_width - right_gutter_width + row_horizontal_padding
                    draw.text(menu_font, ">", arrow_x, row_y + text_offset_y, row_text_color)
                end

                register_hit_region(region_id, panel_x, row_y, panel_width, row_height, {
                    on_click = function()
                        if not menu_entry.enabled then return end
                        if menu_entry.submenu then
                            active_menu.open_submenu_id_by_level[depth_level] = menu_entry.id
                            ensure_submenu_loaded(active_menu, menu_entry)
                        else
                            active_menu.tray_item:menu_event(menu_entry.id)
                            close_tray_menu()
                        end
                    end,
                })

                if active_menu.open_submenu_id_by_level[depth_level] == menu_entry.id then
                    opened_entry = menu_entry
                    opened_entry_y = row_y
                end
                row_y = row_y + row_height
            end
        end

        if not opened_entry then break end
        entries = opened_entry.children or {}
        panel_x = panel_x + panel_width
        panel_y = opened_entry_y
    end
end

-- ============================================================
-- Public API
-- ============================================================

function M.begin_frame(view)
    local frame = scene.compute_frame(view.win)
    if not frame then return nil end
    current_view = view
    view.frame = frame
    view.hit_regions = {}
    return frame
end

function M.draw(content_start_y, options)
    options = options or {}
    local frame = current_view.frame
    local section_gap = scene.round_to_nearest_pixel(SECTION_GAP_AT_REFERENCE * frame.ui_scale_factor)

    draw_top_bar_row(frame, options.show_workspaces ~= false)
    if options.show_tray then draw_tray_row(frame) end

    local cursor_y = content_start_y + section_gap
    local active_player = mpris.active()
    if active_player then
        cursor_y = draw_media_section(frame, cursor_y) + section_gap
    end
    draw_system_sliders(frame, cursor_y)

    if options.show_tray then draw_tray_menu(frame) end
end

function M.is_menu_open()
    return state.active_menu ~= nil
end

M.close_menu = close_tray_menu
M.register_hit_region = register_hit_region
M.draw_hover_glow = draw_hover_glow
M.COLOR_INK = COLOR_INK
M.COLOR_SOFT = COLOR_SOFT
M.COLOR_FAINT = COLOR_FAINT
M.COLOR_TRACK = COLOR_TRACK
M.COLOR_HIT_SURFACE = COLOR_HIT_SURFACE

local function find_topmost_hit_region(view)
    local target_window = view.win
    if not target_window:is_hovered() then return nil end
    local hit_regions = view.hit_regions or {}
    for region_index = #hit_regions, 1, -1 do
        local region = hit_regions[region_index]
        if layout.is_hovered(region, target_window) then
            return region
        end
    end
    return nil
end

function M.update(views, delta_time_in_seconds)
    state.elapsed_seconds = state.elapsed_seconds + delta_time_in_seconds
    if state.is_pipewire_started then pipewire.update() end

    local next_hovered_id = nil
    for _, view in ipairs(views) do
        local target_window = view.win
        local mouse_x, mouse_y = target_window:get_mouse_pos()
        local hovered_region = find_topmost_hit_region(view)
        if hovered_region then next_hovered_id = hovered_region.id end

        if hovered_region and target_window:is_mouse_pressed("left") then
            if hovered_region.on_click then hovered_region.on_click(mouse_x, mouse_y) end
            if hovered_region.on_drag then
                state.active_drag_region = hovered_region
                state.active_drag_window = target_window
                hovered_region.on_drag(mouse_x)
            end
            request_redraw()
        end
        if hovered_region and hovered_region.on_right_click and target_window:is_mouse_pressed("right") then
            hovered_region.on_right_click(mouse_x, mouse_y)
            request_redraw()
        end
        if hovered_region and hovered_region.on_middle_click and target_window:is_mouse_pressed("middle") then
            hovered_region.on_middle_click(mouse_x, mouse_y)
            request_redraw()
        end

        if state.active_drag_region and target_window == state.active_drag_window then
            if target_window:is_mouse_down("left") then
                state.active_drag_region.on_drag(mouse_x)
                request_redraw()
            else
                state.active_drag_region = nil
                state.active_drag_window = nil
            end
        end

        local wheel_delta = target_window:get_mouse_wheel()
        if wheel_delta ~= 0 and hovered_region and hovered_region.on_scroll then
            hovered_region.on_scroll(-wheel_delta)
            request_redraw()
        end
    end
    state.hovered_region_id = next_hovered_id

    local is_any_hover_easing_active = false
    local active_region_ids = {}
    for _, view in ipairs(views) do
        for _, region in ipairs(view.hit_regions or {}) do
            active_region_ids[region.id] = true
        end
    end
    for region_id in pairs(active_region_ids) do
        local current_ease = state.hover_ease_by_id[region_id] or 0
        local target_ease = (region_id == next_hovered_id) and 1 or 0
        if current_ease ~= target_ease then
            local step_amount = delta_time_in_seconds / HOVER_EASE_DURATION_IN_SECONDS
            if current_ease < target_ease then
                current_ease = math.min(target_ease, current_ease + step_amount)
            else
                current_ease = math.max(target_ease, current_ease - step_amount)
            end
            state.hover_ease_by_id[region_id] = current_ease
            is_any_hover_easing_active = true
        end
    end
    if is_any_hover_easing_active then request_redraw() end
    window.animate(is_any_hover_easing_active)

    if state.elapsed_seconds >= state.next_system_poll_time then
        state.next_system_poll_time = state.elapsed_seconds + SYSTEM_POLL_INTERVAL_IN_SECONDS
        refresh_brightness_state()
    end

    local active_player = mpris.active()
    if active_player and active_player.status == "Playing"
        and state.elapsed_seconds >= state.next_media_position_poll_time then
        state.next_media_position_poll_time = state.elapsed_seconds + MEDIA_POSITION_POLL_INTERVAL_IN_SECONDS
        state.media_position_in_seconds = mpris.position(active_player) or state.media_position_in_seconds
        request_redraw()
    end

    window.wake_in(IDLE_WAKE_INTERVAL_IN_SECONDS)
end

function M.show()
    state.has_active_views = true
    state.elapsed_seconds = 0
    state.next_system_poll_time = 0
    state.next_media_position_poll_time = 0
    state.media_position_in_seconds = nil
    refresh_brightness_state()
    if state.is_pipewire_started then pipewire.refresh() end
    local active_player = mpris.active()
    if active_player then state.media_position_in_seconds = mpris.position(active_player) end
end

function M.reset()
    state.has_active_views = false
    state.hovered_region_id = nil
    state.active_drag_region = nil
    state.active_drag_window = nil
    state.active_menu = nil
    window.animate(false)
end

return M
