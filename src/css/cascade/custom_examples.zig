//! Custom properties that a program gives its elements at run time with
//! `Ui.setCustom` and `Ui.printCustom`, as computed-style tests through a
//! window styled by a sheet: how they meet the sheet's declarations in the
//! cascade, and what a change of one restyles.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const style = @import("../../style.zig");
const Ui = @import("../../Ui.zig");
const TestWindow = @import("../../testing.zig").Window;
const Harness = @import("../../testing/Harness.zig");
const Core = @import("../../Window.zig");
const Tape = @import("../../Tape.zig");
const examples = @import("examples.zig");
const Color = geometry.Color;
const classes = examples.classes;
const computed = examples.computed;
const textColor = examples.textColor;

/// A custom property a test page gives an element.
const Custom = struct { name: []const u8, value: []const u8 };

/// One element of a test page, the custom properties the page gives it, and
/// what is declared inside it.
const Element = struct {
    box: style.Box = .{},
    customs: []const Custom = &.{},
    children: []const Element = &.{},
    /// A text declared inside it, after its children.
    text: ?[]const u8 = null,
};

const Page = struct {
    pub const Props = struct { root: *const Element };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        declare(ui, props.root);
    }
};

fn declare(ui: *Ui, element: *const Element) void {
    const node = ui.open(element.box);
    defer ui.close(node);
    for (element.customs) |custom| ui.setCustom(node, custom.name, custom.value);
    for (element.children) |*child| declare(ui, child);
    if (element.text) |words| ui.write(words, .{});
}

/// A window of `root`, styled by `sheet`, after its first frame.
fn open(root: *const Element, sheet: []const u8) !TestWindow {
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{ .root = root }, .{ .sheet = sheet });
    errdefer window.deinit();
    try window.frame();
    return window;
}

