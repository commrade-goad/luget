// Hover glow: a soft white drop shadow around a box, fading in with `amount` (0 to 1).
// Draw it with draw.shader_rect over the box grown by `pad_px` on every side, before the box itself.
uniform float amount;
uniform float pad_px;     // how far the glow reaches, in screen pixels

void main() {
    vec2 box = rect_size - 2.0 * pad_px;                  // the box inside the padded quad
    vec2 p = rect_pos() - rect_size * 0.5;                 // from the quad's center
    vec2 q = abs(p) - box * 0.5;
    float d = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0);   // distance outside the box
    float t = clamp(d / pad_px, 0.0, 1.0);
    float a = exp(-3.5 * t * t) * (1.0 - t) * 0.5 * amount;
    result = vec4(0.8, 0.8, 0.8, a);
}
