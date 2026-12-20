-- Idle mode: no frames until there is a reason. Draws a clock that ticks once a second, a
-- textbox that takes UTF-8 input, the result of a background command and the monitor list.
local TextBox = require("textbox")

state = state or { renders = 0, updates = 0, out = "(running...)", monitors = 0 }

function init()
  window.animate(false)           -- the point: nothing is drawn unless something asked for it
  state.win = window.create({ x = 40, y = 40, w = 700, h = 360, title = "idle", ewmh_type = "normal", fps = 30 })
  state.f = font.load("sans", { size = 26 })
  state.small = font.load("sans", { size = 18 })
  state.box = TextBox.new({ font = state.f, text = "héllo", max_length = 20 })
  state.monitors = #monitor.get_all()

  proc.exec("sleep 1; echo done in the background", function(out, code, reason)
    state.out = (reason or "ok") .. ": " .. out:gsub("\n", "")
  end)
  proc.exec({ "sh", "-c", "echo first; sleep 0.3" }, { queue = "q" }, function(out) state.q = (state.q or "") .. out:gsub("\n", " ") end)
  proc.exec({ "sh", "-c", "echo second" }, { queue = "q" }, function(out) state.q = (state.q or "") .. out:gsub("\n", " ") end)
end

function on_reload() print("reloaded") end

function on_monitors_changed(list)
  state.monitors = #list
  print("monitors changed: " .. #list .. " first " .. list[1].w .. "x" .. list[1].h)
end

function update(dt)
  state.updates = state.updates + 1
  if state.win and state.win:is_key_pressed("escape") then state.win:close() end
  if state.win then state.box:update(state.win) end
  local limit = tonumber(os.getenv("QUIT_AFTER") or "")
  if limit and window.get_time() > limit then window.quit() end
end

function render()
  state.renders = state.renders + 1
  print("render " .. state.renders .. " t=" .. string.format("%.2f", window.get_time()))
  local w = state.win
  if not (w and w:is_open()) then return end
  w:begin_drawing(0.96, 0.95, 0.92, 1)
  local t = os.date("%H:%M:%S")
  draw.text(state.f, t, 30, 24, "#222")
  window.wake_in(1 - (os.time() % 1 == 0 and 0 or 0) - (window.get_time() % 1)) -- next full second of the program clock
  draw.text(state.small, "renders " .. state.renders .. "  updates " .. state.updates .. "  monitors " .. state.monitors, 30, 70, "#555")
  draw.text(state.small, state.out, 30, 100, "#2a6")
  draw.text(state.small, "queue: " .. (state.q or ""), 30, 126, "#2a6")
  draw.rect(30, 170, 400, 44, 1, 1, 1, 1)
  state.box:draw(40, 176, "#111")
  draw.text(state.small, "type here (UTF-8), esc closes", 30, 230, "#888")
  w:end_drawing()
end

function shutdown() if state.win then state.win:destroy() end end
