//! What `content`, the counters and the times of motions measure of their
//! element, as tests that open a window styled by a sheet.

const std = @import("std");
const testing = std.testing;
const animation = @import("../../animation.zig");
const style = @import("../../style.zig");
const text = @import("../../text.zig");
const Tape = @import("../../Tape.zig");
const Ui = @import("../../Ui.zig");
const Core = @import("../../Window.zig");
const Harness = @import("../../testing/Harness.zig");
const TestWindow = @import("../../testing.zig").Window;
const examples = @import("examples.zig");
const Element = examples.Element;
const classes = examples.classes;

/// The second of three elements of a container half as wide as the window.
const page: Element = .{ .children = &.{.{ .box = .{ .classes = classes(&.{"around"}) }, .children = &.{
    .{ .box = .{ .classes = classes(&.{"side"}) } },
    .{ .box = .{ .id = .named("item"), .classes = classes(&.{"item"}) }, .children = &.{
        .{ .box = .{ .id = .named("inner"), .classes = classes(&.{"inner"}) } },
    } },
    .{ .box = .{ .classes = classes(&.{"side"}) } },
} }} };

const around = ".around { container-type: inline-size; width: 50vw; font-size: 9px } ";

/// The text that `::before` shows of the element `id`.
fn shown(window: anytype, id: Tape.Id) []const u8 {
    const tape = &window.core.views.items(.tape)[Core.root];
    const nodes = tape.nodes.slice();
    const box = Tape.generatedBoxes(nodes, examples.find(window, id))[0].?;
    return tape.textBytes(tape.texts.items[nodes.items(.payload)[box + 1]]);
}

/// The first picture that paints in the element `id` or in a box of it.
fn pictureOf(window: anytype, id: Tape.Id) ?style.paint.Image {
    const tape = &window.core.views.items(.tape)[Core.root];
    const node = examples.find(window, id);
    for (node..tape.nodes.items(.end)[node]) |n| {
        const found = tape.decorOf(@intCast(n)) orelse continue;
        for (tape.decors.items[found].effect.backgrounds) |layer| if (layer.image != .none) return layer.image;
    }
    return null;
}

/// The motions of the element `id`.
fn motionsOf(window: anytype, id: Tape.Id) ?animation.Declared {
    const node = examples.find(window, id);
    return for (window.core.styles.?.motionsOf(Core.root)) |found| {
        if (found.node == node) break found;
    } else null;
}

fn openPage(sheet: []const u8) !TestWindow {
    const source = try std.mem.concat(testing.allocator, u8, &.{ around, sheet });
    defer testing.allocator.free(source);
    return examples.open(&page, source);
}

