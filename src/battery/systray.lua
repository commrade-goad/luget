-- systray.lua: a StatusNotifierItem host (the tray protocol Electron, Qt, GTK and Steam apps use today).
-- Needs dbus.lua. Not the old XEmbed tray.
--
--   local systray = require("systray")
--   systray.start{ on_change = function() window.request_redraw() end }
--   systray.update()                                -- call from update(dt) even when closed
--   for _, item in ipairs(systray.items()) do
--       item.title, item.status, item.icon          -- icon: an image handle, or nil
--       item:activate(x, y)   item:secondary(x, y)   item:context_menu(x, y)   item:scroll(1)
--       local menu = item:menu()                    -- the dbusmenu tree, or nil, err
--       local sub  = item:menu(entry.id, 1)         -- lazy submenu refresh
--       item:menu_event(entry.id)
--   end
--
-- It owns org.kde.StatusNotifierWatcher when nothing else does, and registers as a host with the
-- existing watcher (a panel, KDE) when something does. Items are shown from their IconPixmap, or from a
-- PNG found through IconName; svg-only icons give `icon = nil`.
--
-- menu entries: { id, label, enabled, separator, toggle = "checkmark"|"radio"|nil, checked, submenu, children }
-- Items with `is_menu` expect a left click to open the menu instead of calling activate().
local dbus = require("dbus")
local sysfs = require("sysfs")
local ffi = require("ffi")
ffi.cdef("int getpid(void);")

local WATCHER, WATCHER_PATH = "org.kde.StatusNotifierWatcher", "/StatusNotifierWatcher"
local ITEM_IFACE, MENU_IFACE = "org.kde.StatusNotifierItem", "com.canonical.dbusmenu"
local PROPERTIES = "org.freedesktop.DBus.Properties"
local ICON_SIZE = 32
local TIMEOUT = 500

local ICON_SIGNALS = {
    NewIcon = true,
    NewAttentionIcon = true,
    NewStatus = true,
    NewIconThemePath = true,
}

-- Survives hot reloads so the D-Bus connection and watcher ownership aren't leaked/duplicated.
systray_state = systray_state or {
    bus = nil,
    options = nil,
    items = {},
    by_key = {},
    is_watcher = false,
    pending = {},
    themes = nil,
    icon_cache = {},
}
local S = systray_state

local M = {}
local Item = {}
Item.__index = Item

local function changed()
    if S.options and S.options.on_change then S.options.on_change() end
end

local function split_service(service, sender)
    if type(service) ~= "string" or service == "" then return nil end
    if service:sub(1, 1) == "/" then
        if type(sender) ~= "string" or sender == "" then return nil end
        return sender, service
    end
    local dest, path = service:match("^([^/]+)(/.*)$")
    if dest then return dest, path end
    return service, "/StatusNotifierItem"
end

local function watcher_key(item)
    if item.service:sub(1, 1) == "/" then return item.dest .. item.path end
    return item.service
end

