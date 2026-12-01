//! The shader that draws a `scene.Record`, written in Zig for the
//! self-hosted SPIR-V backend, target `spirv32-vulkan`. It holds both
//! stages: `vertex` and `fragment` are the entry points.
//!
//! This is `record.vert` and `record.frag` again, on the same interface and
//! with the same math, so that the two can be drawn side by side and
//! compared. Those files say why each step is there.
//!
//! An `@extern` whose name is that of a SPIR-V built-in, such as `position`
//! or `frag_coord`, becomes that built-in. `layer` is one too, which is why
//! the variables that pass between the stages end in `_out` and `_in`.
//!
//! Modelled on the compiler's own test of this backend,
//! `test/compiler/image_sampling_spirv` in the Zig repository, and its
//! storage buffer on `test/compiler/storage_buffer_opengl`. std has no
//! shader, and gives the specialization constant, `std.spirv.specConst`.
//!
//! One step of the projective path differs in form from the GLSL shader
//! and not in what it draws. The backend has no way to end an invocation,
//! so a pixel outside a half-plane ends with `OpKill` from inline assembly
//! where GLSL writes `terminateInvocation`. Both end the invocation. The
//! `OpKill` comes after the loop over the half-planes, as in GLSL: inside
//! the loop, NVIDIA's compiler in driver 595.104.02 crashed while it made
//! the pipeline. The screen derivatives are `std.spirv.dPdx` and `dPdy`,
//! the same `OpDPdx` and `OpDPdy` that GLSL's `dFdx` and `dFdy` become.

const std = @import("std");

const Vec2 = @Vector(2, f32);
const Vec3 = @Vector(3, f32);
const Vec4 = @Vector(4, f32);

/// The values of `scene.Record.Kind` the stages tell apart.
const kind_quad = 0;
const kind_glyph = 1;
const kind_shadow = 3;
const kind_gradient = 4;

/// The number of steps in a turn of a gradient's angle, as `scene.Record`
/// has it.
const angle_steps = 65536.0;

/// The number of fixed-point steps in one logical pixel, as `scene.Record`
/// has it.
const fixed_steps = 64.0;

