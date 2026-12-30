//! Tests of what an element keeps for a transition while its values stand still.

const std = @import("std");
const testing = std.testing;
const Ui = @import("../../Ui.zig");
const TestWindow = @import("../../testing.zig").Window;
const animation = @import("../../animation.zig");
const examples = @import("examples.zig");
const Dial = @import("font_size_examples.zig").Dial;
const stepTo = @import("font_size_examples.zig").stepTo;

const cell_count = 100;

/// A column of cells, of which the props turn one on.
const Cells = struct {
    pub const Props = struct { on: *const ?usize };

    pub fn render(_: *Cells, ui: *Ui, props: Props) !void {
        const column = ui.open(.{});
        defer ui.close(column);
        for (0..cell_count) |i| {
            const is_on = props.on.* == i;
            ui.close(ui.open(.{ .id = .index(i), .classes = if (is_on) examples.classes(&.{ "cell", "on" }) else examples.classes(&.{"cell"}) }));
        }
    }
};

/// What a window of cells at rest holds, whose transition is `transition`.
const Held = struct {
    bytes_per_cell: usize,
    entries: std.EnumArray(std.meta.Tag(animation.Value), usize),
};

fn hold(transition: []const u8) !Held {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var on: ?usize = null;
    var buffer: [512]u8 = undefined;
    const sheet = try std.mem.print(&buffer, ".cell {{ height: 6px; border: 1px solid #fff; border-radius: 3px; background-color: #e5e7eb; {s} }} .on {{ background-color: #000 }}", .{transition});
    var window: TestWindow = try .init(failing.allocator(), testing.io, Cells, .{ .on = &on }, .{ .sheet = sheet });
    defer window.deinit();
    try window.frame();
    try window.frame();
    return .{ .bytes_per_cell = (failing.allocated_bytes - failing.freed_bytes) / cell_count, .entries = countEntries(&window) };
}

test "an element at rest keeps for transition: all about what it does for the properties that its sheet sets" {
    const none = try hold("");
    const named = try hold("transition: height 1s, border-width 1s, border-color 1s, border-radius 1s, background-color 1s");
    const all = try hold("transition: all 1s");
    try testing.expectEqual(5 * cell_count, named.entries.get(.property));
    try testing.expectEqual(5 * cell_count, all.entries.get(.property));
    try testing.expectEqual(cell_count, all.entries.get(.unmoved));
    try testing.expect(none.bytes_per_cell < named.bytes_per_cell);
    // The room that the table and its pools have to spare differs.
    try testing.expect(all.bytes_per_cell < named.bytes_per_cell * 3 / 2);
}

test "a frame and a restyle of elements at rest under transition: all allocate nothing, and so does a value that moves again" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var on: ?usize = null;
    var window: TestWindow = try .init(failing.allocator(), testing.io, Cells, .{ .on = &on }, .{ .sheet =
        \\.cell { height: 6px; background-color: #e5e7eb; transition: all 1s linear }
        \\.on { background-color: #000; box-shadow: 0 2px #000; translate: 4px }
    });
    defer window.deinit();
    try window.frame();
    var ms: i96 = 0;
    for ([_]?usize{ 1, null, 2, null, 1, 1, null, null }, 0..) |cell, round| {
        const before = failing;
        on = cell;
        window.invalidate();
        try window.frame();
        for ([_]i96{ 400, 700, 1100, 1200 }) |after| try stepTo(&window, ms + after);
        ms += 2000;
        if (round < 4) continue;
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.deallocations, failing.deallocations);
    }
}

/// How many entries `window` has of each kind.
fn countEntries(window: *const TestWindow) std.EnumArray(std.meta.Tag(animation.Value), usize) {
    var counts: std.EnumArray(std.meta.Tag(animation.Value), usize) = .initFill(0);
    for (window.core.scene.animations.entries.values()) |entry| counts.getPtr(entry.value).* += 1;
    return counts;
}