test "a counter counts by what its element measures, and again with no body run when that changes" {
    for ([_]struct { []const u8, []const u8, []const u8 }{
        // Its container is 600px wide and then 400px.
        .{ ".item { counter-reset: n calc(10 + sign(2cqw - 10px) * 5) } .item::before { content: counter(n) }", "15", "5" },
        .{ ".item { counter-reset: n; counter-increment: n calc(10 + sign(2cqw - 10px) * 5) } .item::before { content: counter(n) }", "15", "5" },
        .{ ".item { counter-reset: n; counter-set: n calc(10 + sign(2cqw - 10px) * 5) } .item::before { content: counter(n) }", "15", "5" },
        .{ ".item { counter-reset: n calc(10 + sign(1vw - 10px) * 5) } .item::before { content: counter(n) }", "15", "5" },
        .{ ".item { --s: 2cqw; counter-reset: n calc(10 + sign(var(--s) - 10px) * 5) } .item::before { content: counter(n) }", "15", "5" },
        // The font of the element, not of what is around it.
        .{ ".item { font-size: 2cqw; counter-reset: n calc(10 + sign(1em - 10px) * 5) } .item::before { content: counter(n) }", "15", "5" },
        .{ ".item { font-size: 2cqw } .inner { counter-reset: n calc(10 + sign(1em - 10px) * 5) } .item::before { content: \"\" } .inner::before { content: counter(n) }", "15", "5" },
        // The font of the generated box.
        .{ ".item { counter-reset: n } .item::before { font-size: 2cqw; counter-increment: n calc(10 + sign(1em - 10px) * 5); content: counter(n) }", "15", "5" },
        .{ ".item { counter-reset: n sibling-index() m sibling-count() } .item::before { content: counter(n) counter(m) }", "23", "23" },
        // One of a wrong type leaves the declaration before it.
        .{ ".item { counter-reset: n 3; counter-reset: n 2em } .item::before { content: counter(n) }", "3", "3" },
        .{ ".item { counter-reset: n 3; counter-reset: n calc(1px * sibling-index()) } .item::before { content: counter(n) }", "3", "3" },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        var window = try openPage(case[0]);
        defer window.deinit();
        const id: Tape.Id = if (std.mem.find(u8, case[0], ".inner::before") != null) .named("inner") else .named("item");
        for ([_]f32{ 1200, 800, 1200 }, [_][]const u8{ case[1], case[2], case[1] }) |width, expected| {
            try window.resize(.{ .w = width, .h = 300 }, 1);
            try window.frame();
            try testing.expectEqual(0, window.core.stats.views_rendered);
            try testing.expectEqualStrings(expected, shown(&window, id));
        }
    }
}

test "each of two siblings under the same rules counts by its own font" {
    const siblings: Element = .{ .children = &.{.{ .box = .{ .classes = classes(&.{"around"}) }, .children = &.{
        .{ .box = .{ .id = .named("first"), .classes = classes(&.{"item"}) }, .children = &.{
            .{ .box = .{ .classes = classes(&.{"inner"}) } },
        } },
        .{ .box = .{ .id = .named("second"), .classes = classes(&.{"item"}) } },
    } }} };
    var window = try examples.open(&siblings, around ++
        ".item { font-size: 20px; counter-reset: n calc(10 + sign(1em - 10px) * 5) } .item::before { content: counter(n) } .inner { font-size: 1px }");
    defer window.deinit();
    try testing.expectEqualStrings("15", shown(&window, .named("first")));
    try testing.expectEqualStrings("15", shown(&window, .named("second")));
}

test "a counter has the window measure the font of its element" {
    for ([_][]const u8{
        ".item { font-family: monospace; counter-reset: n calc(10 + sign(1ch - 1px) * 5) }",
        ".item { font-family: monospace; --c: 1ch; counter-reset: n calc(10 + sign(var(--c) - 1px) * 5) }",
        ".item::before { font-family: monospace; counter-increment: n calc(10 + sign(1cap - 1px) * 5); content: counter(n) }",
    }) |sheet| {
        errdefer std.debug.print("{s}\n", .{sheet});
        var window = try openPage(sheet);
        defer window.deinit();
        const measured = window.core.styles.?.fonts.list.items;
        try testing.expectEqual(1, measured.len);
        try testing.expectEqual(text.Font{ .family = .mono }, measured[0].font);
        try testing.expect(measured[0].is_measured);
    }
}

test "a counter measures the glyphs and the zoom of its element" {
    for ([_]struct { []const u8, []const u8 }{
        .{ ".item { font-size: 100px; counter-reset: n calc(10 + sign(1ch - 20px) * 5) } .item::before { content: counter(n) }", "15" },
        .{ ".item { font-size: 10px; counter-reset: n calc(10 + sign(1ch - 20px) * 5) } .item::before { content: counter(n) }", "5" },
        .{ ".item { font-size: 15px; zoom: 2; counter-reset: n calc(10 + sign(1em - 20px) * 5) } .item::before { content: counter(n) }", "5" },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        var window = try openPage(case[0]);
        defer window.deinit();
        try testing.expectEqualStrings(case[1], shown(&window, .named("item")));
    }
}

test "a picture of content takes the lengths of its element, in it and in its place (css-content-3 §content-property)" {
    for ([_][2][]const u8{
        .{ ".item::before { font-size: 20px; content: linear-gradient(red 1em, blue 2em) }", ".item::before { content: linear-gradient(red 20px, blue 40px) }" },
        .{ ".item { font-size: 20px; content: linear-gradient(red 1em, blue 2em) }", ".item { content: linear-gradient(red 20px, blue 40px) }" },
        .{ ".item { font-size: 20px; content: linear-gradient(red calc(10px * sibling-index()), blue 2em) }", ".item { content: linear-gradient(red 20px, blue 40px) }" },
        .{ ".item { --g: linear-gradient(red 1em, blue 2em); font-size: 20px; content: var(--g) }", ".item { content: linear-gradient(red 20px, blue 40px) }" },
        .{ ".item { content: linear-gradient(red 20px, blue 40px); content: linear-gradient(red calc(1em * 1em), blue) }", ".item { content: linear-gradient(red 20px, blue 40px) }" },
    }) |pair| {
        errdefer std.debug.print("{s}\n", .{pair[0]});
        var measured = try openPage(pair[0]);
        defer measured.deinit();
        var plain = try openPage(pair[1]);
        defer plain.deinit();
        try testing.expectEqualDeep(pictureOf(&plain, .named("item")).?, pictureOf(&measured, .named("item")).?);
    }
}

test "the time and the count of a motion measure the element" {
    const grow = "@keyframes grow { to { width: 100px } } ";
    for ([_]struct { []const u8, [2]f64, [2]f64 }{
        .{ ".item { animation: grow 1s; animation-duration: calc(1s + sign(2cqw - 10px) * 500ms) }", .{ 1500, 0 }, .{ 500, 0 } },
        .{ ".item { font-size: 2cqw; animation: grow 1s; animation-delay: calc(1s + sign(1em - 10px) * 500ms) }", .{ 1000, 1500 }, .{ 1000, 500 } },
        .{ ".item { animation: grow calc(1s + sign(2cqw - 10px) * 500ms) 2s }", .{ 1500, 2000 }, .{ 500, 2000 } },
        .{ ".item { --s: 2cqw; animation: grow 1s; animation-delay: calc(1s + sign(var(--s) - 10px) * 500ms) }", .{ 1000, 1500 }, .{ 1000, 500 } },
        .{ ".item { animation: grow 1s 3s; animation-delay: calc(1px * sign(2cqw - 10px)) }", .{ 1000, 3000 }, .{ 1000, 3000 } },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        var buffer: [256]u8 = undefined;
        var window = try openPage(try std.mem.print(&buffer, "{s}{s}", .{ grow, case[0] }));
        defer window.deinit();
        for ([_]f32{ 1200, 800, 1200 }, [_][2]f64{ case[1], case[2], case[1] }) |width, expected| {
            try window.resize(.{ .w = width, .h = 300 }, 1);
            try window.frame();
            const run = motionsOf(&window, .named("item")).?.animation.?;
            for (expected, [_]std.Io.Duration{ run.duration, run.delay }) |ms, time| {
                try testing.expectApproxEqAbs(ms, @as(f64, @floatFromInt(time.nanoseconds)) / std.time.ns_per_ms, 0.001);
            }
        }
    }
}

const Pointed = struct {
    pub const Props = struct {};

    pub fn render(_: *Pointed, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .display = .block });
        defer ui.close(root);
        const box = ui.open(.{ .id = .named("item"), .classes = classes(&.{"item"}), .display = .block, .clickable = true });
        defer ui.close(box);
        ui.close(ui.open(.{ .width = .{ .fixed = 50 }, .height = .{ .fixed = 50 } }));
    }
};

test "a counter takes the font that a hover gives its element, with no body run" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Pointed, .{}, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.item { width: 40px; font-size: 5px; counter-reset: n calc(10 + sign(1em - 10px) * 5) }
        \\.item:hover { font-size: 20px }
        \\.item::before { content: counter(n) }
    });
    for ([_]bool{ false, true, false }) |is_hovered| {
        try driver.moveTo(if (is_hovered) .{ .x = 20, .y = 10 } else .{ .x = 300, .y = 200 });
        try harness.advance(.zero);
        try testing.expectEqualStrings(if (is_hovered) "15" else "5", shown(driver.window, .named("item")));
    }
}

