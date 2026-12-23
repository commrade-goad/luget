-- The lock screen: the popup's scene and widgets with a password box in the middle. The password is
-- checked through PAM with the `common-auth` / `common-account` services every Debian-style system
-- already has, so no file of your own goes in /etc/pam.d (change PAM_SERVICE below for Arch: "system-auth").
--
--   lock.start(opts)        once, from init(): the D-Bus service and logind
--   lock.update(dt)         from update(dt)
--   lock.render()           from render()
--   lock.on_monitors_changed()
--   lock.lock() / lock.is_locked()     there is no unlock call: only the password unlocks
--
-- Ways to lock it (an idle daemon sends one of them):
--   dbus-send --session --type=method_call --dest=org.rikka.Lock /org/rikka/Lock org.rikka.Lock.Lock
--   dbus-send --session --type=method_call --dest=org.freedesktop.ScreenSaver /org/freedesktop/ScreenSaver org.freedesktop.ScreenSaver.Lock
--   loginctl lock-session          (logind's Lock signal)
-- and it locks by itself before the machine suspends (logind PrepareForSleep).
--
-- While locked the windows are override-redirect (the window manager cannot touch them), raised again
-- every second, and the keyboard and pointer are grabbed, so no other program sees a key or a click.
-- Keys typed reach this script as text; Lua strings cannot be wiped, so a typed password may stay in
-- memory until the garbage collector runs, but it is zeroed in the buffer we keep and in the PAM child.

local ffi = require("ffi")
local pam = require("pam")
local scene = require("scene")
local widgets = require("widgets")

local PAM_SERVICE = "common-auth"
local PAM_ACCOUNT_SERVICE = "common-account"
local MAX_PASSWORD = 255
local ERROR_SECONDS = 3
local ERROR_COLOR = "#b3261e"

-- Survives a hot reload (a reload while locked must not unlock: the windows stay).
lock_state = lock_state or {
    views = {}, locked = false, grabbed = false,
    buf = ffi.new("char[?]", MAX_PASSWORD + 1), len = 0,
    checking = false, message = "", message_until = 0, t = 0, next_raise = 0,
}
local L = lock_state

local M = {}
local user = pam.user() or "?"
local popup

function M.is_locked() return L.locked end

-- ============================================================
-- The password
-- ============================================================

local function wipe()
    ffi.fill(L.buf, MAX_PASSWORD + 1, 0)
    L.len = 0
end

local function append(text)
    for i = 1, #text do
        if L.len >= MAX_PASSWORD then return end
        L.buf[L.len] = text:byte(i)
        L.len = L.len + 1
    end
end

local function backspace()
    while L.len > 0 do
        L.len = L.len - 1
        local b = L.buf[L.len]
        L.buf[L.len] = 0
        if b < 0x80 or b >= 0xC0 then break end
    end
end

local function characters()
    local n = 0
    for i = 0, L.len - 1 do
        local b = L.buf[i]
        if b < 0x80 or b >= 0xC0 then n = n + 1 end
    end
    return n
end

local function unlock()
    L.locked = false
    wipe()
    for _, v in ipairs(L.views) do
        v.win:ungrab_input()
        v.win:destroy()
    end
    L.views, L.grabbed, L.checking, L.message = {}, false, false, ""
    widgets.reset()
    window.request_redraw()
end

local function submit()
    if L.checking or L.len == 0 then return end
    local password = ffi.new("char[?]", L.len + 1)     -- zeroed by pam.start right after the fork
    ffi.copy(password, L.buf, L.len)
    wipe()
    L.checking, L.message = true, ""
    pam.start(user, password, { service = PAM_SERVICE, account_service = PAM_ACCOUNT_SERVICE }, function(ok, message)
        L.checking = false
        if ok then
            unlock()
        else
            L.message = (message and message ~= "") and message or "Authentication failure"
            L.message_until = L.t + ERROR_SECONDS
            window.request_redraw()
        end
    end)
    window.request_redraw()
end

-- ============================================================
-- Drawing
-- ============================================================

local function password_box(f)
    local s, sw, sh = f.s, f.sw, f.sh
    local w, h = 440 * s, 112 * s
    local x, y = (sw - w) / 2, (sh - h) / 2
    local white, ink, soft, faint = "#ffffffee", widgets.INK, widgets.SOFT, widgets.FAINT

    widgets.rect(x, y, w, h, white)
    local line = math.max(1, math.floor(2 * s))
    widgets.rect(x, y, w, line, ink)
    widgets.rect(x, y + h - line, w, line, ink)
    widgets.rect(x, y, line, h, ink)
    widgets.rect(x + w - line, y, line, h, ink)

    local pad = 20 * s
    widgets.text(scene.font(scene.FONT_MONO, 20 * s), user, x + pad, y + 14 * s, soft)

    local field = scene.font(scene.FONT_MONO, 30 * s)
    local n = characters()
    if n == 0 then
        widgets.text(field, L.checking and "checking..." or "password", x + pad, y + 42 * s, faint)
    else
        widgets.text(field, string.rep("\u{2022}", n), x + pad, y + 42 * s, ink)
    end
    widgets.rect(x + pad, y + 86 * s, w - 2 * pad, line, widgets.TRACK)

    if L.message ~= "" and L.t < L.message_until then
        widgets.text(scene.font(scene.FONT_MONO, 18 * s), L.message, x + w - pad, y + 16 * s, ERROR_COLOR, "right")
    end
end

local function draw_view(view)
    local w = view.win
    local f = widgets.begin(view)
    if not f then return end
    w:begin_drawing(1, 1, 1, 1)
    scene.draw_back(f)
    scene.draw_front(f)
    widgets.draw{ workspaces = false }   -- no switching workspaces from a locked screen
    password_box(f)
    w:end_drawing()
end

function M.render()
    if not L.locked then return end
    for _, view in ipairs(L.views) do draw_view(view) end
end

-- ============================================================
-- Windows, grab, keys
-- ============================================================

local function create_views()
    for _, v in ipairs(L.views) do v.win:ungrab_input(); v.win:destroy() end
    L.views, L.grabbed = {}, false
    for _, m in ipairs(monitor.get_all()) do
        local win = window.create({
            x = m.x, y = m.y, w = m.w, h = m.h,
            title = "lock " .. (m.name or m.id),
            wm_class = { "lock", "Rikka" },
            override_redirect = true,
            coords = "normalized",
        })
        if win then L.views[#L.views + 1] = { win = win, hits = {} } end
    end
end

local function try_grab()
    local first = L.views[1]
    if not first then return end
    first.win:focus()
    L.grabbed = first.win:grab_input()
end

function M.lock()
    if L.locked then return end
    if popup and popup.is_open() then popup.close() end
    L.locked = true
    L.t, L.message, L.checking = 0, "", false
    wipe()
    widgets.show()
    create_views()
    for _, v in ipairs(L.views) do v.win:raise() end
    try_grab()
    window.request_redraw()
end

function M.on_monitors_changed()
    if not L.locked then return end
    create_views()
    for _, v in ipairs(L.views) do v.win:raise() end
    try_grab()
end

function M.update(dt)
    pam.update()
    M.logind_update()
    if not L.locked then return end
    L.t = L.t + dt

    if L.t >= L.next_raise then
        L.next_raise = L.t + 1
        for _, v in ipairs(L.views) do v.win:raise() end
        if not L.grabbed then try_grab() end
    end

    local changed = false
    for _, view in ipairs(L.views) do
        local w = view.win
        local text = w:get_text()
        if text ~= "" and not L.checking then append(text); changed = true end
        if w:is_key_pressed("backspace") or w:is_key_repeated("backspace") then backspace(); changed = true end
        if w:is_key_pressed("u") and w:has_mod("ctrl") then wipe(); changed = true end
        if w:is_key_pressed("escape") then wipe(); changed = true end
        if w:is_key_pressed("return") or w:is_key_pressed("kp_enter") then submit() end
    end
    if changed then
        L.message = ""
        window.request_redraw()
    end
    if L.message ~= "" and L.t >= L.message_until then
        L.message = ""
        window.request_redraw()
    end
    if L.message ~= "" then window.wake_in(math.max(0.05, L.message_until - L.t)) end

    widgets.update(L.views, dt)
end

-- ============================================================
-- Ways to lock it
-- ============================================================

local logind, sleep_lock, sleep_lock_release_at
function M.logind_update()
    if sleep_lock_release_at and L.t >= sleep_lock_release_at then
        if sleep_lock then sleep_lock:release(); sleep_lock = nil end
        sleep_lock_release_at = nil
    end
    if logind then logind.update() end
end

local function start_logind()
    local ok, mod = pcall(require, "logind")
    if not ok then return end
    local started = mod.start{
        on_lock = M.lock,
        on_sleep = function()
            M.lock()
            -- the delay inhibitor held the suspend until we drew; let it go shortly after
            sleep_lock_release_at = L.t + 0.5
            window.wake_in(0.6)
        end,
        on_resume = function()
            if not sleep_lock then sleep_lock = mod.inhibit_sleep("rikka-lock", "lock before suspend") end
        end,
    }
    if not started then return end
    logind = mod
    sleep_lock = mod.inhibit_sleep("rikka-lock", "lock before suspend")
end

function M.start(opts)
    opts = opts or {}
    popup = opts.popup
    if popup then popup.blocked = M.is_locked end

    local ok_dbus, dbus = pcall(require, "dbus")
    if ok_dbus then
        local bus = dbus.connect("session")
        if bus and bus:request_name("org.rikka.Lock") then
            local path, iface = "/org/rikka/Lock", "org.rikka.Lock"
            bus:on_method(path, iface, "Lock", function() M.lock() end)
            bus:on_method(path, iface, "IsLocked", function() return "b", L.locked end)
            M.bus = bus
        elseif bus then
            bus:close()
            io.stderr:write("lock: org.rikka.Lock is already owned by another process\n")
        end
    end
    start_logind()
end

return M
