//! What a restyle keeps of the values that hold a `var()`, and the changes
//! that make it substitute them again (`Resolver.substitutions`).

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const TestWindow = @import("../../testing.zig").Window;
const Ui = @import("../../Ui.zig");
const classesOf = @import("examples.zig").classes;
const computed = @import("examples.zig").computed;
const Edges = geometry.Edges;

/// What a body declares, which a test changes between frames.
const State = struct {
    page: []const Tape.Class = classesOf(&.{"page"}),
    /// The value of `--own` on the page, or null for none.
    own: ?[]const u8 = null,
    widths: [2][]const u8 = .{ "10px", "20px" },
};

const Page = struct {
    pub const Props = struct { state: *const State };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .classes = props.state.page });
        defer ui.close(page);
        if (props.state.own) |value| ui.setCustom(page, "--own", value);
        for (props.state.widths, 0..) |width, i| {
            ui.close(ui.open(.{ .id = .index(i), .classes = classesOf(&.{"box"}), .clickable = true, .attributes = &.{.{ .name = .named("data-w"), .value = width }} }));
        }
    }
};

fn open(state: *const State, sheet: [:0]const u8) !TestWindow {
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{ .state = state }, .{ .sheet = sheet });
    errdefer window.deinit();
    try window.frame();
    return window;
}

/// Runs the body again, and the frame after.
fn change(window: *TestWindow) !void {
    window.invalidate();
    try window.frame();
}

fn widthOf(window: *const TestWindow, box: u32) style.Sizing {
    return computed(window, .index(box)).width;
}

fn fixed(value: f32) style.Sizing {
    return .{ .fixed = value };
}

test "a restyle of an element whose custom properties stayed substitutes no value again" {
    const state: State = .{};
    var window = try open(&state, ".page { --pad: 2px; --edge: var(--pad) } .box { width: 40px; height: 40px; padding: var(--pad); gap: var(--edge) } .box:hover { width: calc(40px + var(--pad)) }");
    defer window.deinit();
    const resolver = &window.core.styles.?.resolver;
    // The first hover meets the width of a hovered box.
    try window.dispatch(.{ .pointer_move = .{ .x = 5, .y = 5 } });
    try window.frame();
    try testing.expectEqual(fixed(42), widthOf(&window, 0));
    const count = resolver.substituted;
    for (0..3) |_| {
        try window.dispatch(.{ .pointer_move = .{ .x = 5, .y = 60 } });
        try window.frame();
        try testing.expectEqual(fixed(40), widthOf(&window, 0));
        try window.dispatch(.{ .pointer_move = .{ .x = 5, .y = 5 } });
        try window.frame();
        try testing.expectEqual(fixed(42), widthOf(&window, 0));
    }
    try testing.expectEqual(count, resolver.substituted);
    try testing.expectEqual(Edges.all(2), computed(&window, .index(0)).padding);
}

test "a value takes a custom property that changed on the element around, and one that reads it" {
    var state: State = .{ .own = "3px" };
    var window = try open(&state, ".page { --pad: 2px; --edge: var(--own, 1px) } .large { --pad: 9px } .box { padding: var(--pad); width: var(--edge) }");
    defer window.deinit();
    try testing.expectEqual(Edges.all(2), computed(&window, .index(1)).padding);
    try testing.expectEqual(fixed(3), widthOf(&window, 1));
    state.page = classesOf(&.{ "page", "large" });
    state.own = "4px";
    try change(&window);
    try testing.expectEqual(Edges.all(9), computed(&window, .index(1)).padding);
    try testing.expectEqual(fixed(4), widthOf(&window, 1));
    state = .{};
    try change(&window);
    try testing.expectEqual(Edges.all(2), computed(&window, .index(1)).padding);
    try testing.expectEqual(fixed(1), widthOf(&window, 1));
}

test "a sheet read again gives a value its custom property, and a registered one the initial value it names now" {
    const state: State = .{};
    // No custom property gives the width yet, so it is invalid at
    // computed-value time.
    var window = try open(&state, ".page { --pad: 2px } .box { width: var(--w); padding: var(--pad) }");
    defer window.deinit();
    try testing.expectEqual(style.Sizing.auto, widthOf(&window, 0));
    try window.setSheet(".page { --pad: 3px; --w: 8px } .box { width: var(--w); padding: var(--pad) }", null);
    try window.frame();
    try testing.expectEqual(fixed(8), widthOf(&window, 0));
    try testing.expectEqual(Edges.all(3), computed(&window, .index(0)).padding);
    inline for (.{ "5px", "6px" }) |initial| {
        try window.setSheet("@property --w { syntax: \"<length>\"; inherits: true; initial-value: " ++ initial ++ " } .page { --pad: 2px } .box { width: var(--w); padding: var(--pad) }", null);
        try window.frame();
        try testing.expectEqual(fixed(if (initial[0] == '5') 5 else 6), widthOf(&window, 0));
        try testing.expectEqual(Edges.all(2), computed(&window, .index(0)).padding);
    }
}

