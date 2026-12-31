//! `record.vert` and `record.frag` again, both stages in Zig for
//! `spirv32-vulkan`, on the same interface and math so the two can be
//! compared. An `@extern` named like a SPIR-V built-in becomes it, so stage
//! variables end in `_out` and `_in`. `OpKill` follows the half-plane loop:
//! inside it, NVIDIA's driver 595.104.02 crashed making the pipeline.

const std = @import("std");

const Vec2 = @Vector(2, f32);
const Vec3 = @Vector(3, f32);
const Vec4 = @Vector(4, f32);

/// The values of `scene.Record.Kind`, then the kinds only the stages and
/// `Effects.zig` know: a ramp, a styled quad, and an effect group's passes.
const kind_quad = 0;
const kind_glyph = 1;
const kind_image = 2;
const kind_shadow = 3;
const kind_gradient = 4;
const kind_ramp = 5;
const kind_styled = 6;
const kind_inset = 7;
const kind_corrected = 8;
const kind_nearest = 9;
const kind_cut = 10;
const kind_blur_across = 16;
const kind_blur_down = 17;
const kind_color = 18;
const kind_bake = 19;
const kind_composite = 20;
const kind_drop = 22;
const kind_fold = 23;
const kind_picture = 24;

/// The number of steps in a turn of a gradient's angle, as `scene.Record`
/// has it.
const angle_steps = 65536.0;

/// The number of fixed-point steps in one logical pixel, as `scene.Record`
/// has it.
const fixed_steps = 64.0;

/// The steps of an inset shadow's offset and spread, and of how far an
/// image's cut reaches past it, as `scene.Record` has them.
const inset_steps = 16.0;
const cut_steps = 16.0;

/// The steps of a ramp, as `scene.Record.Ramp` has them.
const ramp_length_steps = 16.0;
const ramp_range_steps = 4096.0;
const ramp_turn_steps = 32768.0;
const ramp_stretch_steps = 32767.0;

/// The steps of a seam between two ramps in one device pixel.
const seam_steps = 256.0;
/// `scene.Record.nearest_bias`.
const nearest_bias = 1.0 / 1024.0;

const Frame = extern struct {
    /// The size of the target, in logical pixels.
    viewport: Vec2,
    /// Added to `rect`, in logical pixels, or in a piece of a plane to that
    /// of each letter.
    offset: Vec2,
    /// Device pixels for each logical pixel.
    scale: f32,
    opacity: f32,
    /// A piece of a plane: where its map starts in `planes`, and how many
    /// half-planes follow it. Drawn flat: where the curves of the rounded
    /// clips that cut the records start in `planes`, and how many there
    /// are.
    plane: u32,
    half_planes: u32,
};

const frame = @extern(*addrspace(.push_constant) const Frame, .{ .name = "frame" });

/// The maps and the half-planes of the pieces of planes, as `record.vert`
/// says.
const Planes = extern struct {
    data: @SpirvType(.{ .runtime_array = Vec4 }),
};

const planes = @extern(*addrspace(.storage_buffer) const Planes, .{
    .name = "planes",
    .decoration = .{ .descriptor = .{ .set = 0, .binding = 4 } },
});

/// Whether the records are a piece of a plane, which a pipeline sets as
/// specialization constant 0.
fn isProjective() bool {
    return std.spirv.specConst(bool, false, 0);
}

const Atlas = @SpirvType(.{ .image = .{
    .usage = .{ .sampled = f32 },
    .format = .unknown,
    .dim = .@"2d",
    .depth = .not_depth,
    .arrayed = true,
    .multisampled = false,
    .access = .unknown,
} });
const SampledAtlas = @SpirvType(.{ .sampled_image = Atlas });

const a8 = @extern(*addrspace(.constant) const SampledAtlas, .{
    .name = "a8",
    .decoration = .{ .descriptor = .{ .set = 0, .binding = 0 } },
});
const rgba8 = @extern(*addrspace(.constant) const SampledAtlas, .{
    .name = "rgba8",
    .decoration = .{ .descriptor = .{ .set = 0, .binding = 1 } },
});
/// An effect group's mask and its copy of what is behind it, which only its
/// passes read, as `record.frag` says.
const layer_mask = @extern(*addrspace(.constant) const SampledAtlas, .{
    .name = "layer_mask",
    .decoration = .{ .descriptor = .{ .set = 0, .binding = 2 } },
});
const layer_backdrop = @extern(*addrspace(.constant) const SampledAtlas, .{
    .name = "layer_backdrop",
    .decoration = .{ .descriptor = .{ .set = 0, .binding = 3 } },
});

/// The fields of a `scene.Record`, as the vertex stage receives them.
const record = struct {
    const rect = @extern(*addrspace(.input) const Vec4, .{ .name = "rect", .decoration = .{ .location = 0 } });
    const a = @extern(*addrspace(.input) const @Vector(4, u32), .{ .name = "a", .decoration = .{ .location = 1 } });
    const b = @extern(*addrspace(.input) const @Vector(4, u32), .{ .name = "b", .decoration = .{ .location = 2 } });
    const color = @extern(*addrspace(.input) const Vec4, .{ .name = "color", .decoration = .{ .location = 3 } });
    const border_color = @extern(*addrspace(.input) const Vec4, .{ .name = "border_color", .decoration = .{ .location = 4 } });
    const kind = @extern(*addrspace(.input) const u32, .{ .name = "kind", .decoration = .{ .location = 5 } });
    const page = @extern(*addrspace(.input) const u32, .{ .name = "page", .decoration = .{ .location = 6 } });
    const end_color = @extern(*addrspace(.input) const Vec4, .{ .name = "end_color", .decoration = .{ .location = 7 } });
    /// The record's `padding`, which marks a ramp and holds its shape and
    /// flags.
    const flags = @extern(*addrspace(.input) const u32, .{ .name = "flags", .decoration = .{ .location = 8 } });
};

const vertex_index = @extern(*addrspace(.input) const u32, .{ .name = "vertex_index" });
const position = @extern(*addrspace(.output) Vec4, .{ .name = "position" });
const frag_coord = @extern(*addrspace(.input) const Vec4, .{ .name = "frag_coord" });
const pixel = @extern(*addrspace(.output) Vec4, .{ .name = "pixel", .decoration = .{ .location = 0 } });

/// What the vertex stage hands to the fragment stage. `record.vert` says
/// what each holds.
const out = struct {
    const texel = @extern(*addrspace(.output) Vec2, .{ .name = "texel_out", .decoration = .{ .location = 0 } });
    const texel_bounds = @extern(*addrspace(.output) Vec4, .{ .name = "texel_bounds_out", .decoration = .{ .flat = 1 } });
    const outer = @extern(*addrspace(.output) Vec4, .{ .name = "outer_out", .decoration = .{ .flat = 2 } });
    const inner = @extern(*addrspace(.output) Vec4, .{ .name = "inner_out", .decoration = .{ .flat = 3 } });
    const radii = @extern(*addrspace(.output) Vec4, .{ .name = "radii_out", .decoration = .{ .flat = 4 } });
    const widths = @extern(*addrspace(.output) Vec4, .{ .name = "widths_out", .decoration = .{ .flat = 5 } });
    const limits = @extern(*addrspace(.output) Vec2, .{ .name = "limits_out", .decoration = .{ .flat = 6 } });
    const fill = @extern(*addrspace(.output) Vec4, .{ .name = "fill_out", .decoration = .{ .flat = 7 } });
    const band = @extern(*addrspace(.output) Vec4, .{ .name = "band_out", .decoration = .{ .flat = 8 } });
    const kind = @extern(*addrspace(.output) u32, .{ .name = "kind_out", .decoration = .{ .flat = 9 } });
    const layer = @extern(*addrspace(.output) f32, .{ .name = "layer_out", .decoration = .{ .flat = 10 } });
    const along = @extern(*addrspace(.output) f32, .{ .name = "along_out", .decoration = .{ .location = 11 } });
    const fill_end = @extern(*addrspace(.output) Vec4, .{ .name = "fill_end_out", .decoration = .{ .flat = 12 } });
    const band_end = @extern(*addrspace(.output) Vec4, .{ .name = "band_end_out", .decoration = .{ .flat = 13 } });
    const cuts = @extern(*addrspace(.output) @Vector(2, u32), .{ .name = "cuts_out", .decoration = .{ .flat = 14 } });
    const plane = @extern(*addrspace(.output) Vec2, .{ .name = "plane_out", .decoration = .{ .location = 15 } });
};

const in = struct {
    const texel = @extern(*addrspace(.input) const Vec2, .{ .name = "texel_in", .decoration = .{ .location = 0 } });
    const texel_bounds = @extern(*addrspace(.input) const Vec4, .{ .name = "texel_bounds_in", .decoration = .{ .flat = 1 } });
    const outer = @extern(*addrspace(.input) const Vec4, .{ .name = "outer_in", .decoration = .{ .flat = 2 } });
    const inner = @extern(*addrspace(.input) const Vec4, .{ .name = "inner_in", .decoration = .{ .flat = 3 } });
    const radii = @extern(*addrspace(.input) const Vec4, .{ .name = "radii_in", .decoration = .{ .flat = 4 } });
    const widths = @extern(*addrspace(.input) const Vec4, .{ .name = "widths_in", .decoration = .{ .flat = 5 } });
    const limits = @extern(*addrspace(.input) const Vec2, .{ .name = "limits_in", .decoration = .{ .flat = 6 } });
    const fill = @extern(*addrspace(.input) const Vec4, .{ .name = "fill_in", .decoration = .{ .flat = 7 } });
    const band = @extern(*addrspace(.input) const Vec4, .{ .name = "band_in", .decoration = .{ .flat = 8 } });
    const kind = @extern(*addrspace(.input) const u32, .{ .name = "kind_in", .decoration = .{ .flat = 9 } });
    const layer = @extern(*addrspace(.input) const f32, .{ .name = "layer_in", .decoration = .{ .flat = 10 } });
    const along = @extern(*addrspace(.input) const f32, .{ .name = "along_in", .decoration = .{ .location = 11 } });
    const fill_end = @extern(*addrspace(.input) const Vec4, .{ .name = "fill_end_in", .decoration = .{ .flat = 12 } });
    const band_end = @extern(*addrspace(.input) const Vec4, .{ .name = "band_end_in", .decoration = .{ .flat = 13 } });
    const cuts = @extern(*addrspace(.input) const @Vector(2, u32), .{ .name = "cuts_in", .decoration = .{ .flat = 14 } });
    const plane = @extern(*addrspace(.input) const Vec2, .{ .name = "plane_in", .decoration = .{ .location = 15 } });
};

