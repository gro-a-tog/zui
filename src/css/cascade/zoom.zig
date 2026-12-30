//! CSS's `zoom` (css-viewport-1 §zoom-property). The cascade computes every
//! element as if nothing were zoomed, and `apply` then multiplies the lengths
//! of the element by its effective zoom: its own `zoom` times those of the
//! elements around it. What an element takes from its parent it divides by
//! the parent's effective zoom first.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../../geometry.zig");
const inherit = @import("../../inherit.zig");
const space = @import("../../space.zig");
const style = @import("../../style.zig");
const deep = @import("../../style/deep.zig");
const grid = @import("../../layout/grid.zig");
const VerticalAlign = @import("../../layout/inline.zig").VerticalAlign;
const classes = @import("../classes.zig");
const Core = @import("../../Window.zig");
const tree = @import("../tree.zig");
const Holes = @import("Holes.zig");
const Rules = @import("Rules.zig");
const Style = @import("Style.zig");
const Styles = @import("Styles.zig");
const Tape = @import("../../Tape.zig");
const line_snap = @import("line_snap.zig");
const values = @import("../values.zig");

/// The zoomed values that hold a list, each kept once, which tapes point
/// into until the resolver forgets them (`Resolver.forget`).
pub const Kept = struct {
    values: std.ArrayList(Style.Value) = .empty,
    arena: std.heap.ArenaAllocator.State = .init,

    pub fn deinit(kept: *Kept, gpa: Allocator) void {
        kept.values.deinit(gpa);
        kept.arena.promote(gpa).deinit();
        kept.* = undefined;
    }

    /// The value equal to `value` that `kept` holds, a copy of it when it
    /// held none.
    fn intern(kept: *Kept, gpa: Allocator, value: Style.Value) Allocator.Error!Style.Value {
        for (kept.values.items) |held| if (eqlLists(held, value)) return held;
        try kept.values.ensureUnusedCapacity(gpa, 1);
        var arena = kept.arena.promote(gpa);
        defer kept.arena = arena.state;
        kept.values.appendAssumeCapacity(try Holes.copy(.zoom, arena.allocator(), value));
        return kept.values.getLast();
    }

    /// `Style.eqlDeep` that follows the pointer of a value.
    fn eqlLists(a: Style.Value, b: Style.Value) bool {
        if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
        switch (a) {
            inline .clip_path, .offset_path, .image_group, .border_shape, .basic_shape, .shape_outside => |shape, tag| {
                const other = @field(b, @tagName(tag)) orelse return shape == null;
                return Style.eqlDeep((shape orelse return false).*, other.*);
            },
            .sized_transform => |sized| return Style.eqlDeep(sized.*, b.sized_transform.*),
            else => return Style.eqlDeep(a, b),
        }
    }
};

/// Finds the effective zoom of the parent of the element that `parent`
/// describes, once, and takes it out of what the element inherits.
pub noinline fn enter(parent: *Styles.Parent) void {
    if (parent.zoom != null) return;
    parent.zoom = effectiveOf(parent);
    parent.outer_line_height = parent.around.line_height;
    if (parent.zoom == 1) return;
    parent.around.size /= parent.zoom.?;
    // Below 0 it is a number.
    if (parent.around.line_height > 0) parent.around.line_height /= parent.zoom.?;
}

