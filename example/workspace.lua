-- Workspace observation and switching.
--
-- `workspace.state()` returns the EWMH root state:
--   number / count / number_of_desktops, current / current_desktop,
--   names / desktop_names, client_list, stacking / client_list_stacking,
--   active / active_window, clients = { { window, desktop }, ... },
--   client_desktops[window] = desktop index or "all" (0xFFFFFFFF).
--
-- Watching root and per-client PropertyNotify events, the engine calls the optional
-- `on_workspace_changed(state)` hook whenever those EWMH properties change.
-- Keys: 1..9 switch workspace via a _NET_CURRENT_DESKTOP ClientMessage to the root window;
--       Q / E previous / next workspace; ESC quits.

state = state or { frames = 0, changes = 0, ws = nil }

function init()
    state.title = font.load("sans", { size = 22, bold = true })
    state.body  = font.load("sans", { size = 15 })
    state.small = font.load("sans", { size = 13 })
    state.win = window.create({
        x = 110, y = 110, w = 760, h = 500,
        title = "workspace watcher",
        ewmh_type = "normal",
        fps = 30,
    })
    -- Keep the watcher visible on every workspace so the number keys still reach it
    -- after a switch (0xFFFFFFFF / "all" = sticky).
    state.win:set_desktop("all")
    state.ws = workspace.state()
    print(string.format("workspace: current=%s number=%s names=%s",
        tostring(state.ws.current), tostring(state.ws.number),
        table.concat(state.ws.names, ", ")))
end

-- Called by the engine whenever the watched EWMH properties change.
function on_workspace_changed(ws)
    state.ws = ws
    state.changes = state.changes + 1
    print(string.format("workspace changed -> current=%s number=%s clients=%d",
        tostring(ws.current), tostring(ws.number), #ws.client_list))
end

local function switch_to(index)
    local ws = state.ws or workspace.state()
    local count = ws.number or 0
    if count <= 0 then return end
    if index < 0 or index >= count then return end
    workspace.switch(index) -- data.l[0] = target desktop index (0-based)
end

function update(dt)
    state.frames = state.frames + 1
    local w = state.win
    if w and w:is_open() then
        if w:is_key_pressed("escape") then window.quit() end
        local ws = state.ws or workspace.state()
        local count = ws.number or 0
        local current = ws.current or 0

        for i = 1, 9 do
            if i <= count and w:is_key_pressed(tostring(i)) then
                switch_to(i - 1)
            end
        end
        if count > 0 then
            if w:is_key_pressed("q") then switch_to((current - 1) % count) end
            if w:is_key_pressed("e") then switch_to((current + 1) % count) end
        end
    elseif w then
        window.quit()
    end

    local limit = tonumber(os.getenv("SMOKE_FRAMES") or "")
    if limit and state.frames >= limit then window.quit() end
end

function render()
    local w = state.win
    if not (w and w:is_open()) then return end
    local sw, sh = w:get_size()
    local ws = state.ws or workspace.state()
    local names = ws.names or {}
    local clients = ws.clients or {}
    local client_desktops = ws.client_desktops or {}
    local active = ws.active or 0

    w:begin_drawing(0.07, 0.08, 0.11, 1)
        draw.rect(20, 18, sw - 40, 70, 0.12, 0.14, 0.20, 1)
        draw.text(state.title, "workspace watcher", 36, 30, "#e8ecff")
        draw.text(state.body,
            string.format("current %s / %s    callbacks: %d",
                tostring(ws.current), tostring(ws.number), state.changes),
            36, 58, "#9fc4ff")

        -- Desktop strip: click instructions use the number keys.
        local count = ws.number or #names
        local bx, by = 36, 108
        for i = 0, count - 1 do
            local hot = (ws.current == i)
            local x = bx + i * 124
            if x + 110 > sw - 20 then break end
            draw.rect(x, by, 110, 38,
                hot and 0.24 or 0.13, hot and 0.42 or 0.15, hot and 0.75 or 0.22, 1)
            draw.text(state.small,
                string.format("%d  %s", i + 1, tostring(names[i + 1] or ("Desktop " .. (i + 1)))),
                x + 8, by + 10, hot and "#ffffff" or "#9fb0d0")
        end

        draw.text(state.body, string.format("active window: 0x%x    clients: %d    stacking: %d",
            active, #(ws.client_list or {}), #(ws.stacking or {})), 36, 170, "#b8c7e6")

        draw.text(state.small, "window id     desktop      (0xFFFFFFFF / \"all\" = sticky)", 36, 208, "#8fa3cc")
        local y = 234
        for i = 1, math.min(#clients, 8) do
            local c = clients[i]
            local xid = c.window
            local desktop = client_desktops[xid]
            draw.text(state.small,
                string.format("0x%-10x  %-10s %s",
                    xid, tostring(desktop),
                    xid == active and "<- active" or ""),
                36, y, "#c8d3ec")
            y = y + 24
        end

        draw.text(state.small,
            "1..9 switch workspace    Q / E previous / next    ESC quits",
            36, sh - 34, "#6f82a8")
    w:end_drawing()
end

function shutdown()
    if state.win then state.win:destroy() end
end