export fn vertex() callconv(.spirv_vertex) void {
    const index = vertex_index.*;
    const unit: Vec2 = .{ @floatFromInt(index & 1), @floatFromInt((index >> 1) & 1) };
    const rect = record.rect.*;
    const size = @max(Vec2{ rect[2], rect[3] }, vec2(0));
    const kind = record.kind.*;
    const flags = record.flags.*;
    const is_moved = !isProjective() or kind == kind_glyph or (kind == kind_image and flags & 2 == 0);
    const origin = Vec2{ rect[0], rect[1] } + (if (is_moved) frame.offset else vec2(0));
    var corner = origin + unit * size;

    const tint = premultiplied(record.color.*);
    out.fill.* = tint * vec4(frame.opacity);
    const page = record.page.*;
    out.layer.* = @floatFromInt(page);
    const is_inset = kind == kind_shadow and flags & 1 != 0;
    const is_blurred = kind == kind_shadow and !is_inset and record.b.*[0] != 0 and @min(size[0], size[1]) > 0.0;
    var drawn_kind: u32 = if (kind == kind_shadow and !is_blurred) kind_quad else kind;
    if (is_inset) drawn_kind = kind_inset;
    const is_cut = kind == kind_shadow and !is_inset and flags & 4 != 0;
    if (is_cut) drawn_kind = kind_cut;
    if (kind == kind_gradient and flags != 0) drawn_kind = kind_ramp;
    if (kind == kind_quad and page != 0) drawn_kind = kind_styled;
    if (kind == kind_glyph and flags & 1 != 0) drawn_kind = kind_corrected;
    if (kind == kind_image and flags & 1 != 0) drawn_kind = kind_nearest;

    var texel = vec2(0);
    var texel_bounds = vec4(0);
    var outer = vec4(0);
    var inner = vec4(0);
    var radii = vec4(0);
    var widths = vec4(0);
    var limits = vec2(0);
    var band = vec4(0);
    var along: f32 = 0;
    var fill_end = vec4(0);
    var band_end = vec4(0);
    // 1 along each axis whose side at this corner grows in a plane.
    var grows = vec2(0);

    const a: Vec4 = @floatFromInt(record.a.*);
    const b: Vec4 = @floatFromInt(record.b.*);
    if (drawn_kind == kind_quad or drawn_kind == kind_gradient or drawn_kind == kind_ramp or drawn_kind == kind_styled) {
        const half_size = size * vec2(frame.scale * 0.5);
        const center = (origin + size * vec2(0.5)) * vec2(frame.scale);
        const to_device = frame.scale / fixed_steps;

        outer = .{ center[0], center[1], half_size[0], half_size[1] };
        radii = fitRadii(a * vec4(to_device), half_size * vec2(2.0));
        widths = b * vec4(to_device);
        const inner_center = center + Vec2{ widths[3] - widths[1], widths[0] - widths[2] } * vec2(0.5);
        const inner_half_size = half_size - Vec2{ widths[3] + widths[1], widths[0] + widths[2] } * vec2(0.5);
        inner = .{ inner_center[0], inner_center[1], inner_half_size[0], inner_half_size[1] };
        limits = .{ coverageLimit(half_size), coverageLimit(inner_half_size) };

        const edge = premultiplied(record.border_color.*);
        band = (edge + tint * vec4(1.0 - edge[3])) * vec4(frame.opacity);

        corner += (unit * vec2(2.0) - vec2(1.0)) * vec2(0.5 / frame.scale);

        if (drawn_kind == kind_styled) {
            texel_bounds = .{ @floatFromInt(flags), 0.0, 0.0, 0.0 };
            const dark = shade(record.border_color.*, true);
            const light = shade(record.border_color.*, false);
            fill_end = (premultiplied(dark) + tint * vec4(1.0 - dark[3])) * vec4(frame.opacity);
            band_end = (premultiplied(light) + tint * vec4(1.0 - light[3])) * vec4(frame.opacity);
        }
        if (drawn_kind == kind_ramp) {
            const shape = flags & 3;
            const raw = record.b.*;
            const ramp_origin = (origin + Vec2{ signed16(raw[0]), signed16(raw[1]) } / vec2(ramp_length_steps)) * vec2(frame.scale);
            const stretch = if (raw[3] & 32767 == 0) 1.0 else @as(f32, @floatFromInt(raw[3] & 32767)) / ramp_stretch_steps;
            const ramp_size: Vec2 = if (shape == 2) .{ b[2] / ramp_turn_steps, if (raw[3] & 32768 != 0) -stretch else stretch } else Vec2{ b[2], b[3] } / vec2(ramp_length_steps) * vec2(frame.scale);
            texel_bounds = .{ ramp_origin[0], ramp_origin[1], ramp_size[0], ramp_size[1] };
            const range_bytes: @Vector(4, u32) = @intFromFloat(@round(record.border_color.* * vec4(255.0)));
            const t0 = signed16(range_bytes[0] | (range_bytes[1] << 8)) / ramp_range_steps;
            const t1 = signed16(range_bytes[2] | (range_bytes[3] << 8)) / ramp_range_steps;
            const turn = @as(f32, @floatFromInt(page)) / angle_steps;
            inner = .{ t0, t1, if (shape == 1) turn else (if (shape == 0) turn * 6.28318530717959 else turn), @floatFromInt(flags & 63) };
            fill_end = premultiplied(record.end_color.*) * vec4(frame.opacity);
            band = vec4(0);
            if (flags & 32 != 0) {
                // A ramp cut by a corner of its box, as `record.vert`
                // places the box that cuts it.
                const raw_a = record.a.*;
                const cut_corner = raw_a[3] & 3;
                const outward: Vec2 = .{ if (cut_corner == 1 or cut_corner == 2) 1.0 else -1.0, if (cut_corner >= 2) 1.0 else -1.0 };
                const radius = a[0] * to_device;
                const near = center + outward * half_size + outward * Vec2{ a[1], a[2] } * vec2(to_device);
                const extent = @abs(center - outward * half_size - near);
                const cut_half = vec2(2.0) * @max(extent, vec2(radius)) + vec2(1.0);
                const cut_center = near - outward * cut_half;
                widths = .{ cut_center[0], cut_center[1], cut_half[0], cut_half[1] };
                radii = .{
                    if (cut_corner == 0) radius else 0.0,
                    if (cut_corner == 1) radius else 0.0,
                    if (cut_corner == 2) radius else 0.0,
                    if (cut_corner == 3) radius else 0.0,
                };
                limits[1] = coverageLimit(cut_half);
                const seams = (raw_a[3] >> 2) & 15;
                const seam = center + half_size * Vec2{ if (seams & 1 != 0) -1.0 else 1.0, if (seams & 2 != 0) -1.0 else 1.0 };
                const placed = @floor(seam * vec2(seam_steps) + vec2(0.5)) / vec2(seam_steps);
                band = .{ @floatFromInt(seams), placed[0], placed[1], frame.scale };
            }
        }
        if (drawn_kind == kind_gradient) {
            // The line goes across what the border surrounds, and its
            // direction divided by its length goes in `texel_bounds`, as
            // `record.vert` puts them.
            const angle = @as(f32, @floatFromInt(page)) * (6.28318530717959 / angle_steps);
            const direction: Vec2 = .{ @sin(angle), -@cos(angle) };
            const tile = @max(inner_half_size * vec2(2.0), vec2(0.0));
            const line = @max(@abs(tile[0] * direction[0]) + @abs(tile[1] * direction[1]), 1e-6);
            const from_center = corner * vec2(frame.scale) - inner_center;
            const step = direction / vec2(line);
            texel_bounds = .{ step[0], step[1], 0.0, 0.0 };
            along = from_center[0] * step[0] + from_center[1] * step[1] + 0.5;
            const end_tint = premultiplied(record.end_color.*);
            fill_end = end_tint * vec4(frame.opacity);
            band_end = (edge + end_tint * vec4(1.0 - edge[3])) * vec4(frame.opacity);
        }
    } else if (is_blurred) {
        const shape = blurredShape(origin, size, a * vec4(frame.scale / fixed_steps), b[0] / fixed_steps);
        outer = shape.outer;
        radii = shape.radii;
        widths = shape.widths;
        inner = shape.inner;
        limits = shape.limits;
        corner += (unit * vec2(2.0) - vec2(1.0)) * vec2((3.0 * shape.sigma + 0.5) / frame.scale);
        out.layer.* = 1.0;
    } else if (is_cut) {
        const half_size = size * vec2(frame.scale * 0.5);
        const center = (origin + size * vec2(0.5)) * vec2(frame.scale);
        outer = .{ center[0], center[1], half_size[0], half_size[1] };
        radii = fitRadii(a * vec4(frame.scale / fixed_steps), half_size * vec2(2.0));
        limits = .{ coverageLimit(half_size), 0.0 };
        corner += (unit * vec2(2.0) - vec2(1.0)) * vec2(0.5 / frame.scale);
        out.layer.* = 0.0;
    } else if (is_inset) {
        const half_size = size * vec2(frame.scale * 0.5);
        const center = (origin + size * vec2(0.5)) * vec2(frame.scale);
        const to_device = frame.scale / fixed_steps;
        const box_widths = b * vec4(to_device);
        texel_bounds = .{ center[0], center[1], half_size[0], half_size[1] };
        fill_end = fitRadii(a * vec4(to_device), half_size * vec2(2.0));
        band_end = box_widths;
        const padding_half = half_size - Vec2{ box_widths[3] + box_widths[1], box_widths[0] + box_widths[2] } * vec2(0.5);
        band = .{ coverageLimit(half_size), coverageLimit(padding_half), 0.0, 0.0 };

        const offset_bytes: @Vector(4, u32) = @intFromFloat(@round(record.border_color.* * vec4(255.0)));
        const spread_bytes: @Vector(4, u32) = @intFromFloat(@round(record.end_color.* * vec4(255.0)));
        const shift = Vec2{ signed16(offset_bytes[0] | (offset_bytes[1] << 8)), signed16(offset_bytes[2] | (offset_bytes[3] << 8)) } / vec2(inset_steps);
        const spread = signed16(spread_bytes[0] | (spread_bytes[1] << 8)) / inset_steps;
        const w = b / vec4(fixed_steps);
        const r = fitRadii(a / vec4(fixed_steps), size);
        const hole_origin = origin + Vec2{ w[3], w[0] } + shift + vec2(spread);
        const padding_size = size - Vec2{ w[3] + w[1], w[0] + w[2] };
        const edge = @min(padding_size[0], padding_size[1]);
        const hole_size = padding_size - vec2(2.0 * spread);
        const hole_radii: Vec4 = .{
            holeRadius(r[0], w[3], w[0], edge, spread),
            holeRadius(r[1], w[1], w[0], edge, spread),
            holeRadius(r[2], w[1], w[2], edge, spread),
            holeRadius(r[3], w[3], w[2], edge, spread),
        };
        const blur = @as(f32, @floatFromInt(page)) / fixed_steps;
        if (blur > 0.0 and @min(hole_size[0], hole_size[1]) > 0.0) {
            const shape = blurredShape(hole_origin, hole_size, hole_radii * vec4(frame.scale), blur);
            outer = shape.outer;
            radii = shape.radii;
            widths = shape.widths;
            inner = shape.inner;
            limits = shape.limits;
            out.layer.* = 1.0;
        } else {
            const open = @max(hole_size, vec2(0.0));
            const hole_half = open * vec2(frame.scale * 0.5);
            const hole_center = (hole_origin + open * vec2(0.5)) * vec2(frame.scale);
            outer = .{ hole_center[0], hole_center[1], hole_half[0], hole_half[1] };
            radii = fitRadii(hole_radii * vec4(frame.scale), hole_half * vec2(2.0));
            limits = .{ coverageLimit(hole_half), 0.0 };
            out.layer.* = 0.0;
        }
        corner += (unit * vec2(2.0) - vec2(1.0)) * vec2(0.5 / frame.scale);
    } else {
        const source: Vec2 = .{ a[0], a[1] };
        const extent: Vec2 = .{ a[2], a[3] };
        texel = source + unit * extent;
        const inset = @min(extent * vec2(0.5), vec2(0.5));
        const first = source + inset;
        const last = source + extent - inset;
        texel_bounds = .{ first[0], first[1], last[0], last[1] };
        const raw_b = record.b.*;
        const is_picture = isProjective() and kind == kind_image and flags & 2 != 0;
        if (kind == kind_image and ((raw_b[0] | raw_b[1] | raw_b[2] | raw_b[3]) != 0 or is_picture)) {
            const near: @Vector(4, u32) = @intFromFloat(@round(record.border_color.* * vec4(255.0)));
            const far: @Vector(4, u32) = @intFromFloat(@round(record.end_color.* * vec4(255.0)));
            const reach = Vec4{
                @floatFromInt(near[0] | (near[1] << 8)),
                @floatFromInt(near[2] | (near[3] << 8)),
                @floatFromInt(far[0] | (far[1] << 8)),
                @floatFromInt(far[2] | (far[3] << 8)),
            } / vec4(cut_steps);
            const cut_origin = origin - Vec2{ reach[0], reach[1] };
            const cut_size = size + Vec2{ reach[0], reach[1] } + Vec2{ reach[2], reach[3] };
            const half_size = cut_size * vec2(frame.scale * 0.5);
            const center = (cut_origin + cut_size * vec2(0.5)) * vec2(frame.scale);
            outer = .{ center[0], center[1], half_size[0], half_size[1] };
            radii = fitRadii(b * vec4(frame.scale / fixed_steps), half_size * vec2(2.0));
            limits = .{ coverageLimit(half_size), 0.0 };
            if (is_picture) {
                // Where the picture ends, and the sides that grow, as
                // `record.vert` finds them.
                const is_piece = flags & 4 != 0;
                const own_half = size * vec2(frame.scale * 0.5);
                const own_center = origin * vec2(frame.scale) + own_half;
                widths = if (is_piece) outer else .{ own_center[0], own_center[1], own_half[0], own_half[1] };
                const beside: Vec2 = .{ if (unit[0] == 0.0) reach[0] else reach[2], if (unit[1] == 0.0) reach[1] else reach[3] };
                grows = .{ if (is_piece and beside[0] != 0.0) 0.0 else 1.0, if (is_piece and beside[1] != 0.0) 0.0 else 1.0 };
            }
        }
    }

    if (is_cut) {
        // The box that casts the shadow, as `record.vert` finds it.
        const raw = record.b.*;
        const spread: f32 = @bitCast(raw[3] | (page << 16));
        const shift = Vec2{ signed16(raw[1]), signed16(raw[2]) } / vec2(inset_steps);
        const box_half = (size - vec2(2.0 * spread)) * vec2(frame.scale * 0.5);
        const box_center = (origin + vec2(spread) - shift) * vec2(frame.scale) + box_half;
        texel_bounds = .{ box_center[0], box_center[1], box_half[0], box_half[1] };
        const near: @Vector(4, u32) = @intFromFloat(@round(record.border_color.* * vec4(255.0)));
        const far: @Vector(4, u32) = @intFromFloat(@round(record.end_color.* * vec4(255.0)));
        const corners: Vec4 = .{
            @floatFromInt(near[0] | (near[1] << 8)),
            @floatFromInt(near[2] | (near[3] << 8)),
            @floatFromInt(far[0] | (far[1] << 8)),
            @floatFromInt(far[2] | (far[3] << 8)),
        };
        fill_end = fitRadii(corners * vec4(frame.scale / fixed_steps), box_half * vec2(2.0));
        band = .{ coverageLimit(box_half), 0.0, 0.0, 0.0 };
    }

    out.radii.* = radii;
    out.limits.* = limits;
    out.band.* = band;
    out.along.* = along;
    out.fill_end.* = fill_end;
    out.band_end.* = band_end;
    out.cuts.* = .{ frame.plane, frame.half_planes };
    out.plane.* = vec2(0);

    if (kind >= kind_blur_across) {
        // A pass of an effect group, as `record.vert` lays one out.
        out.texel.* = texel;
        out.kind.* = kind;
        const placed = Vec2{ rect[0], rect[1] } + unit * size;
        out.texel_bounds.* = a;
        out.outer.* = .{ rect[0] * frame.scale, rect[1] * frame.scale, size[0] * frame.scale, size[1] * frame.scale };
        out.widths.* = b;
        out.inner.* = .{ @floatFromInt(flags), 0.0, 0.0, 0.0 };
        const clip = placed / frame.viewport * vec2(2.0) - vec2(1.0);
        position.* = .{ clip[0], clip[1], 0.0, 1.0 };
        return;
    }
    out.kind.* = drawn_kind;
    out.texel_bounds.* = texel_bounds;
    out.outer.* = outer;
    out.inner.* = inner;
    out.widths.* = widths;

    if (!isProjective()) {
        out.texel.* = texel;
        const clip = corner / frame.viewport * vec2(2.0) - vec2(1.0);
        position.* = .{ clip[0], clip[1], 0.0, 1.0 };
        return;
    }

    const map_x = row(frame.plane);
    const map_y = row(frame.plane + 1);
    const map_w = row(frame.plane + 2);
    const exact = origin + unit * size;
    var grown = exact;
    const at = mapPoint(map_x, map_y, map_w, exact);
    const is_grown = drawn_kind == kind_quad or drawn_kind == kind_gradient or drawn_kind == kind_ramp or drawn_kind == kind_styled or is_blurred or is_inset or is_cut;
    if (is_grown) grows = vec2(1.0);
    if ((grows[0] != 0.0 or grows[1] != 0.0) and at[2] > 0.0) {
        const at_xy: Vec2 = .{ at[0], at[1] };
        const along_x = (Vec2{ map_x[0], map_y[0] } * vec2(at[2]) - at_xy * vec2(map_w[0])) / vec2(at[2] * at[2]);
        const along_y = (Vec2{ map_x[1], map_y[1] } * vec2(at[2]) - at_xy * vec2(map_w[1])) / vec2(at[2] * at[2]);
        const area = @max(@abs(along_x[0] * along_y[1] - along_x[1] * along_y[0]), 1e-6);
        const reach = Vec2{ length(along_y), length(along_x) } / vec2(area);
        const blur: f32 = if (is_blurred) 3.0 * b[0] / fixed_steps * 0.5 else 0.0;
        grown = exact + (unit * vec2(2.0) - vec2(1.0)) * (vec2(blur) + vec2(0.5) * grows * reach);
        if (!is_grown) texel += (grown - exact) / @max(size, vec2(1e-6)) * Vec2{ a[2], a[3] };
    }
    out.texel.* = texel;
    if (drawn_kind == kind_gradient) {
        const from_center = grown * vec2(frame.scale) - Vec2{ inner[0], inner[1] };
        out.along.* = from_center[0] * texel_bounds[0] + from_center[1] * texel_bounds[1] + 0.5;
    }
    out.cuts.* = .{ frame.plane + 3, frame.half_planes };
    out.plane.* = grown * vec2(frame.scale);
    const placed = mapPoint(map_x, map_y, map_w, grown);
    const target = frame.viewport * vec2(frame.scale);
    position.* = .{ placed[0] / target[0] * 2.0 - placed[2], placed[1] / target[1] * 2.0 - placed[2], 0.0, placed[2] };
}

