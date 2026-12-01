#version 450

// A first shader for the renderer's own tests. It fills each rectangle with
// its color, and samples the atlases for glyphs and images. Rounded corners
// and borders come with the real shader, on the same interface.

layout(location = 0) in vec4 rect;
layout(location = 1) in uvec4 a;
layout(location = 2) in uvec4 b;
layout(location = 3) in vec4 color;
layout(location = 4) in vec4 border_color;
layout(location = 5) in uint kind;
layout(location = 6) in uint page;

layout(push_constant) uniform Push {
    vec2 viewport;
    vec2 offset;
    float scale;
    float opacity;
} push;

layout(location = 0) out vec4 v_color;
layout(location = 1) out vec2 v_texel;
layout(location = 2) flat out uint v_kind;
layout(location = 3) flat out uint v_page;

void main() {
    // The corners of a triangle strip: (0,0), (1,0), (0,1), (1,1).
    vec2 corner = vec2(gl_VertexIndex & 1, gl_VertexIndex >> 1);
    vec2 position = rect.xy + corner * rect.zw + push.offset;
    gl_Position = vec4(position / push.viewport * 2.0 - 1.0, 0.0, 1.0);
    v_color = color;
    v_texel = vec2(a.xy) + corner * vec2(a.zw);
    v_kind = kind;
    v_page = page;
}
