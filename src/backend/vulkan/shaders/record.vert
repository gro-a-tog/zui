#version 450
#extension GL_GOOGLE_include_directive : require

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
// Both stages read `planes`.
//
// The records of a plane of a 3D rendering context go through the plane's
// map to the screen, with its w, and carry the point of the plane at each
// corner. The point is affine in the plane, so the rasterizer's
// interpolation with perspective gives it exactly at the center of each
// pixel, where the fragment stage measures each distance and turns it into
// device pixels by the point's screen derivatives. The flat path and the
// projective path are one shader, and `is_projective` picks one when a
// pipeline is made, so the flat pipeline holds nothing of the other.

// Whether the records are a piece of a plane, drawn through the map that
// `frame.plane` names and cut by its half-planes, or are drawn flat.
layout(constant_id = 0) const bool is_projective = false;

// Whether the pipeline draws the passes of effect groups, which the renderer
// writes and no scene holds, or the records of a scene. No pass is drawn in
// a plane. A driver compiles neither kind's code for the other's pipeline.
layout(constant_id = 1) const bool draws_passes = false;

layout(location = 0) in vec4 rect;
layout(location = 1) in uvec4 a;
layout(location = 2) in uvec4 b;
layout(location = 3) in vec4 color;
layout(location = 4) in vec4 border_color;
layout(location = 5) in uint kind;
layout(location = 6) in uint page;
layout(location = 7) in vec4 end_color;
// The record's `padding`, which marks a gradient that is a ramp and holds
// the ramp's shape and flags.
layout(location = 8) in uint flags;

layout(push_constant) uniform Frame {
    // The size of the target, in logical pixels.
    vec2 viewport;
    // Added to `rect`, in logical pixels, or in a piece of a plane to that
    // of each letter.
    vec2 offset;
    // Device pixels for each logical pixel.
    float scale;
    float opacity;
    // A piece of a plane: where its map starts in `planes`, and how many
    // half-planes follow it. Drawn flat: where the curves of the rounded
    // clips that cut the records start in `planes`, and how many there
    // are, which are zero where none cuts.
    uint plane;
    uint half_planes;
} frame;

layout(set = 0, binding = 0) uniform sampler2DArray a8;
layout(set = 0, binding = 1) uniform sampler2DArray rgba8;

// The maps and the half-planes of the pieces a frame draws through planes,
// each a vector of three numbers. A piece's map is three rows, which take a
// point of its records, in logical pixels, to the x, the y and the w of a
// point on screen in device pixels, once x and y are divided by w. The
// fourth number of the first row is where the curves of the rounded clips
// that cut the piece start here, that of the second how many there are, and
// that of the third, where the piece holds a video, the scale. Each
// half-plane after them keeps the points of the plane where `a * x + b * y + c` is not negative, for a point in the
// plane's device pixels, its logical pixels times the scale: `a` and `b` as
// the records' logical pixels have them, and `c` times the scale. No
// inverse map is uploaded, since the rasterizer hands the fragment stage
// the point of the plane.
layout(std430, set = 0, binding = 4) readonly buffer Planes {
    vec4 planes[];
};

// Quads and gradients are both quads here. A shadow with a blur keeps its
// values in the outputs of a quad, as each says, because a stage has few
// outputs to give. A shadow with no blur is a quad. An inset shadow keeps
// its hole where a shadow keeps its shape, blurred or not, and the box that
// cuts it where a sprite and a gradient keep theirs, as each says.