export fn fragment() callconv(.{ .spirv_fragment = .{} }) void {
    const fill = in.fill.*;
    const kind = in.kind.*;
    if (kind >= kind_blur_across) {
        pixel.* = pass(kind);
        // The curves around a group cut its composite and its backdrop's
        // picture, as in `record.frag`.
        const cuts = in.cuts.*;
        if (cuts[1] != 0) pixel.* *= vec4(clipCoverage(cuts, .{ frag_coord.*[0], frag_coord.*[1] }));
        return;
    }
    const is_projective = isProjective();
    var at: Vec2 = .{ frag_coord.*[0], frag_coord.*[1] };
    var dx = vec2(0);
    var dy = vec2(0);
    if (is_projective) {
        const cuts = in.cuts.*;
        const point = in.plane.*;
        dx = std.spirv.dPdx(point);
        dy = std.spirv.dPdy(point);
        var is_outside = false;
        var index: u32 = 0;
        while (index < cuts[1]) : (index += 1) {
            const half = row(cuts[0] + index);
            if (half[0] * point[0] + half[1] * point[1] + half[2] < 0.0) is_outside = true;
        }
        if (is_outside) asm volatile ("OpKill");
        at = point;
    }
    if (kind == kind_ramp) {
        pixel.* = ramp(at, is_projective, dx, dy);
    } else if (kind == kind_quad or kind == kind_gradient or kind == kind_styled) {
        const radii = in.radii.*;
        const widths = in.widths.*;
        const limits = in.limits.*;

        const outer = in.outer.*;
        const from_outer = at - Vec2{ outer[0], outer[1] };
        const outer_half_size: Vec2 = .{ outer[2], outer[3] };
        const outer_coverage = if (is_projective)
            coverageInPlane(from_outer, outer_half_size, cornerRadius(from_outer, radii), dx, dy)
        else
            coverageNear(from_outer, outer_half_size, radii, radii, limits[0]);

        const inner = in.inner.*;
        const from_inner = at - Vec2{ inner[0], inner[1] };
        const width: Vec2 = .{
            if (from_inner[0] < 0.0) widths[3] else widths[1],
            if (from_inner[1] < 0.0) widths[0] else widths[2],
        };
        const inner_half_size: Vec2 = .{ inner[2], inner[3] };
        const inner_coverage = @min(outer_coverage, if (is_projective)
            coverageInPlane(from_inner, inner_half_size, @max(cornerRadius(from_inner, radii) - @max(width[0], width[1]), 0.0), dx, dy)
        else
            innerCoverage(from_inner, inner_half_size, radii, widths, limits[1]));

        var background = fill;
        var border = in.band.*;
        if (kind == kind_styled and outer_coverage > inner_coverage) {
            border = styledSide(at, background, from_outer, from_inner, width);
        }
        if (kind == kind_gradient) {
            // Past what the border surrounds, the gradient starts again at
            // each multiple of its size, as `record.frag` has it.
            const t = vec4(clamp(in.along.* - tileShift(at, inner, widths, in.texel_bounds.*), 0.0, 1.0));
            background = fill + (in.fill_end.* - fill) * t;
            border = border + (in.band_end.* - border) * t;
        }
        pixel.* = background * vec4(inner_coverage) + border * vec4(outer_coverage - inner_coverage);
    } else if (kind == kind_shadow) {
        pixel.* = fill * vec4(blurredAlpha(at));
    } else if (kind == kind_cut) {
        const box = in.texel_bounds.*;
        const box_half: Vec2 = .{ box[2], box[3] };
        const corners = in.fill_end.*;
        const from_box = at - Vec2{ box[0], box[1] };
        const box_coverage = if (is_projective)
            coverageInPlane(from_box, box_half, cornerRadius(from_box, corners), dx, dy)
        else
            coverageNear(from_box, box_half, corners, corners, in.band.*[0]);
        var covered: f32 = undefined;
        if (in.layer.* > 0.5) {
            covered = blurredAlpha(at);
        } else {
            const outer = in.outer.*;
            const half_size: Vec2 = .{ outer[2], outer[3] };
            const from_outer = at - Vec2{ outer[0], outer[1] };
            covered = if (is_projective)
                coverageInPlane(from_outer, half_size, cornerRadius(from_outer, in.radii.*), dx, dy)
            else
                coverageNear(from_outer, half_size, in.radii.*, in.radii.*, in.limits.*[0]);
        }
        pixel.* = fill * vec4(covered * (1.0 - box_coverage));
    } else if (kind == kind_inset) {
        const box = in.texel_bounds.*;
        const corners = in.fill_end.*;
        const box_widths = in.band_end.*;
        const box_limits = in.band.*;
        const box_half: Vec2 = .{ box[2], box[3] };
        const from_box = at - Vec2{ box[0], box[1] };
        const box_coverage = if (is_projective)
            coverageInPlane(from_box, box_half, cornerRadius(from_box, corners), dx, dy)
        else
            coverageNear(from_box, box_half, corners, corners, box_limits[0]);
        const padding_center = Vec2{ box[0], box[1] } + Vec2{ box_widths[3] - box_widths[1], box_widths[0] - box_widths[2] } * vec2(0.5);
        const padding_half = box_half - Vec2{ box_widths[3] + box_widths[1], box_widths[0] + box_widths[2] } * vec2(0.5);
        const from_padding = at - padding_center;
        const width: Vec2 = .{
            if (from_padding[0] < 0.0) box_widths[3] else box_widths[1],
            if (from_padding[1] < 0.0) box_widths[0] else box_widths[2],
        };
        const inside = @min(box_coverage, if (is_projective)
            coverageInPlane(from_padding, padding_half, @max(cornerRadius(from_padding, corners) - @max(width[0], width[1]), 0.0), dx, dy)
        else
            innerCoverage(from_padding, padding_half, corners, box_widths, box_limits[1]));
        var hole: f32 = undefined;
        if (in.layer.* > 0.5) {
            hole = blurredAlpha(at);
        } else {
            const outer = in.outer.*;
            const hole_half: Vec2 = .{ outer[2], outer[3] };
            const from_hole = at - Vec2{ outer[0], outer[1] };
            hole = if (is_projective)
                coverageInPlane(from_hole, hole_half, cornerRadius(from_hole, in.radii.*), dx, dy)
            else
                coverageNear(from_hole, hole_half, in.radii.*, in.radii.*, in.limits.*[0]);
        }
        pixel.* = fill * vec4(inside * (1.0 - hole));
    } else {
        const bounds = in.texel_bounds.*;
        const clamped = @min(@max(in.texel.*, Vec2{ bounds[0], bounds[1] }), Vec2{ bounds[2], bounds[3] });
        const texel = if (in.kind.* == kind_nearest) @floor(clamped - vec2(nearest_bias)) + vec2(0.5) else clamped;
        if (in.kind.* == kind_glyph or in.kind.* == kind_corrected) {
            var covered = sample(a8, texel, in.layer.*)[0];
            if (in.kind.* == kind_corrected) covered = correctedCoverage(covered, fill);
            pixel.* = fill * vec4(covered);
        } else {
            var image = fill * sample(rgba8, texel, in.layer.*);
            const radii = in.radii.*;
            const is_round = radii[0] != 0.0 or radii[1] != 0.0 or radii[2] != 0.0 or radii[3] != 0.0;
            const outer = in.outer.*;
            const half_size: Vec2 = .{ outer[2], outer[3] };
            const from_outer = at - Vec2{ outer[0], outer[1] };
            if (is_projective) {
                const ends = in.widths.*;
                var covered: f32 = 1.0;
                if (ends[2] > 0.0) covered = coverageInPlane(at - Vec2{ ends[0], ends[1] }, .{ ends[2], ends[3] }, 0.0, dx, dy);
                if (is_round) covered = @min(covered, coverageInPlane(from_outer, half_size, cornerRadius(from_outer, radii), dx, dy));
                image *= vec4(covered);
            } else if (is_round) {
                image *= vec4(coverageNear(from_outer, half_size, radii, radii, in.limits.*[0]));
            }
            pixel.* = image;
        }
    }
    // A rounded clip cuts what it holds by its curves, as in `record.frag`.
    var curves = in.cuts.*;
    if (is_projective) curves = .{ @intFromFloat(planes.data[curves[0] - 3][3]), @intFromFloat(planes.data[curves[0] - 2][3]) };
    if (curves[1] != 0) pixel.* *= vec4(clipCoverage(curves, .{ frag_coord.*[0], frag_coord.*[1] }));
}

/// How far `from` is from the line of a corner of a traced edge, the
/// `count` pieces from `first` in `planes`, as `record.frag` measures it.
fn lineDistance(from: Vec2, first: u32, count: u32) f32 {
    const last = planes.data[first + count - 1];
    var is_cut = from[1] < last[3] and from[0] < last[2];
    var nearest: f32 = 1e30;
    var i: u32 = 0;
    while (i < count) : (i += 1) {
        const piece = planes.data[first + i];
        const start: Vec2 = .{ piece[0], piece[1] };
        const edge = Vec2{ piece[2], piece[3] } - start;
        const to = from - start;
        const size = dot(edge, edge);
        const along: f32 = if (size > 0.0) clamp(dot(to, edge) / size, 0.0, 1.0) else 0.0;
        const away = to - edge * vec2(along);
        nearest = @min(nearest, dot(away, away));
        if ((piece[1] <= from[1]) != (piece[3] <= from[1]) and from[0] < piece[0] + edge[0] * to[1] / edge[1]) is_cut = !is_cut;
    }
    return if (is_cut) -@sqrt(nearest) else @sqrt(nearest);
}

