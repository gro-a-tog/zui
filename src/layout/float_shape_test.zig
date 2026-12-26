//! Tests of the lines beside a float with a shape (css-shapes-1), by where a
//! window of the testing backend puts the boxes on them.

const std = @import("std");
const testing = std.testing;
const Io = std.Io;
const Core = @import("../Window.zig");
const geometry = @import("../geometry.zig");
const image = @import("../image.zig");
const input = @import("../input.zig");
const Tape = @import("../Tape.zig");
const TestWindow = @import("../testing.zig").Window;
const Ui = @import("../Ui.zig");

/// A block container that holds a float and then a paragraph of `count` boxes,
/// or with `is_inside` the float among the boxes, before all of them, which
/// with `in_block` stand in a block after it.
const Beside = struct {
    pub const Props = struct { is_inside: bool = false, in_block: bool = false, count: u32 = 30 };

    pub fn render(_: *Beside, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .classes = classes(&.{"root"}) });
        defer ui.close(root);
        if (!props.is_inside) declareFloat(ui);
        const words = ui.openParagraph(.{ .classes = classes(&.{"words"}) }, .{});
        defer ui.closeParagraph(words);
        if (props.is_inside) declareFloat(ui);
        if (!props.in_block) return declareItems(ui, props.count);
        const block = ui.openParagraph(.{ .classes = classes(&.{"words"}) }, .{});
        defer ui.closeParagraph(block);
        declareItems(ui, props.count);
    }

    fn declareItems(ui: *Ui, count: u32) void {
        for (0..count) |_| {
            ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
            ui.write(" ", .{});
        }
    }

    fn declareFloat(ui: *Ui) void {
        ui.close(ui.open(.{ .id = .named("float"), .classes = classes(&.{"float"}) }));
    }
};

const rules =
    \\.root { display: block; width: 200px; font-size: 0; line-height: 0 }
    \\.words { display: block }
    \\.item { display: inline-block; vertical-align: top; width: 20px; height: 20px }
    \\.float { float: left; width: 100px; height: 100px }
    \\
;

