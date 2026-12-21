-- Images, textured rectangles, sampler settings and clipping.
-- Draws a picture made from bytes, so there is no file to ship; image.load("x.png") is the same after that.
state = state or { frames = 0 }

local function make_test_image(w, h)
  local bytes = {}
  for y = 0, h - 1 do
    for x = 0, w - 1 do
      local r, g, b, a = x * 255 / w, y * 255 / h, 128, 255
      if x < 12 and y < 12 then r, g, b = 255, 255, 255 end                         -- white marker: top-left
      if x >= w - 12 and y >= h - 12 then r, g, b = 0, 0, 0 end                     -- black marker: bottom-right
      if (x - w / 2) ^ 2 + (y - h / 2) ^ 2 < (w / 5) ^ 2 then a = 0; r, g, b = 0, 0, 0 end -- transparent hole with black rgb
      bytes[#bytes + 1] = string.char(math.floor(r), math.floor(g), math.floor(b), a)
    end
  end
  return table.concat(bytes)
end

function init()
  state.win = window.create({ x = 40, y = 40, w = 980, h = 640, title = "images", ewmh_type = "normal", fps = 30 })
  state.f = font.load("sans", { size = 16 })
  state.img = image.from_rgba(64, 64, make_test_image(64, 64))
  state.nearest = image.from_rgba(64, 64, make_test_image(64, 64), { filter = "nearest" })
  state.rounded = shader.load("shaders/rounded.glsl")
  state.sample = shader.load("shaders/sample_tex.glsl")
  state.tile = buffer.create(32, 32)
  buffer.set_wrap(state.tile, "repeat")
  state.clamped = buffer.create(32, 32) -- the default: clamp
end

function update(dt)
  state.frames = state.frames + 1
  local limit = tonumber(os.getenv("SMOKE_FRAMES") or "")
  if limit and state.frames >= limit then window.quit() end
end

local function label(text, x, y) draw.text(state.f, text, x, y, "#222") end

function render()
  local w = state.win
  w:begin_drawing(0.9, 0.9, 0.86, 1)

  -- the same picture: smooth, pixelated, cropped, flipped, tinted
  label("linear x4", 20, 10);   draw.image(state.img, 20, 30, 256, 256)
  label("nearest x4", 300, 10); draw.image(state.nearest, 300, 30, 256, 256)
  label("src crop + flip_x", 580, 10)
  draw.image(state.img, 580, 30, 128, 128, { src = { 0, 0, 32, 32 }, flip_x = true })
  label("tint", 730, 10);       draw.image(state.img, 730, 30, 128, 128, "#ff8040")
  label("1:1 (w, h omitted)", 580, 180); draw.image(state.img, 580, 200)

  -- standalone shader rect: rounded corners and a border, no buffer
  label("shader_rect", 20, 300)
  shader.use(state.rounded)
  shader.set_float(state.rounded, "radius", 24)
  shader.set_float(state.rounded, "border", 3)
  draw.shader_rect(20, 320, 200, 90, "#7ec8e3")
  draw.shader_rect(240, 320, 90, 90, "#f0a0a0")
  shader.reset()

  -- an image as a uniform of a shader, drawn upright into a shader_rect
  label("image uniform", 360, 300)
  shader.use(state.sample)
  shader.set_texture(state.sample, "tex", state.img, 0)
  shader.set_float(state.sample, "tiles", 1)
  draw.shader_rect(360, 320, 90, 90)
  shader.reset()

  -- a buffer with repeat wrapping, sampled at 3 tiles (the stripes continue: no bleed from the opposite edge)
  for _, b in ipairs { state.tile, state.clamped } do
    buffer.begin(b, 0, 0, 0, 0)
    draw.rect(0, 0, 16, 32, 0.2, 0.4, 0.8, 1)
    draw.rect(16, 0, 16, 32, 1, 1, 1, 1)
    buffer.finish()
  end
  label("wrap = repeat | clamp", 480, 300)
  shader.use(state.sample)
  shader.set_float(state.sample, "tiles", 3)
  shader.set_texture(state.sample, "tex", state.tile, 0)
  draw.shader_rect(480, 320, 96, 64)
  shader.set_texture(state.sample, "tex", state.clamped, 0)
  draw.shader_rect(590, 320, 96, 64)
  shader.reset()

  -- nested clips: the inner one is the intersection; drawing in a buffer ignores the outer clip
  label("clip: nested + scoped to a buffer", 20, 430)
  draw.push_clip(20, 450, 220, 110)
  draw.rect(0, 440, 400, 200, 0.8, 0.8, 0.9, 1)
  draw.push_clip(120, 480, 220, 110)
  draw.rect(0, 440, 400, 200, 0.9, 0.3, 0.3, 1)
  draw.text(state.f, "inside both clips", 130, 500, "#fff")
  draw.pop_clip()
  draw.text(state.f, "outer clip only: this text is cut off by the box edge on the right ->", 30, 460, "#222")
  buffer.begin(state.tile, 0, 0, 0, 0)       -- own, empty clip stack here
  draw.rect(0, 0, 32, 32, 0, 0.6, 0, 1)
  buffer.finish()
  draw.text(state.f, "clip is back after buffer.finish: cut off at the right edge of the box ->", 30, 540, "#a00")
  draw.pop_clip()
  draw.image(state.img, 270, 450, 100, 100)  -- drawn after pop_clip: unclipped
  draw.text(state.f, "clip depth " .. draw.clip_depth(), 270, 560, "#222")

  w:end_drawing()
end

function shutdown() if state.win then state.win:destroy() end end