/// Multiplies the lengths of `computed` by the effective zoom of the
/// element that `parent` describes. An element with a `zoom` of its own
/// hands down each inherited length at its own zoom.
pub noinline fn apply(rules: *const Rules, parent: *Styles.Parent, computed: *Style) Allocator.Error!void {
    const own = computed.rare(.transforms).zoom;
    const around = parent.zoom.?;
    if (own != 1) {
        if (computed.font_size == null) computed.font_size = parent.around.size;
        if (computed.line_height == null) computed.line_height = parent.around.line_height;
        const spacing = parent.core.groups.spacingOf(parent.around.spacing);
        if (computed.get(.letter_spacing) == .inherit) try computed.set(parent.arena, .letter_spacing, .of(?style.paint.AnyDistance, try scale(style.paint.AnyDistance, parent.arena, spacing.letterSpacing(), 1 / around)));
        inline for (.{ .word_spacing, .text_indent, .tab_size }) |property| {
            if (computed.get(property) == .inherit) {
                const held = @field(spacing, @tagName(property));
                try computed.set(parent.arena, property, .of(?@TypeOf(held), try scale(@TypeOf(held), parent.arena, held, 1 / around)));
            }
        }
        inline for (.{ .text_shadow, .text_underline_offset }) |property| {
            if (@field(computed.rare(.layers), @tagName(property)) == null and rules.sets.contains(property)) {
                if (Styles.inheritedFrom(rules, property, parent)) |value| try computed.set(parent.arena, property, value);
            }
        }
    }
    // What the element took from its parent lies in the arena of the
    // restyle, so it is kept even where the two zooms cancel out.
    if (around != 1 or own != 1) try scaleStyle(parent, computed, around * own);
    if (parent.styles) |styles| if (around != 1 or own != 1) try keepLists(&styles.resolver.zoomed, parent, computed);
}

/// Puts the lists of `computed` where they last past the restyle.
fn keepLists(kept: *Kept, parent: *Styles.Parent, computed: *Style) Allocator.Error!void {
    @setEvalBranchQuota(10_000);
    for (std.enums.values(Style.Property)) |property| {
        if (line_snap.isList(property) and !computed.hasRare(.gap_rules)) continue;
        const value = computed.get(property);
        const is_scaled = switch (value) {
            inline else => |held| comptime holdsLength(@TypeOf(held)),
        };
        if (!is_scaled or !deep.isPointing(value)) continue;
        const is_initial = computed.eqlProperty(&Style.initial, property);
        try computed.set(parent.arena, property, if (is_initial) Style.initial.get(property) else try kept.intern(parent.core.gpa, value));
    }
}

/// Keeps the effective zoom of each element of view `row`, whose restyle ends,
/// and has each view inside it restyled whose slot hands it another one than it
/// had. A pass of its own, so that the restyle asks for it once a view.
pub noinline fn noteView(styles: *Styles, core: *Core, row: u32) Allocator.Error!void {
    const views = core.views.slice();
    const nodes = views.items(.tape)[row].nodes.slice();
    const view = &styles.views.items[row];
    view.handed_zoom = 1;
    if (row != Core.root) {
        const up = views.items(.parent)[row];
        const slot = views.items(.slot)[row];
        if (up < styles.views.items.len and slot < styles.views.items[up].zooms.items.len) view.handed_zoom = styles.views.items[up].zooms.items[slot];
    }
    try view.zooms.resize(core.gpa, nodes.len);
    for (nodes.items(.kind), nodes.items(.payload), 0..) |kind, payload, i| {
        const node: u32 = @intCast(i);
        view.zooms.items[node] = switch (kind) {
            .text, .icon => continue,
            .box, .slot => effectiveAt(styles, core, .{ .view = row, .node = node }),
        };
        if (kind != .slot or payload >= styles.views.items.len or styles.hasRun(core, payload)) continue;
        if (styles.views.items[payload].handed_zoom != view.zooms.items[node]) try styles.queueHanded(core, payload);
    }
}

/// Whether `element` had another effective zoom at the last restyle of its view
/// than its rules give it now, which multiplies the lengths of every element
/// inside it.
pub noinline fn isNew(styles: *Styles, core: *const Core, element: tree.Element) bool {
    const zooms = styles.views.items[element.view].zooms.items;
    return element.node < zooms.len and zooms[element.node] != effectiveAt(styles, core, element);
}

/// The effective zoom of `element`, by what `noteView` kept of the one around it
/// in its view.
fn effectiveAt(styles: *Styles, core: *const Core, element: tree.Element) f32 {
    const view = &styles.views.items[element.view];
    const parent = core.views.items(.tape)[element.view].nodes.items(.parent)[element.node];
    return ownOf(styles, core, element) * if (parent == element.node) view.handed_zoom else view.zooms.items[parent];
}

