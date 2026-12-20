-- Fonts and text: load, draw, wrap, measure, bold/italic, fallback glyphs.
state = state or { frames = 0 }

function init()
  state.win = window.create({ x = 60, y = 60, w = 900, h = 620, title = "text", ewmh_type = "normal", fps = 60 })
  state.serif = font.load("Noto Serif", { size = 34 })
  state.bold = font.load("Noto Serif", { size = 34, bold = true })
  state.italic = font.load("Noto Serif", { size = 34, bold = true, italic = true })
  state.sans = font.load("sans", { size = 22 })
  state.small = font.load("sans", { size = 18 })
end

function update(dt)
  state.frames = state.frames + 1
  if state.win and state.win:is_key_pressed("escape") then state.win:close() end
  local limit = tonumber(os.getenv("SMOKE_FRAMES") or "")
  if limit and state.frames >= limit then window.quit() end
end

local LONG = "Word wrapping breaks at spaces, keeps newlines,\nand only splits inside a word when that word alone is wider than the box: Supercalifragilisticexpialidocious."

function render()
  local w = state.win
  if not (w and w:is_open()) then return end
  w:begin_drawing(0.96, 0.95, 0.92, 1)

  draw.text(state.serif, "Regular serif", 30, 20, 0.1, 0.1, 0.1, 1)
  draw.text(state.bold, "Bold", 330, 20, "#a02020")
  draw.text(state.italic, "Bold italic", 450, 20, "#2040a0", { underline = true })
  draw.text(state.sans, "strike through", 700, 28, "#333", { strike = true })

  -- fallback glyphs: arrows and CJK come from other fonts
  draw.text(state.sans, "Fallback: arrows \226\134\146 \226\134\145 and CJK \228\184\173\230\150\135 \230\151\165\230\156\172\232\170\158 \237\149\156\234\184\128", 30, 80, "#222")

  -- measure: a box around the text
  local text = "measured text"
  local tw, th = font.measure(state.serif, text)
  draw.rect(30, 130, tw, th, 1, 0.85, 0.4, 0.6)
  draw.text(state.serif, text, 30, 130, "#111")
  draw.text(state.small, string.format("measure = %d x %d", tw, th), 30 + tw + 12, 142, "#555")

  -- wrapped, three alignments
  local BOX = 260
  for i, align in ipairs { "left", "center", "right" } do
    local x = 30 + (i - 1) * 290
    local ww, hh = font.measure_wrapped(state.sans, LONG, BOX)
    draw.rect(x, 210, BOX, hh, 0.2, 0.5, 0.9, 0.12)
    draw.text_wrapped(state.sans, LONG, x, 210, BOX, "#222", { align = align })
  end

  -- font.wrap as a table, plus a line_height option and metrics
  local lines = font.wrap(state.small, "font.wrap returns a plain table of lines that layout code can reuse", 300)
  local asc, desc, lh = font.metrics(state.small)
  for i, line in ipairs(lines) do draw.text(state.small, i .. ": " .. line, 30, 450 + (i - 1) * 26, "#444") end
  draw.text(state.small, string.format("ascent %d  descent %d  line %d", asc, desc, lh), 30, 450 + #lines * 26 + 8, "#888")
  draw.text_wrapped(state.small, "line_height = 34\nsecond line", 460, 450, 300, "#444", { line_height = 34 })

  w:end_drawing()
end

function shutdown()
  if state.win then state.win:destroy() end
end