test "a custom property the program gives an element wins over the sheet's, and loses to an important one" {
    const root: Element = .{
        .children = &.{
            .{ .box = .{ .id = .named("a"), .classes = classes(&.{"a"}) }, .customs = &.{.{ .name = "--c", .value = "#00ff00" }}, .children = &.{
                .{ .box = .{ .id = .named("inner"), .classes = classes(&.{"inner"}) }, .text = "inner" },
            } },
            .{ .box = .{ .id = .named("b"), .classes = classes(&.{"b"}) }, .customs = &.{.{ .name = "--c", .value = "#00ff00" }} },
            // A name with no two dashes names no custom property, and is not
            // kept.
            .{ .box = .{ .id = .named("c"), .classes = classes(&.{"a"}) }, .customs = &.{.{ .name = "c", .value = "#00ff00" }} },
        },
    };
    var window = try open(&root,
        \\.a { --c: #ff0000; background-color: var(--c) }
        \\.b { --c: #0000ff !important; background-color: var(--c) }
        \\.inner { color: var(--c) }
    );
    defer window.deinit();
    try testing.expectEqual(Color.rgb(0x00ff00), computed(&window, .named("a")).background);
    // A descendant inherits it, as it inherits any custom property.
    try testing.expectEqual(Color.rgb(0x00ff00), textColor(&window, .named("inner")));
    try testing.expectEqual(Color.rgb(0x0000ff), computed(&window, .named("b")).background);
    try testing.expectEqual(Color.rgb(0xff0000), computed(&window, .named("c")).background);
}

test "a value the program gives reads other custom properties with var(), takes a fallback, and a cycle makes it invalid" {
    const root: Element = .{
        .box = .{ .classes = classes(&.{"outer"}) },
        .customs = &.{
            .{ .name = "--x", .value = "var(--y)" },
            .{ .name = "--z", .value = "var(--missing, #abcdef)" },
            .{ .name = "--p", .value = "var(--q)" },
            .{ .name = "--q", .value = "var(--p)" },
        },
        .children = &.{
            .{ .box = .{ .id = .named("x"), .classes = classes(&.{"x"}) } },
            .{ .box = .{ .id = .named("z"), .classes = classes(&.{"z"}) } },
            .{ .box = .{ .id = .named("p"), .classes = classes(&.{"p"}) } },
            // A value that is no `<declaration-value>` is no declaration, and
            // the sheet's stays.
            .{ .box = .{ .id = .named("bad"), .classes = classes(&.{"bad"}) }, .customs = &.{.{ .name = "--w", .value = "#ff0000 )" }} },
        },
    };
    var window = try open(&root,
        \\.outer { --y: #123456; --w: #654321 }
        \\.x { background-color: var(--x) }
        \\.z { background-color: var(--z) }
        \\.p { background-color: var(--p, #00ff00) }
        \\.bad { background-color: var(--w) }
    );
    defer window.deinit();
    try testing.expectEqual(Color.rgb(0x123456), computed(&window, .named("x")).background);
    try testing.expectEqual(Color.rgb(0xabcdef), computed(&window, .named("z")).background);
    // Both custom properties of the cycle are guaranteed-invalid, and a
    // var() of one takes its fallback (css-variables-1 §cycles).
    try testing.expectEqual(Color.rgb(0x00ff00), computed(&window, .named("p")).background);
    try testing.expectEqual(Color.rgb(0x654321), computed(&window, .named("bad")).background);
}

/// A page whose element sets `--c` to what `color` holds, with a view
/// mounted inside it whose text the sheet colors with `--c`, and the times
/// that view's body ran.
const Ripple = struct {
    pub const Props = struct { color: *const []const u8, runs: *u32 };

    pub fn render(_: *Ripple, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .id = .named("page"), .classes = classes(&.{"page"}) });
        defer ui.close(page);
        ui.setCustom(page, "--c", props.color.*);
        ui.write("a", .{});
        _ = ui.mount(Inner, .{ .runs = props.runs }, .{});
    }

    const Inner = struct {
        pub const Props = struct { runs: *u32 };

        pub fn render(_: *Inner, ui: *Ui, props: Inner.Props) !void {
            props.runs.* += 1;
            const box = ui.open(.{ .classes = classes(&.{"inner"}) });
            defer ui.close(box);
            ui.write("b", .{});
        }
    };
};

test "a changed custom property restyles its element and the views inside it with no body, and the same value restyles nothing" {
    var color: []const u8 = "#ff0000";
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Ripple, .{ .color = &color, .runs = &runs }, .{
        .sheet = ".page { background-color: var(--c) } .inner { color: var(--c) }",
    });
    defer window.deinit();
    try window.frame();
    var buffer: [2][2]u32 = undefined;
    try testing.expectEqualSlices([2]u32, &.{ .{ 0x000000, 14 }, .{ 0xff0000, 14 } }, try examples.glyphs(&window, &buffer));
    try testing.expectEqual(1, runs);

    color = "#0000ff";
    window.invalidate();
    try window.frame();
    try testing.expectEqual(1, runs);
    try testing.expectEqual(1, window.core.stats.views_rendered);
    try testing.expectEqual(Color.rgb(0x0000ff), computed(&window, .named("page")).background);
    try testing.expectEqualSlices([2]u32, &.{ .{ 0x000000, 14 }, .{ 0x0000ff, 14 } }, try examples.glyphs(&window, &buffer));
    try testing.expect(isRestyled(&window, 1));

    // The same value again restyles the page, whose body ran, and leaves
    // the view inside it alone.
    window.invalidate();
    try window.frame();
    try testing.expectEqual(1, runs);
    try testing.expect(!isRestyled(&window, 1));
    try testing.expectEqualSlices([2]u32, &.{ .{ 0x000000, 14 }, .{ 0x0000ff, 14 } }, try examples.glyphs(&window, &buffer));
}

/// Whether the last frame restyled view `row`.
fn isRestyled(window: *const TestWindow, row: u32) bool {
    const styles = window.core.styles.?;
    return styles.views.items[row].pass == styles.pass;
}

/// A page whose element a click gives the next of `colors` as `--c`, which
/// the sheet paints it with, and whose body counts its renders.
const Painter = struct {
    clicks: usize = 0,

    pub const Props = struct { colors: []const []const u8, renders: *u32 };

    pub fn render(self: *Painter, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .id = .named("page"), .classes = classes(&.{"page"}), .clickable = true });
        defer ui.close(page);
        if (ui.wasClicked(page)) self.clicks += 1;
        if (ui.mode == .render) props.renders.* += 1;
        ui.setCustom(page, "--c", props.colors[self.clicks % props.colors.len]);
    }
};