test "a counter follows the font size of its element, or of its box, as that moves" {
    for ([_][]const u8{
        \\.item { width: 40px; font-size: 5px; transition: font-size 1s linear; counter-reset: n calc(10 + sign(1em - 10px) * 5) }
        \\.item:hover { font-size: 25px }
        \\.item::before { content: counter(n) }
        ,
        \\.item { width: 40px; counter-reset: n }
        \\.item::before { font-size: 5px; transition: font-size 1s linear; counter-increment: n calc(10 + sign(1em - 10px) * 5); content: counter(n) }
        \\.item:hover::before { font-size: 25px }
        ,
    }) |sheet| {
        errdefer std.debug.print("{s}\n", .{sheet});
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const driver = try harness.openWindow(Pointed, .{}, .{ .size = .{ .w = 320, .h = 240 }, .sheet = sheet });
        try driver.moveTo(.{ .x = 20, .y = 10 });
        try harness.advance(.zero);
        for ([_][]const u8{ "5", "15", "15" }) |expected| {
            try harness.advance(.fromMilliseconds(200));
            if (std.mem.eql(u8, expected, "15")) try harness.advance(.fromMilliseconds(400));
            try testing.expectEqualStrings(expected, shown(driver.window, .named("item")));
        }
    }
}

test "a picture of content follows the font size of its box, or of its element, as that moves" {
    for ([_][]const u8{
        \\.item { width: 40px }
        \\.item::before { font-size: 5px; transition: font-size 1s linear; content: linear-gradient(red calc(10px * sign(1em - 10px)), blue) }
        \\.item:hover::before { font-size: 25px }
        ,
        \\.item { font-size: 5px; transition: font-size 1s linear; content: linear-gradient(red calc(10px * sign(1em - 10px)), blue) }
        \\.item:hover { font-size: 25px }
        ,
    }) |sheet| {
        errdefer std.debug.print("{s}\n", .{sheet});
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const driver = try harness.openWindow(Pointed, .{}, .{ .size = .{ .w = 320, .h = 240 }, .sheet = sheet });
        try driver.moveTo(.{ .x = 20, .y = 10 });
        try harness.advance(.zero);
        for ([_][]const u8{ "-10px", "10px" }, [_]i64{ 200, 600 }) |start, ms| {
            try harness.advance(.fromMilliseconds(ms));
            var buffer: [128]u8 = undefined;
            var plain = try openPage(try std.mem.print(&buffer, ".item {{ content: linear-gradient(red {s}, blue) }}", .{start}));
            defer plain.deinit();
            try testing.expectEqualDeep(pictureOf(&plain, .named("item")).?, pictureOf(driver.window, .named("item")).?);
        }
    }
}

test "lengths that change without end keep the room of what they give bounded" {
    var window = try openPage(".item { counter-reset: n calc(round(2cqw, 1px) / 1px) } .item::before { content: counter(n) }");
    defer window.deinit();
    const styles = window.core.styles.?;
    styles.counters.limit = 8;
    for (0..64) |i| {
        try window.resize(.{ .w = @floatFromInt(1000 + 100 * i), .h = 300 }, 1);
        // The cascade forgets them after the run of a body.
        window.invalidate();
        try window.frame();
        var buffer: [16]u8 = undefined;
        try testing.expectEqualStrings(try std.mem.print(&buffer, "{d}", .{10 + i}), shown(&window, .named("item")));
        // A frame reads one for the width before it and one for its own.
        try testing.expect(styles.counters.substituted.count() <= 8 + 4);
        try testing.expect(styles.counters.ops.items.len < 16);
    }
}
