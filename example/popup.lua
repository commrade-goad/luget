-- A menu and a tooltip hanging off a bar. Click "menu"; hover "clock".

local sans = font.load("sans", { size = 14 })
local ITEMS = { "Open terminal", "Lock screen", "Quit" }
local ITEM_H = 28

state = state or {}  -- survives a reload

local function over(win, x, w)
    if not win:is_hovered() then return false end
    local mx = win:get_mouse_pos()
    return mx >= x and mx < x + w
end

function init()
    state.bar = window.create({
        anchor = { "top", "left", "right" }, h = 30, exclusive = true,
        keyboard = "on_demand", namespace = "luget-popup",  -- so Escape arrives
    })
end

function update()
    if not state.bar:is_open() then window.quit() return end

    if over(state.bar, 0, 80) then
        state.bar:set_cursor("pointer")
        if state.bar:is_mouse_pressed("left") and not (state.menu and state.menu:is_open()) then
            state.menu = state.bar:popup({
                rect = { x = 0, y = 0, w = 80, h = 30 },
                w = 180, h = #ITEMS * ITEM_H, grab = true,
            })
        end
    else
        state.bar:set_cursor("default")
    end

    local want_tip = over(state.bar, 90, 80)
    if want_tip and not state.tip then
        state.tip = state.bar:popup({
            rect = { x = 90, y = 0, w = 80, h = 30 }, w = 230, h = 28, offset_y = 4,
            click_through = true,
        })
    elseif not want_tip and state.tip then
        state.tip:destroy()
        state.tip = nil
    end

    if state.menu then
        if state.menu:should_close() then
            state.menu:destroy()
            state.menu = nil
        elseif state.menu:is_mouse_released("left") then
            local _, my = state.menu:get_mouse_pos()
            local item = ITEMS[math.floor(my / ITEM_H) + 1]
            print("picked", item)
            io.stdout:flush()
            if item == "Quit" then window.quit() end
            state.menu:destroy()
            state.menu = nil
        elseif state.menu:is_key_pressed("escape") or state.bar:is_key_pressed("escape") then
            state.menu:destroy()
            state.menu = nil
        end
    end
end

function render()
    state.bar:begin_drawing(0.08, 0.08, 0.1, 1)
        draw.text(sans, "menu", 20, 6, "#e8ecff")
        draw.text(sans, "clock", 110, 6, "#e8ecff")
    state.bar:end_drawing()

    if state.menu and state.menu:is_open() then
        state.menu:begin_drawing(0.12, 0.13, 0.18, 1)
            local _, my = state.menu:get_mouse_pos()
            for i, label in ipairs(ITEMS) do
                local y = (i - 1) * ITEM_H
                if state.menu:is_hovered() and my >= y and my < y + ITEM_H then
                    draw.rect(0, y, 180, ITEM_H, 0.2, 0.42, 0.7, 1)
                end
                draw.text(sans, label, 12, y + 5, "#e8ecff")
            end
        state.menu:end_drawing()
    end

    if state.tip and state.tip:is_open() then
        state.tip:begin_drawing(0.2, 0.2, 0.25, 1)
            draw.text(sans, os.date("%A %d %B %Y"), 10, 5, "#ffffff")
        state.tip:end_drawing()
    end
end
