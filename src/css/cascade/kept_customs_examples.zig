//! The custom properties an element takes from those kept for its rules and
//! its parent's, as computed-style tests: what a restyle gathers again, and
//! what beside the rules changes the values they make.

const std = @import("std");
const testing = std.testing;
const style = @import("../../style.zig");
const Ui = @import("../../Ui.zig");
const TestWindow = @import("../../testing.zig").Window;
const examples = @import("examples.zig");
const Element = examples.Element;
const classes = examples.classes;
const computed = examples.computed;
const open = examples.open;

/// A box named `id` of the class `a`.
fn boxOf(comptime id: []const u8) Element {
    return comptime .{ .box = .{ .id = .named(id), .classes = classes(&.{"a"}) } };
}

/// A box named `id` of the class `a` whose attribute `data-w` is `width`.
fn boxSized(comptime id: []const u8, comptime width: []const u8) Element {
    return comptime .{ .box = .{ .id = .named(id), .classes = classes(&.{"a"}), .attributes = &.{.{ .name = .named("data-w"), .value = width }} } };
}

fn expectWidth(window: *const TestWindow, comptime id: []const u8, expected: f32) !void {
    try testing.expectEqual(style.Sizing{ .fixed = expected }, computed(window, .named(id)).width);
}

test "an element restyled with the rules and the parent it had gathers no custom property again, and allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    const root: Element = .{ .box = .{ .id = .named("page"), .classes = classes(&.{"page"}) }, .children = &.{ boxOf("first"), boxOf("second") } };
    var window: TestWindow = try .init(failing.allocator(), testing.io, examples.Page, .{ .root = &root }, .{
        .sheet = ".page { --w: 10px; --h: var(--w) } .a { --both: calc(var(--w) + var(--h)); width: var(--both) }",
    });
    defer window.deinit();
    try window.frame();
    const stats = &window.core.styles.?.stats;
    // The page and the first of the two alike.
    try testing.expectEqual(2, stats.gathered);
    for (0..6) |frame| {
        const before = failing;
        window.invalidate();
        try window.frame();
        // The window keeps the last tape beside the new one, so both and
        // their lists find their room in the first frames.
        if (frame >= 3) try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    }
    try testing.expectEqual(2, stats.gathered);
    try expectWidth(&window, "second", 20);
}

/// The width of the element named `one` in a window styled by `sheet` as
/// the window goes from 400 pixels wide to 800 and back, twice.
fn expectWidths(sheet: []const u8, narrow: f32, wide: f32) !void {
    var window = try open(&.{ .children = &.{boxOf("one")} }, sheet);
    defer window.deinit();
    for ([_]f32{ 400, 800, 400, 800 }, [_]f32{ narrow, wide, narrow, wide }) |width, expected| {
        try window.resize(.{ .w = width, .h = 300 }, 1);
        try window.frame();
        try expectWidth(&window, "one", expected);
    }
}

test "a media() test of a custom property that flips gives a kept element another value" {
    try expectWidths(".a { --w: if(media(width > 500px): 30px; else: 40px); width: var(--w) }", 40, 30);
}

test "a layer that a media query places elsewhere gives a kept element another value" {
    try expectWidths(
        \\@media (width > 500px) { @layer late; }
        \\@layer early { .a { --w: 10px } }
        \\@layer late { .a { --w: 20px } }
        \\.a { width: var(--w) }
    , 20, 10);
}

test "elements of the same rules differ by their attributes and by which scoping root is nearer" {
    const inside: Element = .{ .box = .{ .id = .named("dark"), .classes = classes(&.{"s"}) } };
    const outside: Element = .{ .box = .{ .id = .named("light"), .classes = classes(&.{"s"}) } };
    var window = try open(&.{ .children = &.{
        boxSized("ten", "10"),
        boxSized("twenty", "20"),
        .{ .box = .{ .classes = classes(&.{"light"}) }, .children = &.{.{ .box = .{ .classes = classes(&.{"dark"}) }, .children = &.{inside} }} },
        .{ .box = .{ .classes = classes(&.{"dark"}) }, .children = &.{.{ .box = .{ .classes = classes(&.{"light"}) }, .children = &.{outside} }} },
    } },
        \\.a { --w: attr(data-w px); width: var(--w) }
        \\@scope (.dark) { .s { --w: 1px; width: var(--w) } }
        \\@scope (.light) { .s { --w: 2px; width: var(--w) } }
    );
    defer window.deinit();
    try expectWidth(&window, "ten", 10);
    try expectWidth(&window, "twenty", 20);
    try expectWidth(&window, "dark", 1);
    try expectWidth(&window, "light", 2);
}

/// Two boxes of one rule, each of which declares a width of its own.
const Bars = struct {
    pub const Props = struct {};

    pub fn render(_: *Bars, ui: *Ui, _: Props) !void {
        const page = ui.open(.{});
        defer ui.close(page);
        inline for (.{ "10px", "20px" }, .{ "ten", "twenty" }) |width, id| {
            const bar = ui.open(.{ .id = .named(id), .classes = classes(&.{"a"}) });
            defer ui.close(bar);
            ui.setCustom(bar, "--w", width);
        }
    }
};

test "elements of the same rules differ by the custom properties the program gives them" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Bars, .{}, .{ .sheet = ".a { --w: 5px; width: var(--w) }" });
    defer window.deinit();
    try window.frame();
    try expectWidth(&window, "ten", 10);
    try expectWidth(&window, "twenty", 20);
}

/// A page that takes the class `on` while `is_on` holds, with a box inside.
const Toggle = struct {
    pub const Props = struct { is_on: *const bool };

    pub fn render(_: *Toggle, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .classes = if (props.is_on.*) classes(&.{ "page", "on" }) else classes(&.{"page"}) });
        defer ui.close(page);
        ui.close(ui.open(.{ .id = .named("inside"), .classes = classes(&.{"a"}) }));
    }
};

test "an element whose custom property reads one in motion computes it at each frame" {
    var is_on = false;
    var window: TestWindow = try .init(testing.allocator, testing.io, Toggle, .{ .is_on = &is_on }, .{
        .sheet =
        \\@property --r { syntax: "<length>"; inherits: true; initial-value: 0px }
        \\@property --s { syntax: "<length>"; inherits: true; initial-value: 0px }
        \\.page { --r: 0px; transition: --r 1s linear }
        \\.page.on { --r: 100px }
        \\.a { --s: calc(var(--r) * 2); width: var(--s) }
        ,
    });
    defer window.deinit();
    try window.frame();
    is_on = true;
    window.invalidate();
    try window.frame();
    for ([_]f32{ 0.125, 0.25, 0.375, 0.5, 0.75 }) |seconds| {
        try window.runTimers(.fromNanoseconds(@intFromFloat(seconds * std.time.ns_per_s)));
        try window.runFrameTimers();
        try window.frame();
        try expectWidth(&window, "inside", seconds * 200);
    }
}

test "names that differ by their escapes alone are one custom property" {
    var window = try open(&.{ .children = &.{boxOf("one")} },
        \\.a { --wide: 1px; width: var(--wide) }
        \\.a { --\77 ide: 2px }
    );
    defer window.deinit();
    try expectWidth(&window, "one", 2);
}