test "an element that declares nothing a transition moves has one entry under transition: all, whatever records it has" {
    // Each gives the element a record that holds properties it does not set.
    for ([_][]const u8{ "", "order: 1", "min-width: auto; flex-wrap: wrap", "mix-blend-mode: multiply", "perspective: 90px", "position: relative", "text-decoration: none", "cursor: pointer" }) |given| {
        errdefer std.debug.print("{s}\n", .{given});
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer, ".inner::before {{ transition: all 1s; content: ''; {s} }}", .{given}));
        defer dial.window.deinit();
        const counts = countEntries(&dial.window);
        try testing.expectEqual(0, counts.get(.property));
        try testing.expectEqual(0, counts.get(.transform));
        try testing.expectEqual(1, counts.get(.unmoved));
    }
}

/// A property and a value to move it to from its initial one.
const moves = [_][2][]const u8{
    .{ "background-color", "#ff0000" },
    .{ "border-color", "#ff0000" },
    .{ "border-radius", "8px" },
    .{ "box-shadow", "0 2px 4px #000000" },
    .{ "opacity", "0.2" },
    .{ "padding", "8px 10%" },
    .{ "transform", "rotate(40deg)" },
    .{ "translate", "20px 10%" },
    .{ "rotate", "40deg" },
    .{ "scale", "2" },
    .{ "margin", "8px 10%" },
    .{ "filter", "blur(4px)" },
    .{ "backdrop-filter", "blur(4px)" },
    .{ "offset-distance", "50%" },
    .{ "text-shadow", "0 2px 4px #000000" },
    .{ "visibility", "hidden" },
    .{ "outline-offset", "4px" },
    .{ "transform-origin", "0 10px" },
    .{ "perspective-origin", "0 10px" },
    .{ "background-position", "10px 10%" },
};

/// Checks that each property that moves in `window` shows there what it does in
/// `other`.
fn expectSame(window: *const TestWindow, other: *const TestWindow) !void {
    const table = &window.core.scene.animations;
    for (table.entries.keys(), table.entries.values()) |key, *entry| switch (entry.value) {
        .property => |moving| {
            errdefer std.debug.print("{t}\n", .{key.property});
            const found = other.core.scene.animations.entries.getPtr(key) orelse {
                try testing.expectEqual(null, moving.running);
                continue;
            };
            try testing.expectEqual(moving.running != null, found.value.property.running != null);
            try testing.expect(moving.at(table.now).eql(found.value.property.at(table.now)));
        },
        .transform => |transform| {
            const running = &(transform.running orelse continue);
            const found = other.core.scene.animations.entries.getPtr(key).?.value.transform;
            try testing.expectEqual(running.at(table.now), found.running.?.at(table.now));
        },
        .keyframes, .unmoved => {},
    };
}

