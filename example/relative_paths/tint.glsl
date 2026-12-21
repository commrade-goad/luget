// Tinted copy shader loaded from a path relative to the script directory.
// `u_tint` is set from Lua with Surface:set("u_tint", r, g, b).
uniform vec3 u_tint;

void main() {
    vec4 c = unpremultiply(texture(diffuse_texture, texture_uv));
    result = vec4(c.rgb * u_tint, c.a);
}