/// How far a point is from the stroke along lines, as `Meter` of
/// `record.frag` measures it.
const Meter = struct {
    point: Vec2,
    half_width: f32,
    miter: f32,
    nearest: f32 = 1e30,
    along: f32 = 0.0,
    walked: f32 = 0.0,

    fn take(meter: *Meter, distance: f32, along: f32) void {
        if (distance >= meter.nearest) return;
        meter.nearest = distance;
        meter.along = along;
    }

    fn bend(meter: *Meter, at: Vec2, way_in: Vec2, way_out: Vec2) void {
        const off = meter.point - at;
        if (!(dot(off, way_in) > 0.0 and dot(off, way_out) < 0.0)) return;
        if (meter.miter == 0.0) {
            meter.take(glslLength(off), meter.walked);
            return;
        }
        const outward: f32 = if (crossOf(way_in, way_out) > 0.0) -1.0 else 1.0;
        var distance = @max(outward * crossOf(way_in, off), outward * crossOf(way_out, off));
        const cosine = dot(way_in, way_out);
        if (meter.miter * meter.miter * (1.0 + cosine) < 2.0) {
            const short = meter.half_width * (1.0 - @sqrt(@max((1.0 + cosine) * 0.5, 0.0)));
            const middle = way_in - way_out;
            distance = @max(distance, dot(middle / vec2(@max(glslLength(middle), 1e-6)), off) + short);
        }
        meter.take(distance, meter.walked);
    }

    fn openEnd(meter: *Meter, at: Vec2, way: Vec2, along: f32) void {
        const off = meter.point - at;
        const past = dot(off, way);
        if (past > 0.0 and past < 1.0) meter.take(@max(@abs(crossOf(way, off)), meter.half_width + past), along);
    }

    fn endContour(meter: *Meter, start: Vec2, start_way: Vec2, end: Vec2, way: Vec2) void {
        if (start[0] == end[0] and start[1] == end[1]) {
            meter.bend(end, way, start_way);
        } else {
            meter.openEnd(start, -start_way, 0.0);
            meter.openEnd(end, way, meter.walked);
        }
    }
};

fn crossOf(a: Vec2, b: Vec2) f32 {
    return a[0] * b[1] - a[1] * b[0];
}

/// How much of the pixel at `p` from the corner of an outline's box the
/// edge that follows its lines covers, as `record.frag` measures it.
fn outlineCoverage(head: Vec4, form: Vec4, p: Vec2) f32 {
    const first: u32 = @intFromFloat(head[1] + 0.5);
    const n: u32 = @intFromFloat(head[3] + 0.5);
    const drawn: u32 = @intFromFloat(form[1] + 0.5);
    const flags: u32 = @intFromFloat(form[3] + 0.5);
    const is_even_odd = (flags & 1) != 0;
    const by = form[0];
    if (by == 0.0 and (flags & 2) == 0) return linesCoverage(first, n, is_even_odd, p);
    const reach = @abs(by);
    var meter: Meter = .{ .point = p, .half_width = reach, .miter = form[2] };
    var start: Vec2 = vec2(0.0);
    var start_way: Vec2 = vec2(0.0);
    var end: Vec2 = vec2(0.0);
    var way: Vec2 = vec2(0.0);
    var i: u32 = 0;
    while (i < drawn) : (i += 1) {
        const line = planes.data[first + i];
        const from: Vec2 = .{ line[0], line[1] };
        const edge = Vec2{ line[2], line[3] } - from;
        const size = glslLength(edge);
        const its = edge / vec2(size);
        if (i != 0 and line[0] == end[0] and line[1] == end[1]) {
            meter.bend(end, way, its);
        } else {
            if (i != 0) meter.endContour(start, start_way, end, way);
            start = from;
            start_way = its;
        }
        const off = p - from;
        const t = dot(off, its);
        if (t >= 0.0 and t <= size) meter.take(@abs(crossOf(its, off)), meter.walked + t);
        meter.walked += size;
        end = .{ line[2], line[3] };
        way = its;
    }
    if (drawn != 0) meter.endContour(start, start_way, end, way);
    if ((flags & 2) != 0) {
        const share = clamp(0.5 + by - meter.nearest, 0.0, 1.0);
        if ((flags & 4) == 0) return share;
        const dash = planes.data[first - 1];
        const from = @abs(meter.along - dash[1] * @floor(meter.along / dash[1] + 0.5));
        if (dash[2] > 0.5) return clamp(0.5 + dash[0] * 0.5 - glslLength(Vec2{ from, meter.nearest }), 0.0, 1.0);
        return share * clamp(0.5 + dash[0] * 0.5 - from, 0.0, 1.0);
    }
    const is_inside = isInsideLines(first, n, is_even_odd, p);
    if (0.5 + reach - meter.nearest <= 0.0) {
        if (drawn != n) return linesCoverage(first, n, is_even_odd, p);
        return if (is_inside) 1.0 else 0.0;
    }
    const share = clamp(0.5 + by + (if (is_inside) meter.nearest else -meter.nearest), 0.0, 1.0);
    if (drawn == n) return share;
    const fill = linesCoverage(first, n, is_even_odd, p);
    return if (by > 0.0) @max(share, fill) else @min(share, fill);
}

/// How much of the pixel at `from_center` from the middle of a traced
/// edge's box the edge lets through, as `record.frag` measures it.
fn tracedCoverage(box: Vec4, head: Vec4, form: Vec4, from_center: Vec2) f32 {
    const half_size: Vec2 = .{ box[2], box[3] };
    const is_outside = head[2] > 0.5;
    if (head[0] < -1.5) {
        const inside = outlineCoverage(head, form, from_center + half_size);
        return if (is_outside) 1.0 - inside else inside;
    }
    var share: f32 = 1.0;
    if (is_outside) {
        const low = @min(@max(half_size + from_center + vec2(0.5), vec2(0.0)), vec2(1.0));
        const high = @min(@max(half_size - from_center + vec2(0.5), vec2(0.0)), vec2(1.0));
        const along = @max(low + high - vec2(1.0), vec2(0.0));
        share = along[0] * along[1];
    }
    const at: u32 = @intFromFloat(head[1] + 0.5);
    inline for (0..4) |corner| {
        const cut = planes.data[at + corner];
        const from = half_size - cornerSign(corner) * from_center;
        if (cut[3] != 0.0 and from[0] <= cut[0] + 1.0 and from[1] <= cut[1] + 1.0) {
            share *= clamp(0.5 + lineDistance(from, @intFromFloat(cut[2] + 0.5), @intFromFloat(cut[3] + 0.5)), 0.0, 1.0);
        }
    }
    return if (is_outside) 1.0 - share else share;
}

/// How much of the pixel centered on `p` the curves of the rounded clips
/// that cut a record let through, the `curves[1]` curves from `curves[0]`
/// in `planes`, as `record.frag`'s `clipCoverage` measures them.
fn clipCoverage(curves: @Vector(2, u32), p: Vec2) f32 {
    var share: f32 = 1.0;
    var index: u32 = 0;
    while (index < curves[1]) : (index += 1) {
        const at = curves[0] + 3 * index;
        const box = planes.data[at];
        const rx = planes.data[at + 1];
        const ry = planes.data[at + 2];
        const from_center = p - Vec2{ box[0], box[1] };
        const half_size: Vec2 = .{ box[2], box[3] };
        if (rx[0] < 0.0) {
            share *= tracedCoverage(box, rx, ry, from_center);
            continue;
        }
        const is_left = from_center[0] < 0.0;
        const is_top = from_center[1] < 0.0;
        const near = [3]u32{
            if (is_top) (if (is_left) 0 else 1) else (if (is_left) 3 else 2),
            if (!is_top) (if (is_left) 0 else 1) else (if (is_left) 3 else 2),
            if (is_top) (if (!is_left) 0 else 1) else (if (!is_left) 3 else 2),
        };
        var distance: f32 = -1e30;
        inline for (near) |corner| {
            const r: Vec2 = .{ component(rx, corner), component(ry, corner) };
            const from_arc_center = cornerSign(corner) * from_center - half_size + r;
            if (@min(r[0], r[1]) > 0.0 and @min(from_arc_center[0], from_arc_center[1]) > 0.0) {
                distance = @max(distance, ellipseDistance(from_arc_center, r));
            }
        }
        share *= clamp(0.5 - distance, 0.0, 1.0);
    }
    return share;
}

/// How far along a gradient's line the tile under the point starts, from
/// the tile that is what the border surrounds, as `tileShift` of
/// `record.frag` finds it over the tiles that reach into the border box.
fn tileShift(at: Vec2, inner: Vec4, widths: Vec4, step: Vec4) f32 {
    const half_size: Vec2 = .{ inner[2], inner[3] };
    const tile = @max(half_size * vec2(2.0), vec2(0.0));
    const safe = @max(tile, vec2(1e-6));
    const first = -@ceil(Vec2{ widths[3], widths[0] } / safe);
    const last = @ceil(Vec2{ widths[1], widths[2] } / safe);
    var tiles = @floor((at - (Vec2{ inner[0], inner[1] } - half_size)) / safe);
    tiles = @min(@max(tiles, first), last);
    if (tile[0] <= 0.0) tiles[0] = 0.0;
    if (tile[1] <= 0.0) tiles[1] = 0.0;
    return tiles[0] * tile[0] * step[0] + tiles[1] * tile[1] * step[1];
}

/// The color of a ramp at `at`, as `record.frag` draws it: `record.vert`
/// puts its origin and sizes in `texel_bounds`, and its range, its angle
/// and its flags in `inner`.
fn ramp(at: Vec2, is_projective: bool, dx: Vec2, dy: Vec2) Vec4 {
    const outer = in.outer.*;
    const inner = in.inner.*;
    const bounds = in.texel_bounds.*;
    const radii = in.radii.*;
    const from_outer = at - Vec2{ outer[0], outer[1] };
    const outer_half_size: Vec2 = .{ outer[2], outer[3] };
    const flags: u32 = @intFromFloat(inner[3] + 0.5);
    const covered = if (flags & 32 != 0)
        cutCoverage(at, from_outer, is_projective, dx, dy)
    else if (is_projective)
        coverageInPlane(from_outer, outer_half_size, cornerRadius(from_outer, radii), dx, dy)
    else
        coverageNear(from_outer, outer_half_size, radii, radii, in.limits.*[0]);
    const shape = flags & 3;
    const repeating = flags & 4 != 0;
    const from_origin = at - Vec2{ bounds[0], bounds[1] };
    var t: f32 = undefined;
    if (shape == 0) {
        const direction: Vec2 = .{ @sin(inner[2]), -@cos(inner[2]) };
        if (repeating) {
            t = std.spirv.dot(from_origin, direction) / @max(bounds[2], 1e-6);
        } else {
            const box_size: Vec2 = .{ bounds[2], bounds[3] };
            const line = @max(@abs(box_size[0] * direction[0]) + @abs(box_size[1] * direction[1]), 1e-6);
            t = std.spirv.dot(from_origin - box_size * vec2(0.5), direction) / line + 0.5;
        }
    } else if (shape == 1) {
        t = glslLength(from_origin / @max(Vec2{ bounds[2], bounds[3] }, vec2(1e-6))) - inner[2];
    } else {
        const own: Vec2 = if (bounds[3] < 0.0) .{ from_origin[0], from_origin[1] * -bounds[3] } else .{ from_origin[0] * bounds[3], from_origin[1] };
        const turn = atan2(own[0], -own[1]) / 6.28318530717959;
        t = fmod(turn - inner[2], 1.0) / @max(bounds[2], 1e-6);
    }
    if (repeating) t -= @floor(t);
    const is_inside = (flags & 8 != 0 or t >= inner[0]) and (flags & 16 != 0 or t < inner[1]);
    const share = if (inner[1] > inner[0]) clamp((t - inner[0]) / (inner[1] - inner[0]), 0.0, 1.0) else (if (t >= inner[1]) @as(f32, 1.0) else 0.0);
    return if (is_inside) mix(in.fill.*, in.fill_end.*, share) * vec4(covered) else vec4(0);
}

/// The point of the plane under the center of the pixel, in its device
/// pixels at `scale`, by the inverse of its map, as `record.frag` has it.
fn pointInPlane(scale: f32) Vec2 {
    const first = in.cuts.*[0];
    const x = row(first - 3);
    const y = row(first - 2);
    const w = row(first - 1);
    const point = cross(y, w) * @as(Vec3, @splat(frag_coord.*[0])) + cross(w, x) * @as(Vec3, @splat(frag_coord.*[1])) + cross(x, y);
    return Vec2{ point[0], point[1] } / vec2(point[2]) * vec2(scale);
}

fn cross(a: Vec3, b: Vec3) Vec3 {
    return .{ a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0] };
}