fn classes(comptime names: []const []const u8) []const Tape.Class {
    return comptime list: {
        var atoms: [names.len]Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// The rectangle of element `n` past the root, the float and the paragraph,
/// whose boxes come in order.
fn rectsOf(window: *const TestWindow) []const geometry.Rect {
    return window.core.views.items(.tape)[Core.root].nodes.items(.rect);
}

/// Checks where the first box of each line from the top stands, as `x, y`.
fn expectStarts(expected: []const [2]f32, window: *const TestWindow) !void {
    const tape = &window.core.views.items(.tape)[Core.root];
    const nodes = tape.nodes.slice();
    var starts: std.ArrayList([2]f32) = .empty;
    defer starts.deinit(testing.allocator);
    var line: f32 = -1;
    for (nodes.items(.kind), nodes.items(.rect), nodes.items(.end), 0..) |kind, rect, end, n| {
        if (kind != .box or end != n + 1 or rect.h != 20 or rect.y == line) continue;
        line = rect.y;
        try starts.append(testing.allocator, .{ rect.x, rect.y });
        if (starts.items.len == expected.len) break;
    }
    try testing.expectEqualSlices([2]f32, expected, starts.items);
}

fn open(sheet: []const u8, props: Beside.Props) !TestWindow {
    const whole = try std.mem.concat(testing.allocator, u8, &.{ rules, sheet });
    defer testing.allocator.free(whole);
    var window: TestWindow = try .init(testing.allocator, testing.io, Beside, props, .{ .sheet = whole });
    errdefer window.deinit();
    try window.frame();
    return window;
}

test "each line beside a float goes as near as its shape lets it, whether a block or a paragraph holds the float (css-shapes-1 §shape-outside-property)" {
    // The first box of each line, past the widest part of the circle beside it.
    const circle = [_][2]f32{ .{ 90, 0 }, .{ 99, 20 }, .{ 100, 40 }, .{ 99, 60 }, .{ 90, 80 }, .{ 0, 100 } };
    for ([_]struct { []const u8, []const [2]f32 }{
        .{ ".float { shape-outside: circle() }", &circle },
        .{ ".float { shape-outside: circle(30px); shape-margin: 10% }", &circle },
        .{ ".float { shape-outside: none }", &.{ .{ 100, 0 }, .{ 100, 20 }, .{ 100, 40 }, .{ 100, 60 }, .{ 100, 80 }, .{ 0, 100 } } },
        .{ ".float { shape-outside: inset(0 100% 0 0) }", &.{ .{ 0, 0 }, .{ 0, 20 } } },
        .{ ".float { shape-outside: linear-gradient(to right, red 60%, transparent 60%) }", &.{ .{ 60, 0 }, .{ 60, 20 } } },
        .{ ".float { shape-outside: linear-gradient(black, transparent); shape-image-threshold: 0.5 }", &.{ .{ 100, 0 }, .{ 100, 20 }, .{ 100, 40 }, .{ 0, 60 } } },
    }) |case| {
        const sheet, const starts = case;
        errdefer std.debug.print("{s}\n", .{sheet});
        for ([_]bool{ false, true }) |is_inside| {
            errdefer std.debug.print("is_inside {}\n", .{is_inside});
            var window = try open(sheet, .{ .is_inside = is_inside });
            defer window.deinit();
            try expectStarts(starts, &window);
        }
    }
}

test "a right float gives the lines beside it the room its shape leaves, and one box more where that is enough" {
    for ([_]bool{ false, true }) |is_inside| {
        var window = try open(".float { float: right; shape-outside: polygon(100% 0, 100% 100%, 0 100%) }", .{ .is_inside = is_inside, .count = 40 });
        defer window.deinit();
        // The room of each line is 180, 160, 140, 120 and 100 wide.
        const rects = rectsOf(&window);
        var counts: [5]u32 = @splat(0);
        for (rects) |rect| if (rect.w == 20 and rect.y < 100) {
            counts[@trunc(rect.y / 20)] += 1;
        };
        try testing.expectEqual([5]u32{ 9, 8, 7, 6, 5 }, counts);
    }
}

test "each box of a float is a shape, with the corners it has (css-shapes-1 §shapes-from-box-values)" {
    const sized = ".float { box-sizing: content-box; width: 40px; height: 40px; margin: 5%; border: 10px solid; padding: 10px; ";
    for ([_]struct { []const u8, [5]f32 }{
        .{ sized ++ "shape-outside: margin-box }", @splat(100) },
        .{ sized ++ "shape-outside: border-box }", @splat(90) },
        .{ sized ++ "shape-outside: half-border-box }", @splat(85) },
        .{ sized ++ "shape-outside: padding-box }", .{ 0, 80, 80, 80, 0 } },
        .{ sized ++ "shape-outside: content-box }", .{ 0, 70, 70, 70, 0 } },
        .{ sized ++ "shape-outside: inset(0 50% 0 0) content-box }", .{ 0, 50, 50, 50, 0 } },
        // The corners of a margin box as round as its sides are long.
        .{ ".float { border-radius: 50%; shape-outside: margin-box }", .{ 90, 99, 100, 99, 90 } },
        .{ ".float { padding: 20px; border-radius: 50%; shape-outside: content-box }", .{ 0, 78, 80, 78, 0 } },
    }) |case| {
        const sheet, const starts = case;
        errdefer std.debug.print("{s}\n", .{sheet});
        for ([_]bool{ false, true }) |is_inside| {
            errdefer std.debug.print("is_inside {}\n", .{is_inside});
            var window = try open(sheet, .{ .is_inside = is_inside, .count = 50 });
            defer window.deinit();
            for (starts, 0..) |start, line| {
                const first = for (rectsOf(&window)[1..]) |rect| {
                    if (rect.w == 20 and rect.h == 20 and rect.y == @as(f32, @floatFromInt(line)) * 20) break rect.x;
                } else return error.TestLineMissing;
                try testing.expectEqual(start, first);
            }
        }
    }
}

test "a line with no room for its box beside a shape goes down to where it has some, by a pixel at a time" {
    for ([_]bool{ false, true }) |is_inside| {
        // The right edge of the shape is at 100 less the way down.
        var window = try open(".root { width: 120px } .item { width: 60px } .float { shape-outside: polygon(0 0, 100% 0, 0 100%) }", .{ .is_inside = is_inside });
        defer window.deinit();
        try expectStarts(&.{ .{ 60, 40 }, .{ 40, 60 }, .{ 20, 80 }, .{ 0, 100 } }, &window);
    }
}

/// A float, and boxes of the heights 24 and 36 beside it.
const Uneven = struct {
    pub const Props = struct {};

    pub fn render(_: *Uneven, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .classes = classes(&.{"root"}) });
        defer ui.close(root);
        const words = ui.openParagraph(.{ .classes = classes(&.{"words"}) }, .{});
        defer ui.closeParagraph(words);
        ui.close(ui.open(.{ .classes = classes(&.{"float"}) }));
        for ([_]f32{ 24, 36, 36, 24 }) |height| {
            ui.close(ui.open(.{ .classes = classes(&.{"item"}), .height = .{ .fixed = height } }));
            ui.write(" ", .{});
        }
    }
};

