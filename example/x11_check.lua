-- Smoke test for the X11 helpers: nothing here should crash or hang, even without a WM.
local t = 0
function on_workspace_changed(s) print("workspace changed", s.number, s.current) end
function init()
    win = window.create({ w = 300, h = 200, title = "x11 check" })
    win:set_state("above")                 -- before map: written as a property
    win:set_desktop("all")
    win:set_cursor("nesw-resize")
    print("input_rects", win:set_input_rects({}), win:set_input_rects(), win:set_input_rects({{x=0,y=0,w=50,h=50}}))
    local s = workspace.state()
    print("desktops", s.number, s.current, #s.clients)
    print("states", table.concat(win:get_states(), ","), "desktop", win:get_desktop())
    print("shift/A", win:is_key_down("shift"), win:is_key_down("A"), win:has_mod("ctrl"))
    win:focus()
    window.animate(true)
end
function update(dt) t = t + dt; if t > 1.2 then os.exit(0) end end
function render() win:begin_drawing(0.1,0.1,0.12,1); draw.rect_outline(10,10,100,60,2,"#fff"); win:end_drawing() end