/// The share of a pixel that a ramp cut by a corner of its box covers, as
/// `cutCoverage` in `record.frag` measures it.
fn cutCoverage(at: Vec2, from_outer: Vec2, is_projective: bool, dx: Vec2, dy: Vec2) f32 {
    const outer = in.outer.*;
    const radii = in.radii.*;
    const box = in.widths.*;
    const seams: u32 = @intFromFloat(in.band.*[0] + 0.5);
    const half_size: Vec2 = .{ outer[2], outer[3] };
    const place = in.band.*;
    const point = if (is_projective) pointInPlane(place[3]) else at;
    const is_after_x = point[0] >= place[1];
    const is_after_y = point[1] >= place[2];
    if ((seams & 1 != 0 and !is_after_x) or (seams & 4 != 0 and is_after_x)) return 0.0;
    if ((seams & 2 != 0 and !is_after_y) or (seams & 8 != 0 and is_after_y)) return 0.0;
    var covered: f32 = undefined;
    if (is_projective) {
        var low = Vec2{ outer[0], outer[1] } - half_size;
        var high = Vec2{ outer[0], outer[1] } + half_size;
        if (seams & 1 != 0) low[0] -= 4096.0;
        if (seams & 2 != 0) low[1] -= 4096.0;
        if (seams & 4 != 0) high[0] += 4096.0;
        if (seams & 8 != 0) high[1] += 4096.0;
        const grown_half = (high - low) * vec2(0.5);
        covered = coverageInPlane(at - (low + grown_half), grown_half, 0.0, dx, dy);
    } else {
        var along = @min(@max(vec2(0.5) - @abs(from_outer) + half_size, vec2(0.0)), @min(@max(half_size * vec2(2.0), vec2(0.0)), vec2(1.0)));
        if (if (from_outer[0] < 0.0) seams & 1 != 0 else seams & 4 != 0) along[0] = 1.0;
        if (if (from_outer[1] < 0.0) seams & 2 != 0 else seams & 8 != 0) along[1] = 1.0;
        covered = along[0] * along[1];
    }
    if (!(@max(@max(radii[0], radii[1]), @max(radii[2], radii[3])) > 0.0)) return covered;
    const from_cut = at - Vec2{ box[0], box[1] };
    const box_half: Vec2 = .{ box[2], box[3] };
    const cut = if (is_projective)
        coverageInPlane(from_cut, box_half, cornerRadius(from_cut, radii), dx, dy)
    else
        coverage(@abs(from_cut) - box_half, vec2(cornerRadius(from_cut, radii)), box_half, in.limits.*[1]);
    return @min(covered, cut);
}

/// What a styled border shows at `at`, over `background`: the side whose
/// edge is nearest as a share of its width, the left, then the top and the
/// bottom, on a tie, in its style, as `record.frag` draws it.
fn styledSide(at: Vec2, background: Vec4, from_outer: Vec2, from_inner: Vec2, width_at: Vec2) Vec4 {
    const outer = in.outer.*;
    const inner = in.inner.*;
    const widths = in.widths.*;
    const radii = in.radii.*;
    const box_min = Vec2{ outer[0], outer[1] } - Vec2{ outer[2], outer[3] };
    const box_max = Vec2{ outer[0], outer[1] } + Vec2{ outer[2], outer[3] };
    const distances: Vec4 = .{ at[1] - box_min[1], box_max[0] - at[0], box_max[1] - at[1], at[0] - box_min[0] };
    const into = -edgeDistance(@abs(from_outer) - Vec2{ outer[2], outer[3] }, vec2(cornerRadius(from_outer, radii)));
    const out_of = edgeDistance(@abs(from_inner) - Vec2{ inner[2], inner[3] }, @max(vec2(cornerRadius(from_inner, radii)) - width_at, vec2(0)));
    const corner: u32 = if (from_outer[0] < 0.0) (if (from_outer[1] < 0.0) 0 else 3) else (if (from_outer[1] < 0.0) 1 else 2);
    const corner_flags: u32 = @intFromFloat(in.texel_bounds.*[0] + 0.5);
    if ((corner_flags >> @intCast(corner)) & 1 != 0) {
        const h: u32 = if (corner < 2) 0 else 2;
        const v: u32 = if (corner == 0 or corner == 3) 3 else 1;
        const width_h = component(widths, h);
        const width_v = component(widths, v);
        const s = if (width_v <= 0.0)
            1.0
        else if (width_h <= 0.0)
            0.0
        else
            clamp(0.5 + (component(distances, v) / width_v - component(distances, h) / width_h) / @sqrt(1.0 / (width_h * width_h) + 1.0 / (width_v * width_v)), 0.0, 1.0);
        const look_h = sideLook(h, at, into, out_of);
        const look_v = sideLook(v, at, into, out_of);
        const has_h = sideStyle(h) >= 2;
        const has_v = sideStyle(v) >= 2;
        const is_after = (corner_flags >> @intCast(4 + corner)) & 1 != 0;
        if (has_h and has_v) return mix(mix(background, look_h.color, s * look_h.shown), look_v.color, (1.0 - s) * look_v.shown);
        if (has_h) return mix(background, look_h.color, (if (is_after) s * s else s) * look_h.shown);
        if (has_v) {
            const y = (1.0 - s) * look_v.shown;
            return mix(background, look_v.color, if (is_after) y else y / @max(1.0 - s * (1.0 - y), 1e-6));
        }
        return background;
    }
    var side: u32 = 0;
    var best: f32 = 1e30;
    inline for (.{ 3, 0, 2, 1 }) |candidate| {
        if (widths[candidate] > 0.0) {
            const share = distances[candidate] / widths[candidate];
            if (share < best) {
                best = share;
                side = candidate;
            }
        }
    }
    const look = sideLook(side, at, into, out_of);
    return mix(background, look.color, look.shown);
}

/// The style of side `side` of a styled quad, as `record.frag`'s
/// `sideStyle` numbers it.
fn sideStyle(side: u32) u32 {
    const code: u32 = @intFromFloat(in.layer.* + 0.5);
    return ((code >> @intCast(4 * side)) & 15) -% 1;
}

/// What a side shows, as `record.frag`'s `sideLook` works it out: its color
/// over the background, and how much of it covers the background.
const Look = struct { color: Vec4, shown: f32 };

fn sideLook(side: u32, at: Vec2, into: f32, out_of: f32) Look {
    const outer = in.outer.*;
    const box_min = Vec2{ outer[0], outer[1] } - Vec2{ outer[2], outer[3] };
    const box_max = Vec2{ outer[0], outer[1] } + Vec2{ outer[2], outer[3] };
    const width = component(in.widths.*, side);
    var across: f32 = 0.0;
    if (cornerRadius(at - Vec2{ outer[0], outer[1] }, in.radii.*) <= 0.0) {
        const distances: Vec4 = .{ at[1] - box_min[1], box_max[0] - at[0], box_max[1] - at[1], at[0] - box_min[0] };
        across = clamp(component(distances, side), 0.0, width);
    } else if (into + out_of > 0.0) {
        across = width * clamp(into / (into + out_of), 0.0, 1.0);
    }
    const is_across = side == 0 or side == 2;
    const along = if (is_across) at[0] - box_min[0] else at[1] - box_min[1];
    const side_length = if (is_across) box_max[0] - box_min[0] else box_max[1] - box_min[1];
    const style_index = sideStyle(side);
    const is_top_left = side == 0 or side == 3;
    var shown: f32 = 1.0;
    var color = in.band.*;
    if (style_index <= 1) {
        shown = 0.0;
    } else if (style_index == 3 or style_index == 4) {
        shown = dashCoverage(along, side_length, width, style_index == 4);
    } else if (style_index == 5 and width >= 3.0) {
        const outer_stripe = @floor(width / 3.0);
        const inner_start = @ceil(width * 2.0 / 3.0);
        shown = @max(clamp(outer_stripe - across + 0.5, 0.0, 1.0), clamp(across - inner_start + 0.5, 0.0, 1.0));
    } else if (style_index == 8 or style_index == 9) {
        color = if (is_top_left == (style_index == 8)) in.fill_end.* else in.band_end.*;
    } else if (style_index == 6 or style_index == 7) {
        const outer_darker = is_top_left == (style_index == 6);
        const outer_color = if (outer_darker) in.fill_end.* else in.band_end.*;
        const inner_color = if (outer_darker) in.band_end.* else in.fill_end.*;
        color = mix(inner_color, outer_color, clamp(width / 2.0 - across + 0.5, 0.0, 1.0));
    }
    return .{ .color = color, .shown = shown };
}

/// A pass of an effect group, as `record.frag` draws each: `record.vert`
/// gives it its source's rectangle in `texel_bounds`, where it draws in
/// `outer`, and its `b` in `widths`.
fn pass(kind: u32) Vec4 {
    const bounds = in.texel_bounds.*;
    const outer = in.outer.*;
    const widths = in.widths.*;
    const here: Vec2 = .{ frag_coord.*[0], frag_coord.*[1] };
    const at = Vec2{ bounds[0], bounds[1] } + (here - Vec2{ outer[0], outer[1] });
    if (kind == kind_blur_across or kind == kind_blur_down) {
        const deviation = widths[0] / 64.0;
        const radius: i32 = @intFromFloat(@ceil(3.0 * deviation));
        const step_by: Vec2 = if (kind == kind_blur_across) .{ 1.0, 0.0 } else .{ 0.0, 1.0 };
        const mirrors = @as(u32, @intFromFloat(in.inner.*[0] + 0.5)) & 1 != 0;
        var sum = vec4(0);
        var total: f32 = 0;
        var i: i32 = -radius;
        while (i <= radius) : (i += 1) {
            const x: f32 = @floatFromInt(i);
            const weight = @exp(-(x * x) / (2.0 * deviation * deviation));
            total += weight;
            const tap = at + step_by * vec2(x);
            sum += sourceAt(if (mirrors) mirrored(tap) else tap) * vec4(weight);
        }
        return sum / vec4(total);
    }
    if (kind == kind_color) {
        const low: u32 = @intFromFloat(widths[0] + 0.5);
        const high: u32 = @intFromFloat(widths[1] + 0.5);
        const amount: f32 = @bitCast(low | (high << 16));
        return colorFunction(@intFromFloat(widths[2] + 0.5), amount, @intFromFloat(widths[3] + 0.5), sourceAt(at));
    }
    if (kind == kind_bake) {
        var color = sourceAt(at);
        const flags: u32 = @intFromFloat(in.inner.*[0] + 0.5);
        if (flags & 1 != 0) {
            const mask_at = here + Vec2{ 0.0, widths[0] };
            color *= vec4(sample(layer_mask, mask_at, 0.0)[3]);
        }
        if (widths[1] < 65535.0) color *= vec4(shapeCoverage(@intFromFloat(widths[1] + 0.5), here));
        return color;
    }
    if (kind == kind_fold) {
        const flags: u32 = @intFromFloat(widths[2] + 0.5);
        const layer_at = Vec2{ widths[0], widths[1] } + (here - Vec2{ outer[0], outer[1] });
        const drawn = sample(layer_mask, layer_at, 0.0);
        const source = if (flags & 4 != 0) 0.2125 * drawn[0] + 0.7154 * drawn[1] + 0.0721 * drawn[2] else drawn[3];
        const destination = sourceAt(at)[3];
        const op = flags & 3;
        var value = source;
        if (flags & 8 == 0) {
            if (op == 0) {
                value = source + destination * (1.0 - source);
            } else if (op == 1) {
                value = source * (1.0 - destination);
            } else if (op == 2) {
                value = source * destination;
            } else {
                value = source * (1.0 - destination) + destination * (1.0 - source);
            }
        }
        return vec4(value);
    }
    if (kind == kind_drop and widths[3] >= 0.5) {
        const first_row: u32 = @intFromFloat(widths[2] + 0.5);
        const point: Vec3 = .{ here[0], here[1], 1.0 };
        const from: Vec3 = .{ std.spirv.dot(row(first_row), point), std.spirv.dot(row(first_row + 1), point), std.spirv.dot(row(first_row + 2), point) };
        if (from[2] <= 0.0) return vec4(0);
        const spot = Vec2{ from[0] / from[2], from[1] / from[2] } - vec2(0.5);
        const whole = @floor(spot);
        const first = whole + vec2(0.5);
        const part = spot - whole;
        const top = mix(vec4(sourceAt(first)[3]), vec4(sourceAt(first + Vec2{ 1.0, 0.0 })[3]), part[0]);
        const bottom = mix(vec4(sourceAt(first + Vec2{ 0.0, 1.0 })[3]), vec4(sourceAt(first + Vec2{ 1.0, 1.0 })[3]), part[0]);
        return in.fill.* * mix(top, bottom, part[1]);
    }
    if (kind == kind_drop) {
        const offset: Vec2 = .{ signed16(@intFromFloat(widths[0] + 0.5)), signed16(@intFromFloat(widths[1] + 0.5)) };
        return in.fill.* * vec4(sourceAt(at - offset)[3]);
    }
    if (kind == kind_picture) {
        // A picture of a view transition, as `record.frag` draws one.
        const origin: Vec2 = .{ bounds[0], bounds[1] };
        const extent: Vec2 = .{ bounds[2], bounds[3] };
        const spot = origin + (here - Vec2{ outer[0], outer[1] }) / Vec2{ outer[2], outer[3] } * extent - vec2(0.5);
        const low = origin + vec2(0.5);
        const high = origin + extent - vec2(0.5);
        const whole = @floor(spot);
        const part = spot - whole;
        const first = whole + vec2(0.5);
        const top = mix(sourceAt(clampPoint(first, low, high)), sourceAt(clampPoint(first + Vec2{ 1.0, 0.0 }, low, high)), part[0]);
        const bottom = mix(sourceAt(clampPoint(first + Vec2{ 0.0, 1.0 }, low, high)), sourceAt(clampPoint(first + Vec2{ 1.0, 1.0 }, low, high)), part[0]);
        const source = mix(top, bottom, part[1]) * vec4(widths[1] / 65535.0);
        if (widths[0] < 0.5) return source;
        const backdrop = sample(layer_backdrop, here, 0.0);
        return plusLighter(source, backdrop);
    }
    if (kind == kind_composite) {
        const source = sourceAt(at) * vec4(1.0 - widths[1] / 65535.0);
        const mode: u32 = @intFromFloat(widths[0] + 0.5);
        if (mode == 0 or source[3] <= 0.0) return source;
        const backdrop = sample(layer_backdrop, here, 0.0);
        if (mode == 16) return plusLighter(source, backdrop);
        const cs = Vec3{ source[0], source[1], source[2] } / @as(Vec3, @splat(source[3]));
        const cb: Vec3 = if (backdrop[3] > 0.0) Vec3{ backdrop[0], backdrop[1], backdrop[2] } / @as(Vec3, @splat(backdrop[3])) else @splat(0.0);
        const mixed = blend(mode, cb, cs);
        const result = @as(Vec3, @splat(source[3])) * (@as(Vec3, @splat(1.0 - backdrop[3])) * cs + @as(Vec3, @splat(backdrop[3])) * mixed);
        return .{ result[0], result[1], result[2], source[3] };
    }
    // A backdrop filter's picture inside the element's rounded border box
    // and its clip path, faded, as `record.frag` draws it.
    var covered = shapeCoverage(@intFromFloat(widths[1] + 0.5), here) * (1.0 - widths[2] / 65535.0);
    if (widths[0] > 0.5) covered *= shapeCoverage(@as(u32, @intFromFloat(widths[0] + 0.5)) - 1, here);
    return sourceAt(at) * vec4(covered);
}

