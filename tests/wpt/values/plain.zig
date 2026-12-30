//! One form for the computed values that a sheet writes in several ways and
//! that are drawn the same, such as a track list with `repeat(2, 1px)` and one
//! with `1px 1px`. Modelled on `resolveAppendPosix` of std/fs/path.zig, which
//! gives one path for every way to write it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const zui = @import("zui");
const style = zui.style;
const Style = zui.css.cascade.Style;
const Value = Style.Value;
const TrackPart = @typeInfo(@FieldType(@FieldType(Value, "tracks"), "parts")).pointer.child;

/// Past this many tracks a `repeat()` stays as it is written.
const max_tracks = 10_000;

/// The value of `property` in `from`, in the form that every value drawn as it
/// is has.
pub fn plainOf(arena: Allocator, from: *const Style, property: Style.Property) Allocator.Error!Value {
    const value = from.get(property);
    switch (value) {
        .tracks => |tracks| {
            var parts: std.ArrayList(TrackPart) = .empty;
            try appendTracks(arena, &parts, tracks.parts);
            var plain = value;
            plain.tracks.parts = parts.items;
            return plain;
        },
        .areas => |rows| {
            const plain = try arena.alloc([]const u8, rows.len);
            for (plain, rows) |*row, written| row.* = try rowOf(arena, written);
            return .{ .areas = plain };
        },
        .images => |images| {
            const plain = try arena.dupe(style.paint.Image, images);
            for (plain) |*image| image.* = try imageOf(arena, image.*);
            return .{ .images = if (isAll(plain, .none)) &.{} else plain };
        },
        .image => |image| return .{ .image = try imageOf(arena, image) },
        // A list that says of every layer what no list says of it.
        .positions => |list| if (isAll(list, .top_left)) return .{ .positions = &.{} },
        .layer_sizes => |list| if (isAll(list, .auto)) return .{ .layer_sizes = &.{} },
        .repeats => |list| if (isAll(list, .{})) return .{ .repeats = &.{} },
        .attachments => |list| if (isAll(list, .scroll)) return .{ .attachments = &.{} },
        .blends => |list| if (isAll(list, .normal)) return .{ .blends = &.{} },
        .box_edges => |list| if (isAll(list, if (property == .background_origin) .padding_box else .border_box)) return .{ .box_edges = &.{} },
        .layer_offsets => |list| if (isAll(list, .{})) return .{ .layer_offsets = &.{} },
        .mask_modes => |list| if (isAll(list, .match_source)) return .{ .mask_modes = &.{} },
        .composites => |list| if (isAll(list, .add)) return .{ .composites = &.{} },
        // What an element that says nothing has.
        .fit => |fit| return .{ .fit = fit orelse .fill },
        .place => |place| if (place == null and property == .object_position) return .{ .place = .{ .x = .{ .distance = .{ .percent = 0.5 } }, .y = .{ .distance = .{ .percent = 0.5 } } } },
        // `currentcolor`, of an element that has a color.
        .side_color => |color| if (color == null) switch (property) {
            .border_top_color, .border_right_color, .border_bottom_color, .border_left_color => return .{ .side_color = from.border_color },
            .text_decoration_color => return .{ .side_color = from.color },
            else => {},
        },
        .text_shadows => |shadows| if (shadows) |list| {
            const plain = try arena.dupe(@TypeOf(list[0]), list);
            for (plain) |*shadow| shadow.color = shadow.color orelse from.color;
            return .{ .text_shadows = plain };
        },
        .text_emphasis_color => |tint| if (tint) |held| if (held.color == null) return .{ .text_emphasis_color = .{ .color = from.color } },
        // motion-1 §offset-rotate-property.
        .offset_rotate => |turn| if (turn.follows == .reverse) return .{ .offset_rotate = .{ .follows = .auto, .angle = turn.angle + 180 } },
        .rule_colors => |list| {
            var plain = list;
            // `currentcolor`, of an element that has a color.
            inline for (.{ "leading", "auto", "trailing" }) |name| {
                const colors = try arena.dupe(?zui.geometry.Color, @field(list, name));
                for (colors) |*color| color.* = color.* orelse from.color;
                @field(plain, name) = colors;
            }
            return .{ .rule_colors = plain };
        },
        .rotate => |rotate| if (rotate) |turn| return .{ .rotate = turnOf(turn) },
        // A fill without a shape has the shape of its line (css-text-decor-4
        // §text-emphasis-style-property).
        .text_emphasis_style => |mark| if (mark) |held| if (from.get(.writing_mode) == .writing_mode) if (from.get(.writing_mode).writing_mode) |mode| {
            const plain = try arena.create(zui.text.emphasis.Mark);
            plain.* = held.in(mode);
            return .{ .text_emphasis_style = plain };
        },
        .position_area => |area| if (area) |place| {
            var plain = place;
            // What is the same from both ends is so whichever end it is read from.
            for ([_]*@TypeOf(place.across){ &plain.across, &plain.down }) |tracks| if (tracks.span == .center or tracks.span == .all) {
                tracks.by = .physical;
            };
            if (std.meta.eql(plain.across, plain.down)) plain.along = .physical;
            return .{ .position_area = plain };
        },
        .clip_path => |clip| if (clip) |path| {
            const plain = try arena.create(style.ClipPath);
            plain.* = path.*;
            if (plain.shape) |*shape| centre(shape);
            return .{ .clip_path = plain };
        },
        .shape_outside => |outside| if (outside) |held| {
            const plain = try arena.create(@TypeOf(held.*));
            plain.* = held.*;
            switch (plain.*) {
                .shape => |*path| if (path.shape) |*shape| centre(shape),
                .image => |*image| image.* = try imageOf(arena, image.*),
            }
            return .{ .shape_outside = plain };
        },
        .filters => |filters| {
            var plain: std.ArrayList(style.Filter) = .empty;
            for (filters) |filter| if (functionOf(filter)) |function| try plain.append(arena, function);
            return .{ .filters = plain.items };
        },
        else => {},
    }
    return value;
}