test "a value takes the other branch of its if() when a media() test flips, in the sheet or in what a body declares" {
    // Each alone, since what a body declares changes the custom properties
    // that the value of the sheet reads.
    const in_sheet: State = .{};
    var sheet_window = try open(&in_sheet, ".page { --pad: 2px } .box { width: if(media(width > 600px): var(--pad); else: 1px) }");
    defer sheet_window.deinit();
    const in_body: State = .{ .own = "if(media(width > 600px): 2px; else: 1px)" };
    var body_window = try open(&in_body, ".box { width: var(--own) }");
    defer body_window.deinit();
    for ([_]*TestWindow{ &sheet_window, &body_window }) |window| for ([_]f32{ 400, 800, 400, 800 }) |width| {
        try window.resize(.{ .w = width, .h = 300 }, 1);
        try window.frame();
        try testing.expectEqual(0, window.core.stats.views_rendered);
        try testing.expectEqual(fixed(if (width > 600) 2 else 1), widthOf(window, 0));
    };
}

test "an env() gives its length in a sheet that keeps no other text, in what a body declares, and in a sheet read again" {
    var state: State = .{};
    var window = try open(&state, ".box { width: calc(7px + env(safe-area-inset-top)); height: var(--own, 1px) }");
    defer window.deinit();
    try testing.expectEqual(fixed(7), widthOf(&window, 0));
    try testing.expectEqual(fixed(1), computed(&window, .index(0)).height);
    state.own = "calc(8px + env(safe-area-inset-left, 1px))";
    try change(&window);
    try testing.expectEqual(fixed(8), computed(&window, .index(0)).height);
    for ([_][]const u8{ ".page { --w: env(safe-area-inset-top) } .box { width: calc(9px + var(--w)) }", "@property --w { syntax: \"<length>\"; inherits: true; initial-value: 3px } .page { --w: env(safe-area-inset-top) } .box { width: calc(9px + var(--w)) }" }) |sheet| {
        try window.setSheet(sheet, null);
        try window.frame();
        try testing.expectEqual(fixed(9), widthOf(&window, 0));
    }
}

test "attr() reads each element, though they share their custom properties" {
    var state: State = .{};
    var window = try open(&state, ".page { --pad: 2px } .box { width: calc(attr(data-w type(<length>)) + var(--pad)) }");
    defer window.deinit();
    try testing.expectEqual(fixed(12), widthOf(&window, 0));
    try testing.expectEqual(fixed(22), widthOf(&window, 1));
    state.widths = .{ "20px", "10px" };
    try change(&window);
    try testing.expectEqual(fixed(22), widthOf(&window, 0));
    try testing.expectEqual(fixed(12), widthOf(&window, 1));
}

// The integer is written as a moving one is, so that their text is the same.
test "a value follows a custom property that a transition moves, and a style() test asks of it" {
    var state: State = .{};
    var window = try open(&state,
        \\@property --w { syntax: "<length>"; inherits: true; initial-value: 0px }
        \\@property --n { syntax: "<integer>"; inherits: true; initial-value: 0 }
        \\.page { --w: 10px; --n: 0; transition: --w 100s linear, --n 100s linear }
        \\.large { --w: 110px; --n: 100 }
        \\.box { width: if(media(width > 0px): var(--w); else: 0px); height: if(style(--n: +0000000003): 33px; else: 1px) }
    );
    defer window.deinit();
    state.page = classesOf(&.{ "page", "large" });
    try change(&window);
    for (1..7) |second| {
        try window.runTimers(.fromNanoseconds(@intCast(second * std.time.ns_per_s)));
        try window.runFrameTimers();
        try window.frame();
        try testing.expectApproxEqAbs(10 + @as(f32, @floatFromInt(second)), widthOf(&window, 0).fixed, 0.001);
        try testing.expectEqual(fixed(if (second == 3) 33 else 1), computed(&window, .index(0)).height);
    }
}

test "the substitutions kept have a bound" {
    var state: State = .{};
    var window = try open(&state, ".box { width: var(--own); padding: var(--own) }");
    defer window.deinit();
    const resolver = &window.core.styles.?.resolver;
    resolver.limit = 8;
    var buffer: [8]u8 = undefined;
    for (1..40) |width| {
        state.own = try std.mem.print(&buffer, "{d}px", .{width});
        try change(&window);
        try testing.expectEqual(fixed(@floatFromInt(width)), widthOf(&window, 0));
        try testing.expect(resolver.substitutions.count() <= resolver.limit + 2);
    }
}
