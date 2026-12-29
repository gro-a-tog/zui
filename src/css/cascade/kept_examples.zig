//! What the rules keep of a radius, a grid template and the shape of a float
//! that change from frame to frame: only what an element of the window still has.

const std = @import("std");
const testing = std.testing;
const examples = @import("examples.zig");
const classesOf = examples.classes;
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const Ui = @import("../../Ui.zig");
const TestWindow = @import("../../testing.zig").Window;

/// A box that moves, one that does not, and one inside each.
const Page = struct {
    pub const Props = struct { with: With };

    /// The class of both boxes, which says what the length sizes.
    const With = enum { corners, shares, gaps, tracks, widths, floats };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .classes = classesOf(&.{"page"}) });
        defer ui.close(page);
        inline for (.{ "mover", "still" }) |class| showBox(ui, class, props.with);
        _ = ui.mount(Apart, .{ .with = props.with }, .{});
    }

    /// A still box in a view of its own, which no frame restyles while the
    /// one of the page moves, and whose radius no other box has.
    const Apart = struct {
        pub const Props = Page.Props;

        pub fn render(_: *Apart, ui: *Ui, props: Apart.Props) !void {
            showBox(ui, "apart", props.with);
        }
    };

    fn showBox(ui: *Ui, comptime class: []const u8, with: With) void {
        const more: Tape.Class = switch (with) {
            inline else => |tag| .named(@tagName(tag)),
        };
        const box = ui.open(.{ .id = .named(class), .classes = &.{ .named("box"), .named(class), more } });
        defer ui.close(box);
        ui.close(ui.open(.{ .id = .named(class ++ " heir"), .classes = classesOf(&.{"heir"}) }));
        ui.close(ui.open(.{ .id = .named(class ++ " other"), .classes = classesOf(&.{"other"}) }));
    }

    const mover = 1;
    const still = 4;

    const sheet =
        \\@property --r { syntax: "<length>"; inherits: false; initial-value: 6px }
        \\@keyframes grow { from { --r: 4px } to { --r: 2004px } }
        \\.page { width: 400px; height: 200px }
        \\.box { width: 100px; height: 60px }
        \\.mover { --r: 4px; animation: grow 2000s linear }
        \\.heir { width: 10px; height: 10px; border-radius: inherit }
        \\.heir:hover { height: 12px }
        \\.other { height: 10px }
        \\.corners { border-radius: calc(var(--r) * 2) / 5px }
        \\.apart { border-radius: calc(10px + 1vw) / 5px }
        \\.shares { border-radius: calc(var(--r) + 1vw) / 5px }
        \\.gaps { display: grid; grid-template-columns: 10px 10px; column-gap: var(--r) }
        \\.tracks { display: grid; grid-template-columns: var(--r) 10px }
        \\.widths { display: grid; grid-template-columns: 10px 10px; column-gap: 1vw }
        \\.floats { float: left; shape-outside: circle(); shape-margin: var(--r) }
    ;

    fn frameAt(window: *TestWindow, seconds: f64) !void {
        try window.runTimers(.fromNanoseconds(@intFromFloat(seconds * std.time.ns_per_s)));
        try window.runFrameTimers();
        try window.frame();
    }

    /// The first corner of element `n` of view `view`.
    fn cornerOf(window: *const TestWindow, view: u32, n: u32) ?style.paint.Contour.AnyRadius {
        return (window.core.views.items(.tape)[view].contourOf(n) orelse return null).radii[0];
    }

    /// How far the shape of element `n` of the page grows.
    fn marginOf(window: *const TestWindow, n: u32) ?f32 {
        const tape = &window.core.views.items(.tape)[0];
        for (tape.rare_layouts.items) |*record| {
            if (record.node == n) return (tape.lengthsOf(record) orelse return null).float_shape.?.margin.distance.px;
        }
        return null;
    }

    /// How far to the right of the first box inside `of` the other starts.
    fn startOf(window: *TestWindow, comptime of: []const u8) f32 {
        return examples.rect(window, .named(of ++ " other")).x - examples.rect(window, .named(of ++ " heir")).x;
    }
};

