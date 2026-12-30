-- Workspaces over ext-workspace-v1. Click one, or press 1..9, to switch. ESC quits.

state = state or {}
local body

function init()
    body = font.load("sans", { size = 14 })
    state.win = window.create({
        anchor = { "top", "left", "right" }, h = 30, exclusive = true,
        keyboard = "on_demand", namespace = "luget-workspaces",
    })
    state.ws = workspace.state()
end

function on_workspace_changed(ws)
    state.ws = workspace.state()
end

local CELL = 40

function update()
    local w, ws = state.win, state.ws
    if w:is_key_pressed("escape") then window.quit() end
    for i = 1, math.min(ws.count, 9) do
        if w:is_key_pressed(tostring(i)) then workspace.switch(i - 1) end
    end
    if w:is_mouse_pressed("left") then
        local mx = w:get_mouse_pos()
        local index = math.floor(mx / CELL)
        if index >= 0 and index < ws.count then workspace.switch(index) end
    end
end

function render()
    local w, ws = state.win, state.ws
    w:begin_drawing(0.08, 0.08, 0.1, 1)
        if not ws.supported then
            draw.text(body, "this compositor has no ext-workspace-v1", 10, 6, "#ff8a80")
        end
        for i, one in ipairs(ws.workspaces) do
            local x = (i - 1) * CELL
            if one.active then draw.rect(x, 0, CELL, 30, 0.2, 0.42, 0.7, 1) end
            draw.text(body, one.name, x + 14, 6, one.urgent and "#ff8a80" or "#e8ecff")
        end
    w:end_drawing()
end