// Sprites: the atlas texel under the pixel.
layout(location = 0) out vec2 texel;
// Sprites: the centers of the first and the last texel of the source.
// Inset shadows and outer ones that are cut: the center and the half size
// of the border box. Styled
// quads: the record's flags, which mark the corners to blend.
layout(location = 1) flat out vec4 texel_bounds;
// Quads: the center and the half size of the shape. Shadows: the center
// and the half size, with the longer side pulled in.
layout(location = 2) flat out vec4 outer;
// Quads: the center and the half size of what the border surrounds.
// Shadows: the scale of the alpha near each corner. Sprites: the size of
// the atlas, which takes the texture unit's time to ask for at each pixel.
layout(location = 3) flat out vec4 inner;
// Quads: top-left, top-right, bottom-right, bottom-left. Shadows: the
// radius of the superellipse at each corner, in that order.
layout(location = 4) flat out vec4 radii;
// Quads: top, right, bottom, left. Shadows: the exponent of the
// superellipse at each corner, in the order of `radii`. Pictures in a plane:
// the center and the half size of where the picture ends.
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
// opacity. For a gradient, over the color where its line starts. Inset
// shadows: the most a pixel can be covered by the border box and by the
// padding box, as a quad's `limits`.
layout(location = 8) flat out vec4 band;
layout(location = 9) flat out uint record_kind;
// Sprites: the atlas page. Inset shadows: 1 when the hole is blurred, and 0
// when it is cut as a quad. Outer shadows that are cut: 1 when they are
// blurred, and 0 when they are drawn as a quad.
layout(location = 10) flat out float layer;
// Gradients: how far along the line the point is, as a share of the line.
// It changes linearly across the rectangle, so each vertex works it out
// and the rasterizer interpolates it exactly.
layout(location = 11) out float along;
// Gradients: `fill` and `band` where the line ends. Inset shadows: the
// radii of the border box's corners, and its border's widths, in the
// orders of `radii` and `widths`.
layout(location = 12) flat out vec4 fill_end;
layout(location = 13) flat out vec4 band_end;
// A piece of a plane: where its half-planes start in `planes`, and how
// many there are. Drawn flat: where the curves of the rounded clips that
// cut the record start in `planes`, and how many there are.
layout(location = 14) flat out uvec2 cuts;
// A piece of a plane: the point of the plane, in its device pixels.
layout(location = 15) out vec2 plane;

#include "grown.glsl"

const uint kind_quad = 0;
const uint kind_glyph = 1;
const uint kind_image = 2;
const uint kind_shadow = 3;
const uint kind_gradient = 4;
// A gradient record that is a ramp, a span of a gradient of many stops,
// which only the stages tell apart from a gradient.
const uint kind_ramp = 5;
// A quad whose sides have styles, likewise.
const uint kind_styled = 6;
// A shadow with `scene.Record.inset_flag` in its flags, likewise.
const uint kind_inset = 7;
// A glyph with `scene.Record.corrected_flag` in its flags, likewise.
const uint kind_corrected = 8;
// An image with `scene.Record.nearest_flag` in its flags, likewise.
const uint kind_nearest = 9;
// A shadow with `scene.Record.outside_flag` in its flags, likewise.
const uint kind_cut = 10;

// The number of steps in a turn of a gradient's angle, as `scene.Record`
// has it.
const float angle_steps = 65536.0;

// The number of fixed-point steps in one logical pixel, as `scene.Record`
// has it.
const float fixed_steps = 64.0;

// The steps of an inset shadow's offset and spread, and of how far an
// image's cut reaches past it, as `scene.Record` has them.
const float inset_steps = 16.0;
const float cut_steps = 16.0;

// The steps of a ramp, as `scene.Record.Ramp` has them.
const float ramp_length_steps = 16.0;
const float ramp_range_steps = 4096.0;
const float ramp_turn_steps = 32768.0;
const float ramp_stretch_steps = 32767.0;

// The steps of a seam between two ramps in one device pixel.
const float seam_steps = 256.0;

// The relative luminance of WCAG 2, of a color with straight alpha.
float luminance(vec3 c) {
    vec3 linear = mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(vec3(0.04045), c));
    return dot(linear, vec3(0.2126, 0.7152, 0.0722));
}

