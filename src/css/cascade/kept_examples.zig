//! What the rules keep of a radius and of a grid template that change from
//! frame to frame: only what an element of the window still has.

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
    const With = enum { corners, shares, gaps, tracks, widths };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const with: Tape.Class = switch (props.with) {
            inline else => |with| .named(@tagName(with)),
        };
        const page = ui.open(.{ .classes = classesOf(&.{"page"}) });
        defer ui.close(page);
        inline for (.{ "mover", "still" }) |class| {
            const box = ui.open(.{ .id = .named(class), .classes = &.{ .named("box"), .named(class), with } });
            defer ui.close(box);
            ui.close(ui.open(.{ .id = .named(class ++ " heir"), .classes = classesOf(&.{"heir"}) }));
            ui.close(ui.open(.{ .id = .named(class ++ " other"), .classes = classesOf(&.{"other"}) }));
        }
    }

    const mover = 1;
    const still = 4;

    const sheet =
        \\@property --r { syntax: "<length>"; inherits: false; initial-value: 6px }
        \\@keyframes grow { from { --r: 4px } to { --r: 2004px } }
        \\.page { width: 400px; height: 200px }
        \\.box { width: 100px; height: 60px }
        \\.mover { --r: 4px; animation: grow 2000s linear }
        \\.heir { height: 10px; border-radius: inherit }
        \\.heir:hover { height: 12px }
        \\.other { height: 10px }
        \\.corners { border-radius: calc(var(--r) * 2) / 5px }
        \\.shares { border-radius: calc(var(--r) + 1vw) / 5px }
        \\.gaps { display: grid; grid-template-columns: 10px 10px; column-gap: var(--r) }
        \\.tracks { display: grid; grid-template-columns: var(--r) 10px }
        \\.widths { display: grid; grid-template-columns: 10px 10px; column-gap: 1vw }
    ;

    fn frameAt(window: *TestWindow, seconds: f64) !void {
        try window.runTimers(.fromNanoseconds(@intFromFloat(seconds * std.time.ns_per_s)));
        try window.runFrameTimers();
        try window.frame();
    }

    /// The first corner of element `n`.
    fn cornerOf(window: *const TestWindow, n: u32) ?style.paint.Contour.Radius {
        return (window.core.views.items(.tape)[0].contourOf(n) orelse return null).radii[0];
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
    for (0..1000) |second| {
        try Page.frameAt(&window, @floatFromInt(second));
        for ([_]u32{ Page.mover, Page.still }, [_]f32{ @floatFromInt(2 * (4 + 4 * (second % 500))), 12 }) |box, x| {
            const corner = Page.cornerOf(&window, box).?;
            try testing.expectApproxEqAbs(x, corner.x.px, 0.001);
            try testing.expectEqual(5, corner.y.px);
            try testing.expectEqual(corner, Page.cornerOf(&window, box + 1));
        }
        // The box inside the still one asks its parent again.
        if (second % 100 == 99) try window.dispatch(.{ .pointer_move = .{ .x = 5, .y = if (second % 200 == 99) 65 else 190 } });
    }
    try testing.expect(rules.corner_radii.slots.items.len <= 300);
}

test "a grid whose gap or track moves leaves no template behind" {
    for ([_]Page.With{ .gaps, .tracks }) |with| {
        errdefer std.debug.print("{t}\n", .{with});
        var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{ .with = with }, .{ .sheet = Page.sheet });
        defer window.deinit();
        const rules = &window.core.styles.?.rules;
        const before: f32 = if (with == .gaps) 10 else 0;
        for (0..1000) |second| {
            try Page.frameAt(&window, @floatFromInt(second));
            try testing.expectApproxEqAbs(before + @as(f32, @floatFromInt(4 + second)), Page.startOf(&window, "mover"), 0.001);
            try testing.expectEqual(before + 6, Page.startOf(&window, "still"));
        }
        try testing.expect(rules.templates.held.items.len <= 300);
    }
}

test "a radius and a gap that follow the width of the window leave none behind" {
    for ([_]Page.With{ .shares, .widths }) |with| {
        errdefer std.debug.print("{t}\n", .{with});
        var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{ .with = with }, .{ .sheet = Page.sheet });
        defer window.deinit();
        const rules = &window.core.styles.?.rules;
        for (0..1000) |step| {
            const width: f32 = @floatFromInt(400 + step);
            try window.resize(.{ .w = width, .h = 300 }, 1);
            try window.frame();
            if (with == .widths) {
                // Layout puts the edges on whole pixels.
                try testing.expectApproxEqAbs(10 + width / 100, Page.startOf(&window, "still"), 1);
            } else {
                try testing.expectApproxEqAbs(6 + width / 100, Page.cornerOf(&window, Page.still).?.x.px, 0.01);
            }
        }
        try testing.expect(rules.corner_radii.slots.items.len <= 300);
        try testing.expect(rules.templates.held.items.len <= 300);
    }
}