test "a click that changes a custom property restyles its element, and one that gives the same value draws nothing" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var renders: u32 = 0;
    const colors = [_][]const u8{ "#ff0000", "#0000ff", "#0000ff" };
    const driver = try harness.openWindow(Painter, .{ .colors = &colors, .renders = &renders }, .{
        .sheet = ".page { width: 100px; height: 100px; background-color: var(--c) }",
    });
    try testing.expectEqual(Color.rgb(0xff0000), backgroundOf(&driver.window.core, .named("page")));

    try driver.click(.{ .id = .named("page") });
    try testing.expectEqual(Color.rgb(0x0000ff), backgroundOf(&driver.window.core, .named("page")));

    // The body runs for the click and gives the value it gave before, so
    // the window keeps what it drew.
    const rendered = renders;
    const undrawn = driver.window.undrawn_frames;
    try driver.click(.{ .id = .named("page") });
    try testing.expectEqual(rendered + 1, renders);
    try testing.expectEqual(undrawn + 1, driver.window.undrawn_frames);
    try testing.expectEqual(Color.rgb(0x0000ff), backgroundOf(&driver.window.core, .named("page")));
}

/// The background the cascade computed for the element named `id` in the
/// root view of a window of any backend.
fn backgroundOf(core: *const Core, id: Tape.Id) Color {
    const tape = &core.views.items(.tape)[Core.root];
    const nodes = tape.nodes.slice();
    for (nodes.items(.key), nodes.items(.parent), 0..) |key, parent, n| {
        const parent_key = if (parent != n) nodes.items(.key)[parent] else core.views.items(.key)[Core.root];
        if (key != Tape.hashKey(parent_key, id, 0)) continue;
        const declared = core.styles.?.declaredOf(tape, @intCast(n)) catch @panic("out of memory");
        return declared.background;
    }
    @panic("no element has the id");
}

/// A page of three elements, each of which takes its width from a custom
/// property that the page prints from `step`.
const Bars = struct {
    pub const Props = struct { step: *const u32 };

    pub fn render(_: *Bars, ui: *Ui, props: Props) !void {
        const page = ui.open(.{});
        defer ui.close(page);
        for (0..3) |i| {
            const bar = ui.open(.{ .classes = classes(&.{"bar"}) });
            defer ui.close(bar);
            ui.printCustom(bar, "--w", "{d}px", .{((props.step.* + i) % 4) * 10});
        }
    }
};

test "a warm frame whose custom properties change among values it met before allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var step: u32 = 0;
    var window: TestWindow = try .init(failing.allocator(), testing.io, Bars, .{ .step = &step }, .{
        .sheet = ".bar { width: var(--w); height: 4px }",
    });
    defer window.deinit();
    try window.frame();
    // Each value once, to warm up.
    for (1..4) |next| {
        step = @intCast(next);
        window.invalidate();
        try window.frame();
    }
    for (1..9) |next| {
        step = @intCast(next % 4);
        const before = failing;
        window.invalidate();
        try window.frame();
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.deallocations, failing.deallocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    }
    // The last frame printed 0, 10 and 20 pixels, after the page.
    const bars = window.core.views.items(.tape)[0].nodes.items(.rect);
    try testing.expectEqual(10, bars[2].w);
    try testing.expectEqual(20, bars[3].w);
}

/// A page whose element takes the class `on` while `is_on` holds, with a
/// view mounted inside it whose body counts its runs.
const Toggle = struct {
    pub const Props = struct { is_on: *const bool, runs: *u32 };

    pub fn render(_: *Toggle, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .id = .named("page"), .classes = if (props.is_on.*) classes(&.{ "page", "on" }) else classes(&.{"page"}) });
        defer ui.close(page);
        _ = ui.mount(Ripple.Inner, .{ .runs = props.runs }, .{});
    }
};