// WebKit's `Color::lightened` and `Color::darkened`.
vec4 lightened(vec4 c) {
    if (c.r == 0.0 && c.g == 0.0 && c.b == 0.0) return vec4(vec3(84.0 / 255.0), c.a);
    float v = max(c.r, max(c.g, c.b));
    return vec4(c.rgb * (min(1.0, v + 0.33) / v), c.a);
}
vec4 darkened(vec4 c) {
    if (c == vec4(1.0)) return vec4(vec3(171.0 / 255.0), 1.0);
    float v = max(c.r, max(c.g, c.b));
    return vec4(c.rgb * max(0.0, (v - 0.33) / v), c.a);
}

// The color an inset, outset, groove or ridge border shows on a side that
// sinks, or rises when `darker` is false, as WebKit's
// `calculateBorderStyleColor` shades it.
vec4 shade(vec4 c, bool darker) {
    float l = luminance(c.rgb);
    if (l <= 0.014443844) return darker ? lightened(c) : lightened(lightened(c));
    if (darker) return darkened(c);
    return l > 0.83077 ? c : lightened(c);
}

// A signed number of `steps` from 16 bits as the record holds them.
float signed16(uint bits) {
    return float(int(bits) - (bits >= 32768u ? 65536 : 0));
}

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

// The radii `r` of a box of `size`, each scaled by the least of each side
// over the sum of the two radii at its ends where that sum is longer, as
// `scene.fitRadii` scales them (css-backgrounds-3 §corner-overlap).
float sideFactor(float side, float sum) {
    return sum > side ? max(side, 0.0) / sum : 1.0;
}
vec4 fitRadii(vec4 r, vec2 size) {
    float factor = min(min(sideFactor(size.x, r.x + r.y), sideFactor(size.y, r.y + r.z)), min(sideFactor(size.x, r.z + r.w), sideFactor(size.y, r.w + r.x)));
    return factor >= 1.0 ? r : r * factor;
}

// Raph Levien's blurred rounded rectangle, as gpui's shader has it, of a
// rectangle at `origin` of `size` and a blur of `blur`, in logical pixels,
// with corners of `device_radii`, in device pixels: everything that depends
// on the corner and not on the pixel, into the outputs that `record.frag`
// reads for a shadow. Returns the standard deviation in device pixels.
float blurredShape(vec2 origin, vec2 size, vec4 device_radii, float blur) {
    vec2 device_size = size * frame.scale;
    vec2 center = (origin + size * 0.5) * frame.scale;
    float sigma = blur * frame.scale * 0.5;
    float s = max(sigma * sqrt(2.0), 1e-6);
    float s_inv = 1.0 / s;
    float min_edge = min(device_size.x, device_size.y);
    float largest = 0.5 * min_edge;
    // The closed form holds for a corner no rounder than half the shorter
    // side, and radii that overlap along a side shrink first.
    vec4 corners = min(fitRadii(device_radii, device_size), largest);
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
    return sigma;
}

// A hole's corner, as `software/Renderer.zig`'s `holeRadius` takes it from
// the border box's corner `radius` and the two widths that meet there.
float holeRadius(float radius, float across, float down, float edge, float spread) {
    if (!(radius > 0.0)) return 0.0;
    float inside = max(radius - (across + down) * 0.5, 0.0);
    if (!(inside > 0.0)) return 0.0;
    if (spread >= 0.0 || inside > -spread) return max(inside - spread, 0.0);
    float share = 2.0 * inside / edge;
    if (share > 1.0) return inside - spread;
    float rest = 1.0 + inside / spread;
    return inside - spread * (1.0 - rest * rest * rest * (1.0 - share * share * share));
}

