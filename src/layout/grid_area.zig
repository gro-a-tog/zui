//! The grid areas that boxes outside the passes go by (css-grid-2 §9): the one
//! that is the containing block of a box out of flow whose containing block a
//! grid container makes, and the size of the one that a `relative` item is in.
//! And the static position of a child of a grid container.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const alignment = @import("alignment.zig");
const grid = @import("grid.zig");
const position = @import("position.zig");
const Point = geometry.Point;
const Rect = geometry.Rect;

/// The area of one box out of flow, in the grid of its containing block.
pub const Area = struct {
    /// The box out of flow.
    node: u32,
    column: grid.Placement,
    row: grid.Placement,
    /// The next area of the same container, or `none`.
    next: u32,
    /// Written by layout: where the area starts and ends along each axis,
    /// from the start of the container's content box. An edge that is null
    /// is the edge of the container's padding box.
    edges: [2][2]?f32 = @splat(.{ null, null }),
    /// Written by the cut into columns: where the area starts and ends down,
    /// as `edges` has it, once the breaks in its container have moved the rows
    /// that it goes by.
    broken: [2]?f32 = .{ null, null },
    is_marked: bool = false,

    pub const none = std.math.maxInt(u32);
};

/// What layout keeps for the areas of a tape.
pub const Scratch = struct {
    /// Sorted by the box, and empty on a tape that has none.
    areas: std.ArrayList(Area) = .empty,
    /// The size of the area along the columns and along the rows of each item
    /// whose insets are a share of it. By key, which a copy of a tape keeps.
    sizes: std.hash_map.Auto(Tape.Key, [2]f32) = .empty,
    /// Whether `sizes` has every item of every grid, for a program that reads
    /// where the margins of an item end.
    has_every_item: bool = false,
    /// The keys of the elements that the passes lay out.
    keys: []const Tape.Key = &.{},
    /// Whether the passes have an area to write.
    is_asked: bool = false,
    /// The grid of a container with no item in flow, which the passes do not
    /// arrange.
    empty_grid: grid.Layout = .empty,

    pub fn deinit(scratch: *Scratch, gpa: Allocator) void {
        scratch.areas.deinit(gpa);
        scratch.sizes.deinit(gpa);
        scratch.empty_grid.deinit(gpa);
        scratch.* = undefined;
    }
};

/// Lists in the tape's layout scratch the elements of `scratch.outs` whose
/// placement gives them an area of a grid container, and links each from its
/// container's record, where layout finds it for `mark`.
pub fn gather(scratch: *const position.Scratch, tape: *Tape) Allocator.Error!void {
    const areas = &tape.layout_scratch.?.grid_areas.areas;
    areas.clearRetainingCapacity();
    for (tape.grids.items) |*record| record.outs = Area.none;
    for (scratch.outs.items) |n| {
        const own = find(tape, n) orelse continue;
        if (isAuto(own.column) and isAuto(own.row)) continue;
        const declared = scratch.positionOf(n);
        if (declared != .absolute and declared != .fixed) continue;
        const around = position.containerAround(scratch, tape, n, declared) orelse continue;
        const container = find(tape, around) orelse continue;
        if (container.template == null) continue;
        try areas.append(tape.layout_scratch.?.gpa, .{ .node = n, .column = own.column, .row = own.row, .next = container.outs });
        container.outs = @intCast(areas.items.len - 1);
    }
    if (areas.items.len != 0) tape.layout_scratch.?.grid_areas.is_asked = true;
}

/// Lists in the scratch of `tape`, which has a grid, the `relative` items whose
/// insets are a share of their area, as a layout of the whole tape starts.
pub fn gatherItems(tape: *const Tape) Allocator.Error!void {
    const scratch = &tape.layout_scratch.?.grid_areas;
    scratch.is_asked = false;
    scratch.sizes.clearRetainingCapacity();
    if (scratch.has_every_item) try gatherEveryItem(tape);
    const positions = tape.positionScratch() orelse return;
    for (positions.records.items) |*record| {
        if (record.position != .relative or record.node == 0) continue;
        const inset = &record.inset;
        const has_percent = inset.top == .percent or inset.right == .percent or inset.bottom == .percent or inset.left == .percent;
        if (!has_percent and position.rareLayoutOf(tape, record.node).lengths == Tape.RareLayout.none) continue;
        const container = find(tape, position.boxParent(tape, record.node)) orelse continue;
        if (container.template == null) continue;
        try scratch.sizes.put(tape.layout_scratch.?.gpa, tape.nodes.items(.key)[record.node], @splat(0));
        scratch.is_asked = true;
    }
}

