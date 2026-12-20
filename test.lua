-- Callbacks are called by the Jai host. Save this file while the app runs to hot reload it.
-- Globals survive reloads, so guard persistent data like this:
state = state or { t = 0 }

function init()
    window.set_ewmh_type("normal")
    window.set_size(1280, 720)
end

function on_reload()
    print("script reloaded, t =", state.t)
end

function update(dt)
    state.t = state.t + dt

    if key.is_pressed("escape") then
        window.close()
    end

    if key.is_pressed("c") then
        clipboard.set("hello from luajit")
    end

    if mouse.is_pressed("left") then
        local mx, my = mouse.get_pos()
        print("click", mx, my)
    end

    local text = key.get_text()
    if text ~= "" then
        print("typed", text)
    end
end

function draw()
    window.clear(0.11, 0.11, 0.11, 1.0)
end

function shutdown()
    print("bye")
end
