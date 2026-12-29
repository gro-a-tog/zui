//! Tests that the shape of the pointer follows what a press would select from,
//! over trees of elements that overlap, scroll, turn and mount views.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const hit = @import("../hit.zig");
const pointed = @import("pointed.zig");
const selection = @import("../selection.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const TestWindow = @import("../testing.zig").Window;
const Ui = @import("../Ui.zig");
const Core = @import("../Window.zig");
const Point = geometry.Point;

const look: style.Text = .{ .size = 20, .line_height = 20 };

const sheet =
    \\.off { user-select: none } .on { user-select: text } .whole { user-select: all }
    \\.raised { position: relative; z-index: 1 } .lowered { position: relative; z-index: -1 }
    \\.over { position: absolute; left: 10px; top: 15px } .stuck { position: sticky; top: 0 }
    \\.beside { margin-top: -20px } .faded { opacity: 0.5 }
    \\.turned { transform: perspective(300px) rotateY(20deg) } .moved { transform: translateX(15px) }
    \\.cut { overflow: hidden; height: 30px } .columns { columns: 2; column-gap: 10px }
    \\.hidden { visibility: hidden } .shown { visibility: visible }
;
const classes = [_][]const u8{ "off", "on", "whole", "raised", "lowered", "over", "stuck", "beside", "faded", "turned", "moved", "cut", "columns", "hidden", "shown", "plain" };

/// A tree that `seed` picks.
const Random = struct {
    pub const Props = struct { seed: u64, depth: u32 = 0 };

    pub fn render(_: *Random, ui: *Ui, props: Props) !void {
        var prng: std.Random.DefaultPrng = .init(props.seed);
        const pick = prng.random();
        const root = ui.open(.{ .width = .fill, .height = if (props.depth == 0) .fill else .auto });
        defer ui.close(root);
        for (0..pick.intRangeAtMost(u32, 1, 3)) |_| add(ui, pick, props.depth + 1);
    }

    fn add(ui: *Ui, pick: std.Random, depth: u32) void {
        if (depth > 5) return ui.write("deep", look);
        const class: Tape.Class = .fromName(classes[pick.uintLessThan(usize, classes.len)]);
        switch (pick.uintLessThan(u32, 8)) {
            0 => ui.write("some words", look),
            1 => _ = ui.mount(Random, .{ .seed = pick.int(u64), .depth = depth }, .{ .id = .index(pick.int(u32)), .width = .fill }),
            2 => {
                const p = ui.openParagraph(.{ .width = .fill, .classes = &.{class} }, .{});
                defer ui.closeParagraph(p);
                ui.write("a line of words ", look);
                const box = ui.open(.{ .display = if (pick.boolean()) .@"inline" else .inline_block, .padding = .all(5), .classes = &.{.fromName(if (pick.boolean()) "off" else "plain")} });
                ui.write("within", look);
                ui.close(box);
                ui.write(" and more", look);
            },
            3 => {
                const list = ui.scroll(.{ .id = .index(pick.int(u32)), .width = .fill, .height = .{ .fixed = 50 }, .classes = &.{.named("list")} });
                defer ui.close(list);
                for (0..3) |_| add(ui, pick, depth + 1);
            },
            4 => {
                const box = ui.open(.{ .clickable = pick.boolean(), .padding = .all(5) });
                defer ui.close(box);
                if (pick.boolean()) ui.styleUserSelect(if (pick.boolean()) .none else .text);
                ui.write("label", look);
            },
            else => {
                const box = ui.open(.{ .padding = .all(5), .direction = if (pick.boolean()) .row else .column, .classes = &.{class} });
                defer ui.close(box);
                for (0..pick.intRangeAtMost(u32, 1, 3)) |_| add(ui, pick, depth + 1);
            },
        }
    }
};

/// The element that a press at a point selects from.
const Pressed = struct {
    element: hit.Element,
    /// Whether the point is on the element, and not beside it.
    is_inside: bool,

    fn at(core: *Core, point: Point) !?Pressed {
        core.selection.last_press = null;
        try selection.press(core, point, false);
        const target = core.selection.gestures[0].press.target orelse return null;
        for (core.views.items(.tape), 0..) |*tape, view| {
            for (tape.nodes.items(.key), 0..) |key, node| {
                if (key == target.element) return .{ .element = .{ .view = @intCast(view), .node = @intCast(node) }, .is_inside = target.is_inside };
            }
        }
        return null;
    }

    /// Whether the box that led the press to the element is one that
    /// `hit.findAll` passes over, since its view shows nothing at the point
    /// and is mounted elsewhere.
    fn isPassedOver(pressed: Pressed, core: *const Core, point: Point) bool {
        const views = core.columns;
        var holder = pressed.element;
        while (!hit.PointIn.of(core, holder.view, point).isOnBox(holder.node)) {
            const parent = views.items(.tape)[holder.view].nodes.items(.parent)[holder.node];
            if (parent != holder.node) {
                holder.node = parent;
                continue;
            }
            const mounted = holder.view;
            if (mounted == Core.root) return false;
            holder = .{ .view = views.items(.parent)[mounted], .node = views.items(.slot)[mounted] };
        }
        for (core.selection.under.items) |under| if (std.meta.eql(under, holder)) return false;
        return true;
    }
};

test "the pointer finds a text where a press selects from it, and no other" {
    const gpa = testing.allocator;
    var found: u32 = 0;
    var passed_over: u32 = 0;
    for (0..400) |seed| {
        var window: TestWindow = try .init(gpa, testing.io, Random, .{ .seed = seed }, .{ .size = .{ .w = 200, .h = 200 }, .sheet = sheet });
        defer window.deinit();
        try window.frame();
        const core = &window.core;
        for (core.views.items(.tape), 0..) |*tape, view| for (tape.clips.items, 0..) |clip, i| {
            _ = core.scrollTo(@intCast(view), @intCast(i), .{ .x = 0, .y = @min(clip.limit().y, 25) });
        };
        try window.frame();
        for (0..20) |y| for (0..20) |x| {
            const point: Point = .{ .x = 3 + (10 * @as(f32, @floatFromInt(x))), .y = 7 + (10 * @as(f32, @floatFromInt(y))) };
            errdefer std.debug.print("seed {d} at {d},{d}\n", .{ seed, point.x, point.y });
            const pressed = try Pressed.at(core, point);
            const expected = if (pressed) |press| press.is_inside and try pointed.isOnLineOf(core, &window.text, press.element, point) else false;
            const is_on_line = try pointed.isOnLine(core, &window.text, point);
            found += @intFromBool(expected);
            if (is_on_line != expected and pressed != null and pressed.?.isPassedOver(core, point)) {
                passed_over += 1;
                continue;
            }
            try testing.expectEqual(expected, is_on_line);
        };
    }
    try testing.expect(found > 10_000);
    try testing.expect(passed_over < 20);
}

test "the shape over a text waits for the frame that a window has work for" {
    const Line = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const page = ui.open(.{ .width = .fill, .height = .fill });
            defer ui.close(page);
            ui.write("words", look);
        }
    };

    var window: TestWindow = try .init(testing.allocator, testing.io, Line, .{}, .{ .size = .{ .w = 100, .h = 100 } });
    defer window.deinit();
    try window.frame();
    try window.dispatch(.{ .pointer_move = .{ .x = 90, .y = 90 } });
    try testing.expectEqual(.default, window.cursor());
    window.invalidate();
    try window.dispatch(.{ .pointer_move = .{ .x = 5, .y = 10 } });
    try testing.expectEqual(.default, window.cursor());
    try window.frame();
    try testing.expectEqual(.text, window.cursor());
    // Nothing waits, so a move finds the edge of the text at once.
    try window.dispatch(.{ .pointer_move = .{ .x = 90, .y = 90 } });
    try testing.expectEqual(.default, window.cursor());
}