noinline fn gatherEveryItem(tape: *const Tape) Allocator.Error!void {
    const scratch = &tape.layout_scratch.?.grid_areas;
    for (tape.nodes.items(.key)[1..], 1..) |key, n| {
        const container = find(tape, position.boxParent(tape, @intCast(n))) orelse continue;
        if (container.template != null) try scratch.sizes.put(tape.layout_scratch.?.gpa, key, @splat(0));
    }
    scratch.is_asked = scratch.sizes.count() != 0;
}

/// Writes the size of the area of each item that `gatherItems` listed among
/// `nodes`, the items of the grid that `layout` has arranged.
pub fn noteSizes(scratch: *Scratch, nodes: []const u32, layout: *const grid.Layout) void {
    if (scratch.sizes.count() == 0) return;
    for (nodes, 0..) |node, index| {
        const size = scratch.sizes.getPtr(scratch.keys[node]) orelse continue;
        size.* = .{ layout.areaWidth(index), layout.areaHeight(index) };
    }
}

/// The size of the area of item `n` along the columns and along the rows, or
/// null for an element that `gatherItems` did not list.
pub fn sizeOf(tape: *const Tape, n: u32) ?[2]f32 {
    const scratch = &tape.layout_scratch.?.grid_areas;
    if (scratch.sizes.count() == 0) return null;
    return scratch.sizes.get(tape.nodes.items(.key)[n]);
}

/// Writes where the areas linked from `first` lie along `axis` in the grid
/// that `layout` has arranged there. `subgrid` is the item that is their
/// container, or null when it is the container of the grid itself.
pub fn mark(areas: []Area, first: u32, layout: *const grid.Layout, items: []const grid.Item, subgrid: ?usize, axis: grid.Axis) void {
    var at = first;
    while (at != Area.none) : (at = areas[at].next) {
        const area = &areas[at];
        const placement = switch (axis) {
            .horizontal => area.column,
            .vertical => area.row,
        };
        area.edges[@backingInt(axis)] = layout.edgesOut(items, subgrid, axis, placement);
        area.is_marked = true;
    }
}

/// Moves the edges down of the areas linked from `first` that go by a row, which
/// the cut into columns took from `natural` to `placed`, each a top and a bottom
/// in the content box. The rows come from the top down.
pub fn moveRow(areas: []Area, first: u32, natural: [2]f32, placed: [2]f32) void {
    const tolerance = 0.01;
    var at = first;
    while (at != Area.none) : (at = areas[at].next) {
        const area = &areas[at];
        for (area.edges[1], &area.broken, 0..) |edge, *moved, side| {
            const y = edge orelse continue;
            // The top of a row starts an area, and does not end one.
            if (if (side == 0) y < natural[0] - tolerance else y <= natural[0] + tolerance) continue;
            const is_past = y > natural[0] + tolerance and y >= natural[1] - tolerance;
            moved.* = if (is_past) y + placed[1] - natural[1] else y + placed[0] - natural[0];
        }
    }
}

