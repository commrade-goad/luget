local ok = window_create(800, 600, "lua + jai window", 60)
window_set_ewmh_type("normal")
if not ok then
    print("failed to create window")
    return
end
window_set_size(1280, 720);
while not window_should_close() do
    window_update()
    window_begin_drawing(0.11, 0.11, 0.11, 1.0)
    window_end_drawing()
end

window_destroy()