void main() {
    vec2 unit = vec2(gl_VertexIndex & 1, (gl_VertexIndex >> 1) & 1);
    // A glyph is a letter, and so is an image without `scene.Record.picture_flag`.
    bool is_moved = !is_projective || kind == kind_glyph || (kind == kind_image && (flags & 2u) == 0u);
    vec2 origin = is_moved ? rect.xy + frame.offset : rect.xy;
    vec2 size = max(rect.zw, 0.0);
    vec2 corner = origin + unit * size;

    vec4 tint = vec4(color.rgb * color.a, color.a);
    fill = tint * frame.opacity;
    layer = float(page);
    // A shadow with no blur or no area is drawn as the shape it is.
    bool is_inset = kind == kind_shadow && (flags & 1u) != 0u;
    bool is_blurred = kind == kind_shadow && !is_inset && b.x != 0u && min(size.x, size.y) > 0.0;
    record_kind = kind == kind_shadow && !is_blurred ? kind_quad : kind;
    if (is_inset) record_kind = kind_inset;
    bool is_cut = kind == kind_shadow && !is_inset && (flags & 4u) != 0u;
    if (is_cut) record_kind = kind_cut;
    if (kind == kind_gradient && flags != 0u) record_kind = kind_ramp;
    if (kind == kind_quad && page != 0u) record_kind = kind_styled;
    if (kind == kind_glyph && (flags & 1u) != 0u) record_kind = kind_corrected;
    if (kind == kind_image && (flags & 1u) != 0u) record_kind = kind_nearest;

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
    cuts = uvec2(frame.plane, frame.half_planes);
    plane = vec2(0.0);
    // 1 along each axis whose side at this corner grows in a plane.
    vec2 grows = vec2(0.0);

    if (draws_passes) {
        // `rect` is where the pass draws, in logical pixels with no
        // offset, `a` the source it reads, in the source's texels, and `b`
        // and `flags` what `record.frag` says each pass reads of them.
        record_kind = kind;
        corner = rect.xy + unit * size;
        texel_bounds = vec4(a);
        outer = vec4(rect.xy * frame.scale, size * frame.scale);
        widths = vec4(b);
        inner = vec4(float(flags), 0.0, 0.0, 0.0);
        gl_Position = vec4(corner / frame.viewport * 2.0 - 1.0, 0.0, 1.0);
        return;
    }

    if (record_kind == kind_quad || record_kind == kind_gradient || record_kind == kind_ramp || record_kind == kind_styled) {
        vec2 half_size = size * (frame.scale * 0.5);
        vec2 center = (origin + size * 0.5) * frame.scale;
        float to_device = frame.scale / fixed_steps;

        outer = vec4(center, half_size);
        radii = fitRadii(vec4(a) * to_device, 2.0 * half_size);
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

        if (record_kind == kind_styled) {
            // The corners whose two sides `record.frag` blends, from the
            // record's flags, as `scene.Record.corner_blend` marks them.
            texel_bounds = vec4(float(flags), 0.0, 0.0, 0.0);
            // The border's color as each side's style shades it, over the
            // background: darker in `fill_end` and lighter in `band_end`.
            vec4 dark = shade(border_color, true);
            vec4 light = shade(border_color, false);
            fill_end = (vec4(dark.rgb * dark.a, dark.a) + tint * (1.0 - dark.a)) * frame.opacity;
            band_end = (vec4(light.rgb * light.a, light.a) + tint * (1.0 - light.a)) * frame.opacity;
        }
        if (record_kind == kind_ramp) {
            // `record.frag` says where each of the ramp's values is: the
            // origin and the sizes in device pixels, in `texel_bounds`, and
            // the range, the angle and the flags, in `inner`.
            uint shape = flags & 3u;
            vec2 ramp_origin = (origin + vec2(signed16(b.x), signed16(b.y)) / ramp_length_steps) * frame.scale;
            // A conic gradient's period and its stretch, negative where it
            // scales the offset down in place of across, and 1 for 0.
            float stretch = (b.w & 32767u) == 0u ? 1.0 : float(b.w & 32767u) / ramp_stretch_steps;
            vec2 ramp_size = shape == 2u ? vec2(float(b.z) / ramp_turn_steps, (b.w & 32768u) != 0u ? -stretch : stretch) : vec2(b.zw) / ramp_length_steps * frame.scale;
            texel_bounds = vec4(ramp_origin, ramp_size);
            uvec4 range_bytes = uvec4(round(border_color * 255.0));
            float t0 = signed16(range_bytes.x | (range_bytes.y << 8)) / ramp_range_steps;
            float t1 = signed16(range_bytes.z | (range_bytes.w << 8)) / ramp_range_steps;
            float turn = float(page) / angle_steps;
            inner = vec4(t0, t1, shape == 1u ? turn : (shape == 0u ? turn * 6.28318530717959 : turn), float(flags & 63u));
            fill_end = vec4(end_color.rgb * end_color.a, end_color.a) * frame.opacity;
            band = vec4(0.0);
            if ((flags & 32u) != 0u) {
                // A ramp cut by a corner of its box, as
                // `scene.Record.Ramp.Cut` says, keeps its corner, radius,
                // reach and seams in `a`. Its own corners are square. The
                // box that cuts it goes from that corner far past the
                // ramp's other sides, rounded at that corner alone, as
                // `RampShape` in `software/Renderer.zig` makes it: its
                // center and half size go in `widths`, its radii in
                // `radii`, the most of a pixel it covers in `limits.y`,
                // the seams in `band.x`, where the one across and the one
                // down are in `band.yz`, and the scale in `band.w`. The two
                // ramps that meet at a seam work it out from rectangles of
                // their own, and round it to the same step.
                uint corner = a.w & 3u;
                vec2 outward = vec2(corner == 1u || corner == 2u ? 1.0 : -1.0, corner >= 2u ? 1.0 : -1.0);
                float radius = float(a.x) * to_device;
                vec2 near = center + outward * half_size + outward * vec2(a.y, a.z) * to_device;
                vec2 extent = abs(center - outward * half_size - near);
                vec2 cut_half = 2.0 * max(extent, vec2(radius)) + 1.0;
                widths = vec4(near - outward * cut_half, cut_half);
                radii = vec4(0.0);
                radii[corner] = radius;
                limits.y = coverageLimit(cut_half);
                uint seams = (a.w >> 2u) & 15u;
                vec2 seam = center + half_size * vec2((seams & 1u) != 0u ? -1.0 : 1.0, (seams & 2u) != 0u ? -1.0 : 1.0);
                band = vec4(float(seams), floor(seam * seam_steps + 0.5) / seam_steps, frame.scale);
            }
        }
        if (record_kind == kind_gradient) {
            // The line goes across what the border surrounds and reaches
            // its corners farthest along it. The direction divided by the
            // line's length goes in `texel_bounds.xy`, where `record.frag`
            // finds how far along the line each tile past that box starts.
            float angle = float(page) * (6.28318530717959 / angle_steps);
            vec2 direction = vec2(sin(angle), -cos(angle));
            vec2 tile = max(2.0 * inner.zw, 0.0);
            float line = max(abs(tile.x * direction.x) + abs(tile.y * direction.y), 1e-6);
            texel_bounds = vec4(direction / line, 0.0, 0.0);
            along = dot(corner * frame.scale - inner.xy, texel_bounds.xy) + 0.5;
            vec4 end_tint = vec4(end_color.rgb * end_color.a, end_color.a);
            fill_end = end_tint * frame.opacity;
            band_end = (edge + end_tint * (1.0 - edge.a)) * frame.opacity;
        }
    } else if (is_blurred) {
        float sigma = blurredShape(origin, size, vec4(a) * (frame.scale / fixed_steps), float(b.x) / fixed_steps);
        // Three standard deviations out, the alpha rounds to nothing.
        corner += (unit * 2.0 - 1.0) * ((3.0 * sigma + 0.5) / frame.scale);
        layer = 1.0;
    } else if (is_cut) {
        vec2 half_size = size * (frame.scale * 0.5);
        outer = vec4((origin + size * 0.5) * frame.scale, half_size);
        radii = fitRadii(vec4(a) * (frame.scale / fixed_steps), 2.0 * half_size);
        limits = vec2(coverageLimit(half_size), 0.0);
        corner += (unit * 2.0 - 1.0) * (0.5 / frame.scale);
        layer = 0.0;
    } else if (is_inset) {
        // The border box and its border, which cut the shadow to the
        // padding box as a quad's border surrounds it.
        vec2 half_size = size * (frame.scale * 0.5);
        vec2 center = (origin + size * 0.5) * frame.scale;
        float to_device = frame.scale / fixed_steps;
        vec4 box_widths = vec4(b) * to_device;
        texel_bounds = vec4(center, half_size);
        fill_end = fitRadii(vec4(a) * to_device, 2.0 * half_size);
        band_end = box_widths;
        vec2 padding_half = half_size - vec2(box_widths.w + box_widths.y, box_widths.x + box_widths.z) * 0.5;
        band = vec4(coverageLimit(half_size), coverageLimit(padding_half), 0.0, 0.0);

        // The hole, in logical pixels: the padding box moved by the offset
        // and shrunk by the spread.
        uvec4 offset_bytes = uvec4(round(border_color * 255.0));
        uvec4 spread_bytes = uvec4(round(end_color * 255.0));
        vec2 shift = vec2(signed16(offset_bytes.x | (offset_bytes.y << 8)), signed16(offset_bytes.z | (offset_bytes.w << 8))) / inset_steps;
        float spread = signed16(spread_bytes.x | (spread_bytes.y << 8)) / inset_steps;
        vec4 w = vec4(b) / fixed_steps;
        vec4 r = fitRadii(vec4(a) / fixed_steps, size);
        vec2 hole_origin = origin + vec2(w.w, w.x) + shift + spread;
        vec2 padding_size = size - vec2(w.w + w.y, w.x + w.z);
        float edge = min(padding_size.x, padding_size.y);
        vec2 hole_size = padding_size - 2.0 * spread;
        vec4 hole_radii = vec4(
            holeRadius(r.x, w.w, w.x, edge, spread),
            holeRadius(r.y, w.y, w.x, edge, spread),
            holeRadius(r.z, w.y, w.z, edge, spread),
            holeRadius(r.w, w.w, w.z, edge, spread));
        float blur = float(page) / fixed_steps;
        if (blur > 0.0 && min(hole_size.x, hole_size.y) > 0.0) {
            blurredShape(hole_origin, hole_size, hole_radii * frame.scale, blur);
            layer = 1.0;
        } else {
            // A hole with no area is a quad that covers nothing.
            vec2 hole_half = max(hole_size, 0.0) * (frame.scale * 0.5);
            outer = vec4((hole_origin + max(hole_size, 0.0) * 0.5) * frame.scale, hole_half);
            radii = fitRadii(hole_radii * frame.scale, 2.0 * hole_half);
            limits = vec2(coverageLimit(hole_half), 0.0);
            layer = 0.0;
        }
        corner += (unit * 2.0 - 1.0) * (0.5 / frame.scale);
    } else {
        vec2 source = vec2(a.xy);
        vec2 extent = vec2(a.zw);
        texel = source + unit * extent;
        // A filter that reads past these would blend in the neighbors of
        // the source in the atlas.
        vec2 inset = min(extent * 0.5, 0.5);
        texel_bounds = vec4(source + inset, source + extent - inset);
        inner.xy = vec2(kind == kind_image ? textureSize(rgba8, 0).xy : textureSize(a8, 0).xy);
        // An image cut by rounded corners holds their radii in `b`, which
        // its pixels then take a quad's coverage from, of the box that
        // `scene.Record.cutBy` puts around it. In a plane every picture
        // does, of where it ends.
        bool is_picture = is_projective && kind == kind_image && (flags & 2u) != 0u;
        if (kind == kind_image && (b != uvec4(0u) || is_picture)) {
            uvec4 near = uvec4(round(border_color * 255.0));
            uvec4 far = uvec4(round(end_color * 255.0));
            vec4 reach = vec4(float(near.x | (near.y << 8)), float(near.z | (near.w << 8)), float(far.x | (far.y << 8)), float(far.z | (far.w << 8))) / cut_steps;
            vec2 cut_origin = origin - reach.xy;
            vec2 cut_size = size + reach.xy + reach.zw;
            vec2 half_size = cut_size * (frame.scale * 0.5);
            outer = vec4((cut_origin + cut_size * 0.5) * frame.scale, half_size);
            radii = fitRadii(vec4(b) * (frame.scale / fixed_steps), 2.0 * half_size);
            limits = vec2(coverageLimit(half_size), 0.0);
            if (is_picture) {
                // A piece of a picture ends hard where the next one starts,
                // which is at each side that the box reaches past.
                bool is_piece = (flags & 4u) != 0u;
                vec2 own_half = size * (frame.scale * 0.5);
                widths = is_piece ? outer : vec4(origin * frame.scale + own_half, own_half);
                grows = is_piece ? vec2(equal(mix(reach.xy, reach.zw, unit), vec2(0.0))) : vec2(1.0);
            }
        }
    }

    if (is_cut) {
        // The box that casts the shadow, from the shadow's offset and spread,
        // with its corners where a border's color and an end color would be.
        float spread = uintBitsToFloat(b.w | (page << 16));
        vec2 box_origin = origin + spread - vec2(signed16(b.y), signed16(b.z)) / inset_steps;
        vec2 box_half = (size - 2.0 * spread) * (frame.scale * 0.5);
        texel_bounds = vec4(box_origin * frame.scale + box_half, box_half);
        uvec4 near = uvec4(round(border_color * 255.0));
        uvec4 far = uvec4(round(end_color * 255.0));
        vec4 corners = vec4(near.x | (near.y << 8), near.z | (near.w << 8), far.x | (far.y << 8), far.z | (far.w << 8));
        fill_end = fitRadii(corners * (frame.scale / fixed_steps), 2.0 * box_half);
        band = vec4(coverageLimit(box_half), 0.0, 0.0, 0.0);
    }

    if (!is_projective) {
        gl_Position = vec4(corner / frame.viewport * 2.0 - 1.0, 0.0, 1.0);
        return;
    }

    // Above, a corner grew in logical pixels, which a plane does not keep.
    // Here it grows in the plane by what half a device pixel is on screen
    // there, square to each edge, as far as the flat path grew it.
    mat3 map = transpose(mat3(planes[frame.plane].xyz, planes[frame.plane + 1u].xyz, planes[frame.plane + 2u].xyz));
    vec2 exact = origin + unit * size;
    vec2 grown = exact;
    vec3 at = map * vec3(exact, 1.0);
    bool is_grown = record_kind == kind_quad || record_kind == kind_gradient || record_kind == kind_ramp || record_kind == kind_styled || is_blurred || is_inset || is_cut;
    if (is_grown) grows = vec2(1.0);
    // A corner behind the viewer has no screen to measure on, and the
    // rasterizer cuts the quad where w is zero.
    if (grows != vec2(0.0) && at.z > 0.0) {
        // A blur is measured in the plane, and reaches three standard
        // deviations there.
        float blur = is_blurred ? 3.0 * float(b.x) / fixed_steps * 0.5 : 0.0;
        grown = exact + (unit * 2.0 - 1.0) * (blur + 0.5 * grows * pixelInPlane(map, at));
        // A picture's texels go on past where it ends, for `record.frag` to
        // hold at the last one. No other record that grows has any.
        texel += (grown - exact) / max(size, vec2(1e-6)) * vec2(a.zw);
    }
    if (record_kind == kind_gradient) {
        // How far along its line the grown corner is, as for a flat quad.
        // It is affine in the plane, so the rasterizer's interpolation with
        // perspective gives it exactly at each pixel.
        along = dot(grown * frame.scale - inner.xy, texel_bounds.xy) + 0.5;
    }
    cuts = uvec2(frame.plane + 3u, frame.half_planes);
    plane = grown * frame.scale;
    vec3 placed = map * vec3(grown, 1.0);
    vec2 target = frame.viewport * frame.scale;
    gl_Position = vec4(placed.xy / target * 2.0 - placed.z, 0.0, placed.z);
}