/// Writes where the area of element `n` lies when no pass has, since its
/// container holds no item in flow: its grid is then as large as its tracks
/// alone, in the content box that layout has given it.
pub fn markEmpty(positions: *const position.Scratch, tape: *Tape, n: u32) Allocator.Error!void {
    const scratch = &tape.layout_scratch.?.grid_areas;
    const found = std.sort.binarySearch(Area, scratch.areas.items, n, order) orelse return;
    if (scratch.areas.items[found].is_marked) return;
    const around = position.containerAround(positions, tape, n, positions.positionOf(n)).?;
    const record = find(tape, around).?;
    const rect = tape.nodes.items(.rect)[around];
    const padding = tape.nodes.items(.layout)[around].padding;
    var sizes: [2]f32 = .{ @max(rect.w - padding.left - padding.right, 0), @max(rect.h - padding.top - padding.bottom, 0) };
    if (position.turnedFlows(tape)) |turned| {
        if (turned.modes.items[around].isOrthogonal(turned.frame)) std.mem.swap(f32, &sizes[0], &sizes[1]);
    }
    const gpa = tape.layout_scratch.?.gpa;
    const layout = &scratch.empty_grid;
    layout.is_reversed = .{ position.rareLayoutOf(tape, around).is_rtl, false };
    _ = try layout.place(gpa, record.template.?, &.{}, .{ .definite(sizes[0]), .definite(sizes[1]) });
    for ([2]grid.Axis{ .horizontal, .vertical }, sizes) |axis, size| {
        _ = try layout.sizeTracks(gpa, axis, record.template.?, &.{}, .definite(size));
        try layout.arrange(gpa, axis, record.template.?, &.{}, size);
        mark(scratch.areas.items, record.outs, layout, &.{}, null, axis);
    }
}

/// The containing block of element `n`, whose containing block a grid
/// container with these boxes may make: its area, or `padding_box` when it
/// has none. `areas` is sorted by element. Its edges are on the device pixels
/// of `scale`, as those of an item in flow are, so that a box as large as its
/// area meets the next. `halves` is `layout.halvesOf` its flow.
pub fn containingBlock(areas: []const Area, n: u32, padding_box: Rect, content_box: Rect, scale: f32, halves: [2]f32) Rect {
    const found = std.sort.binarySearch(Area, areas, n, order) orelse return padding_box;
    const edges = areas[found].edges;
    const down: [2]?f32 = .{ areas[found].broken[0] orelse edges[1][0], areas[found].broken[1] orelse edges[1][1] };
    const left = if (edges[0][0]) |x| snapped(content_box.x + x, scale, halves[0]) else padding_box.x;
    const right = if (edges[0][1]) |x| snapped(content_box.x + x, scale, halves[0]) else padding_box.x + padding_box.w;
    const top = if (down[0]) |y| snapped(content_box.y + y, scale, halves[1]) else padding_box.y;
    const bottom = if (down[1]) |y| snapped(content_box.y + y, scale, halves[1]) else padding_box.y + padding_box.h;
    return .{ .x = left, .y = top, .w = @max(right - left, 0), .h = @max(bottom - top, 0) };
}

fn snapped(edge: f32, scale: f32, half: f32) f32 {
    return @floor(edge * scale + half) / scale;
}

fn order(n: u32, area: Area) std.math.Order {
    return std.math.order(n, area.node);
}

/// The static position of element `n`, which has a margin box of `outer`, a
/// child of the grid container `parent` with `template`: where the only item
/// of a grid would go whose one area is the container's content box
/// (css-grid-2 §9.2).
pub fn staticPosition(tape: *const Tape, n: u32, parent: u32, template: *const grid.Template, content_box: Rect, outer: geometry.Size) Point {
    const own = position.rareLayoutOf(tape, n);
    const justify = justifySelf(tape, n);
    var ways: [2]alignment.Way = .{ position.wayIn(tape, parent, n), position.wayDown(tape, parent, n) };
    if (template.lanes) |lanes| {
        @branchHint(.unlikely);
        const stacking = @backingInt(template.stackingAxis(find(tape, parent).?.subgrid).?);
        ways[stacking].is_flow_reversed = lanes.is_fill_reversed;
        ways[1 - stacking].is_flow_reversed = lanes.is_track_reversed;
    }
    const across = alignment.ofItem(if (justify == .auto) alignment.alone(template.justify_items) else justify, ways[0]);
    const down = alignment.ofItem(alignment.alone(if (own.align_self == .auto) template.align_items else alignment.inGrid(own.align_self)), ways[1]);
    return .{
        .x = content_box.x + across.offset(content_box.w - outer.w),
        .y = content_box.y + down.offset(content_box.h - outer.h),
    };
}

