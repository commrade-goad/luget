local utf8 = require("utf8")

local TextBox = {}
TextBox.__index = TextBox

function TextBox.new(opts)
  opts = opts or {}
  local text = opts.text or ""
  return setmetatable({
    font = opts.font, text = text, cursor = #text + 1,
    max_length = opts.max_length, multiline = opts.multiline or false,
    blink = opts.blink or 0.5, changed_at = window.get_time(),
  }, TextBox)
end

function TextBox:_touch() self.changed_at = window.get_time(); window.request_redraw() end

-- Typed text: control characters never go in; a newline only in a multiline box.
function TextBox:insert(str)
  local clean = {}
  for ch in utf8.chars(str) do
    local b = ch:byte()
    if (b >= 0x20 and b ~= 0x7F) or (self.multiline and ch == "\n") then clean[#clean + 1] = ch end
  end
  local add = table.concat(clean)
  if self.max_length then
    local room = self.max_length - utf8.len(self.text)
    if room <= 0 then return false end
    add = utf8.sub(add, 1, room)
  end
  if add == "" then return false end
  self.text = self.text:sub(1, self.cursor - 1) .. add .. self.text:sub(self.cursor)
  self.cursor = self.cursor + #add
  self:_touch()
  return true
end

function TextBox:backspace()
  if self.cursor <= 1 then return false end
  local from = utf8.prev(self.text, self.cursor)
  self.text = self.text:sub(1, from - 1) .. self.text:sub(self.cursor)
  self.cursor = from
  self:_touch()
  return true
end

function TextBox:delete()
  if self.cursor > #self.text then return false end
  local to = utf8.next(self.text, self.cursor)
  self.text = self.text:sub(1, self.cursor - 1) .. self.text:sub(to)
  self:_touch()
  return true
end

function TextBox:left()   if self.cursor > 1 then self.cursor = utf8.prev(self.text, self.cursor); self:_touch() end end
function TextBox:right()  if self.cursor <= #self.text then self.cursor = utf8.next(self.text, self.cursor); self:_touch() end end
function TextBox:home()   self.cursor = 1; self:_touch() end
function TextBox:finish() self.cursor = #self.text + 1; self:_touch() end

function TextBox:set_text(text) self.text = text; self.cursor = #text + 1; self:_touch() end

-- Applies what the window received since the last frame. True if the text changed.
function TextBox:update(win)
  local changed = false
  local typed = win:get_text()
  if typed and typed ~= "" and self:insert(typed) then changed = true end
  local function held(key)
    return win:is_key_pressed(key) or win:is_key_repeated(key)
  end
  if held("backspace") and self:backspace() then changed = true end
  if held("Delete") and self:delete() then changed = true end
  if held("left") then self:left() end
  if held("right") then self:right() end
  if win:is_key_pressed("Home") then self:home() end
  if win:is_key_pressed("End") then self:finish() end
  if self.multiline and win:is_key_pressed("enter") and self:insert("\n") then changed = true end
  return changed
end

function TextBox:cursor_x()
  return (font.measure(self.font, self.text:sub(1, self.cursor - 1)))
end

-- The caret position (a byte index) nearest to `px` pixels from the start of the text.
function TextBox:index_at(px)
  local best, best_d, i = 1, math.huge, 1
  while true do
    local d = math.abs((font.measure(self.font, self.text:sub(1, i - 1))) - px)
    if d < best_d then best, best_d = i, d end
    if i > #self.text then break end
    i = utf8.next(self.text, i)
  end
  return best
end

-- Draws the text and a caret that blinks. In idle mode it also asks for the next blink.
function TextBox:draw(x, y, color, opts)
  opts = opts or {}
  local w, h = draw.text(self.font, self.text, x, y, color or "#fff")
  if opts.caret ~= false then
    local now = window.get_time()
    local phase = (now - self.changed_at) % (self.blink * 2)
    if phase < self.blink then -- visible; solid right after typing
      local _, line = font.measure(self.font, "x")
      local before = self.text:sub(1, self.cursor - 1)
      local _, nlines = before:gsub("\n", "")
      local last = before:match("([^\n]*)$")
      draw.rect(x + font.measure(self.font, last), y + nlines * line, 2, line, opts.caret or color or "#fff")
    end
    window.wake_in(self.blink - phase % self.blink)
  end
  return w, h
end

return TextBox
