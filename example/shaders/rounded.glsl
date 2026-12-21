// A rounded rectangle with a border, from nothing but draw.shader_rect: no buffer.
// Set `radius` and `border` (pixels) with shader.set_float; the fill is the tint of the draw call.
uniform float radius;
uniform float border;

void main() {
    vec2 half_size = rect_size * 0.5;
    vec2 p = rect_pos() - half_size;
    float d = length(max(abs(p) - (half_size - radius), 0.0)) - radius;       // < 0 inside
    float outside = 1.0 - smoothstep(-1.0, 0.5, d);                           // the shape
    float edge = smoothstep(-border - 1.0, -border, d);                       // the border ring
    vec3 rgb = mix(vertex_color.rgb, vec3(0.1), edge * 0.8);
    result = vec4(rgb, vertex_color.a * outside);
}