const toggle_sheet =
    \\@property --r { syntax: "<length>"; inherits: true; initial-value: 0px }
    \\@property --c { syntax: "<color>"; inherits: true; initial-value: black }
    \\.page { --r: 0px; --c: #ff0000; --w: 10px; transition: --r 1s linear, --c 1s linear, --w 1s linear allow-discrete; width: var(--r); height: 4px; background-color: var(--c) }
    \\.page.on { --r: 100px; --c: #0000ff; --w: 20px }
    \\.inner { width: var(--w); height: 2px }
;

/// Moves the window's clock to `seconds` and takes the frame there, as an
/// app does when the platform takes a frame.
fn frameAt(window: *TestWindow, seconds: f64) !void {
    try window.runTimers(.fromNanoseconds(@intFromFloat(seconds * std.time.ns_per_s)));
    try window.runFrameTimers();
    try window.frame();
}

test "a registered custom property moves by its computed value through a transition, which runs no body, and an unregistered one flips at the midpoint" {
    var is_on = false;
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Toggle, .{ .is_on = &is_on, .runs = &runs }, .{ .sheet = toggle_sheet });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(0, examples.rect(&window, .named("page")).w);
    try testing.expect(!window.hasFrameTimers());

    is_on = true;
    window.invalidate();
    try window.frame();
    try testing.expect(window.hasFrameTimers());
    // At the change, each shows where it started.
    try testing.expectEqual(0, examples.rect(&window, .named("page")).w);
    try testing.expectEqual(Color.rgb(0xff0000), computed(&window, .named("page")).background);

    try frameAt(&window, 0.25);
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqual(25, examples.rect(&window, .named("page")).w);
    // A var() in the view inside reads the start value before the
    // midpoint.
    try testing.expectEqual(10, window.core.views.items(.tape)[1].nodes.items(.rect)[0].w);

    try frameAt(&window, 0.5);
    try testing.expectEqual(50, examples.rect(&window, .named("page")).w);
    // Red to blue meets halfway in sRGB.
    try testing.expectEqual(Color.rgb(0x800080), computed(&window, .named("page")).background);

    try frameAt(&window, 0.75);
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqual(75, examples.rect(&window, .named("page")).w);
    try testing.expectEqual(20, window.core.views.items(.tape)[1].nodes.items(.rect)[0].w);

    try frameAt(&window, 1.25);
    try testing.expectEqual(100, examples.rect(&window, .named("page")).w);
    try testing.expectEqual(Color.rgb(0x0000ff), computed(&window, .named("page")).background);
    try testing.expect(!window.hasFrameTimers());
    // Neither body ran while the properties moved.
    try testing.expectEqual(1, runs);
}

test "a change back while a registered custom property moves reverses it in the time it has run" {
    var is_on = false;
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Toggle, .{ .is_on = &is_on, .runs = &runs }, .{ .sheet = toggle_sheet });
    defer window.deinit();
    try window.frame();
    is_on = true;
    window.invalidate();
    try window.frame();
    try frameAt(&window, 0.25);
    try testing.expectEqual(25, examples.rect(&window, .named("page")).w);

    is_on = false;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(25, examples.rect(&window, .named("page")).w);
    // Back to 0 in the quarter of a second it ran.
    try frameAt(&window, 0.35);
    try testing.expectEqual(15, examples.rect(&window, .named("page")).w);
    try frameAt(&window, 0.5);
    try testing.expectEqual(0, examples.rect(&window, .named("page")).w);
    try testing.expect(!window.hasFrameTimers());
}

