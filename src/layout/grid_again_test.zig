//! Tests that a grid's layout gives what a new one gives, whatever it laid out
//! before, by grids that a seed draws.

const std = @import("std");
const testing = std.testing;
const grid = @import("grid.zig");
const grid_lanes = @import("grid_lanes.zig");

/// Items whose content is a box of a width and a height.
const Boxes = struct {
    sizes: []const [2]f32,

    pub fn width(boxes: Boxes, item: usize, _: grid.Intrinsic, _: ?f32) error{}!f32 {
        return boxes.sizes[item][0];
    }

    pub fn height(boxes: Boxes, item: usize, _: f32) error{}!f32 {
        return boxes.sizes[item][1];
    }
};

const track_lists = [_][]const grid.TrackPart{
    &.{},
    &.{.{ .track = .fixed(50) }},
    &.{ .{ .track = .fixed(50) }, .{ .track = .auto }, .{ .track = .fixed(20) } },
    &.{ .{ .repeat = .{ .count = .{ .times = 4 }, .parts = &.{.{ .track = .fixed(50) }} } }, .{ .track = .fixed(15) } },
    &.{.{ .repeat = .{ .count = .auto_fill, .parts = &.{.{ .track = .auto }} } }},
    &.{.{ .repeat = .{ .count = .auto_fit, .parts = &.{.{ .track = .fixed(40) }} } }},
    &.{ .{ .track = .min_content }, .{ .track = .auto } },
};

const placements = [_]grid.Placement{ .{}, .{}, .{}, .at(1), .at(3), .span(2), .span(4), .lines(1, 3), .lines(2, 3) };

const alignments = [_]grid.SelfAlignment{ .auto, .auto, .start, .end, .center, .baseline, .last_baseline };

const lengths = [_]grid.Length{ .auto, .auto, .auto, .{ .fixed = 30 }, .{ .percent = 0.5 } };

const spaces = [_]grid.Space{ .max_content, .min_content, .definite(100), .definite(300) };

const gaps = [_]grid.Length{ .zero, .{ .fixed = 5 }, .{ .percent = 0.1 } };

fn drawTemplate(random: std.Random) grid.Template {
    return .{
        .columns = pick(random, []const grid.TrackPart, &track_lists),
        .rows = pick(random, []const grid.TrackPart, &track_lists),
        .is_dense = random.boolean(),
        .flow = random.enumValue(grid.Flow),
        .column_gap = pick(random, grid.Length, &gaps),
        .row_gap = pick(random, grid.Length, &gaps),
        .lanes = if (random.boolean()) .{
            .direction = random.enumValue(grid.Lanes.Direction),
            .is_fill_reversed = random.boolean(),
            .is_track_reversed = random.boolean(),
            .is_dense = random.boolean(),
            .tolerance = pick(random, grid.Length, &.{ .zero, .{ .fixed = 16 }, .{ .percent = 0.1 } }),
        } else null,
    };
}

/// A grid of some items. Those from the first on that `subgrids` names are
/// subgrids, each in the one before it.
const Case = struct {
    template: grid.Template,
    items: [6]grid.Item,
    sizes: [6][2]f32,
    len: usize,
    subgrids: [2]grid.Subgrid,
    depth: usize,
    spaces: [2]grid.Space,

    fn draw(random: std.Random) Case {
        var case: Case = .{
            .template = drawTemplate(random),
            .items = @splat(.{}),
            .sizes = undefined,
            .len = random.uintAtMost(usize, 6),
            .subgrids = @splat(.{}),
            .depth = 0,
            .spaces = .{ pick(random, grid.Space, &spaces), pick(random, grid.Space, &spaces) },
        };
        for (&case.items, &case.sizes) |*item, *size| {
            item.column = pick(random, grid.Placement, &placements);
            item.row = pick(random, grid.Placement, &placements);
            item.align_self = pick(random, grid.SelfAlignment, &alignments);
            item.justify_self = pick(random, grid.SelfAlignment, &alignments);
            item.may_share_columns = mayShare(item);
            item.width = pick(random, grid.Length, &lengths);
            item.height = pick(random, grid.Length, &lengths);
            size.* = .{ @floatFromInt(random.uintAtMost(u32, 6) * 10), @floatFromInt(random.uintAtMost(u32, 6) * 10) };
        }
        case.depth = random.uintAtMost(usize, @min(case.subgrids.len, case.len));
        var most: u32 = @intCast(case.len);
        for (case.subgrids[0..case.depth], 0..) |*subgrid, at| {
            most = random.intRangeAtMost(u32, @intCast(case.depth - at - 1), most - 1);
            subgrid.* = .{ .template = drawTemplate(random), .columns = random.boolean(), .rows = random.boolean(), .count = most };
            if (!subgrid.columns) subgrid.rows = true;
        }
        return case;
    }

    /// Takes one part of `other`, as a program that runs changes one thing.
    fn change(case: *Case, random: std.Random, other: *const Case) void {
        const at = random.uintLessThan(usize, case.items.len);
        const nested = random.uintLessThan(usize, case.subgrids.len);
        const template = if (random.boolean()) &case.template else &case.subgrids[nested].template;
        switch (random.uintLessThan(u32, 8)) {
            0 => case.sizes[at] = other.sizes[at],
            1 => case.items[at] = other.items[at],
            2 => case.items[at].justify_self = other.items[at].justify_self,
            3 => case.items[at].align_self = other.items[at].align_self,
            4 => case.spaces = other.spaces,
            5 => template.lanes = other.template.lanes,
            6 => template.* = other.template,
            7 => {
                case.subgrids[nested].columns = !case.subgrids[nested].columns;
                if (!case.subgrids[nested].columns) case.subgrids[nested].rows = true;
            },
            else => unreachable,
        }
        case.items[at].may_share_columns = mayShare(&case.items[at]);
    }

    fn layOut(case: *const Case, layout: *grid.Layout) !void {
        var items = case.items;
        var subgrids = case.subgrids;
        var stacking = case.template.stackingAxis(.{});
        for (subgrids[0..case.depth], items[0..case.depth]) |*subgrid, *item| {
            stacking = grid_lanes.join(subgrid, stacking);
            item.subgrid = subgrid;
        }
        _ = try layout.layOut(testing.allocator, &case.template, items[0..case.len], case.spaces, Boxes{ .sizes = &case.sizes });
    }
};

fn mayShare(item: *const grid.Item) bool {
    return item.justify_self == .baseline or item.justify_self == .last_baseline;
}

fn pick(random: std.Random, T: type, from: []const T) T {
    return from[random.uintLessThan(usize, from.len)];
}

test "a grid laid out after any other goes where a new one does" {
    var prng: std.Random.DefaultPrng = .init(0);
    const random = prng.random();
    var used: grid.Layout = .empty;
    defer used.deinit(testing.allocator);
    var before: Case = .draw(random);
    for (0..6000) |round| {
        var case: Case = .draw(random);
        if (random.boolean()) {
            const other = case;
            case = before;
            case.change(random, &other);
        }
        var new: grid.Layout = .empty;
        defer new.deinit(testing.allocator);
        try case.layOut(&new);
        try case.layOut(&used);
        for (0..case.len) |item| {
            errdefer std.debug.print("round {d}, item {d}: {any}\nafter {any}\n", .{ round, item, case, before });
            try testing.expectEqual(new.itemRect(item), used.itemRect(item));
        }
        before = case;
    }
}