/// What `record.vert`'s `blurredShape` works out for a blurred rounded
/// rectangle, and its standard deviation in device pixels.
const Blurred = struct { outer: Vec4, radii: Vec4, widths: Vec4, inner: Vec4, limits: Vec2, sigma: f32 };

/// Raph Levien's blurred rounded rectangle, as `record.vert`'s
/// `blurredShape` works it out.
fn blurredShape(origin: Vec2, size: Vec2, device_radii: Vec4, blur: f32) Blurred {
    const device_size = size * vec2(frame.scale);
    const center = (origin + size * vec2(0.5)) * vec2(frame.scale);
    const sigma = blur * frame.scale * 0.5;
    const s = @max(sigma * @sqrt(2.0), 1e-6);
    const s_inv = 1.0 / s;
    const min_edge = @min(device_size[0], device_size[1]);
    const largest = 0.5 * min_edge;
    const corners = @min(fitRadii(device_radii, device_size), vec4(largest));
    const r0 = @min(@sqrt(corners * corners + vec4(1.15 * 1.15 * s * s)), vec4(largest));
    const r1 = @min(@sqrt(corners * corners + vec4(4.0 * s * s)), vec4(largest));
    const half_extent = device_size * vec2(0.5 * s_inv);
    const delta = 1.25 * s * (@exp(-half_extent[0] * half_extent[0]) - @exp(-half_extent[1] * half_extent[1]));
    const adjusted: Vec2 = .{ device_size[0] + @min(delta, 0.0), device_size[1] - @max(delta, 0.0) };
    const longer = @max(adjusted[0], adjusted[1]);
    return .{
        .outer = .{ center[0], center[1], adjusted[0] * 0.5, adjusted[1] * 0.5 },
        .radii = r1,
        .widths = vec4(2.0) * r1 / r0,
        .inner = .{
            0.5 * erf7(s_inv * 0.5 * (longer - 0.5 * corners[0])),
            0.5 * erf7(s_inv * 0.5 * (longer - 0.5 * corners[1])),
            0.5 * erf7(s_inv * 0.5 * (longer - 0.5 * corners[2])),
            0.5 * erf7(s_inv * 0.5 * (longer - 0.5 * corners[3])),
        },
        .limits = .{ s_inv, min_edge },
        .sigma = sigma,
    };
}

/// The radii `r` of a box of `size`, as `record.vert`'s `fitRadii` scales
/// them where two along a side overlap.
fn fitRadii(r: Vec4, size: Vec2) Vec4 {
    const factor = @min(
        @min(sideFactor(size[0], r[0] + r[1]), sideFactor(size[1], r[1] + r[2])),
        @min(sideFactor(size[0], r[2] + r[3]), sideFactor(size[1], r[3] + r[0])),
    );
    return if (factor >= 1.0) r else r * vec4(factor);
}

fn sideFactor(side: f32, sum: f32) f32 {
    return if (sum > side) @max(side, 0.0) / sum else 1.0;
}

/// A hole's corner, as `record.vert`'s `holeRadius` takes it.
fn holeRadius(radius: f32, across: f32, down: f32, edge: f32, spread: f32) f32 {
    if (!(radius > 0.0)) return 0.0;
    const inside = @max(radius - (across + down) * 0.5, 0.0);
    if (!(inside > 0.0)) return 0.0;
    if (spread >= 0.0 or inside > -spread) return @max(inside - spread, 0.0);
    const share = 2.0 * inside / edge;
    if (share > 1.0) return inside - spread;
    const rest = 1.0 + inside / spread;
    return inside - spread * (1.0 - rest * rest * rest * (1.0 - share * share * share));
}

/// The alpha of a blurred rounded rectangle at `at`, as `record.frag`'s
/// `blurredAlpha` takes it from what the vertex stage worked out.
fn blurredAlpha(at: Vec2) f32 {
    const outer = in.outer.*;
    const limits = in.limits.*;
    const from_center = at - Vec2{ outer[0], outer[1] };
    // The values of each corner come in the order of its radii.
    const radius = cornerRadius(from_center, in.radii.*);
    const exponent = cornerRadius(from_center, in.widths.*);
    const p0 = @abs(from_center) - (Vec2{ outer[2], outer[3] } - vec2(radius));
    const p1 = @max(p0, vec2(0.0));
    const outside = if (p1[0] > 0.0 and p1[1] > 0.0)
        pow(pow(p1[0], exponent) + pow(p1[1], exponent), 1.0 / exponent)
    else
        p1[0] + p1[1];
    const distance = outside + @min(@max(p0[0], p0[1]), 0.0) - radius;
    return cornerRadius(from_center, in.inner.*) * (erf7(limits[0] * (limits[1] + distance)) - erf7(limits[0] * distance));
}

fn vec2(value: f32) Vec2 {
    return @splat(value);
}

fn vec4(value: f32) Vec4 {
    return @splat(value);
}

/// `point` held inside the rectangle from `low` to `high`.
fn clampPoint(point: Vec2, low: Vec2, high: Vec2) Vec2 {
    return .{ clamp(point[0], low[0], high[0]), clamp(point[1], low[1], high[1]) };
}

fn clamp(value: f32, low: f32, high: f32) f32 {
    return @min(@max(value, low), high);
}

fn length(vector: Vec2) f32 {
    return @sqrt(vector[0] * vector[0] + vector[1] * vector[1]);
}

/// `base` to the power `exponent`, for a positive `base`, as GLSL's `pow`
/// computes it.
fn pow(base: f32, exponent: f32) f32 {
    return @exp2(exponent * @log2(base));
}

/// gpui's approximation of the error function, as `record.frag` has it.
fn erf7(value: f32) f32 {
    const x = clamp(value, -10.0, 10.0) * (2.0 / @sqrt(3.14159265358979));
    const xx = x * x;
    const y = x + (0.24295 + (0.03395 + 0.0104 * xx) * xx) * (x * xx);
    return y / @sqrt(1.0 + y * y);
}

/// A color with straight alpha, with its alpha multiplied in.
fn premultiplied(color: Vec4) Vec4 {
    return .{ color[0] * color[3], color[1] * color[3], color[2] * color[3], color[3] };
}

/// The largest share of a pixel that a rectangle of this half size can cover.
fn coverageLimit(half_size: Vec2) f32 {
    const size = @min(@max(half_size * vec2(2.0), vec2(0.0)), vec2(1.0));
    return size[0] * size[1];
}

/// The radius of the corner in the quadrant that `point` is in, where
/// `point` is measured from the center of the rectangle.
fn cornerRadius(point: Vec2, radii: Vec4) f32 {
    if (point[0] < 0.0) return if (point[1] < 0.0) radii[0] else radii[3];
    return if (point[1] < 0.0) radii[1] else radii[2];
}

/// The share of a pixel that a rectangle with rounded corners covers, near
/// one of its corners. `from_corner` is the vector from that corner to the
/// pixel's center, positive on each axis where the center is past the edge,
/// `corner_radii` are the two radii of the ellipse that rounds the corner,
/// `half_size` is half the rectangle's size, and `limit` is the most of a
/// pixel the rectangle can cover.
fn coverage(from_corner: Vec2, corner_radii: Vec2, half_size: Vec2, limit: f32) f32 {
    const span = @min(@max(half_size * vec2(2.0), vec2(0.0)), vec2(1.0));
    const from_center = from_corner + corner_radii;
    if (@min(corner_radii[0], corner_radii[1]) > 0.0 and @min(from_center[0], from_center[1]) > 0.0) {
        const k0 = length(from_center / corner_radii);
        const k1 = length(from_center / (corner_radii * corner_radii));
        const distance = @max(k0 * (k0 - 1.0) / k1, @max(from_corner[0], from_corner[1]));
        return clamp(0.5 - distance, 0.0, limit);
    }
    const along = @min(@max(vec2(0.5) - from_corner, vec2(0.0)), span);
    return along[0] * along[1];
}

/// The direction of corner `corner` from a rectangle's center, as
/// `record.frag`'s `cornerSign` gives it.
fn cornerSign(corner: u32) Vec2 {
    return .{ if (corner == 1 or corner == 2) 1.0 else -1.0, if (corner >= 2) 1.0 else -1.0 };
}

/// The share of a pixel that a rectangle covers at `point` from its center,
/// cut by the curve of each corner near it whose box holds it, the deepest
/// cut counting, as `record.frag`'s `coverageNear` measures it.
fn coverageNear(point: Vec2, half_size: Vec2, rx: Vec4, ry: Vec4, limit: f32) f32 {
    const edges = @abs(point) - half_size;
    var distance = @max(edges[0], edges[1]);
    var is_curved = false;
    const is_left = point[0] < 0.0;
    const is_top = point[1] < 0.0;
    const near = [3]u32{
        if (is_top) (if (is_left) 0 else 1) else (if (is_left) 3 else 2),
        if (!is_top) (if (is_left) 0 else 1) else (if (is_left) 3 else 2),
        if (is_top) (if (!is_left) 0 else 1) else (if (!is_left) 3 else 2),
    };
    inline for (near) |corner| {
        const r: Vec2 = .{ component(rx, corner), component(ry, corner) };
        const from_arc_center = cornerSign(corner) * point - half_size + r;
        if (@min(r[0], r[1]) > 0.0 and @min(from_arc_center[0], from_arc_center[1]) > 0.0) {
            const k0 = length(from_arc_center / r);
            const k1 = length(from_arc_center / (r * r));
            distance = @max(distance, k0 * (k0 - 1.0) / k1);
            is_curved = true;
        }
    }
    if (is_curved) return clamp(0.5 - distance, 0.0, limit);
    const along = @min(@max(vec2(0.5) - edges, vec2(0.0)), @min(@max(half_size * vec2(2.0), vec2(0.0)), vec2(1.0)));
    return along[0] * along[1];
}

/// `coverageNear` of what a border of `widths` surrounds, with its corners
/// fitted as `record.frag`'s `fitInner` takes them from the outer `radii`.
fn innerCoverage(point: Vec2, half_size: Vec2, radii: Vec4, widths: Vec4, limit: f32) f32 {
    var rx = @max(radii - Vec4{ widths[3], widths[1], widths[1], widths[3] }, vec4(0));
    var ry = @max(radii - Vec4{ widths[0], widths[0], widths[2], widths[2] }, vec4(0));
    const size = half_size * vec2(2.0);
    const factor = @min(
        @min(sideFactor(size[0], rx[0] + rx[1]), sideFactor(size[1], ry[1] + ry[2])),
        @min(sideFactor(size[0], rx[2] + rx[3]), sideFactor(size[1], ry[3] + ry[0])),
    );
    if (factor < 1.0) {
        rx *= vec4(factor);
        ry *= vec4(factor);
    }
    return coverageNear(point, half_size, rx, ry, limit);
}