const keyframes_sheet =
    \\@property --r { syntax: "<length>"; inherits: true; initial-value: 0px }
    \\@property --c { syntax: "<color>"; inherits: true; initial-value: black }
    \\@keyframes grow { from { --r: 0px; --c: #ff0000 } 50% { --w: 20px } to { --r: 100px; --c: #0000ff } }
    \\.page { --w: 10px; width: var(--r); height: 4px; background-color: var(--c) }
    \\.page.on { animation: grow 1s linear }
    \\.inner { width: var(--w); height: 2px }
;

test "keyframes move a registered custom property by its computed value, which runs no body, and flip an unregistered one half way between keyframes" {
    var is_on = false;
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Toggle, .{ .is_on = &is_on, .runs = &runs }, .{ .sheet = keyframes_sheet });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(0, examples.rect(&window, .named("page")).w);

    is_on = true;
    window.invalidate();
    try window.frame();
    try testing.expect(window.hasFrameTimers());
    try testing.expectEqual(0, examples.rect(&window, .named("page")).w);
    try testing.expectEqual(Color.rgb(0xff0000), computed(&window, .named("page")).background);

    try frameAt(&window, 0.2);
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqual(20, examples.rect(&window, .named("page")).w);
    // `--w` runs from the element's own 10px at 0 to 20px at the middle
    // keyframe, and shows the first until half way between them.
    try testing.expectEqual(10, window.core.views.items(.tape)[1].nodes.items(.rect)[0].w);

    try frameAt(&window, 0.5);
    try testing.expectEqual(50, examples.rect(&window, .named("page")).w);
    try testing.expectEqual(Color.rgb(0x800080), computed(&window, .named("page")).background);

    try frameAt(&window, 0.6);
    try testing.expectEqual(60, examples.rect(&window, .named("page")).w);
    try testing.expectEqual(20, window.core.views.items(.tape)[1].nodes.items(.rect)[0].w);

    try frameAt(&window, 0.8);
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqual(80, examples.rect(&window, .named("page")).w);
    try testing.expectEqual(10, window.core.views.items(.tape)[1].nodes.items(.rect)[0].w);

    // Past its end, with no fill, each takes the element's own value again:
    // the initial values of the registered ones.
    try frameAt(&window, 1.25);
    try testing.expectEqual(0, examples.rect(&window, .named("page")).w);
    try testing.expectEqual(Color.rgb(0x000000), computed(&window, .named("page")).background);
    try testing.expectEqual(10, window.core.views.items(.tape)[1].nodes.items(.rect)[0].w);
    try testing.expect(!window.hasFrameTimers());
    try testing.expectEqual(1, runs);
}

test "keyframes move a custom property that no rule declares, from the frame that starts them on" {
    const sheet =
        \\@property --r { syntax: "<length>"; inherits: false; initial-value: 6px }
        \\@keyframes grow { from { --r: 40px } to { --r: 140px } }
        \\@keyframes flip { from { --u: 40px } to { --u: 80px } }
        \\.page { width: var(--r); height: 4px; animation: grow 1s linear }
        \\.page.on { animation: grow 1s linear 1s }
        \\.inner { width: var(--u, 6px); height: 2px; animation: flip 1s linear }
    ;
    for ([_]bool{ false, true }) |is_delayed| {
        var is_on = is_delayed;
        var runs: u32 = 0;
        var window: TestWindow = try .init(testing.allocator, testing.io, Toggle, .{ .is_on = &is_on, .runs = &runs }, .{ .sheet = sheet });
        defer window.deinit();
        const start: f64 = if (is_delayed) 1 else 0;
        const inner = struct {
            fn width(of: *const TestWindow) f32 {
                return of.core.views.items(.tape)[1].nodes.items(.rect)[0].w;
            }
        }.width;
        try frameAt(&window, 0);
        try testing.expectEqual(@as(f32, if (is_delayed) 6 else 40), examples.rect(&window, .named("page")).w);
        try testing.expectEqual(40, inner(&window));
        try testing.expect(window.hasFrameTimers());
        try frameAt(&window, start + 0.25);
        try testing.expectEqual(65, examples.rect(&window, .named("page")).w);
        try frameAt(&window, start + 0.75);
        try testing.expectEqual(115, examples.rect(&window, .named("page")).w);
        try testing.expectEqual(@as(f32, if (is_delayed) 6 else 80), inner(&window));
        try frameAt(&window, start + 1.25);
        try testing.expectEqual(6, examples.rect(&window, .named("page")).w);
        try testing.expectEqual(6, inner(&window));
        try testing.expect(!window.hasFrameTimers());
        try testing.expectEqual(1, runs);
    }
}

test "a CSS-wide keyword in a keyframe gives a custom property another's value (css-cascade-5 §defaulting-keywords)" {
    const root: examples.Element = .{ .children = &.{
        .{ .box = .{ .id = .named("outer"), .classes = examples.classes(&.{"outer"}) }, .children = &.{
            .{ .box = .{ .id = .named("inner"), .classes = examples.classes(&.{"inner"}) } },
        } },
    } };
    var window = try examples.open(&root,
        \\@property --w { syntax: "<length>"; inherits: false; initial-value: 10px }
        \\@property --h { syntax: "<length>"; inherits: false; initial-value: 10px }
        \\@property --p { syntax: "<length>"; inherits: true; initial-value: 10px }
        \\@property --m { syntax: "<length>"; inherits: false; initial-value: 10px }
        \\@keyframes move {
        \\  from { --w: 50px; --h: 50px; --p: 50px; --m: 50px }
        \\  to { --w: revert-layer; --h: unset; --p: unset; --m: inherit }
        \\}
        \\.outer { --p: 30px; --m: 20px }
        \\.inner { --w: 150px; --h: 150px; --p: 150px; --m: 150px }
        \\.inner { width: var(--w); height: var(--h); padding: 0 var(--m) 0 var(--p) }
        \\.inner { animation: move 2s linear -1s paused }
    );
    defer window.deinit();
    const inner = computed(&window, .named("inner"));
    try testing.expectEqual(style.Sizing{ .fixed = 100 }, inner.width);
    try testing.expectEqual(style.Sizing{ .fixed = 30 }, inner.height);
    try testing.expectEqual(40, inner.padding.left);
    try testing.expectEqual(35, inner.padding.right);
}

test "an important declaration of a custom property beats its keyframes, and a paused animation holds where it is" {
    var is_on = false;
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Toggle, .{ .is_on = &is_on, .runs = &runs }, .{
        .sheet =
        \\@property --r { syntax: "<length>"; inherits: true; initial-value: 0px }
        \\@keyframes grow { to { --r: 100px; --h: 8px } }
        \\.page { --h: 4px !important; width: var(--r); height: var(--h); animation: grow 1s linear }
        \\.page.on { animation-play-state: paused }
        \\.inner { width: 2px; height: 2px }
        ,
    });
    defer window.deinit();
    try window.frame();
    try frameAt(&window, 0.5);
    try testing.expectEqual(50, examples.rect(&window, .named("page")).w);
    try testing.expectEqual(4, examples.rect(&window, .named("page")).h);

    is_on = true;
    window.invalidate();
    try window.frame();
    try frameAt(&window, 0.9);
    try testing.expectEqual(50, examples.rect(&window, .named("page")).w);
    try testing.expect(!window.hasFrameTimers());

    // Running again goes on from the half it had run.
    try window.runTimers(.fromNanoseconds(std.time.ns_per_s));
    is_on = false;
    window.invalidate();
    try window.frame();
    try frameAt(&window, 1.25);
    try testing.expectEqual(75, examples.rect(&window, .named("page")).w);
}