/// The `justify-self` of element `n`, which is out of flow.
pub fn justifySelf(tape: *const Tape, n: u32) grid.SelfAlignment {
    return alignment.alone((find(tape, n) orelse return .auto).justify_self);
}

/// The alignment across that element `n`, out of flow, has at its static
/// position in block container `parent`: its own, or the `justify-items` of
/// `parent` (css-align-3 §6.1).
pub fn staticJustify(tape: *const Tape, n: u32, parent: u32) grid.SelfAlignment {
    const own = justifySelf(tape, n);
    if (own != .auto) return own;
    return alignment.alone((find(tape, parent) orelse return .auto).justify_items);
}

/// The template of element `n` when it is a grid container.
pub fn templateOf(tape: *const Tape, n: u32) ?*const grid.Template {
    return (find(tape, n) orelse return null).template;
}

fn find(tape: *const Tape, n: u32) ?*Tape.Grid {
    const found = std.sort.binarySearch(Tape.Grid, tape.grids.items, n, orderGrid) orelse return null;
    return &tape.grids.items[found];
}

fn orderGrid(n: u32, record: Tape.Grid) std.math.Order {
    return std.math.order(n, record.node);
}

fn isAuto(placement: grid.Placement) bool {
    return placement.start == .auto and placement.end == .auto;
}

const testing = std.testing;
const TestWindow = @import("../testing.zig").Window;
const Ui = @import("../Ui.zig");

/// The window of the tests, 200 wide and 100 high.
const small: TestWindow.Options = .{ .size = .{ .w = 200, .h = 100 } };

const fill_inset: style.Inset = .{ .top = .zero, .right = .zero, .bottom = .zero, .left = .zero };

/// Checks the rectangles of the elements of the window's root view after its
/// root, in declaration order.
fn expectRects(window: *TestWindow, expected: []const Rect) !void {
    const tape = &window.core.views.items(.tape)[0];
    try testing.expectEqualSlices(Rect, expected, tape.nodes.items(.rect)[1..]);
}

/// A grid of two columns and two rows inside a padding of 5, with a gap of
/// 10, and boxes out of flow that fill what their placement gives them.
const Areas = struct {
    pub const Props = struct { has_item: bool };

    const template: grid.Template = .{
        .columns = &.{ .{ .track = .fixed(30) }, .{ .track = .fixed(40) } },
        .rows = &.{ .{ .track = .fixed(20) }, .{ .track = .fixed(10) } },
        .column_gap = .{ .fixed = 10 },
    };

    pub fn render(_: *Areas, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const container = ui.open(.{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 60 }, .padding = .all(5), .position = .relative, .grid = &template });
        defer ui.close(container);
        if (props.has_item) ui.close(ui.open(.{ .grid_column = &.at(1) }));
        const placements = [_][2]grid.Placement{
            .{ .lines(2, 3), .lines(1, 3) },
            .{ .at(2), .{} },
            .{ .{ .end = .{ .nth = .{ .index = 2 } } }, .lines(1, 7) },
            .{ .{ .start = .{ .span = .{ .count = 2 } }, .end = .{ .nth = .{ .index = 3 } } }, .at(3) },
        };
        for (placements) |placement| {
            ui.close(ui.open(.{ .position = .absolute, .inset = &fill_inset, .grid_column = &placement[0], .grid_row = &placement[1] }));
        }
    }
};

test "a box out of flow takes the grid area its placement gives it, whose edge is the padding edge where a line is auto or not of the grid (css-grid-2 9.1)" {
    const areas = [_]Rect{
        .{ .x = 45, .y = 5, .w = 40, .h = 30 },
        .{ .x = 45, .y = 0, .w = 55, .h = 60 },
        .{ .x = 0, .y = 5, .w = 35, .h = 55 },
        .{ .x = 5, .y = 35, .w = 80, .h = 25 },
    };
    const container: Rect = .{ .w = 100, .h = 60 };
    var window: TestWindow = try .init(testing.allocator, testing.io, Areas, .{ .has_item = true }, small);
    defer window.deinit();
    try window.frame();
    try expectRects(&window, &(.{ container, Rect{ .x = 5, .y = 5, .w = 30, .h = 20 } } ++ areas));

    // A grid that holds no item in flow has the same lines.
    var empty: TestWindow = try .init(testing.allocator, testing.io, Areas, .{ .has_item = false }, small);
    defer empty.deinit();
    try empty.frame();
    try expectRects(&empty, &(.{container} ++ areas));
}