/// The product of the `zoom` of each element around the one that `parent`
/// describes.
fn effectiveOf(parent: *const Styles.Parent) f32 {
    const styles = parent.styles orelse return 1;
    var product: f32 = 1;
    var at = parent.element;
    while (tree.parent(parent.core, at)) |up| : (at = up) product *= ownOf(styles, parent.core, up);
    return product;
}

/// The size that a container query reads of the container `element`, whose
/// content box is `size` as laid out: in the pixels of the element, which
/// its effective zoom multiplied.
pub noinline fn unzoomed(core: *const Core, element: tree.Element, size: geometry.Size) geometry.Size {
    const styles = core.styles.?;
    const inside = insideOf(styles, core, element);
    return .{ .w = size.w / inside, .h = size.h / inside };
}

/// Keeps the font that the root `element` hands down in `group` as the one
/// `rem` and `rlh` measure, with its lengths as if nothing were zoomed, since
/// the zoom of the element that says one multiplies it.
pub noinline fn keepRootFont(styles: *Styles, core: *const Core, element: tree.Element, group: inherit.Group) void {
    const own = if (styles.rules.has_zoom) ownOf(styles, core, element) else 1;
    styles.root_font = core.groups.get(group);
    if (own == 1) return;
    styles.root_font.size /= own;
    // Below 0 it is a number.
    if (styles.root_font.line_height > 0) styles.root_font.line_height /= own;
}

/// The effective zoom of `element`, which multiplies its lengths.
pub noinline fn insideOf(styles: *Styles, core: *const Core, element: tree.Element) f32 {
    return effectiveOf(&.init(styles, core, element, .{}, .empty)) * ownOf(styles, core, element);
}

/// What `zoom` computes to on `element`, which the cascade does not keep.
fn ownOf(styles: *Styles, core: *const Core, element: tree.Element) f32 {
    const rules = &styles.rules;
    var highest: Rules.Rank = .{};
    var winner: ?u32 = null;
    for (styles.matched.rulesOf(element)) |entry| {
        if (!styles.isApplying(core, element, entry)) continue;
        const ranks = rules.ranksAt(entry, &.{ .core = core, .element = element });
        for (rules.applicationsOf(entry)) |application| {
            if (application.property != .zoom) continue;
            const rank = ranks.of(application);
            if (winner != null and rank.isBelow(highest)) continue;
            highest = rank;
            winner = application.value;
        }
    }
    const customs = styles.views.items[element.view].customs.items;
    var parent: Styles.Parent = .init(styles, core, element, .{}, if (element.node < customs.len) customs[element.node] else .empty);
    return switch (Styles.valueAt(rules, winner orelse return 1, &parent) orelse return 1) {
        .length => |zoom| zoom,
        .inherit => if (tree.parent(core, element)) |up| ownOf(styles, core, up) else 1,
        else => 1,
    };
}

/// Multiplies each length of `computed`, a style of the element that
/// `parent` describes, by `factor`: a percentage, a number and what the
/// element inherits stay. Lists that hold a length are written anew into the
/// arena of `parent`.
pub noinline fn scaleStyle(parent: *Styles.Parent, computed: *Style, factor: f32) Allocator.Error!void {
    const arena = parent.arena;
    for (std.enums.values(Style.Property)) |property| {
        // The field holds the sides, which `property` is one of.
        if (property.whole() != null) continue;
        // These start above 0, which would give each element columns, lines or a grid.
        if (property == .column_em and !computed.hasRare(.columns)) continue;
        if (line_snap.isList(property) and !computed.hasRare(.gap_rules)) continue;
        if (property == .lanes_em and !computed.hasRare(.grid_template)) continue;
        const value = computed.get(property);
        const scaled: Style.Value = switch (value) {
            // A line height below 0 is a number.
            .length => |length| if (isLength(property) and !(property == .line_height and length < 0)) .{ .length = length * factor } else continue,
            .distance => |distance| if (isLength(property)) .{ .distance = (distance orelse continue) * factor } else continue,
            .corners => |corners| .{ .corners = try scaleRadius(parent, corners, factor) },
            inline else => |held, tag| if (comptime holdsLength(@TypeOf(held)))
                @unionInit(Style.Value, @tagName(tag), try scale(@TypeOf(held), arena, held, factor))
            else
                continue,
        };
        try computed.set(arena, property, scaled);
    }
}