fn isAll(list: anytype, item: @typeInfo(@TypeOf(list)).pointer.child) bool {
    return for (list) |other| {
        if (!std.meta.eql(other, item)) break false;
    } else true;
}

/// Adds `parts` with each `repeat()` of a number of times written out, and the
/// names of one line together.
fn appendTracks(arena: Allocator, to: *std.ArrayList(TrackPart), parts: []const TrackPart) Allocator.Error!void {
    for (parts) |part| switch (part) {
        .track => try to.append(arena, part),
        .names => |names| {
            if (names.len == 0) continue;
            const last = if (to.items.len == 0) null else &to.items[to.items.len - 1];
            if (last != null and last.?.* == .names) {
                last.?.names = try std.mem.concat(arena, []const u8, &.{ last.?.names, names });
            } else try to.append(arena, part);
        },
        .repeat => |repeat| {
            if (repeat.count == .times and repeat.count.times * repeat.parts.len <= max_tracks) {
                for (0..repeat.count.times) |_| try appendTracks(arena, to, repeat.parts);
                continue;
            }
            var repeated: std.ArrayList(TrackPart) = .empty;
            try appendTracks(arena, &repeated, repeat.parts);
            try to.append(arena, .{ .repeat = .{ .count = repeat.count, .parts = repeated.items } });
        },
    };
}

/// A row of `grid-template-areas` with one space between its cells, and one
/// `.` for a cell with no name (css-grid-2 §grid-template-areas-property).
fn rowOf(arena: Allocator, written: []const u8) Allocator.Error![]const u8 {
    var row: std.ArrayList(u8) = .empty;
    var it = std.mem.tokenizeAny(u8, written, " \t\n\r\x0c");
    while (it.next()) |cell| {
        if (row.items.len != 0) try row.append(arena, ' ');
        try row.appendSlice(arena, if (std.mem.findNone(u8, cell, ".") == null) "." else cell);
    }
    return row.items;
}

/// An ending shape whose two radii are one length is a circle, however it is
/// written, and a share of a turn is an angle.
fn imageOf(arena: Allocator, image: style.paint.Image) Allocator.Error!style.paint.Image {
    var plain = image;
    if (plain == .conic) {
        const stops = try arena.dupe(@TypeOf(plain.conic.stops[0]), plain.conic.stops);
        for (stops) |*stop| if (stop.at) |*at| {
            at.* = .{ .px = at.px + at.percent * 360 };
        };
        plain.conic.stops = stops;
    }
    // One color that does not show, as `none` is in a `light-dark()`
    // (css-color-5 §light-dark).
    if (plain == .linear and plain.linear.stops.len == 1 and plain.linear.stops[0].color.a == 0) return .none;
    if (plain == .radial and plain.radial.extent == .radii) {
        const radii = plain.radial.extent.radii;
        plain.radial.circle = std.meta.eql(radii.x, radii.y);
    }
    return plain;
}

