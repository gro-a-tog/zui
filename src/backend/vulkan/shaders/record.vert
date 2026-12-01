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
layout(location = 7) in vec4 end_color;

layout(push_constant) uniform Frame {
    // The size of the target, in logical pixels.
    vec2 viewport;
    // Added to `rect`, in logical pixels.
    vec2 offset;
    // Device pixels for each logical pixel.
    float scale;
    float opacity;
} frame;

// Quads and gradients are both quads here. A shadow with a blur keeps its
// values in the outputs of a quad, as each says, because a stage has few
// outputs to give. A shadow with no blur is a quad.

// Sprites: the atlas texel under the pixel.
layout(location = 0) out vec2 texel;
// Sprites: the centers of the first and the last texel of the source.
layout(location = 1) flat out vec4 texel_bounds;
// Quads: the center and the half size of the shape. Shadows: the center
// and the half size, with the longer side pulled in.
layout(location = 2) flat out vec4 outer;
// Quads: the center and the half size of what the border surrounds.
// Shadows: the scale of the alpha near each corner.
layout(location = 3) flat out vec4 inner;
// Quads: top-left, top-right, bottom-right, bottom-left. Shadows: the
// radius of the superellipse at each corner, in that order.
layout(location = 4) flat out vec4 radii;
// Quads: top, right, bottom, left. Shadows: the exponent of the
// superellipse at each corner, in the order of `radii`.
layout(location = 5) flat out vec4 widths;
// Quads: the most a pixel can be covered by the shape, and by what the
// border surrounds. Under one when either is thinner than a pixel.
// Shadows: one over the standard deviation times the square root of two,
// and the shorter side.
layout(location = 6) flat out vec2 limits;
// The record's color, premultiplied and scaled by the opacity. For a
// gradient, the color where its line starts.
layout(location = 7) flat out vec4 fill;
// Quads: the border over the background, premultiplied and scaled by the
// opacity. For a gradient, over the color where its line starts.
layout(location = 8) flat out vec4 band;
layout(location = 9) flat out uint record_kind;
layout(location = 10) flat out float layer;
// Gradients: how far along the line the point is, as a share of the line.
// It changes linearly across the rectangle, so each vertex works it out
// and the rasterizer interpolates it exactly.
layout(location = 11) out float along;
// Gradients: `fill` and `band` where the line ends.
layout(location = 12) flat out vec4 fill_end;
layout(location = 13) flat out vec4 band_end;

const uint kind_quad = 0;
const uint kind_shadow = 3;
const uint kind_gradient = 4;

// The number of steps in a turn of a gradient's angle, as `scene.Record`
// has it.
const float angle_steps = 65536.0;

// The number of fixed-point steps in one logical pixel, as `scene.Record`
// has it.
const float fixed_steps = 64.0;

// The largest share of a pixel that a rectangle of this half size can cover.
// A signed distance alone would report a sliver as half covered.
float coverageLimit(vec2 half_size) {
    vec2 size = clamp(half_size * 2.0, 0.0, 1.0);
    return size.x * size.y;
}

// gpui's approximation of the error function, good to about one part in ten
// thousand.
vec4 erf7(vec4 value) {
    vec4 x = clamp(value, -10.0, 10.0) * (2.0 / sqrt(3.14159265358979));
    vec4 xx = x * x;
    vec4 y = x + (0.24295 + (0.03395 + 0.0104 * xx) * xx) * (x * xx);
    return y / sqrt(1.0 + y * y);
}

void main() {
    vec2 unit = vec2(gl_VertexIndex & 1, (gl_VertexIndex >> 1) & 1);
    vec2 origin = rect.xy + frame.offset;
    vec2 size = max(rect.zw, 0.0);
    vec2 corner = origin + unit * size;

    vec4 tint = vec4(color.rgb * color.a, color.a);
    fill = tint * frame.opacity;
    layer = float(page);
    // A shadow with no blur or no area is drawn as the shape it is.
    bool is_blurred = kind == kind_shadow && b.x != 0u && min(size.x, size.y) > 0.0;
    record_kind = kind == kind_shadow && !is_blurred ? kind_quad : kind;

    texel = vec2(0.0);
    texel_bounds = vec4(0.0);
    outer = vec4(0.0);
    inner = vec4(0.0);
    radii = vec4(0.0);
    widths = vec4(0.0);
    limits = vec2(0.0);
    band = vec4(0.0);
    along = 0.0;
    fill_end = vec4(0.0);
    band_end = vec4(0.0);

    if (record_kind == kind_quad || record_kind == kind_gradient) {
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

        if (record_kind == kind_gradient) {
            float angle = float(page) * (6.28318530717959 / angle_steps);
            vec2 direction = vec2(sin(angle), -cos(angle));
            // The line reaches the corners farthest along it.
            float line = max(abs(2.0 * half_size.x * direction.x) + abs(2.0 * half_size.y * direction.y), 1e-6);
            along = dot(corner * frame.scale - center, direction / line) + 0.5;
            vec4 end_tint = vec4(end_color.rgb * end_color.a, end_color.a);
            fill_end = end_tint * frame.opacity;
            band_end = (edge + end_tint * (1.0 - edge.a)) * frame.opacity;
        }
    } else if (is_blurred) {
        // Raph Levien's blurred rounded rectangle, as gpui's shader has it:
        // everything that depends on the corner and not on the pixel.
        vec2 device_size = size * frame.scale;
        vec2 center = (origin + size * 0.5) * frame.scale;
        float sigma = float(b.x) / fixed_steps * frame.scale * 0.5;
        float s = max(sigma * sqrt(2.0), 1e-6);
        float s_inv = 1.0 / s;
        float min_edge = min(device_size.x, device_size.y);
        float largest = 0.5 * min_edge;
        vec4 corners = min(vec4(a) * (frame.scale / fixed_steps), largest);
        vec4 r0 = min(sqrt(corners * corners + 1.15 * 1.15 * s * s), largest);
        vec4 r1 = min(sqrt(corners * corners + 4.0 * s * s), largest);
        vec2 half_extent = device_size * (0.5 * s_inv);
        // Pulling in the longer side makes the shape less eccentric.
        float delta = 1.25 * s * (exp(-half_extent.x * half_extent.x) - exp(-half_extent.y * half_extent.y));
        vec2 adjusted = vec2(device_size.x + min(delta, 0.0), device_size.y - max(delta, 0.0));

        outer = vec4(center, adjusted * 0.5);
        radii = r1;
        widths = 2.0 * r1 / r0;
        inner = 0.5 * erf7(s_inv * 0.5 * (max(adjusted.x, adjusted.y) - 0.5 * corners));
        limits = vec2(s_inv, min_edge);

        // Three standard deviations out, the alpha rounds to nothing.
        corner += (unit * 2.0 - 1.0) * ((3.0 * sigma + 0.5) / frame.scale);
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