test "a line is as wide as the floats beside its own height leave it, and not as beside a taller box that went to the next line (CSS 2.2 §9.5)" {
    for ([_]struct { []const u8, [4][2]f32 }{
        .{ ".float { width: 120px; height: 120px; shape-outside: circle() }", .{ .{ 108, 0 }, .{ 120, 24 }, .{ 120, 60 }, .{ 108, 96 } } },
        // With the whole width the first line takes a box that reaches the shape.
        .{ ".float { width: 120px; height: 90px; shape-outside: inset(30px 0 0 0) }", .{ .{ 120, 0 }, .{ 120, 24 }, .{ 120, 60 }, .{ 0, 96 } } },
        .{ ".float { width: 90px; height: 90px; margin-top: 30px }", .{ .{ 90, 0 }, .{ 90, 24 }, .{ 90, 60 }, .{ 90, 96 } } },
    }) |case| {
        const sheet, const places = case;
        errdefer std.debug.print("{s}\n", .{sheet});
        const whole = try std.mem.concat(testing.allocator, u8, &.{ rules, ".root { width: 200px } .item { width: 60px } ", sheet });
        defer testing.allocator.free(whole);
        var window: TestWindow = try .init(testing.allocator, testing.io, Uneven, .{}, .{ .sheet = whole });
        defer window.deinit();
        try window.frame();
        var n: usize = 0;
        for (rectsOf(&window)) |rect| if (rect.w == 60) {
            try testing.expectEqual(places[n], [2]f32{ rect.x, rect.y });
            n += 1;
        };
        try testing.expectEqual(places.len, n);
    }
}

/// A float with a shape, another float, a box that starts a formatting context
/// and a line, one after the other.
const Stacked = struct {
    pub const Props = struct {};

    pub fn render(_: *Stacked, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .classes = classes(&.{"root"}) });
        defer ui.close(root);
        inline for (.{ "float", "second", "context" }) |name| ui.close(ui.open(.{ .classes = classes(&.{name}) }));
    }
};

test "a shape moves neither a float after it nor a box that starts a formatting context (css-shapes-1 §relation-to-box-model-and-float-behavior)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Stacked, .{}, .{
        .sheet = rules ++ ".float { shape-outside: inset(0 80% 80% 0) } .second { float: left; width: 30px; height: 30px } .context { display: flow-root; height: 30px }",
    });
    defer window.deinit();
    try window.frame();
    const rects = rectsOf(&window);
    try testing.expectEqual(geometry.Rect{ .x = 100, .y = 0, .w = 30, .h = 30 }, rects[2]);
    try testing.expectEqual(geometry.Rect{ .x = 130, .y = 0, .w = 70, .h = 30 }, rects[3]);
}

test "a frame that changes nothing beside a shape allocates nothing, and a sheet that changes the shape moves the lines" {
    for ([_]Beside.Props{ .{}, .{ .is_inside = true }, .{ .is_inside = true, .in_block = true } }) |props| {
        errdefer std.debug.print("{}\n", .{props});
        var failing: testing.FailingAllocator = .init(testing.allocator, .{});
        var window: TestWindow = try .init(failing.allocator(), testing.io, Beside, props, .{
            .sheet = rules ++ ".float { shape-outside: circle(); shape-margin: 2px } .float:hover { shape-outside: inset(0 40px 0 0) }",
        });
        defer window.deinit();
        for (0..3) |_| {
            window.invalidate();
            try window.frame();
        }
        for (0..5) |_| {
            const before = failing;
            window.invalidate();
            try window.frame();
            try testing.expectEqual(before.allocations, failing.allocations);
            try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
        }
        try expectStarts(&.{ .{ 92, 0 }, .{ 100, 20 } }, &window);
        try window.dispatch(.{ .pointer_move = .{ .x = 50, .y = 50 } });
        try window.frame();
        try expectStarts(&.{ .{ 62, 0 }, .{ 62, 20 } }, &window);
    }
}

/// Three boxes to point at, a paragraph that holds a float and then boxes, which
/// with `in_block` stand in a block, and another float.
const Returning = struct {
    pub const Props = struct { in_block: bool };

    pub fn render(_: *Returning, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .classes = classes(&.{"root"}) });
        defer ui.close(root);
        inline for (.{ "first", "second", "third" }) |name| ui.close(ui.open(.{ .classes = classes(&.{ "point", name }) }));
        {
            const words = ui.openParagraph(.{ .classes = classes(&.{ "words", "outer" }) }, .{});
            defer ui.closeParagraph(words);
            Beside.declareFloat(ui);
            if (props.in_block) {
                const block = ui.openParagraph(.{ .classes = classes(&.{"words"}) }, .{});
                defer ui.closeParagraph(block);
                Beside.declareItems(ui, 30);
            } else Beside.declareItems(ui, 30);
        }
        const last = ui.open(.{ .classes = classes(&.{"last"}) });
        defer ui.close(last);
        ui.close(ui.open(.{ .classes = classes(&.{"other"}) }));
    }
};

