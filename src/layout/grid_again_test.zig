//! Tests that a grid's layout gives what a new one gives, whatever it laid out
//! before, by grids that a seed draws.

const std = @import("std");
const testing = std.testing;
const grid = @import("grid.zig");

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

const alignments = [_]grid.SelfAlignment{ .auto, .auto, .start, .end, .center };

const lengths = [_]grid.Length{ .auto, .auto, .auto, .{ .fixed = 30 }, .{ .percent = 0.5 } };

const spaces = [_]grid.Space{ .max_content, .min_content, .definite(100), .definite(300) };

const Case = struct {
    template: grid.Template,
    items: [5]grid.Item,
    sizes: [5][2]f32,
    len: usize,
    spaces: [2]grid.Space,

    fn draw(random: std.Random) Case {
        var case: Case = .{
            .template = .{
                .columns = pick(random, []const grid.TrackPart, &track_lists),
                .rows = pick(random, []const grid.TrackPart, &track_lists),
                .is_dense = random.boolean(),
                .flow = random.enumValue(grid.Flow),
                .column_gap = pick(random, grid.Length, &.{ .zero, .{ .fixed = 5 }, .{ .percent = 0.1 } }),
                .row_gap = pick(random, grid.Length, &.{ .zero, .{ .fixed = 5 }, .{ .percent = 0.1 } }),
                .lanes = if (random.boolean()) .{
                    .direction = random.enumValue(grid.Lanes.Direction),
                    .is_fill_reversed = random.boolean(),
                    .is_track_reversed = random.boolean(),
                    .is_dense = random.boolean(),
                    .tolerance = pick(random, grid.Length, &.{ .zero, .{ .fixed = 16 }, .{ .percent = 0.1 } }),
                } else null,
            },
            .items = @splat(.{}),
            .sizes = undefined,
            .len = random.uintAtMost(usize, 5),
            .spaces = .{ pick(random, grid.Space, &spaces), pick(random, grid.Space, &spaces) },
        };
        for (&case.items, &case.sizes) |*item, *size| {
            item.column = pick(random, grid.Placement, &placements);
            item.row = pick(random, grid.Placement, &placements);
            item.align_self = pick(random, grid.SelfAlignment, &alignments);
            item.justify_self = pick(random, grid.SelfAlignment, &alignments);
            item.width = pick(random, grid.Length, &lengths);
            item.height = pick(random, grid.Length, &lengths);
            size.* = .{ @floatFromInt(random.uintAtMost(u32, 6) * 10), @floatFromInt(random.uintAtMost(u32, 6) * 10) };
        }
        return case;
    }

    fn layOut(case: *const Case, layout: *grid.Layout) !void {
        _ = try layout.layOut(testing.allocator, &case.template, case.items[0..case.len], case.spaces, Boxes{ .sizes = &case.sizes });
    }
};

fn pick(random: std.Random, T: type, from: []const T) T {
    return from[random.uintLessThan(usize, from.len)];
}

test "a grid laid out after any other goes where a new one does" {
    var prng: std.Random.DefaultPrng = .init(0);
    const random = prng.random();
    var used: grid.Layout = .empty;
    defer used.deinit(testing.allocator);
    var before: Case = undefined;
    for (0..2000) |round| {
        const case: Case = .draw(random);
        try case.layOut(&used);
        var new: grid.Layout = .empty;
        defer new.deinit(testing.allocator);
        try case.layOut(&new);
        for (0..case.len) |item| {
            errdefer std.debug.print("round {d}, item {d}: {any}\nafter {any}\n", .{ round, item, case, before });
            try testing.expectEqual(new.itemRect(item), used.itemRect(item));
        }
        before = case;
    }
}