test "a radius that moves leaves none behind, comes back as it was, and those that stay keep theirs" {
    // The length runs twice through the same values.
    const sheet = Page.sheet ++ ".mover { animation: grow 500s linear infinite }";
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{ .with = .corners }, .{ .sheet = sheet });
    defer window.deinit();
    const rules = &window.core.styles.?.rules;
    const apart: style.paint.Contour.AnyRadius = .{ .radius = .{ .x = .{ .px = 18 }, .y = .{ .px = 5 } } };
    var is_over = false;
    for (0..1000) |second| {
        try Page.frameAt(&window, @floatFromInt(second));
        const mover = Page.cornerOf(&window, 0, Page.mover).?;
        try testing.expectApproxEqAbs(@as(f32, @floatFromInt(2 * (4 + 4 * (second % 500)))), mover.radius.x.px, 0.001);
        try testing.expectEqual(5, mover.radius.y.px);
        try testing.expectEqual(mover, Page.cornerOf(&window, 0, Page.mover + 1));
        // The box that nothing restyles, and the one inside it, which asks
        // its parent again as the pointer comes and goes.
        for (0..2) |n| try testing.expectEqual(apart, Page.cornerOf(&window, 1, @intCast(n)));
        const heir = window.core.views.items(.tape)[1].nodes.items(.rect)[1];
        try testing.expectEqual(@as(f32, if (is_over) 12 else 10), heir.h);
        if (second % 100 != 99) continue;
        is_over = !is_over;
        try window.dispatch(.{ .pointer_move = .{ .x = 5, .y = if (is_over) 125 else 190 } });
    }
    try testing.expect(rules.corner_radii.slots.items.len <= 300);
}

/// How many values a test goes through that leaves one behind at each: enough
/// for the two sweeps that 256 of them each bring.
const steps = 600;

test "an element whose own radius an animation covers has it back, though radii came and went meanwhile" {
    const sheet = Page.sheet ++
        \\@keyframes round { from { border-radius: 2px } to { border-radius: 8px } }
        \\.apart { animation: round 600s linear }
        \\.heir:not(:hover) { border-radius: 0px }
    ;
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{ .with = .corners }, .{ .sheet = sheet });
    defer window.deinit();
    for (0..700) |second| try Page.frameAt(&window, @floatFromInt(second));
    // The box inside takes its parent's radius once the pointer is on it.
    try window.dispatch(.{ .pointer_move = .{ .x = 5, .y = 125 } });
    try window.frame();
    try testing.expectEqual(12, window.core.views.items(.tape)[1].nodes.items(.rect)[1].h);
    const apart: style.paint.Contour.AnyRadius = .{ .radius = .{ .x = .{ .px = 18 }, .y = .{ .px = 5 } } };
    for (0..2) |n| try testing.expectEqual(apart, Page.cornerOf(&window, 1, @intCast(n)));
}

test "a grid whose gap or track moves leaves no template behind" {
    for ([_]Page.With{ .gaps, .tracks }) |with| {
        errdefer std.debug.print("{t}\n", .{with});
        var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{ .with = with }, .{ .sheet = Page.sheet });
        defer window.deinit();
        const rules = &window.core.styles.?.rules;
        const before: f32 = if (with == .gaps) 10 else 0;
        var sweeps: examples.Sweeps = .{};
        for (0..steps) |second| {
            try Page.frameAt(&window, @floatFromInt(second));
            try testing.expectApproxEqAbs(before + @as(f32, @floatFromInt(4 + second)), Page.startOf(&window, "mover"), 0.001);
            try testing.expectEqual(before + 6, Page.startOf(&window, "still"));
            try sweeps.see(rules.templates.held.items.len);
        }
        try testing.expect(sweeps.count >= 2);
    }
}

test "a float whose shape moves leaves none behind, and those that stay keep theirs" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{ .with = .floats }, .{ .sheet = Page.sheet });
    defer window.deinit();
    const rules = &window.core.styles.?.rules;
    var sweeps: examples.Sweeps = .{};
    for (0..steps) |second| {
        try Page.frameAt(&window, @floatFromInt(second));
        try testing.expectApproxEqAbs(@as(f32, @floatFromInt(4 + second)), Page.marginOf(&window, Page.mover).?, 0.001);
        try testing.expectEqual(6, Page.marginOf(&window, Page.still).?);
        try sweeps.see(rules.float_shapes.held.items.len);
    }
    try testing.expect(sweeps.count >= 2);
}

test "a radius and a gap that follow the width of the window leave none behind" {
    for ([_]Page.With{ .shares, .widths }) |with| {
        errdefer std.debug.print("{t}\n", .{with});
        var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{ .with = with }, .{ .sheet = Page.sheet });
        defer window.deinit();
        const rules = &window.core.styles.?.rules;
        var sweeps: examples.Sweeps = .{};
        for (0..steps) |step| {
            const width: f32 = @floatFromInt(400 + step);
            try window.resize(.{ .w = width, .h = 300 }, 1);
            try window.frame();
            if (with == .widths) {
                // Layout puts the edges on whole pixels.
                try testing.expectApproxEqAbs(10 + width / 100, Page.startOf(&window, "still"), 1);
            } else {
                try testing.expectApproxEqAbs(6 + width / 100, Page.cornerOf(&window, 0, Page.still).?.radius.x.px, 0.01);
            }
            try sweeps.see(if (with == .widths) rules.templates.held.items.len else rules.corner_radii.count);
        }
        try testing.expect(sweeps.count >= 2);
        try testing.expect(rules.corner_radii.slots.items.len <= 300);
    }
}
