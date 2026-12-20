// Single-pass glow for a padded surface (see surface.lua).
//
// Provided by the host (graphics.jai):
//   vertex_color, texture_uv, diffuse_texture (premultiplied alpha), unpremultiply(), out vec4 result
// Set from Lua with surface:set(...) / shader.set_*:
//   resolution (set automatically by Surface:draw), radius_px, u_hover
// `result` must be straight (non-premultiplied) alpha.
uniform vec2  resolution;
uniform float radius_px;
uniform float u_hover;

void main() {
    vec2 px = 1.0 / resolution;
    vec4 base = unpremultiply(texture(diffuse_texture, texture_uv));

    // Blur the alpha channel with three rings of taps to get a soft halo
    float halo = 0.0;
    float total = 0.0;
    for (int ring = 1; ring <= 3; ring++) {
        float r = radius_px * float(ring) / 3.0;
        float w = 1.0 / float(ring);
        for (int i = 0; i < 16; i++) {
            float a = 6.2831853 * float(i) / 16.0;
            vec2 offset = vec2(cos(a), sin(a)) * r * px;
            halo  += texture(diffuse_texture, texture_uv + offset).a * w;
            total += w;
        }
    }
    halo /= total;
    halo *= mix(0.6, 1.4, u_hover);

    vec3  glow_color = vec3(0.30, 0.55, 1.00);
    float glow_alpha = clamp(halo, 0.0, 1.0) * (1.0 - base.a);

    float out_a = base.a + glow_alpha;
    vec3  out_rgb = out_a > 0.0 ? (base.rgb * base.a + glow_color * glow_alpha) / out_a : vec3(0.0);
    result = vertex_color * vec4(out_rgb, out_a);
}