const returning = rules ++
    \\.point { display: block; height: 10px }
    \\.last { display: flow-root }
    \\.other { float: left; width: 100px; height: 100px }
    \\.first:hover ~ .outer, .second:hover ~ .outer { display: none }
    \\
;

test "a paragraph that comes back to the layout lays out its floats and inline boxes as before" {
    try expectReturn(returning, .{ .{ 100, 30 }, .{ 100, 50 } }, .{ .{ 100, 30 }, .{ 100, 50 } });
}

test "a paragraph that comes back to the layout wraps around the shape its float has now, though that took the room of the one it had" {
    try expectReturn(returning ++
        \\.float { shape-outside: circle() }
        \\.second:hover ~ .last .other, .third:hover ~ .outer .float { shape-outside: inset(0 40px 0 0) }
    , .{ .{ 90, 30 }, .{ 99, 50 } }, .{ .{ 60, 30 }, .{ 60, 50 } });
}

/// Checks where the lines of `Returning` start at first, and after it was
/// out of the layout for two frames.
fn expectReturn(sheet: []const u8, first: [2][2]f32, last: [2][2]f32) !void {
    for ([_]bool{ false, true }) |in_block| {
        errdefer std.debug.print("in a block: {}\n", .{in_block});
        var window: TestWindow = try .init(testing.allocator, testing.io, Returning, .{ .in_block = in_block }, .{ .sheet = sheet });
        defer window.deinit();
        try window.frame();
        try expectStarts(&first, &window);
        for ([_]f32{ 5, 15, 25 }) |y| {
            try window.dispatch(.{ .pointer_move = .{ .x = 50, .y = y } });
            try window.frame();
        }
        try expectStarts(&last, &window);
    }
}

test "at two device pixels to one, lines stand on half pixels beside a shape" {
    for ([_]bool{ false, true }) |is_inside| {
        var window = try open(".float { shape-outside: circle() }", .{ .is_inside = is_inside });
        defer window.deinit();
        try window.resize(.{ .w = 800, .h = 600 }, 2);
        try window.frame();
        // Past 50 and the root of 2400, which is 98.99.
        try expectStarts(&.{ .{ 90, 0 }, .{ 99, 20 }, .{ 100, 40 } }, &window);
        try window.setSheet(rules ++ ".float { shape-outside: inset(0 49.5% 0 0) }", null);
        try window.frame();
        try expectStarts(&.{ .{ 50.5, 0 }, .{ 50.5, 20 } }, &window);
    }
}

const Inbox = struct {
    wake: input.Wake = .init(notify),
    woken: Io.Event = .unset,

    fn notify(wake: *input.Wake, io: Io) void {
        const inbox: *Inbox = @fieldParentPtr("wake", wake);
        inbox.woken.set(io);
    }

    /// Waits for a post, and hands what was posted to `window`.
    fn deliver(inbox: *Inbox, window: *TestWindow) !void {
        try inbox.woken.wait(testing.io);
        inbox.woken.reset();
        var buffer: [input.Wake.capacity]input.Wake.Token = undefined;
        try window.wake(inbox.wake.drain(testing.io, &buffer));
    }
};

test "a picture gives a float its shape once it arrives (css-shapes-1 §shapes-from-image)" {
    const gpa = testing.allocator;
    // Two texels beside each other, the right one clear.
    const pixels = [_]u8{ 9, 9, 9, 255, 0, 0, 0, 0 };
    const encoded = try image.encodePng(gpa, 2, 1, &pixels);
    defer gpa.free(encoded);
    const encoder = std.base64.standard.Encoder;
    const text = try gpa.alloc(u8, encoder.calcSize(encoded.len));
    defer gpa.free(text);
    const sheet = try gpa.print("{s} .float {{ shape-outside: url(data:image/png;base64,{s}) }}", .{ rules, encoder.encode(text, encoded) });
    defer gpa.free(sheet);
    for ([_]bool{ false, true }) |is_inside| {
        var inbox: Inbox = .{};
        var window: TestWindow = try .init(gpa, testing.io, Beside, .{ .is_inside = is_inside }, .{ .wake = &inbox.wake, .sheet = sheet });
        defer window.deinit();
        try window.frame();
        try expectStarts(&.{ .{ 100, 0 }, .{ 100, 20 } }, &window);
        try inbox.deliver(&window);
        try window.frame();
        try expectStarts(&.{ .{ 50, 0 }, .{ 50, 20 } }, &window);
    }
}