local function watcher_keys()
    local list = {}
    for _, item in ipairs(S.items) do list[#list + 1] = watcher_key(item) end
    return list
end

-- Icons ------------------------------------------------------------------------------------------

local function pixmap_image(pixmaps)
    if type(pixmaps) ~= "table" then return nil end
    local best, best_score
    for _, p in ipairs(pixmaps) do
        local w, h, data = p[1], p[2], p[3]
        local valid_data = (type(data) == "table" or type(data) == "string") and #data == w * h * 4
        if w and h and w > 0 and h > 0 and valid_data then
            local score = h >= ICON_SIZE and h - ICON_SIZE or 1000 + ICON_SIZE - h
            if not best_score or score < best_score then best, best_score = p, score end
        end
    end
    if not best then return nil end

    local w, h, data = best[1], best[2], best[3]
    local rgba = ffi.new("uint8_t[?]", w * h * 4)
    if type(data) == "table" then
        for i = 0, w * h - 1 do
            local o = i * 4
            rgba[o], rgba[o + 1], rgba[o + 2], rgba[o + 3] = data[o + 2], data[o + 3], data[o + 4], data[o + 1]
        end
    else
        for i = 0, w * h - 1 do
            local o = i * 4
            local a, r, g, b = data:byte(o + 1, o + 4)
            rgba[o], rgba[o + 1], rgba[o + 2], rgba[o + 3] = r, g, b, a
        end
    end
    return image.from_rgba(w, h, ffi.string(rgba, w * h * 4))
end

local SIZES = { "32x32", "48x48", "24x24", "64x64", "22x22", "16x16", "128x128", "256x256" }
local CONTEXTS = { "apps", "status", "panel", "devices", "actions", "categories", "mimetypes" }

local function icon_themes()
    if S.themes then return S.themes end
    S.themes = { "hicolor", "Adwaita" }
    local f = io.open((os.getenv("HOME") or "") .. "/.config/gtk-3.0/settings.ini")
    if f then
        local name = f:read("*a"):match("gtk%-icon%-theme%-name%s*=%s*([^\r\n]+)")
        f:close()
        if name then
            name = name:match("^%s*(.-)%s*$")
            if name ~= "" then table.insert(S.themes, 1, name) end
        end
    end
    return S.themes
end

local function find_icon(name, theme_path)
    if name:sub(1, 1) == "/" then return sysfs.exists(name) and name or nil end
    local cache_key = name .. "|" .. (theme_path or "")
    if S.icon_cache[cache_key] ~= nil then return S.icon_cache[cache_key] or nil end

    local roots = { (os.getenv("HOME") or "") .. "/.local/share/icons", "/usr/share/icons" }
    if theme_path and theme_path ~= "" then table.insert(roots, 1, theme_path) end
    local found
    local function try(path)
        if not found and sysfs.exists(path) then found = path end
    end

    if theme_path and theme_path ~= "" then
        try(theme_path .. "/" .. name .. ".png")
    end
    for _, root in ipairs(roots) do
        for _, theme in ipairs(icon_themes()) do
            for _, size in ipairs(SIZES) do
                for _, context in ipairs(CONTEXTS) do
                    try(string.format("%s/%s/%s/%s/%s.png", root, theme, size, context, name))
                    if found then break end
                end
                if found then break end
            end
            if found then break end
        end
        if found then break end
    end
    try("/usr/share/pixmaps/" .. name .. ".png")
    S.icon_cache[cache_key] = found or false
    return found
end

local function load_icon_from_props(p, status)
    local theme_path = type(p.IconThemePath) == "string" and p.IconThemePath or nil
    local handle
    if status == "NeedsAttention" then
        handle = pixmap_image(p.AttentionIconPixmap)
        if not handle and type(p.AttentionIconName) == "string" and p.AttentionIconName ~= "" then
            local path = find_icon(p.AttentionIconName, theme_path)
            if path then handle = image.load(path) end
        end
    end
    if not handle then
        handle = pixmap_image(p.IconPixmap)
    end
    if not handle and type(p.IconName) == "string" and p.IconName ~= "" then
        local path = find_icon(p.IconName, theme_path)
        if path then handle = image.load(path) end
    end
    return handle
end

-- Items ------------------------------------------------------------------------------------------

function Item:refresh(update_icon)
    if not S.bus then return false end
    if update_icon == nil then update_icon = true end

    local ok, p = S.bus:get_all(self.dest, self.path, ITEM_IFACE, TIMEOUT)
    if not ok or type(p) ~= "table" then return false end

    self.id = p.Id or ""
    self.title = (p.Title and p.Title ~= "") and p.Title or self.id
    self.status = p.Status or "Active"
    self.is_menu = p.ItemIsMenu == true
    self.menu_path = p.Menu
    self.has_menu = type(p.Menu) == "string" and p.Menu ~= "" and p.Menu ~= "/NO_DBUSMENU"

    if update_icon then
        if self.icon_owned then
            image.destroy(self.icon_owned)
            self.icon_owned, self.icon = nil, nil
        end
        local handle = load_icon_from_props(p, self.status)
        self.icon = handle
        self.icon_owned = handle
    end
    return true
end

function Item:send(method, sig, args)
    if not S.bus then return end
    S.bus:send(self.dest, self.path, ITEM_IFACE, method, sig, args)
end

function Item:activate(x, y) self:send("Activate", "ii", { x or 0, y or 0 }) end
function Item:secondary(x, y) self:send("SecondaryActivate", "ii", { x or 0, y or 0 }) end
function Item:context_menu(x, y) self:send("ContextMenu", "ii", { x or 0, y or 0 }) end
function Item:scroll(delta, orientation) self:send("Scroll", "is", { delta, orientation or "vertical" }) end

local function entry(node)
    local props = node[2] or {}
    local label = (props.label or ""):gsub("__", "\1"):gsub("_", ""):gsub("\1", "_")
    local e = {
        id = node[1],
        label = label,
        enabled = props.enabled ~= false,
        visible = props.visible ~= false,
        separator = props.type == "separator",
        toggle = (props["toggle-type"] ~= "" and props["toggle-type"]) or nil,
        checked = props["toggle-state"] == 1,
        children = {},
    }
    for _, child in ipairs(node[3] or {}) do
        local c = entry(child)
        if c.visible then e.children[#e.children + 1] = c end
    end
    e.submenu = #e.children > 0 or props["children-display"] == "submenu"
    return e
end

function Item:menu(parent_id, depth)
    if not S.bus then return nil, "not started" end
    if not self.has_menu then return nil, "no menu" end
    parent_id = parent_id or 0
    S.bus:call(self.dest, self.menu_path, MENU_IFACE, "AboutToShow", "i", { parent_id }, TIMEOUT)
    local ok, r = S.bus:call(self.dest, self.menu_path, MENU_IFACE, "GetLayout", "iias", { parent_id, depth or -1, {} }, TIMEOUT)
    if not ok or type(r) ~= "table" or type(r[2]) ~= "table" then return nil, r end
    return entry(r[2])
end

function Item:menu_event(id)
    if not S.bus or not self.has_menu then return end
    S.bus:send(self.dest, self.menu_path, MENU_IFACE, "Event", "isvu", { id, "clicked", { "i", 0 }, os.time() })
end

local function add_item(service, sender)
    if not S.bus then return end
    local dest, path = split_service(service, sender)
    if not dest then return end
    local key = dest .. path
    if S.by_key[key] then return end

    local item = setmetatable({ key = key, dest = dest, path = path, service = service }, Item)
    if dest:sub(1, 1) == ":" then
        item.owner = dest
    else
        local ok, owner = S.bus:call("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
            "GetNameOwner", "s", { dest }, TIMEOUT)
        item.owner = (ok and type(owner) == "table" and owner[1]) or dest
    end
    if not item:refresh(true) then return end

    S.items[#S.items + 1] = item
    S.by_key[key] = item
    changed()
    return item
end

local function remove_item(item)
    if item.icon_owned then
        image.destroy(item.icon_owned)
        item.icon_owned, item.icon = nil, nil
    end
    S.by_key[item.key] = nil
    for i, v in ipairs(S.items) do
        if v == item then table.remove(S.items, i) break end
    end
    if S.is_watcher and S.bus then
        S.bus:emit(WATCHER_PATH, WATCHER, "StatusNotifierItemUnregistered", "s", watcher_key(item))
    end
    changed()
end

-- Watcher ----------------------------------------------------------------------------------------

local function serve_watcher()
    S.is_watcher = true
    S.bus:on_method(WATCHER_PATH, WATCHER, "RegisterStatusNotifierItem", function(args, info)
        local service = args and args[1]
        if type(service) == "string" and service ~= "" then
            S.pending[#S.pending + 1] = { service, info and info.sender }
            if window and window.wake_in then window.wake_in(0.01) end
        end
    end)
    S.bus:on_method(WATCHER_PATH, WATCHER, "RegisterStatusNotifierHost", function() end)

    local function properties()
        return {
            RegisteredStatusNotifierItems = { "as", watcher_keys() },
            IsStatusNotifierHostRegistered = { "b", true },
            ProtocolVersion = { "i", 0 },
        }
    end
    S.bus:on_method(WATCHER_PATH, PROPERTIES, "Get", function(args)
        local key = args and args[2]
        return "v", properties()[key] or { "s", "" }
    end)
    S.bus:on_method(WATCHER_PATH, PROPERTIES, "GetAll", function() return "a{sv}", properties() end)
end

local function join_watcher()
    S.is_watcher = false
    S.bus:call(WATCHER, WATCHER_PATH, WATCHER, "RegisterStatusNotifierHost", "s", { S.options.host_name }, TIMEOUT)
    local ok, registered = S.bus:get(WATCHER, WATCHER_PATH, WATCHER, "RegisteredStatusNotifierItems", TIMEOUT)
    if ok and type(registered) == "table" then
        for _, service in ipairs(registered) do
            if type(service) == "string" then add_item(service) end
        end
    end
    S.bus:subscribe({ interface = WATCHER, member = "StatusNotifierItemRegistered" }, function(msg)
        local raw = msg.args and msg.args[1]
        if type(raw) == "string" then add_item(raw) end
    end)
    S.bus:subscribe({ interface = WATCHER, member = "StatusNotifierItemUnregistered" }, function(msg)
        local raw = msg.args and msg.args[1]
        if type(raw) ~= "string" then return end
        local dest, path = split_service(raw)
        local item = dest and S.by_key[dest .. path]
        if not item then
            for _, v in ipairs(S.items) do
                if v.service == raw or watcher_key(v) == raw then item = v break end
            end
        end
        if item then remove_item(item) end
    end)
end

function M.start(o)
    if S.bus then
        S.options = o or S.options
        return true
    end
    local b, err = dbus.connect("session")
    if not b then return false, err end
    S.bus = b
    S.options = o or {}
    S.options.host_name = "org.kde.StatusNotifierHost-" .. ffi.C.getpid()
    S.bus:request_name(S.options.host_name)

    S.bus:subscribe({ interface = "org.freedesktop.DBus", member = "NameOwnerChanged" }, function(msg)
        local name, new_owner = msg.args and msg.args[1], msg.args and msg.args[3]
        if not name or new_owner ~= "" then return end
        for i = #S.items, 1, -1 do
            local item = S.items[i]
            if item.owner == name or item.dest == name then remove_item(item) end
        end
    end)
    S.bus:subscribe({ interface = ITEM_IFACE }, function(msg)
        local update_icon = ICON_SIGNALS[msg.member] == true
        for _, item in ipairs(S.items) do
            if item.owner == msg.sender and item.path == msg.path then
                if item:refresh(update_icon) then changed() end
            end
        end
    end)

    if S.bus:request_name(WATCHER) then
        serve_watcher()
        S.bus:emit(WATCHER_PATH, WATCHER, "StatusNotifierHostRegistered", "")
    else
        join_watcher()
    end
    return true
end

function M.update()
    if #S.pending == 0 or not S.bus then return end
    local queue = S.pending
    S.pending = {}
    for _, req in ipairs(queue) do
        local item = add_item(req[1], req[2])
        if item and S.is_watcher then
            S.bus:emit(WATCHER_PATH, WATCHER, "StatusNotifierItemRegistered", "s", watcher_key(item))
        end
    end
end

function M.items() return S.items end

function M.stop()
    for i = #S.items, 1, -1 do remove_item(S.items[i]) end
    S.pending = {}
    S.is_watcher = false
    if S.bus then S.bus:close(); S.bus = nil end
end

return M
