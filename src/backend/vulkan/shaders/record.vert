#version 450

// Places one `scene.Record` as a rectangle of four strip vertices, and works
// out once for the instance everything the fragment stage would otherwise
// compute for each pixel.
//
// Lengths leave this stage in device pixels, measured from the target's
// top-left corner, because the fragment stage antialiases over one device
// pixel and reads `gl_FragCoord`. The viewport must therefore start at the
// target's origin and cover all of it.
//
// Only this stage reads the push constants, and only the fragment stage
// reads the atlases, so a pipeline layout may give each to that stage alone.

layout(location = 0) in vec4 rect;
layout(location = 1) in uvec4 a;
layout(location = 2) in uvec4 b;
layout(location = 3) in vec4 color;
layout(location = 4) in vec4 border_color;
layout(location = 5) in uint kind;
layout(location = 6) in uint page;

layout(push_constant) uniform Frame {
    // The size of the target, in logical pixels.
    vec2 viewport;
    // Added to `rect`, in logical pixels.
    vec2 offset;
    // Device pixels for each logical pixel.
    float scale;
    float opacity;
} frame;

// Sprites: the atlas texel under the pixel.
layout(location = 0) out vec2 texel;
// Sprites: the centers of the first and the last texel of the source.
layout(location = 1) flat out vec4 texel_bounds;
// Quads: the center and the half size of the shape.
layout(location = 2) flat out vec4 outer;
// Quads: the center and the half size of what the border surrounds.
layout(location = 3) flat out vec4 inner;
// Quads: top-left, top-right, bottom-right, bottom-left.
layout(location = 4) flat out vec4 radii;
// Quads: top, right, bottom, left.
layout(location = 5) flat out vec4 widths;
// Quads: the most a pixel can be covered by the shape, and by what the
// border surrounds. Under one when either is thinner than a pixel.
layout(location = 6) flat out vec2 limits;
// The record's color, premultiplied and scaled by the opacity.
layout(location = 7) flat out vec4 fill;
// Quads: the border over the background, premultiplied and scaled by the
// opacity.
layout(location = 8) flat out vec4 band;
layout(location = 9) flat out uint record_kind;
layout(location = 10) flat out float layer;

const uint kind_quad = 0;

// The number of fixed-point steps in one logical pixel, as `scene.Record`
// has it.
const float fixed_steps = 64.0;

// The largest share of a pixel that a rectangle of this half size can cover.
// A signed distance alone would report a sliver as half covered.
float coverageLimit(vec2 half_size) {
    vec2 size = clamp(half_size * 2.0, 0.0, 1.0);
    return size.x * size.y;
}

void main() {
    vec2 unit = vec2(gl_VertexIndex & 1, (gl_VertexIndex >> 1) & 1);
    vec2 origin = rect.xy + frame.offset;
    vec2 size = max(rect.zw, 0.0);
    vec2 corner = origin + unit * size;

    vec4 tint = vec4(color.rgb * color.a, color.a);
    fill = tint * frame.opacity;
    record_kind = kind;
    layer = float(page);

    texel = vec2(0.0);
    texel_bounds = vec4(0.0);
    outer = vec4(0.0);
    inner = vec4(0.0);
    radii = vec4(0.0);
    widths = vec4(0.0);
    limits = vec2(0.0);
    band = vec4(0.0);

    if (kind == kind_quad) {
        vec2 half_size = size * (frame.scale * 0.5);
        vec2 center = (origin + size * 0.5) * frame.scale;
        float to_device = frame.scale / fixed_steps;

        outer = vec4(center, half_size);
        radii = min(vec4(a) * to_device, min(half_size.x, half_size.y));
        widths = vec4(b) * to_device;
        inner = vec4(
            center + vec2(widths.w - widths.y, widths.x - widths.z) * 0.5,
            half_size - vec2(widths.w + widths.y, widths.x + widths.z) * 0.5);
        limits = vec2(coverageLimit(outer.zw), coverageLimit(inner.zw));

        vec4 edge = vec4(border_color.rgb * border_color.a, border_color.a);
        band = (edge + tint * (1.0 - edge.a)) * frame.opacity;

        // The edge is antialiased across the pixels it passes through, and
        // the centers of some of those lie just outside the rectangle.
        corner += (unit * 2.0 - 1.0) * (0.5 / frame.scale);
    } else {
        vec2 source = vec2(a.xy);
        vec2 extent = vec2(a.zw);
        texel = source + unit * extent;
        // A filter that reads past these would blend in the neighbors of
        // the source in the atlas.
        vec2 inset = min(extent * 0.5, 0.5);
        texel_bounds = vec4(source + inset, source + extent - inset);
    }

    gl_Position = vec4(corner / frame.viewport * 2.0 - 1.0, 0.0, 1.0);
}
