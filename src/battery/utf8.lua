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