/// Multiplies by `factor` the lengths of the size that `layout`, what a body
/// declared, gives a picture.
pub fn scaleHint(arena: Allocator, layout: *Tape.Layout, factor: f32) Allocator.Error!void {
    layout.width = try scale(style.Sizing, arena, layout.width, factor);
    layout.height = try scale(style.Sizing, arena, layout.height, factor);
}

/// `radius` with the lengths of each corner times `factor`, those of a
/// corner that `Rules.internRadius` numbered among them.
fn scaleRadius(parent: *Styles.Parent, radius: geometry.Corners, factor: f32) Allocator.Error!geometry.Corners {
    var scaled = radius;
    inline for (@typeInfo(geometry.Corners).@"struct".field_names) |name| {
        const corner = &@field(scaled, name);
        if (corner.* >= 0) {
            corner.* *= factor;
        } else if (parent.styles) |styles| {
            const held = try scale(style.paint.Contour.AnyRadius, parent.arena, styles.rules.corner_radii.radiusOf(corner.*), factor);
            corner.* = try styles.rules.corner_radii.numberOf(parent.core.gpa, held);
        }
    }
    return scaled;
}

/// Multiplies each length of `keyframe` by `factor`, as `scaleStyle` does
/// those of a style.
pub fn scaleKeyframe(arena: Allocator, keyframe: *style.Keyframe, factor: f32) Allocator.Error!void {
    inline for (.{ "outline_width", "outline_offset" }) |name| {
        if (@field(keyframe, name)) |*length| length.* *= factor;
    }
    inline for (@typeInfo(style.Keyframe).@"struct".field_names, @typeInfo(style.Keyframe).@"struct".field_types) |name, Field| {
        if (comptime holdsLength(Field)) @field(keyframe, name) = try scale(Field, arena, @field(keyframe, name), factor);
    }
}

/// Whether the number that `property` holds as `Style.Value.length` or
/// `Style.Value.distance` is a length.
fn isLength(property: Style.Property) bool {
    return switch (property) {
        .opacity, .flex_grow, .flex_shrink, .aspect_ratio, .zoom, .text_autospace_size, .shape_image_threshold => false,
        .corner_top_left_shape, .corner_top_right_shape, .corner_bottom_right_shape, .corner_bottom_left_shape => false,
        else => true,
    };
}

/// Whether a value of type `T` may hold a length that `scale` multiplies.
fn holdsLength(comptime T: type) bool {
    @setEvalBranchQuota(10_000);
    return switch (T) {
        geometry.Edges, geometry.Corners, geometry.Point, style.Distance, grid.TrackPart, space.Mat4 => true,
        style.Length, style.Sizing, style.Basis, grid.Breadth, grid.Length => true,
        style.text_decoration.Thickness, style.text_decoration.Offset, style.text_spacing.TabSize, style.IntrinsicSize.Extent => true,
        style.gap_rules.List(f32), style.BorderSpacing, VerticalAlign, style.Filter, style.Transforms, grid.Length.Mixed, *const style.Calculation => true,
        // A slice counts the pixels of its image.
        style.Gradient, classes.Slice => false,
        else => switch (@typeInfo(T)) {
            .optional => |optional| holdsLength(optional.child),
            .pointer => |pointer| holdsLength(pointer.child),
            .array => |array| holdsLength(array.child),
            inline .@"struct", .@"union" => |info| for (info.field_types) |Field| {
                if (holdsLength(Field)) break true;
            } else false,
            else => false,
        },
    };
}

/// `calculation` with each length in its tree times `factor`.
fn scaleCalculation(arena: Allocator, calculation: ?*const style.Calculation, factor: f32) Allocator.Error!?*const style.Calculation {
    const found = calculation orelse return null;
    const scaled = try arena.create(style.Calculation);
    scaled.* = switch (found.*) {
        inline .nodes, .limit => |nodes, tag| @unionInit(style.Calculation, @tagName(tag), try scaleNodes(arena, nodes, factor)),
        // The anchor functions give lengths that are drawn, zoom and all.
        .anchored => |anchored| .{ .anchored = .{
            .nodes = try scaleNodes(arena, anchored.nodes, factor),
            .functions = anchored.functions,
            .without = if (anchored.without) |without| try scaleNodes(arena, without, factor) else null,
        } },
        else => return found,
    };
    return scaled;
}

