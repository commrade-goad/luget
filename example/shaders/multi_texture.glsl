// Samples two independent Surface buffers from one shader.
// See example/multi_texture.lua for bindings and texture slots.
uniform sampler2D u_a;
uniform sampler2D u_b;

void main() {
    vec4 a = texture(u_a, texture_uv);
    vec4 b = texture(u_b, texture_uv);
    result = vec4(a.rgb + b.rgb, max(a.a, b.a));
}