/// The share of a pixel that a rectangle with rounded corners covers in a
/// plane, as `coverageInPlane` in `record.frag` measures it: `point` from
/// the rectangle's center in the plane's device pixels, and `dx` and `dy`
/// how far it moves for a step of one device pixel across and down, the
/// Jacobian of the inverse map as the screen derivatives measure it.
fn coverageInPlane(point: Vec2, half_size: Vec2, radius: f32, dx: Vec2, dy: Vec2) f32 {
    if (@min(half_size[0], half_size[1]) <= 0.0) return 0.0;
    const sign: Vec2 = .{ if (point[0] < 0.0) -1.0 else 1.0, if (point[1] < 0.0) -1.0 else 1.0 };
    const q = @abs(point) - half_size + vec2(radius);
    var distance: f32 = undefined;
    var direction: Vec2 = undefined;
    if (q[0] > 0.0 and q[1] > 0.0) {
        const len = length(q);
        distance = len - radius;
        direction = sign * q / vec2(len);
    } else if (q[0] > q[1]) {
        distance = q[0] - radius;
        direction = .{ sign[0], 0.0 };
    } else {
        distance = q[1] - radius;
        direction = .{ 0.0, sign[1] };
    }
    const per_pixel = @max(length(.{ dot(direction, dx), dot(direction, dy) }), 1e-6);
    const limit_x = clamp(2.0 * half_size[0] / @max(length(.{ dx[0], dy[0] }), 1e-6), 0.0, 1.0);
    const limit_y = clamp(2.0 * half_size[1] / @max(length(.{ dx[1], dy[1] }), 1e-6), 0.0, 1.0);
    return @min(clamp(0.5 - distance / per_pixel, 0.0, 1.0), limit_x * limit_y);
}

fn dot(a: Vec2, b: Vec2) f32 {
    return a[0] * b[0] + a[1] * b[1];
}

fn dot4(a: Vec4, b: Vec4) f32 {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2] + a[3] * b[3];
}

/// Vector `index` of `planes`, as the three numbers of a row of a map or
/// of a half-plane.
fn row(index: u32) Vec3 {
    const value = planes.data[index];
    return .{ value[0], value[1], value[2] };
}

/// Where the point `p` lands through the map of rows `x`, `y` and `w`,
/// before x and y are divided by w.
fn mapPoint(x: Vec3, y: Vec3, w: Vec3, p: Vec2) Vec3 {
    return .{
        x[0] * p[0] + x[1] * p[1] + x[2],
        y[0] * p[0] + y[1] * p[1] + y[2],
        w[0] * p[0] + w[1] * p[1] + w[2],
    };
}

/// The texel of `atlas` at `at`, which is in texels, on the page `layer`.
fn sample(atlas: *addrspace(.constant) const SampledAtlas, at: Vec2, layer: f32) Vec4 {
    const size: @Vector(3, i32) = asm volatile (
        \\%sampled = OpLoad %SampledAtlas %atlas
        \\%image   = OpImage %Atlas %sampled
        \\%size    = OpImageQuerySizeLod %Size %image %level
        : [size] "" (-> @Vector(3, i32)),
        : [SampledAtlas] "t" (SampledAtlas),
          [Atlas] "t" (Atlas),
          [Size] "t" (@Vector(3, i32)),
          [atlas] "" (atlas),
          [level] "" (@as(i32, 0)),
    );
    const uv: Vec3 = .{
        at[0] / @as(f32, @floatFromInt(size[0])),
        at[1] / @as(f32, @floatFromInt(size[1])),
        layer,
    };
    return asm volatile (
        \\%sampled = OpLoad %SampledAtlas %atlas
        \\%texel   = OpImageSampleExplicitLod %Texel %sampled %uv Lod %level
        : [texel] "" (-> Vec4),
        : [SampledAtlas] "t" (SampledAtlas),
          [Texel] "t" (Vec4),
          [atlas] "" (atlas),
          [uv] "" (uv),
          [level] "" (@as(f32, 0.0)),
    );
}

/// Component `index` of `vector`, for an index known only at run time.
fn component(vector: Vec4, index: u32) f32 {
    return switch (index) {
        0 => vector[0],
        1 => vector[1],
        2 => vector[2],
        else => vector[3],
    };
}

/// GLSL's `mix` of two colors by one share, the `FMix` of GLSL.std.450
/// that `record.frag` compiles to, so that the two round alike.
fn mix(from: Vec4, to: Vec4, share: f32) Vec4 {
    return asm (
        \\%glsl = OpExtInstImport "GLSL.std.450"
        \\%ret  = OpExtInst %Vec4 %glsl 46 %from %to %share
        : [ret] "" (-> Vec4),
        : [Vec4] "t" (Vec4),
          [from] "" (from),
          [to] "" (to),
          [share] "" (vec4(share)),
    );
}

/// GLSL's `length`, the `Length` of GLSL.std.450.
fn glslLength(vector: Vec2) f32 {
    return asm (
        \\%glsl = OpExtInstImport "GLSL.std.450"
        \\%ret  = OpExtInst %f32 %glsl 66 %vector
        : [ret] "" (-> f32),
        : [f32] "t" (f32),
          [vector] "" (vector),
    );
}

/// GLSL's `atan(y, x)`, the `Atan2` of GLSL.std.450, which std has no
/// builtin for.
fn atan2(y: f32, x: f32) f32 {
    return asm (
        \\%glsl = OpExtInstImport "GLSL.std.450"
        \\%ret  = OpExtInst %f32 %glsl 25 %y %x
        : [ret] "" (-> f32),
        : [f32] "t" (f32),
          [y] "" (y),
          [x] "" (x),
    );
}

/// GLSL's `mod` of floats, `OpFMod`, which `@mod` spells out in other
/// steps.
fn fmod(x: f32, y: f32) f32 {
    return asm (
        \\%ret = OpFMod %f32 %x %y
        : [ret] "" (-> f32),
        : [f32] "t" (f32),
          [x] "" (x),
          [y] "" (y),
    );
}

/// A signed number of steps from 16 bits as the record holds them.
fn signed16(bits: u32) f32 {
    const value: i32 = @bitCast(bits);
    return @floatFromInt(value - (if (bits >= 32768) @as(i32, 65536) else 0));
}

/// The relative luminance of WCAG 2, of a color with straight alpha.
fn luminance(color: Vec3) f32 {
    var linear: Vec3 = undefined;
    inline for (0..3) |i| {
        const c = color[i];
        const low = c / 12.92;
        const high = pow((c + 0.055) / 1.055, 2.4);
        linear[i] = low + (high - low) * (if (c < 0.04045) @as(f32, 0.0) else 1.0);
    }
    return std.spirv.dot(linear, Vec3{ 0.2126, 0.7152, 0.0722 });
}

/// The sRGB transfer function, from an encoded channel to linear light, and
/// back, as `record.frag` has them.
fn decodeSrgb(encoded: f32) f32 {
    return if (encoded <= 0.04045) encoded / 12.92 else pow((encoded + 0.055) / 1.055, 2.4);
}

fn encodeSrgb(linear: f32) f32 {
    return if (linear <= 0.0031308) linear * 12.92 else 1.055 * pow(linear, 1.0 / 2.4) - 0.055;
}

/// The coverage of a glyph of text in `color`, premultiplied, corrected by
/// the luminance of the color, as `record.frag` has it.
fn correctedCoverage(covered: f32, color: Vec4) f32 {
    const by: f32 = if (color[3] > 0.0) 1.0 / color[3] else 0.0;
    const linear_text = 0.2126 * decodeSrgb(color[0] * by) + 0.7152 * decodeSrgb(color[1] * by) + 0.0722 * decodeSrgb(color[2] * by);
    const text = encodeSrgb(linear_text);
    const ground = 1.0 - text;
    const linear_ground = decodeSrgb(ground);
    const boosted = covered + (1.0 - covered) * 0.5 * linear_ground * covered;
    if (@abs(text - ground) < 1.0 / 256.0) return boosted;
    const linear = linear_text * boosted + linear_ground * (1.0 - boosted);
    return (encodeSrgb(linear) - ground) / (text - ground);
}

/// WebKit's `Color::lightened` and `Color::darkened`, as `record.vert` has
/// them.
fn lightened(c: Vec4) Vec4 {
    if (c[0] == 0.0 and c[1] == 0.0 and c[2] == 0.0) return .{ 84.0 / 255.0, 84.0 / 255.0, 84.0 / 255.0, c[3] };
    const v = @max(c[0], @max(c[1], c[2]));
    const by = @min(1.0, v + 0.33) / v;
    return .{ c[0] * by, c[1] * by, c[2] * by, c[3] };
}

fn darkened(c: Vec4) Vec4 {
    if (c[0] == 1.0 and c[1] == 1.0 and c[2] == 1.0 and c[3] == 1.0) return .{ 171.0 / 255.0, 171.0 / 255.0, 171.0 / 255.0, 1.0 };
    const v = @max(c[0], @max(c[1], c[2]));
    const by = @max(0.0, (v - 0.33) / v);
    return .{ c[0] * by, c[1] * by, c[2] * by, c[3] };
}

/// The color an inset, outset, groove or ridge border shows on a side that
/// sinks, or rises when `darker` is false, as `record.vert` shades it.
fn shade(c: Vec4, darker: bool) Vec4 {
    const l = luminance(.{ c[0], c[1], c[2] });
    if (l <= 0.014443844) return if (darker) lightened(c) else lightened(lightened(c));
    if (darker) return darkened(c);
    return if (l > 0.83077) c else lightened(c);
}

/// The signed distance from a pixel's center to the edge of a rectangle
/// with rounded corners, negative inside, as `record.frag` measures it.
fn edgeDistance(from_corner: Vec2, corner_radii: Vec2) f32 {
    const from_center = from_corner + corner_radii;
    if (@min(corner_radii[0], corner_radii[1]) > 0.0 and @min(from_center[0], from_center[1]) > 0.0) {
        const k0 = length(from_center / corner_radii);
        const k1 = length(from_center / (corner_radii * corner_radii));
        return @max(k0 * (k0 - 1.0) / k1, @max(from_corner[0], from_corner[1]));
    }
    return @max(from_corner[0], from_corner[1]);
}

/// Where the dashes of a line start within their pattern, as `record.frag`
/// says.
fn patternOffset(pattern_length: f32, line: f32) f32 {
    var offset = pattern_length;
    const segments = @floor(line / pattern_length);
    const remainder = line - segments * pattern_length;
    const is_odd = fmod(segments, 2.0) == 1.0;
    if (is_odd and remainder != 0.0) {
        offset -= remainder / 2.0;
    } else if (!is_odd) {
        offset += if (remainder != 0.0) offset - (pattern_length + remainder) / 2.0 else pattern_length / 2.0;
    }
    return offset;
}

/// How much of a pixel `along` a dashed or dotted side covers, as
/// `record.frag` lays the dashes out.
fn dashCoverage(along: f32, side_length: f32, width: f32, dotted: bool) f32 {
    const corner = if (dotted) width else @min(2.0 * width, @max(width, side_length / 3.0));
    const ends = @max(clamp(corner - along + 0.5, 0.0, 1.0), clamp(along - (side_length - corner) + 0.5, 0.0, 1.0));
    const between = side_length - 2.0 * corner;
    const pattern_length = if (dotted) width else @min(3.0 * width, @max(width, between / 3.0));
    if (between <= pattern_length + 1.0) return ends;
    if (along < corner or along > side_length - corner) return ends;
    const phase = fmod(along - corner + patternOffset(pattern_length, between), 2.0 * pattern_length);
    const inside = if (phase < pattern_length) @min(phase, pattern_length - phase) else -@min(phase - pattern_length, 2.0 * pattern_length - phase);
    return @max(ends, clamp(inside + 0.5, 0.0, 1.0));
}

/// A texel of a pass's source at the center `at`, in texels, or nothing
/// outside the source's rectangle.
fn sourceAt(at: Vec2) Vec4 {
    const bounds = in.texel_bounds.*;
    if (at[0] < bounds[0] or at[1] < bounds[1] or at[0] >= bounds[0] + bounds[2] or at[1] >= bounds[1] + bounds[3]) return vec4(0);
    return sample(a8, at, 0.0);
}

/// Where a pass's source, mirrored at each of its edges, takes the texel
/// for `at`.
fn mirrored(at: Vec2) Vec2 {
    const bounds = in.texel_bounds.*;
    var result: Vec2 = undefined;
    inline for (0..2) |axis| {
        const from = fmod(at[axis] - bounds[axis], 2.0 * bounds[axis + 2]);
        result[axis] = bounds[axis] + @min(from, 2.0 * bounds[axis + 2] - from);
    }
    return result;
}

/// An estimate of the signed distance from a point to an ellipse.
fn ellipseDistance(from_center: Vec2, radii: Vec2) f32 {
    const k0 = glslLength(from_center / radii);
    const k1 = glslLength(from_center / (radii * radii));
    if (k1 == 0.0) return -@min(radii[0], radii[1]);
    return k0 * (k0 - 1.0) / k1;
}