/// A copy of `nodes` in `arena` with each length of theirs times `factor`.
fn scaleNodes(arena: Allocator, nodes: []const values.Node, factor: f32) Allocator.Error![]const values.Node {
    const scaled = try arena.dupe(values.Node, nodes);
    for (scaled) |*node| {
        if (node.tag == .value and node.value.unit == .px) node.value.value *= factor;
    }
    return scaled;
}

/// `value` with each length in it times `factor`. What it points at and
/// holds a length is written anew into `arena`.
fn scale(comptime T: type, arena: Allocator, value: T, factor: f32) Allocator.Error!T {
    if (!comptime holdsLength(T)) return value;
    var scaled = value;
    switch (T) {
        style.Distance => scaled.px *= factor,
        grid.Length.Mixed => {
            scaled.px *= factor;
            scaled.calculation = try scaleCalculation(arena, value.calculation, factor);
        },
        VerticalAlign => scaled = value.scaled(factor),
        *const style.Calculation => scaled = (try scaleCalculation(arena, value, factor)).?,
        Style.Size => {
            scaled.sizing = try scale(style.Sizing, arena, value.sizing, factor);
            scaled.offset *= factor;
            scaled.calculation = try scaleCalculation(arena, value.calculation, factor);
        },
        style.Mixed(style.Length), style.Mixed(style.Basis) => {
            scaled.length = try scale(@TypeOf(value.length), arena, value.length, factor);
            scaled.offset *= factor;
            scaled.calculation = try scaleCalculation(arena, value.calculation, factor);
        },
        // The pixels of a picture grow too, so fewer of them make a length.
        []const style.paint.Image => {
            const held = try arena.alloc(style.paint.Image, value.len);
            for (held, value) |*to, from| to.* = switch (from) {
                .url, .picture => .{ .set = try arena.dupe(style.paint.SetOption, &.{.{ .image = from, .resolution = 1 / factor }}) },
                .set => |options| set: {
                    const zoomed = try arena.dupe(style.paint.SetOption, options);
                    for (zoomed) |*option| option.* = .{ .image = try scale(style.paint.Image, arena, option.image, factor), .resolution = option.resolution / factor };
                    break :set .{ .set = zoomed };
                },
                else => try scale(style.paint.Image, arena, from, factor),
            };
            scaled = held;
        },
        style.gap_rules.List(f32) => inline for (.{ "leading", "auto", "trailing" }) |part| {
            const held = try arena.dupe(f32, @field(value, part));
            for (held) |*width| width.* *= factor;
            @field(scaled, part) = held;
        },
        // The numbers along a conic gradient are degrees.
        style.Conic => scaled.center = try scale(@TypeOf(value.center), arena, value.center, factor),
        // The share a side of the padding adds is of the containing block.
        Style.Padding => {
            scaled.px = try scale(geometry.Edges, arena, value.px, factor);
            if (value.calculations) |sides| {
                const copy = try arena.create(style.CalculatedSides);
                copy.* = sides.*;
                inline for (@typeInfo(style.CalculatedSides).@"struct".field_names) |side| {
                    @field(copy, side) = try scaleCalculation(arena, @field(sides, side), factor);
                }
                scaled.calculations = copy;
            }
        },
        style.text_spacing.TabSize => if (value.is_length) {
            scaled.amount *= factor;
        },
        style.IntrinsicSize.Extent => switch (scaled) {
            .none, .auto_none => {},
            .length, .auto => |*length| length.* *= factor,
        },
        style.TransformFunction => switch (scaled) {
            .perspective => |*inverse| inverse.* /= factor,
            inline else => |*held| held.* = try scale(@TypeOf(held.*), arena, held.*, factor),
        },
        // A translation grows with the lengths it moves, and what a
        // perspective divides by them shrinks.
        space.Mat4 => {
            inline for (.{ "r0", "r1", "r2" }) |row| @field(scaled, row).w *= factor;
            inline for (.{ "x", "y", "z" }) |column| @field(scaled.r3, column) /= factor;
        },
        style.Keyframe.Lengths => {
            inline for (@typeInfo(T).@"struct".field_names, @typeInfo(T).@"struct".field_types) |name, Field| switch (Field) {
                // Nor do these shares hold a length.
                f32, geometry.Edges => if (comptime !std.mem.endsWith(u8, name, "_share")) {
                    if (Field == f32) @field(scaled, name) *= factor else @field(scaled, name) = try scale(Field, arena, @field(value, name), factor);
                },
                else => {},
            };
            scaled.calculations = try scale(style.Calculations, arena, value.calculations, factor);
            scaled.radii = try scale(@TypeOf(value.radii), arena, value.radii, factor);
        },
        geometry.Edges, geometry.Corners, geometry.Point, style.BorderSpacing => {
            inline for (@typeInfo(T).@"struct".field_names) |name| @field(scaled, name) *= factor;
        },
        style.Filter => switch (scaled) {
            .blur => |*deviation| deviation.* *= factor,
            .drop_shadow => |*cast| {
                cast.offset = try scale(geometry.Point, arena, cast.offset, factor);
                cast.blur *= factor;
            },
            else => {},
        },
        style.Shadow, style.TextShadow => {
            scaled.offset = try scale(geometry.Point, arena, value.offset, factor);
            scaled.blur *= @floatCast(factor);
            if (T == style.Shadow) scaled.spread *= @floatCast(factor);
        },
        style.Transforms => {
            inline for (.{ "x", "y", "z" }) |axis| @field(scaled.translate, axis) *= factor;
        },
        style.Translate => {
            scaled.x.px *= factor;
            scaled.y.px *= factor;
            scaled.z *= factor;
            scaled.calculated = try scale(?*const style.paint.AnyPosition, arena, value.calculated, factor);
        },
        style.Pivot => {
            scaled.at = try scale(style.paint.Position, arena, value.at, factor);
            scaled.z *= factor;
            scaled.calculated = try scale(?*const style.paint.AnyPosition, arena, value.calculated, factor);
        },
        style.text_decoration.Thickness, style.text_decoration.Offset => switch (scaled) {
            .length => |*length| length.* *= factor,
            .sum => |*sum| sum.px *= factor,
            .calculation => |*calculation| calculation.* = try scale(*const style.Calculation, arena, calculation.*, factor),
            else => {},
        },
        style.Sizing, style.Length, style.Basis, grid.Breadth, grid.Length => switch (scaled) {
            .fixed => |*length| length.* *= factor,
            inline else => |*held| held.* = try scale(@TypeOf(held.*), arena, held.*, factor),
        },
        else => switch (@typeInfo(T)) {
            .optional => |optional| if (value) |held| {
                scaled = try scale(optional.child, arena, held, factor);
            },
            .pointer => |pointer| switch (pointer.size) {
                .one => {
                    const held = try arena.create(pointer.child);
                    held.* = try scale(pointer.child, arena, value.*, factor);
                    scaled = held;
                },
                .slice => {
                    const held = try arena.alloc(pointer.child, value.len);
                    for (held, value) |*to, from| to.* = try scale(pointer.child, arena, from, factor);
                    scaled = held;
                },
                else => comptime unreachable,
            },
            .array => for (&scaled) |*held| {
                held.* = try scale(@TypeOf(held.*), arena, held.*, factor);
            },
            .@"struct" => |info| inline for (info.field_names, info.field_types) |name, Field| {
                if (T == style.BorderImage and comptime std.mem.eql(u8, name, "slice")) continue;
                @field(scaled, name) = try scale(Field, arena, @field(value, name), factor);
            },
            .@"union" => switch (scaled) {
                inline else => |*held| held.* = try scale(@TypeOf(held.*), arena, held.*, factor),
            },
            else => comptime unreachable,
        },
    }
    return scaled;
}