/// A grid whose children out of flow have no inset, in the grid itself or in
/// a box around it that makes their containing block.
const Static = struct {
    pub const Props = struct { is_container: bool };

    const template: grid.Template = .{ .columns = &.{ .{ .track = .fixed(30) }, .{ .track = .fixed(40) } }, .justify_items = .center, .align_items = .end };

    pub fn render(_: *Static, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .position = .relative });
        defer ui.close(root);
        const container = ui.open(.{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 60 }, .padding = .all(5), .position = if (props.is_container) .relative else .static, .grid = &template });
        defer ui.close(container);
        const out: style.Box = .{ .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 }, .position = .absolute };
        var placed = out;
        placed.grid_column = &.at(2);
        ui.close(ui.open(placed));
        placed.justify_self = .last_baseline;
        placed.align_self = .start;
        ui.close(ui.open(placed));
    }
};

test "a child out of flow of a grid stands as the only item of the content box, or of its area where the grid makes its containing block (css-grid-2 9.2)" {
    const container: Rect = .{ .w = 100, .h = 60 };
    var inside: TestWindow = try .init(testing.allocator, testing.io, Static, .{ .is_container = false }, small);
    defer inside.deinit();
    try inside.frame();
    try expectRects(&inside, &.{ container, .{ .x = 45, .y = 45, .w = 10, .h = 10 }, .{ .x = 85, .y = 5, .w = 10, .h = 10 } });

    // The second column runs from 35 to the padding edge, and the rows are
    // `auto`, so the area is as high as the padding box. Its edges land on
    // device pixels.
    var against: TestWindow = try .init(testing.allocator, testing.io, Static, .{ .is_container = true }, small);
    defer against.deinit();
    try against.frame();
    try expectRects(&against, &.{ container, .{ .x = 63, .y = 50, .w = 10, .h = 10 }, .{ .x = 90, .y = 0, .w = 10, .h = 10 } });
}

/// A subgrid of the columns of the grid it is in, with a gap of its own and
/// a padding, and a box out of flow in one of its columns.
const Sub = struct {
    pub const Props = struct {};

    const outer: grid.Template = .{ .columns = &.{ .{ .track = .fixed(20) }, .{ .track = .fixed(40) }, .{ .track = .fixed(40) } }, .column_gap = .{ .fixed = 10 } };
    const inner: grid.Template = .{ .column_gap = .{ .fixed = 4 }, .rows = &.{.{ .track = .fixed(30) }} };

    pub fn render(_: *Sub, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .{ .fixed = 120 }, .height = .fill, .grid = &outer });
        defer ui.close(root);
        const container = ui.open(.{ .padding = .all(3), .position = .relative, .grid = &inner, .subgrid = .{ .columns = true }, .grid_column = &.lines(2, 4) });
        defer ui.close(container);
        for ([_]grid.Placement{ .at(1), .lines(2, 3) }) |placement| {
            ui.close(ui.open(.{ .position = .absolute, .inset = &fill_inset, .grid_column = &placement, .grid_row = &.lines(1, 2) }));
        }
    }
};

test "a box out of flow in a subgrid takes the tracks of the grid that sizes them, with the subgrid's own gutters between (css-grid-2 9.1)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Sub, .{}, small);
    defer window.deinit();
    try window.frame();
    try expectRects(&window, &.{
        .{ .x = 30, .y = 0, .w = 90, .h = 100 },
        .{ .x = 33, .y = 3, .w = 87, .h = 30 },
        .{ .x = 77, .y = 3, .w = 40, .h = 30 },
    });
}