/// Whether `p` is inside the outline of the `n` lines at `first` in
/// `planes`, by the even-odd rule or the nonzero one.
fn isInsideLines(first: u32, n: u32, is_even_odd: bool, p: Vec2) bool {
    var winding: i32 = 0;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        const line = planes.data[first + i];
        if ((line[1] <= p[1]) == (line[3] <= p[1])) continue;
        const side = (line[2] - line[0]) * (p[1] - line[1]) - (line[3] - line[1]) * (p[0] - line[0]);
        if (line[1] <= p[1]) {
            if (side > 0.0) winding += 1;
        } else if (side < 0.0) {
            winding -= 1;
        }
    }
    return if (is_even_odd) (winding & 1) != 0 else winding != 0;
}

/// How much of the pixel centered on `p` the outline of the `n` lines at
/// `first` in `planes` covers, as `record.frag` measures it.
fn linesCoverage(first: u32, n: u32, is_even_odd: bool, p: Vec2) f32 {
    var nearest: f32 = 1e30;
    var on_line = p;
    var way: Vec2 = .{ 1.0, 0.0 };
    var passing: u32 = 0;
    var last: Vec4 = @splat(0);
    var is_joined = true;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        const line = planes.data[first + i];
        const from: Vec2 = .{ line[0], line[1] };
        const edge = Vec2{ line[2], line[3] } - from;
        const t = clamp(std.spirv.dot(p - from, edge) / @max(std.spirv.dot(edge, edge), 1e-12), 0.0, 1.0);
        const to = from + edge * vec2(t) - p;
        const d = glslLength(to);
        if (d < nearest) {
            nearest = d;
            on_line = p + to;
            way = if (d > 1e-3) to / vec2(d) else Vec2{ -edge[1], edge[0] } / vec2(@max(glslLength(edge), 1e-6));
        }
        if (d >= 0.75) continue;
        passing += 1;
        const follows = line[0] == last[2] and line[1] == last[3];
        const leads = line[2] == last[0] and line[3] == last[1];
        if (passing > 1 and !follows and !leads) is_joined = false;
        last = line;
    }
    if (passing == 0) return if (isInsideLines(first, n, is_even_odd, p)) 1.0 else 0.0;
    if (passing <= 2 and is_joined) {
        const is_inside = isInsideLines(first, n, is_even_odd, on_line - way * vec2(0.01));
        if (passing == 1 and is_inside == isInsideLines(first, n, is_even_odd, on_line + way * vec2(0.01))) return if (is_inside) 1.0 else 0.0;
        return clamp(0.5 + (if (is_inside) nearest else -nearest), 0.0, 1.0);
    }
    var inside: f32 = 0.0;
    i = 0;
    while (i < 16) : (i += 1) {
        const at = p + Vec2{ @as(f32, @floatFromInt(i & 3)) - 1.5, @as(f32, @floatFromInt(i >> 2)) - 1.5 } * vec2(0.25);
        if (isInsideLines(first, n, is_even_odd, at)) inside += 1.0 / 16.0;
    }
    return inside;
}

/// How much of the pixel centered on `p` the shape at `index` in `planes`
/// covers, as `record.frag` measures a clip path's shapes.
fn shapeCoverage(index: u32, p: Vec2) f32 {
    const head = planes.data[index];
    const shape: u32 = @intFromFloat(head[0] + 0.5);
    if (shape == 1 or shape == 5) {
        const r = planes.data[index + 1];
        const corners = planes.data[index + 2];
        const half_size = Vec2{ r[2], r[3] } * vec2(0.5);
        if (@min(half_size[0], half_size[1]) <= 0.0) return 0.0;
        const from_center = p - (Vec2{ r[0], r[1] } + half_size);
        const radius = @min(cornerRadius(from_center, corners), @min(half_size[0], half_size[1]));
        if (shape == 5) return coverage(@abs(from_center) - half_size, vec2(radius), half_size, 1.0);
        const q = @abs(from_center) - half_size + vec2(radius);
        const d = glslLength(@max(q, vec2(0.0))) + @min(@max(q[0], q[1]), 0.0) - radius;
        return clamp(0.5 - d, 0.0, 1.0);
    }
    if (shape == 2) {
        const e = planes.data[index + 1];
        if (!(e[2] > 0.0 and e[3] > 0.0)) return 0.0;
        return clamp(0.5 - ellipseDistance(p - Vec2{ e[0], e[1] }, .{ e[2], e[3] }), 0.0, 1.0);
    }
    if (shape == 4) {
        const c = planes.data[index + 1];
        return clamp(c[2] - glslLength(p - Vec2{ c[0], c[1] }) + 0.5, 0.0, 1.0);
    }
    if (shape == 3) {
        return linesCoverage(index + 1, @intFromFloat(head[1] + 0.5), head[2] > 0.5, p);
    }
    return 1.0;
}

/// A color function of filter-effects-1 on a premultiplied color, as
/// `record.frag` applies it: 1 brightness, 2 contrast, 3 grayscale, 4
/// hue-rotate, 5 invert, 6 opacity, 7 saturate, 8 sepia, and 9 the matrix
/// of `feColorMatrix`, whose four rows and then its constants start at
/// vector `matrix` of `planes`. A matrix is three rows, and multiplies a
/// color column by column, as GLSL's does.
fn colorFunction(function: u32, amount: f32, matrix: u32, color: Vec4) Vec4 {
    if (color[3] <= 0.0) return vec4(0);
    const c = Vec3{ color[0], color[1], color[2] } / @as(Vec3, @splat(color[3]));
    var alpha = color[3];
    var m: [3]Vec3 = .{ .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 } };
    var add: Vec3 = @splat(0.0);
    if (function == 1) {
        m = diagonal(@max(amount, 0.0));
    } else if (function == 2) {
        const a = @max(amount, 0.0);
        m = diagonal(a);
        add = @splat(0.5 - 0.5 * a);
    } else if (function == 3) {
        const g = 1.0 - clamp(amount, 0.0, 1.0);
        m = .{
            .{ 0.2126 + 0.7874 * g, 0.7152 - 0.7152 * g, 0.0722 - 0.0722 * g },
            .{ 0.2126 - 0.2126 * g, 0.7152 + 0.2848 * g, 0.0722 - 0.0722 * g },
            .{ 0.2126 - 0.2126 * g, 0.7152 - 0.7152 * g, 0.0722 + 0.9278 * g },
        };
    } else if (function == 4) {
        const r = amount * (6.28318530717959 / 360.0);
        const co = @cos(r);
        const si = @sin(r);
        m = .{
            .{ 0.213 + co * 0.787 - si * 0.213, 0.715 - co * 0.715 - si * 0.715, 0.072 - co * 0.072 + si * 0.928 },
            .{ 0.213 - co * 0.213 + si * 0.143, 0.715 + co * 0.285 + si * 0.140, 0.072 - co * 0.072 - si * 0.283 },
            .{ 0.213 - co * 0.213 - si * 0.787, 0.715 - co * 0.715 + si * 0.715, 0.072 + co * 0.928 + si * 0.072 },
        };
    } else if (function == 5) {
        const a = clamp(amount, 0.0, 1.0);
        m = diagonal(1.0 - 2.0 * a);
        add = @splat(a);
    } else if (function == 6) {
        alpha *= clamp(amount, 0.0, 1.0);
    } else if (function == 7) {
        const a = @max(amount, 0.0);
        m = .{
            .{ 0.213 + 0.787 * a, 0.715 - 0.715 * a, 0.072 - 0.072 * a },
            .{ 0.213 - 0.213 * a, 0.715 + 0.285 * a, 0.072 - 0.072 * a },
            .{ 0.213 - 0.213 * a, 0.715 - 0.715 * a, 0.072 + 0.928 * a },
        };
    } else if (function == 9) {
        const straight = Vec4{ c[0], c[1], c[2], alpha };
        const constants = planes.data[matrix + 4];
        var result: Vec4 = undefined;
        inline for (0..4) |i| result[i] = clamp(dot4(planes.data[matrix + i], straight) + constants[i], 0.0, 1.0);
        return .{ result[0] * result[3], result[1] * result[3], result[2] * result[3], result[3] };
    } else if (function == 8) {
        const a = 1.0 - clamp(amount, 0.0, 1.0);
        m = .{
            .{ 0.393 + 0.607 * a, 0.769 - 0.769 * a, 0.189 - 0.189 * a },
            .{ 0.349 - 0.349 * a, 0.686 + 0.314 * a, 0.168 - 0.168 * a },
            .{ 0.272 - 0.272 * a, 0.534 - 0.534 * a, 0.131 + 0.869 * a },
        };
    }
    const columns: [3]Vec3 = .{ .{ m[0][0], m[1][0], m[2][0] }, .{ m[0][1], m[1][1], m[2][1] }, .{ m[0][2], m[1][2], m[2][2] } };
    const product = columns[0] * @as(Vec3, @splat(c[0])) + columns[1] * @as(Vec3, @splat(c[1])) + columns[2] * @as(Vec3, @splat(c[2]));
    const result = @min(@max(product + add, @as(Vec3, @splat(0.0))), @as(Vec3, @splat(1.0)));
    alpha = clamp(alpha, 0.0, 1.0);
    return .{ result[0] * alpha, result[1] * alpha, result[2] * alpha, alpha };
}

/// The rows of a matrix with `value` on its diagonal, as GLSL's `mat3` of
/// one number.
fn diagonal(value: f32) [3]Vec3 {
    return .{ .{ value, 0, 0 }, .{ 0, value, 0 }, .{ 0, 0, value } };
}

/// `source` added to `backdrop`, as `record.frag`'s `plusLighter` has it.
fn plusLighter(source: Vec4, backdrop: Vec4) Vec4 {
    const sum = @min(source + backdrop, vec4(1.0));
    const alpha: f32 = if (backdrop[3] < 1.0) (sum[3] - backdrop[3]) / (1.0 - backdrop[3]) else 1.0;
    const under = backdrop * vec4(1.0 - alpha);
    return .{ sum[0] - under[0], sum[1] - under[1], sum[2] - under[2], alpha };
}

/// The blend function B(cb, cs) of compositing-1.
fn blend(mode: u32, cb: Vec3, cs: Vec3) Vec3 {
    return switch (mode) {
        12 => withLuminosity(withSaturation(cs, saturationOf(cb)), luminosityOf(cb)),
        13 => withLuminosity(withSaturation(cb, saturationOf(cs)), luminosityOf(cb)),
        14 => withLuminosity(cs, luminosityOf(cb)),
        15 => withLuminosity(cb, luminosityOf(cs)),
        else => .{ blendChannel(mode, cb[0], cs[0]), blendChannel(mode, cb[1], cs[1]), blendChannel(mode, cb[2], cs[2]) },
    };
}

fn luminosityOf(c: Vec3) f32 {
    return c[0] * 0.3 + c[1] * 0.59 + c[2] * 0.11;
}

fn saturationOf(c: Vec3) f32 {
    return @max(c[0], @max(c[1], c[2])) - @min(c[0], @min(c[1], c[2]));
}

fn withLuminosity(c: Vec3, l: f32) Vec3 {
    const gray: Vec3 = @splat(l);
    var moved = c + @as(Vec3, @splat(l - luminosityOf(c)));
    const low = @min(moved[0], @min(moved[1], moved[2]));
    const high = @max(moved[0], @max(moved[1], moved[2]));
    if (low < 0.0) moved = gray + (moved - gray) * @as(Vec3, @splat(l / (l - low)));
    if (high > 1.0) moved = gray + (moved - gray) * @as(Vec3, @splat((1.0 - l) / (high - l)));
    return moved;
}

fn withSaturation(c: Vec3, s: f32) Vec3 {
    const range = saturationOf(c);
    if (range <= 0.0) return @splat(0.0);
    return (c - @as(Vec3, @splat(@min(c[0], @min(c[1], c[2]))))) * @as(Vec3, @splat(s / range));
}

/// The separable blend function B(cb, cs) of compositing-1, for one
/// channel.
fn blendChannel(mode: u32, cb: f32, cs: f32) f32 {
    return switch (mode) {
        1 => cb * cs,
        2 => cb + cs - cb * cs,
        3 => if (cb <= 0.5) cs * 2.0 * cb else cs + (2.0 * cb - 1.0) - cs * (2.0 * cb - 1.0),
        4 => @min(cb, cs),
        5 => @max(cb, cs),
        6 => if (cb == 0.0) 0.0 else (if (cs >= 1.0) 1.0 else @min(1.0, cb / (1.0 - cs))),
        7 => if (cb >= 1.0) 1.0 else (if (cs <= 0.0) 0.0 else 1.0 - @min(1.0, (1.0 - cb) / cs)),
        8 => if (cs <= 0.5) cb * 2.0 * cs else cb + (2.0 * cs - 1.0) - cb * (2.0 * cs - 1.0),
        9 => soft: {
            if (cs <= 0.5) break :soft cb - (1.0 - 2.0 * cs) * cb * (1.0 - cb);
            const d = if (cb <= 0.25) ((16.0 * cb - 12.0) * cb + 4.0) * cb else @sqrt(cb);
            break :soft cb + (2.0 * cs - 1.0) * (d - cb);
        },
        10 => @abs(cb - cs),
        11 => cb + cs - 2.0 * cb * cs,
        else => cs,
    };
}