const Frame = extern struct {
    /// The size of the target, in logical pixels.
    viewport: Vec2,
    /// Added to `rect`, in logical pixels.
    offset: Vec2,
    /// Device pixels for each logical pixel.
    scale: f32,
    opacity: f32,
    /// A piece of a plane: where its maps start in `planes`, and how many
    /// half-planes follow them.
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
    .decoration = .{ .descriptor = .{ .set = 0, .binding = 2 } },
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
    const origin = Vec2{ rect[0], rect[1] } + frame.offset;
    const size = @max(Vec2{ rect[2], rect[3] }, vec2(0));
    var corner = origin + unit * size;

    const tint = premultiplied(record.color.*);
    out.fill.* = tint * vec4(frame.opacity);
    out.layer.* = @floatFromInt(record.page.*);
    const kind = record.kind.*;
    const is_blurred = kind == kind_shadow and record.b.*[0] != 0 and @min(size[0], size[1]) > 0.0;
    const drawn_kind: u32 = if (kind == kind_shadow and !is_blurred) kind_quad else kind;
    out.kind.* = drawn_kind;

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

    const a: Vec4 = @floatFromInt(record.a.*);
    const b: Vec4 = @floatFromInt(record.b.*);
    if (drawn_kind == kind_quad or drawn_kind == kind_gradient) {
        const half_size = size * vec2(frame.scale * 0.5);
        const center = (origin + size * vec2(0.5)) * vec2(frame.scale);
        const to_device = frame.scale / fixed_steps;

        outer = .{ center[0], center[1], half_size[0], half_size[1] };
        radii = @min(a * vec4(to_device), vec4(@min(half_size[0], half_size[1])));
        widths = b * vec4(to_device);
        const inner_center = center + Vec2{ widths[3] - widths[1], widths[0] - widths[2] } * vec2(0.5);
        const inner_half_size = half_size - Vec2{ widths[3] + widths[1], widths[0] + widths[2] } * vec2(0.5);
        inner = .{ inner_center[0], inner_center[1], inner_half_size[0], inner_half_size[1] };
        limits = .{ coverageLimit(half_size), coverageLimit(inner_half_size) };

        const edge = premultiplied(record.border_color.*);
        band = (edge + tint * vec4(1.0 - edge[3])) * vec4(frame.opacity);

        corner += (unit * vec2(2.0) - vec2(1.0)) * vec2(0.5 / frame.scale);

        if (drawn_kind == kind_gradient) {
            const angle = @as(f32, @floatFromInt(record.page.*)) * (6.28318530717959 / angle_steps);
            const direction: Vec2 = .{ @sin(angle), -@cos(angle) };
            const line = @max(@abs(2.0 * half_size[0] * direction[0]) + @abs(2.0 * half_size[1] * direction[1]), 1e-6);
            const from_center = corner * vec2(frame.scale) - center;
            const step = direction / vec2(line);
            along = from_center[0] * step[0] + from_center[1] * step[1] + 0.5;
            const end_tint = premultiplied(record.end_color.*);
            fill_end = end_tint * vec4(frame.opacity);
            band_end = (edge + end_tint * vec4(1.0 - edge[3])) * vec4(frame.opacity);
        }
    } else if (is_blurred) {
        const device_size = size * vec2(frame.scale);
        const center = (origin + size * vec2(0.5)) * vec2(frame.scale);
        const sigma = b[0] / fixed_steps * frame.scale * 0.5;
        const s = @max(sigma * @sqrt(2.0), 1e-6);
        const s_inv = 1.0 / s;
        const min_edge = @min(device_size[0], device_size[1]);
        const largest = 0.5 * min_edge;
        const corners = @min(a * vec4(frame.scale / fixed_steps), vec4(largest));
        const r0 = @min(@sqrt(corners * corners + vec4(1.15 * 1.15 * s * s)), vec4(largest));
        const r1 = @min(@sqrt(corners * corners + vec4(4.0 * s * s)), vec4(largest));
        const half_extent = device_size * vec2(0.5 * s_inv);
        const delta = 1.25 * s * (@exp(-half_extent[0] * half_extent[0]) - @exp(-half_extent[1] * half_extent[1]));
        const adjusted: Vec2 = .{ device_size[0] + @min(delta, 0.0), device_size[1] - @max(delta, 0.0) };

        outer = .{ center[0], center[1], adjusted[0] * 0.5, adjusted[1] * 0.5 };
        radii = r1;
        widths = vec4(2.0) * r1 / r0;
        const longer = @max(adjusted[0], adjusted[1]);
        inner = .{
            0.5 * erf7(s_inv * 0.5 * (longer - 0.5 * corners[0])),
            0.5 * erf7(s_inv * 0.5 * (longer - 0.5 * corners[1])),
            0.5 * erf7(s_inv * 0.5 * (longer - 0.5 * corners[2])),
            0.5 * erf7(s_inv * 0.5 * (longer - 0.5 * corners[3])),
        };
        limits = .{ s_inv, min_edge };

        corner += (unit * vec2(2.0) - vec2(1.0)) * vec2((3.0 * sigma + 0.5) / frame.scale);
    } else {
        const source: Vec2 = .{ a[0], a[1] };
        const extent: Vec2 = .{ a[2], a[3] };
        texel = source + unit * extent;
        const inset = @min(extent * vec2(0.5), vec2(0.5));
        const first = source + inset;
        const last = source + extent - inset;
        texel_bounds = .{ first[0], first[1], last[0], last[1] };
    }

    out.texel.* = texel;
    out.texel_bounds.* = texel_bounds;
    out.outer.* = outer;
    out.inner.* = inner;
    out.radii.* = radii;
    out.widths.* = widths;
    out.limits.* = limits;
    out.band.* = band;
    out.along.* = along;
    out.fill_end.* = fill_end;
    out.band_end.* = band_end;
    out.cuts.* = .{ 0, 0 };
    out.plane.* = vec2(0);

    if (!isProjective()) {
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
    const is_grown = drawn_kind == kind_quad or drawn_kind == kind_gradient or is_blurred;
    if (is_grown and at[2] > 0.0) {
        const at_xy: Vec2 = .{ at[0], at[1] };
        const along_x = (Vec2{ map_x[0], map_y[0] } * vec2(at[2]) - at_xy * vec2(map_w[0])) / vec2(at[2] * at[2]);
        const along_y = (Vec2{ map_x[1], map_y[1] } * vec2(at[2]) - at_xy * vec2(map_w[1])) / vec2(at[2] * at[2]);
        const area = @max(@abs(along_x[0] * along_y[1] - along_x[1] * along_y[0]), 1e-6);
        const reach = Vec2{ length(along_y), length(along_x) } / vec2(area);
        const blur: f32 = if (is_blurred) 3.0 * b[0] / fixed_steps * 0.5 else 0.0;
        grown = exact + (unit * vec2(2.0) - vec2(1.0)) * (vec2(blur) + vec2(0.5) * reach);
    }
    if (drawn_kind == kind_gradient) {
        const angle = @as(f32, @floatFromInt(record.page.*)) * (6.28318530717959 / angle_steps);
        const direction: Vec2 = .{ @sin(angle), -@cos(angle) };
        const line = @max(@abs(2.0 * outer[2] * direction[0]) + @abs(2.0 * outer[3] * direction[1]), 1e-6);
        const from_center = grown * vec2(frame.scale) - Vec2{ outer[0], outer[1] };
        const step = direction / vec2(line);
        out.along.* = from_center[0] * step[0] + from_center[1] * step[1] + 0.5;
    }
    out.cuts.* = .{ frame.plane + 6, frame.half_planes };
    out.plane.* = grown * vec2(frame.scale);
    const placed = mapPoint(map_x, map_y, map_w, grown);
    const target = frame.viewport * vec2(frame.scale);
    position.* = .{ placed[0] / target[0] * 2.0 - placed[2], placed[1] / target[1] * 2.0 - placed[2], 0.0, placed[2] };
}

export fn fragment() callconv(.{ .spirv_fragment = .{} }) void {
    const fill = in.fill.*;
    const kind = in.kind.*;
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
    if (kind == kind_quad or kind == kind_gradient) {
        const radii = in.radii.*;
        const widths = in.widths.*;
        const limits = in.limits.*;

        const outer = in.outer.*;
        const from_outer = at - Vec2{ outer[0], outer[1] };
        const outer_half_size: Vec2 = .{ outer[2], outer[3] };
        const outer_coverage = if (is_projective)
            coverageInPlane(from_outer, outer_half_size, cornerRadius(from_outer, radii), dx, dy)
        else
            coverage(
                @abs(from_outer) - outer_half_size,
                vec2(cornerRadius(from_outer, radii)),
                outer_half_size,
                limits[0],
            );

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
            coverage(
                @abs(from_inner) - inner_half_size,
                @max(vec2(cornerRadius(from_inner, radii)) - width, vec2(0)),
                inner_half_size,
                limits[1],
            ));

        var background = fill;
        var border = in.band.*;
        if (kind == kind_gradient) {
            const t = vec4(clamp(in.along.*, 0.0, 1.0));
            background = fill + (in.fill_end.* - fill) * t;
            border = border + (in.band_end.* - border) * t;
        }
        pixel.* = background * vec4(inner_coverage) + border * vec4(outer_coverage - inner_coverage);
    } else if (kind == kind_shadow) {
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
        const alpha = cornerRadius(from_center, in.inner.*) * (erf7(limits[0] * (limits[1] + distance)) - erf7(limits[0] * distance));
        pixel.* = fill * vec4(alpha);
    } else {
        const bounds = in.texel_bounds.*;
        const texel = @min(@max(in.texel.*, Vec2{ bounds[0], bounds[1] }), Vec2{ bounds[2], bounds[3] });
        if (in.kind.* == kind_glyph) {
            const covered = sample(a8, texel, in.layer.*)[0];
            pixel.* = fill * vec4(covered);
        } else {
            const straight = sample(rgba8, texel, in.layer.*);
            pixel.* = fill * Vec4{ straight[0] * straight[3], straight[1] * straight[3], straight[2] * straight[3], straight[3] };
        }
    }
}

fn vec2(value: f32) Vec2 {
    return @splat(value);
}

fn vec4(value: f32) Vec4 {
    return @splat(value);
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
