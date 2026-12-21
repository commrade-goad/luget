// utf8.* and require("textbox"): the small pieces a text input needs.
//
// LuaJIT has no utf8 library, and `#s` or `s:sub()` cut a multi-byte character in half, so a
// backspace in "héllo" would leave garbage. Everything here moves by whole characters.
//
//   utf8.len(s)             characters in s (a stray byte counts as one)
//   utf8.next(s, i)         byte index of the character after the one that starts at i (#s + 1 at the end)
//   utf8.prev(s, i)         byte index where the character before position i starts
//   utf8.offset(s, n)       byte index of the n-th character (#s + 1 when n is len + 1)
//   utf8.sub(s, i, j)       characters i..j (negative counts from the end), like string.sub
//   utf8.chars(s)           iterator over the characters of s
//   utf8.char(code, ...)    the character(s) for these code points
//   utf8.codepoint(s, i)    the code point of the character that starts at byte i
//
//   local TextBox = require("textbox")
//   local box = TextBox.new({ font = f, text = "hi", max_length = 40, multiline = false })
//   box:update(win)                               -- typed text and the editing keys of that window
//   box:draw(x, y, "#222", { caret = "#000" })    -- draws the text and a blinking caret, returns width
//   box.text, box.cursor                          -- cursor: byte index of the character after the caret
//   box:insert("é"), box:backspace(), box:delete(), box:left(), box:right(), box:home(), box:finish()
//   box:cursor_x()                                -- pixels from the start of the text to the caret
//   box:index_at(px)                              -- the caret position closest to a click at px

UTF8_LUA :: #string LUA
local utf8 = {}

local function width_at(s, i)
  local b = s:byte(i)
  if not b then return 0 end
  local n = b < 0x80 and 1 or b >= 0xF0 and 4 or b >= 0xE0 and 3 or b >= 0xC0 and 2 or 1
  for k = 1, n - 1 do
    local c = s:byte(i + k)
    if not c or c < 0x80 or c >= 0xC0 then return k end -- a cut-off sequence: what is there is one character
  end
  return n
end

function utf8.next(s, i) return i + math.max(width_at(s, i), 1) end

function utf8.prev(s, i)
  if i <= 1 then return 1 end
  local j = i - 1
  while j > 1 do
    local b = s:byte(j)
    if b < 0x80 or b >= 0xC0 then break end
    j = j - 1
  end
  -- Not a valid sequence ending at i - 1: it is a single stray byte.
  if j + width_at(s, j) ~= i then return i - 1 end
  return j
end

function utf8.len(s)
  local n, i = 0, 1
  while i <= #s do i = utf8.next(s, i); n = n + 1 end
  return n
end

function utf8.offset(s, n)
  local i = 1
  while n > 1 and i <= #s do i = utf8.next(s, i); n = n - 1 end
  return i
end

function utf8.sub(s, i, j)
  local len = utf8.len(s)
  i = i or 1
  j = j or len
  if i < 0 then i = len + i + 1 end
  if j < 0 then j = len + j + 1 end
  if i < 1 then i = 1 end
  if j > len then j = len end
  if i > j then return "" end
  local from = utf8.offset(s, i)
  return s:sub(from, utf8.offset(s, j + 1) - 1)
end

function utf8.chars(s)
  local i = 1
  return function()
    if i > #s then return nil end
    local nextI = utf8.next(s, i)
    local c = s:sub(i, nextI - 1)
    i = nextI
    return c
  end
end

function utf8.char(...)
  local out = {}
  for _, c in ipairs { ... } do
    if c < 0x80 then out[#out + 1] = string.char(c)
    elseif c < 0x800 then out[#out + 1] = string.char(0xC0 + math.floor(c / 64), 0x80 + c % 64)
    elseif c < 0x10000 then out[#out + 1] = string.char(0xE0 + math.floor(c / 4096), 0x80 + math.floor(c / 64) % 64, 0x80 + c % 64)
    else out[#out + 1] = string.char(0xF0 + math.floor(c / 262144), 0x80 + math.floor(c / 4096) % 64, 0x80 + math.floor(c / 64) % 64, 0x80 + c % 64) end
  end
  return table.concat(out)
end

function utf8.codepoint(s, i)
  i = i or 1
  local n = width_at(s, i)
  local b = s:byte(i)
  if not b then return nil end
  if n == 1 then return b end
  local c = b % (n == 2 and 0x20 or n == 3 and 0x10 or 0x08)
  for k = 1, n - 1 do c = c * 64 + s:byte(i + k) % 0x40 end
  return c
end

return utf8
LUA;

TEXTBOX_LUA :: #string LUA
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
LUA;

register_preload :: (L: *Lua.lua_State, name: string, source: string) {
    Lua.lua_getglobal(L, "package");
    if Lua.lua_type(L, -1) != LUA_T_TABLE { Lua.lua_pop(L, 1); return; }
    push_table_field(L, -1, "preload");
    if Lua.luaL_loadbuffer(L, source.data, cast(u64) source.count, temp_c_string(tprint("@builtin/%.lua", name))) != Lua.LUA_OK {
        log_error("built-in %: %\n", name, Lua.to_string(L, -1));
        Lua.lua_pop(L, 3);
        return;
    }
    Lua.set_field(L, -2, name);
    Lua.lua_pop(L, 2);
}

text_edit_register :: (L: *Lua.lua_State) {
    register_preload(L, "utf8", UTF8_LUA);
    register_preload(L, "textbox", TEXTBOX_LUA);
    // `utf8` is also a global, as in newer Lua versions.
    ok, err := Lua.do_string(L, "utf8 = require('utf8')", "@utf8.lua");
    if !ok log_error("utf8: %\n", err);
}
