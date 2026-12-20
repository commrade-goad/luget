local ok = window.create(800, 600, "lua + jai window", 60)
if not ok then
    print("failed to create window")
    return
end

window.set_ewmh_type("normal")
window.set_size(1280, 720)

while not window.should_close() do
    window.update()

    if key.is_pressed("escape") then
        window.close()
    end

    if key.is_pressed("c") then
        clipboard.set("hello from luaji")
    end

    if mouse.is_pressed("left") then
        local mx, my = mouse.get_pos()
        print("click", mx, my)
    end

    window.begin_drawing(0.11, 0.11, 0.11, 1.0)
    window.end_drawing()
end

window.destroy()