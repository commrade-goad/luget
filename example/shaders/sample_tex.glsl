// Draws an image or buffer given as the uniform `tex` into whatever quad it is used on: the same
// `texture(tex, texture_uv)` shows either upright, because both are stored with the top row at v = 1.
uniform sampler2D tex;
uniform float tiles;

void main() {
    vec4 c = texture(tex, texture_uv * tiles); // beyond 1.0 the wrap mode of the texture decides
    result = vertex_color * unpremultiply(c);
}