/// `turn` about an axis of length 1 that points along the first of x, y and z
/// that it goes along.
fn turnOf(turn: style.Rotate) style.Rotate {
    const axis = turn.axis;
    const length = @sqrt(axis.x * axis.x + axis.y * axis.y + axis.z * axis.z);
    if (length == 0) return turn;
    const first = if (axis.x != 0) axis.x else if (axis.y != 0) axis.y else axis.z;
    const by = if (first < 0) -length else length;
    return .{ .axis = .{ .x = axis.x / by, .y = axis.y / by, .z = axis.z / by }, .angle = if (first < 0) -turn.angle else turn.angle };
}

/// Puts a circle or an ellipse that names no place in the middle of its box
/// (css-shapes-1 §funcdef-basic-shape-circle).
fn centre(shape: *style.Shape) void {
    switch (shape.*) {
        inline .circle, .ellipse => |*round| if (round.center == null) {
            round.center = .{ .x = .{ .percent = 0.5 }, .y = .{ .percent = 0.5 } };
        },
        else => {},
    }
}

/// `filter` with its amount no further than it does something
/// (filter-effects-1 §supported-filter-functions), or null where it does
/// nothing.
fn functionOf(filter: style.Filter) ?style.Filter {
    switch (filter) {
        inline .grayscale, .invert, .sepia => |amount, tag| {
            const held = std.math.clamp(amount, 0, 1);
            return if (held == 0) null else @unionInit(style.Filter, @tagName(tag), held);
        },
        .opacity => |amount| {
            const held = std.math.clamp(amount, 0, 1);
            return if (held == 1) null else .{ .opacity = held };
        },
        inline .brightness, .contrast, .saturate => |amount, tag| {
            const held = @max(amount, 0);
            return if (held == 1) null else @unionInit(style.Filter, @tagName(tag), held);
        },
        inline .blur, .hue_rotate => |amount| return if (amount == 0) null else filter,
        .drop_shadow => |cast| return if (cast.color.a == 0) null else filter,
        else => return filter,
    }
}

test plainOf {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const track: TrackPart = .{ .track = .fixed(1) };
    var a: Style = .{};
    var b: Style = .{};
    try a.set(arena, .grid_template_rows, .{ .tracks = .{ .parts = &.{ .{ .names = &.{"a"} }, .{ .repeat = .{ .count = .{ .times = 2 }, .parts = &.{ .{ .names = &.{"b"} }, track } } }, .{ .names = &.{} } } } });
    try b.set(arena, .grid_template_rows, .{ .tracks = .{ .parts = &.{ .{ .names = &.{ "a", "b" } }, track, .{ .names = &.{"b"} }, track } } });
    try std.testing.expectEqualDeep(try plainOf(arena, &a, .grid_template_rows), try plainOf(arena, &b, .grid_template_rows));
    try b.set(arena, .grid_template_rows, .{ .tracks = .{ .parts = &.{ .{ .names = &.{ "a", "b" } }, track, track } } });
    const wrong = try plainOf(arena, &b, .grid_template_rows);
    try std.testing.expectEqual(3, wrong.tracks.parts.len);
    try a.set(arena, .grid_template_areas, .{ .areas = &.{"  a   b ..."} });
    try std.testing.expectEqualStrings("a b .", (try plainOf(arena, &a, .grid_template_areas)).areas[0]);
    try a.set(arena, .rotate, .{ .rotate = .{ .axis = .{ .x = -0.5, .y = 0, .z = 0 }, .angle = 90 } });
    try std.testing.expectEqual(style.Rotate{ .axis = .{ .x = 1, .y = 0, .z = 0 }, .angle = -90 }, (try plainOf(arena, &a, .rotate)).rotate.?);
    try a.set(arena, .filter, .{ .filters = &.{ .{ .sepia = 0 }, .{ .drop_shadow = .{ .offset = .{ .x = 1, .y = 1 }, .color = .transparent } }, .{ .grayscale = 3 }, .{ .brightness = 1.5 } } });
    try std.testing.expectEqualSlices(style.Filter, &.{ .{ .grayscale = 1 }, .{ .brightness = 1.5 } }, (try plainOf(arena, &a, .filter)).filters);
}