test "transition: all moves a property from its initial value and back as one that names it does, and has an entry for it until it is back" {
    const rules = [_][]const u8{
        // A body changes the class, and a pointer the state.
        ".on .inner {{ {[name]s}: {[value]s} }}",
        ".card:hover .inner {{ {[name]s}: {[value]s} }}",
        // An element with no before-change style starts at its starting style.
        ".card {{ display: none }} .on {{ display: block }} @starting-style {{ .inner {{ {[name]s}: {[value]s} }} }}",
    };
    inline for (rules, 0..) |rule, at| for (moves) |move| {
        errdefer std.debug.print("{s}, rule {d}\n", .{ move[0], at });
        var dials: [2]Dial = @splat(.{});
        var len: usize = 0;
        defer for (dials[0..len]) |*dial| dial.window.deinit();
        for (&dials, [_][]const u8{ move[0], "all" }) |*dial, moved| {
            var buffer: [1024]u8 = undefined;
            try dial.init(try std.mem.print(&buffer, ".card {{ width: 200px; height: 100px }} .inner {{ width: 40px; height: 20px; offset-path: path('M 0 0 L 200 0'); background-image: linear-gradient(red, blue); transition: {[moved]s} 1s linear }} " ++ rule, .{ .moved = moved, .name = move[0], .value = move[1] }));
            len += 1;
        }
        const named, const all = .{ &dials[0], &dials[1] };
        const rest = countEntries(&all.window).get(.property) + countEntries(&all.window).get(.transform);
        for ([_]bool{ true, false }, 0..) |is_on, turn| {
            for (&dials) |*dial| {
                if (at == 1) {
                    try dial.window.dispatch(.{ .pointer_move = if (is_on) .{ .x = 5, .y = 5 } else .{ .x = 500, .y = 500 } });
                    try dial.window.frame();
                } else try dial.turn(is_on);
                try dial.step(@as(i96, @intCast(turn)) * 2000 + 400);
            }
            try testing.expect((at == 2 and !is_on) or named.window.core.scene.animations.running != 0);
            try expectSame(&named.window, &all.window);
            try expectSame(&all.window, &named.window);
            for (&dials) |*dial| try dial.step(@as(i96, @intCast(turn)) * 2000 + 1500);
            try testing.expectEqual(0, all.window.core.scene.animations.running);
        }
        // The next restyle finds it at rest where it began.
        try all.turn(all.is_on);
        try testing.expectEqual(rest, countEntries(&all.window).get(.property) + countEntries(&all.window).get(.transform));
    };
}

test "a transition that comes with a change moves what changes and nothing else (css-transitions-1 §starting)" {
    for ([_][]const u8{
        ".on .inner { transition: all 1s linear; opacity: 0.5 }",
        ".card { display: none } .on { display: block } .inner { transition: all 1s linear; opacity: 0.5 } @starting-style { .inner { opacity: 1; margin: 4px; color: #ff0000 } }",
    }) |rule| {
        errdefer std.debug.print("{s}\n", .{rule});
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer, ".inner {{ color: #ff0000; margin: 4px; border: 1px solid #00ff00; box-shadow: 0 1px #000000 }} {s}", .{rule}));
        defer dial.window.deinit();
        // As an event does whose handler changes the class.
        dial.window.core.allowKeep(0);
        try dial.turn(true);
        try testing.expectEqual(1, dial.window.core.scene.animations.running);
    }
}

test "a list of properties that grows or shrinks with a change moves each value it names from where it was (css-transitions-1 §starting)" {
    const cases = [_]struct { []const u8, []const u8, [2]u32 }{
        .{ "opacity 1s linear", "all 1s linear", .{ 2, 1 } },
        .{ "all 1s linear", "opacity 1s linear", .{ 1, 2 } },
        .{ "none", "all 1s linear", .{ 2, 0 } },
        .{ "all 1s linear", "none", .{ 0, 2 } },
    };
    for (cases) |case| {
        errdefer std.debug.print("{s}, then {s}\n", .{ case[0], case[1] });
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer, ".inner {{ transition: {s} }} .on .inner {{ transition: {s}; opacity: 0.2; background-color: #ff0000 }}", .{ case[0], case[1] }));
        defer dial.window.deinit();
        for ([_]bool{ true, false }, case[2], 0..) |is_on, running, turn| {
            // As an event does whose handler changes the class.
            dial.window.core.allowKeep(0);
            try dial.turn(is_on);
            try dial.step(@as(i96, @intCast(turn)) * 1500 + 400);
            const table = &dial.window.core.scene.animations;
            try testing.expectEqual(running, table.running);
            for (table.entries.keys(), table.entries.values()) |key, entry| {
                if (key.property != .opacity or entry.value != .property) continue;
                const moving = entry.value.property;
                const goal: f32 = if (is_on) 0.2 else 1;
                try testing.expectApproxEqAbs(if (moving.running == null) goal else 1.2 - goal + ((2 * goal - 1.2) * 0.4), moving.at(table.now).vector[0], 0.001);
            }
            try dial.step(@as(i96, @intCast(turn)) * 1500 + 1500);
            try testing.expectEqual(0, table.running);
        }
    }
}