/// A page whose element prints the radius of its gradient from `radius`.
const Ring = struct {
    pub const Props = struct { radius: *const u32 };

    pub fn render(_: *Ring, ui: *Ui, props: Props) !void {
        const ring = ui.open(.{ .id = .named("ring"), .classes = classes(&.{"ring"}) });
        defer ui.close(ring);
        ui.printCustom(ring, "--r", "{d}px", .{props.radius.*});
    }
};

test "an image that reads a custom property of a new value at every frame keeps a bounded number of classes" {
    var radius: u32 = 1;
    var window: TestWindow = try .init(testing.allocator, testing.io, Ring, .{ .radius = &radius }, .{
        .sheet = ".ring { width: 100px; height: 100px; background-image: radial-gradient(circle var(--r) at 50px 50px, #ff0000, transparent) }",
    });
    defer window.deinit();
    const resolver = &window.core.styles.?.resolver;
    resolver.kept_limit = 8;
    try window.frame();
    var most: usize = 0;
    for (2..40) |next| {
        radius = @intCast(next);
        window.invalidate();
        try window.frame();
        most = @max(most, resolver.kept.items.len);
        try testing.expectEqual(0, resolver.forgotten.items.len);
    }
    // Past the limit the cascade forgot them and restyled every view, which
    // kept the class of the value each element reads now.
    try testing.expect(most <= resolver.kept_limit + 1);
    try testing.expect(resolver.kept.items.len >= 1);
    // The ring still draws its gradient.
    try testing.expect(window.core.views.items(.tape)[0].decorOf(examples.find(&window, .named("ring"))) != null);
}

test "inherit takes the parent's value of a custom property that its @property keeps from inheriting" {
    var window = try examples.open(&.{ .box = .{ .classes = classes(&.{"outer"}) }, .children = &.{
        .{ .box = .{ .id = .named("named"), .classes = classes(&.{"named"}) } },
        .{ .box = .{ .id = .named("left"), .classes = classes(&.{"left"}) } },
    } },
        \\@property --x { syntax: "<length>"; inherits: false; initial-value: 3px }
        \\.outer { --x: 40px; width: 200px }
        \\.named { --x: inherit }
        \\.named, .left { width: var(--x); height: 1px }
    );
    defer window.deinit();
    try testing.expectEqual(40, examples.rect(&window, .named("named")).w);
    try testing.expectEqual(3, examples.rect(&window, .named("left")).w);
}
