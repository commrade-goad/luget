-- A minimal lock screen. Type your password and press Return.
--
--   luget example/lock.lua
--
-- The session stays locked if this script dies, so try it first from somewhere you can reach a TTY.

local pam = require("pam")

local debian = io.open("/etc/pam.d/common-auth") ~= nil
local PAM = { service = debian and "common-auth" or "login", account_service = debian and "common-account" or nil }

state = state or { views = {}, password = "", message = "", checking = false }
local big, small

local function make_views()
    for _, win in ipairs(state.views) do win:destroy() end
    state.views = {}
    for _, m in ipairs(monitor.get_all()) do
        state.views[#state.views + 1] = window.create({ layer = "lock", monitor = m.name })
    end
end

function init()
    big, small = font.load("sans", { size = 28 }), font.load("sans", { size = 16 })
    if not session.lock() then
        io.stderr:write("this compositor cannot lock the session\n")
        window.quit()
        return
    end
    make_views()
end

function on_monitors_changed()
    if session.is_locked() then make_views() end
end

local function submit()
    if state.checking or state.password == "" then return end
    state.checking, state.message = true, "checking..."
    pam.start(pam.user(), state.password, PAM, function(ok, message)
        state.checking = false
        if ok then
            session.unlock()
            window.quit()
        else
            state.message = message
        end
        window.request_redraw()
    end)
    state.password = ""
end

function update()
    pam.update()
    if not session.is_locked() then window.quit() return end

    for _, win in ipairs(state.views) do
        local typed = win:get_text()
        if typed ~= "" and not state.checking then
            state.password, state.message = state.password .. typed, ""
        end
        if win:is_key_pressed("backspace") or win:is_key_repeated("backspace") then
            state.password = state.password:gsub("[%z\1-\127\194-\244][\128-\191]*$", "")
        end
        if win:is_key_pressed("escape") then state.password = "" end
        if win:is_key_pressed("return") or win:is_key_pressed("kp_enter") then submit() end
    end
end

function render()
    for _, win in ipairs(state.views) do
        if win:is_open() then
            local w, h = win:get_size()
            win:begin_drawing(0.05, 0.06, 0.09, 1)
                local _, count = state.password:gsub("[^\128-\191]", "")
                draw.text(big, "Locked", w / 2, h / 2 - 60, "#e8ecff", { align = "center" })
                draw.text(big, string.rep("*", count), w / 2 - count * 8, h / 2, "#ffffff")
                draw.text(small, state.message, 24, h - 40, "#ff8a80")
            win:end_drawing()
        end
    end
end
