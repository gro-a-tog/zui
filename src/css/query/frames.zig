//! Tests of how a frame follows a sheet's conditions: crossing a breakpoint
//! restyles only the elements behind the changed queries and runs no body,
//! a resize that crosses none restyles nothing, and a container's size,
//! known after layout, restyles its descendants for the layout that follows.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const Ui = @import("../../Ui.zig");
const classes = @import("../classes.zig");
const query = @import("../query.zig");
const style = @import("../../style.zig");
const Style = @import("../cascade/Style.zig");
const TestWindow = @import("../../testing.zig").Window;
const examples = @import("../cascade/examples.zig");
const Color = geometry.Color;

/// A list of three cards, each a view of its own, whose bodies count their
/// runs.
const Cards = struct {
    pub const Props = struct { runs: *u32 };

    pub fn render(_: *Cards, ui: *Ui, props: Props) !void {
        props.runs.* += 1;
        const cards = ui.open(.{ .width = .fill, .classes = &.{.named("cards")} });
        defer ui.close(cards);
        for (0..3) |i| _ = ui.mount(Card, .{ .runs = props.runs }, .{ .id = .index(i) });
    }

    const Card = struct {
        pub const Props = struct { runs: *u32 };

        pub fn render(_: *Card, ui: *Ui, props: Card.Props) !void {
            props.runs.* += 1;
            ui.close(ui.open(.{ .classes = &.{.named("card")} }));
        }
    };
};

const cards_sheet =
    \\.cards { flex-direction: column; gap: 4px }
    \\.card { width: 50px; height: 20px; background-color: #3060c0 }
    \\@media (width >= 600px) {
    \\  .cards { flex-direction: row }
    \\  .card { width: 120px }
    \\}
;

/// The rectangle of slot `slot` of the root view, which mounts card
/// `slot - 1`.
fn slotRect(window: *const TestWindow, slot: u32) geometry.Rect {
    return window.core.views.items(.tape)[0].nodes.items(.rect)[slot];
}

/// The rectangle of the first card, in its own view.
fn cardRect(window: *const TestWindow) geometry.Rect {
    return window.core.views.items(.tape)[1].nodes.items(.rect)[0];
}

fn resize(window: *TestWindow, width: f32, height: f32, scale: f32) !void {
    window.core.styles.?.stats = .{};
    try window.dispatch(.{ .resize = .{ .size = .{ .w = width, .h = height }, .scale = scale } });
    try window.frame();
}

test "crossing a breakpoint on resize restyles what the query reaches and runs no body, and a resize that crosses none restyles nothing" {
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Cards, .{ .runs = &runs }, .{ .size = .{ .w = 400, .h = 300 }, .sheet = cards_sheet });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(4, runs);
    try testing.expectEqual(geometry.Rect{ .x = 0, .y = 24, .w = 50, .h = 20 }, slotRect(&window, 2));

    try resize(&window, 500, 300, 1);
    const styles = window.core.styles.?;
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqual(0, styles.stats.conditioned);
    try testing.expectEqual(0, styles.stats.alone);
    try testing.expectEqual(0, styles.stats.elements);
    try testing.expectEqual(geometry.Rect{ .x = 0, .y = 24, .w = 50, .h = 20 }, slotRect(&window, 2));

    try resize(&window, 700, 300, 1);
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqual(4, runs);
    try testing.expectEqual(4, styles.stats.conditioned);
    try testing.expectEqual(4, styles.stats.alone);
    try testing.expectEqual(0, styles.stats.views);
    try testing.expect(window.core.stats.layouts >= 4);
    try testing.expectEqual(geometry.Rect{ .x = 124, .y = 0, .w = 120, .h = 20 }, slotRect(&window, 2));

    try resize(&window, 650, 300, 1);
    try testing.expectEqual(0, styles.stats.conditioned);
    try resize(&window, 599, 300, 1);
    try testing.expectEqual(4, styles.stats.conditioned);
    try testing.expectEqual(geometry.Rect{ .x = 0, .y = 24, .w = 50, .h = 20 }, slotRect(&window, 2));
    try testing.expectEqual(4, runs);
}

test "a body that runs after a breakpoint was crossed applies the rules of the new range" {
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Cards, .{ .runs = &runs }, .{ .size = .{ .w = 700, .h = 300 }, .sheet = cards_sheet });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(geometry.Rect{ .x = 124, .y = 0, .w = 120, .h = 20 }, slotRect(&window, 2));
    try window.dispatch(.{ .resize = .{ .size = .{ .w = 300, .h = 300 }, .scale = 1 } });
    window.invalidate();
    for (window.core.views.items(.dirty)[1..]) |*marks| marks.render = true;
    try window.frame();
    try testing.expectEqual(8, runs);
    try testing.expectEqual(geometry.Rect{ .x = 0, .y = 24, .w = 50, .h = 20 }, slotRect(&window, 2));
}

test "declarations directly inside a @media nested in a style rule apply from a sheet read at run time, and a crossing restyles them alone" {
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Cards, .{ .runs = &runs }, .{
        .size = .{ .w = 400, .h = 300 },
        .sheet =
        \\.cards { flex-direction: column; gap: 4px }
        \\.card {
        \\  width: 50px; height: 20px;
        \\  @media (width >= 600px) {
        \\    width: 120px;
        \\    @supports (display: flex) { height: 30px }
        \\  }
        \\}
        ,
    });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(geometry.Rect{ .x = 0, .y = 24, .w = 50, .h = 20 }, slotRect(&window, 2));

    try resize(&window, 700, 300, 1);
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqual(3, window.core.styles.?.stats.conditioned);
    try testing.expectEqual(geometry.Rect{ .x = 0, .y = 34, .w = 120, .h = 30 }, slotRect(&window, 2));

    try resize(&window, 500, 300, 1);
    try testing.expectEqual(geometry.Rect{ .x = 0, .y = 24, .w = 50, .h = 20 }, slotRect(&window, 2));
    try testing.expectEqual(4, runs);
}

test "crossing a breakpoint that changes what an element's records hold, such as a margin, lays it out anew" {
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Cards, .{ .runs = &runs }, .{
        .size = .{ .w = 400, .h = 300 },
        .sheet = ".cards { flex-direction: column } .card { width: 50px; height: 20px } @media (width >= 600px) { .card { margin-left: 10px } }",
    });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(0, cardRect(&window).x);
    try resize(&window, 700, 300, 1);
    try testing.expectEqual(10, cardRect(&window).x);
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try resize(&window, 500, 300, 1);
    try testing.expectEqual(0, cardRect(&window).x);
    try testing.expectEqual(4, runs);
}

/// A box that declares a margin of its own.
const Margined = struct {
    pub const Props = struct {};

    pub fn render(_: *Margined, ui: *Ui, _: Props) !void {
        ui.close(ui.open(.{ .classes = &.{.named("card")}, .margin = .{ .left = .{ .fixed = 5 } } }));
    }
};

test "an element restyled alone across a breakpoint keeps the records it declared, and gets them back without the sheet" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Margined, .{}, .{
        .size = .{ .w = 400, .h = 300 },
        .sheet = ".card { width: 50px; height: 20px } @media (width >= 600px) { .card { width: 80px } }",
    });
    defer window.deinit();
    try window.frame();
    const rect = struct {
        fn of(w: *const TestWindow) geometry.Rect {
            return w.core.views.items(.tape)[0].nodes.items(.rect)[0];
        }
    }.of;
    try testing.expectEqual(geometry.Rect{ .x = 5, .y = 0, .w = 50, .h = 20 }, rect(&window));
    try resize(&window, 700, 300, 1);
    try testing.expectEqual(1, window.core.styles.?.stats.alone);
    try testing.expectEqual(geometry.Rect{ .x = 5, .y = 0, .w = 80, .h = 20 }, rect(&window));
    try window.setSheet(null, null);
    try window.frame();
    try testing.expectEqual(5, rect(&window).x);
}

/// One box whose color the sheet gives.
const Swatch = struct {
    pub const Props = struct {};

    pub fn render(_: *Swatch, ui: *Ui, _: Props) !void {
        ui.close(ui.open(.{ .classes = &.{.named("swatch")} }));
    }
};

fn swatchColor(window: *const TestWindow) Color {
    return window.core.views.items(.tape)[0].nodes.items(.paint)[0].background;
}

test "a layer first named inside @media moves in the layer order as the window crosses the condition, with no body" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Swatch, .{}, .{
        .size = .{ .w = 400, .h = 300 },
        .sheet =
        \\@media (width >= 600px) { @layer late { .swatch { background-color: #ff0000 } } }
        \\@layer first { .swatch { width: 10px; height: 10px; background-color: #0000ff } }
        \\@layer late { .swatch { background-color: #00ff00 } }
        ,
    });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(Color.rgb(0x00ff00), swatchColor(&window));
    try resize(&window, 700, 300, 1);
    try testing.expectEqual(Color.rgb(0x0000ff), swatchColor(&window));
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqual(1, window.core.styles.?.stats.views);
    try resize(&window, 650, 300, 1);
    try testing.expectEqual(0, window.core.styles.?.stats.views);
    try resize(&window, 500, 300, 1);
    try testing.expectEqual(Color.rgb(0x00ff00), swatchColor(&window));
}

test "a dark preference, less motion and a new scale restyle what their queries reach" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Swatch, .{}, .{
        .sheet =
        \\.swatch { width: 10px; height: 10px; background-color: #ffffff }
        \\@media (prefers-color-scheme: dark) { .swatch { background-color: #101010 } }
        \\@media (prefers-reduced-motion) { .swatch { width: 20px } }
        \\@media (min-resolution: 2dppx) { .swatch { height: 30px } }
        ,
    });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(Color.rgb(0xffffff), swatchColor(&window));

    window.core.styles.?.stats = .{};
    window.setPreferences(.{ .color_scheme = .dark });
    try window.frame();
    try testing.expectEqual(Color.rgb(0x101010), swatchColor(&window));
    try testing.expectEqual(1, window.core.styles.?.stats.conditioned);
    try testing.expectEqual(0, window.core.stats.views_rendered);

    window.setPreferences(.{ .color_scheme = .dark, .is_motion_reduced = true });
    try window.frame();
    try testing.expectEqual(20, window.core.views.items(.tape)[0].nodes.items(.rect)[0].w);

    try resize(&window, 800, 600, 2);
    try testing.expectEqual(30, window.core.views.items(.tape)[0].nodes.items(.rect)[0].h);
    try testing.expectEqual(1, window.core.styles.?.stats.conditioned);

    window.setPreferences(.{});
    try window.frame();
    try testing.expectEqual(Color.rgb(0xffffff), swatchColor(&window));
    try testing.expectEqual(10, window.core.views.items(.tape)[0].nodes.items(.rect)[0].w);
}

test "less transparency turns a see-through background solid with no body and the same layout" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Swatch, .{}, .{
        .sheet =
        \\.swatch { width: 10px; height: 10px; background-color: rgb(250 250 249 / 52%) }
        \\@media (prefers-reduced-transparency: reduce) { .swatch { background-color: #eceef2 } }
        ,
    });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(Color.rgba(0xfafaf985), swatchColor(&window));
    const rect = window.core.views.items(.tape)[0].nodes.items(.rect)[0];

    window.core.styles.?.stats = .{};
    window.setPreferences(.{ .is_transparency_reduced = true });
    try window.frame();
    try testing.expectEqual(Color.rgb(0xeceef2), swatchColor(&window));
    try testing.expectEqual(1, window.core.styles.?.stats.conditioned);
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqual(rect, window.core.views.items(.tape)[0].nodes.items(.rect)[0]);

    window.setDesktopPreferences(.{});
    try window.frame();
    try testing.expectEqual(Color.rgb(0xeceef2), swatchColor(&window));
    window.setPreferences(.{});
    try window.frame();
    try testing.expectEqual(Color.rgba(0xfafaf985), swatchColor(&window));
}

/// A page whose panel is half its width and a query container, with two
/// items in it and a view of one more item.
const Panel = struct {
    pub const Props = struct { runs: *u32 };

    pub fn render(_: *Panel, ui: *Ui, props: Props) !void {
        props.runs.* += 1;
        const page = ui.open(.{ .classes = &.{.named("page")}, .width = .fill, .direction = .row });
        defer ui.close(page);
        const panel = ui.open(.{ .classes = &.{.named("panel")} });
        defer ui.close(panel);
        ui.close(ui.open(.{ .classes = &.{.named("item")} }));
        ui.close(ui.open(.{ .classes = &.{.named("item")} }));
        _ = ui.mount(Item, .{ .runs = props.runs }, .{});
    }

    const Item = struct {
        pub const Props = struct { runs: *u32 };

        pub fn render(_: *Item, ui: *Ui, props: Item.Props) !void {
            props.runs.* += 1;
            ui.close(ui.open(.{ .classes = &.{.named("item")} }));
        }
    };
};

const panel_sheet =
    \\.panel { container-type: inline-size; width: 50%; padding: 5px; flex-direction: column }
    \\.item { width: 40px; height: 10px }
    \\@container (width > 250px) { .item { width: 200px; height: 12px } }
;

fn itemRect(window: *const TestWindow, node: u32) geometry.Rect {
    return window.core.views.items(.tape)[0].nodes.items(.rect)[node];
}

fn innerItemRect(window: *const TestWindow) geometry.Rect {
    return window.core.views.items(.tape)[1].nodes.items(.rect)[0];
}

test "a container's size, known after its layout, styles its descendants before they are laid out again" {
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Panel, .{ .runs = &runs }, .{ .size = .{ .w = 400, .h = 300 }, .sheet = panel_sheet });
    defer window.deinit();
    try window.frame();
    // The panel is 200 wide, and its content box 190.
    try testing.expectEqual(200, itemRect(&window, 1).w);
    try testing.expectEqual(40, itemRect(&window, 2).w);
    try testing.expectEqual(40, innerItemRect(&window).w);

    try resize(&window, 600, 300, 1);
    // The items in both views take the wide style without running a body.
    try testing.expectEqual(2, runs);
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqual(200, itemRect(&window, 2).w);
    try testing.expectEqual(12, itemRect(&window, 3).h);
    try testing.expectEqual(200, innerItemRect(&window).w);
    try testing.expectEqual(3, window.core.styles.?.stats.requeried);

    try resize(&window, 640, 300, 1);
    try testing.expectEqual(0, window.core.styles.?.stats.requeried);
    try testing.expectEqual(0, window.core.styles.?.stats.alone);

    try resize(&window, 400, 300, 1);
    try testing.expectEqual(40, itemRect(&window, 2).w);
    try testing.expectEqual(40, innerItemRect(&window).w);
    try testing.expectEqual(2, runs);
}

test "a query container and an element that declares contain are sized as if they had no content, css-contain-3 §containment-size" {
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Panel, .{ .runs = &runs }, .{
        .size = .{ .w = 400, .h = 300 },
        .sheet =
        \\.panel { container-type: inline-size; padding: 5px; flex-direction: column }
        \\.item { width: 40px; height: 10px }
        \\@container (width > 0px) { .item { height: 20px } }
        ,
    });
    defer window.deinit();
    try window.frame();
    // The panel's width is its padding alone, and its height its content,
    // which is laid out past its edge. Its content box is 0 wide, so the
    // query is false.
    try testing.expectEqual(geometry.Rect{ .x = 0, .y = 0, .w = 10, .h = 40 }, itemRect(&window, 1));
    try testing.expectEqual(geometry.Rect{ .x = 5, .y = 5, .w = 40, .h = 10 }, itemRect(&window, 2));

    try window.setSheet(
        \\.panel { contain: strict; padding: 5px; flex-direction: column }
        \\.item { width: 40px; height: 10px }
        \\@container (width >= 0px) { .item { height: 20px } }
    , null);
    try window.frame();
    // Size containment along both axes, and no query container.
    try testing.expectEqual(geometry.Rect{ .x = 0, .y = 0, .w = 10, .h = 10 }, itemRect(&window, 1));
    try testing.expectEqual(10, itemRect(&window, 2).h);

    try window.setSheet(".panel { padding: 5px; flex-direction: column } .item { width: 40px; height: 10px }", null);
    try window.frame();
    try testing.expectEqual(geometry.Rect{ .x = 0, .y = 0, .w = 50, .h = 40 }, itemRect(&window, 1));
    try testing.expectEqual(2, runs);
}

test "container query units resolve from the nearest container's content box, and again when its size changes, css-contain-3 §container-lengths" {
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Panel, .{ .runs = &runs }, .{
        .size = .{ .w = 400, .h = 300 },
        .sheet =
        \\.panel { container-type: inline-size; width: 50%; padding: 5px; flex-direction: column }
        \\.item { width: 50cqw; height: calc(2px + 10cqi); padding: 1cqmin }
        ,
    });
    defer window.deinit();
    try window.frame();
    // The panel's content box is 190 wide. No container answers along the
    // block axis, so `cqmin` is the smaller of 190 and the window's 300.
    try testing.expectEqual(geometry.Rect{ .x = 5, .y = 5, .w = 95, .h = 21 }, itemRect(&window, 2));
    try testing.expectEqual(95, innerItemRect(&window).w);
    try testing.expectEqual(1.9, window.core.views.items(.tape)[0].nodes.items(.layout)[2].padding.top);

    try resize(&window, 600, 300, 1);
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqual(geometry.Rect{ .x = 5, .y = 5, .w = 145, .h = 31 }, itemRect(&window, 2));
    try testing.expectEqual(145, innerItemRect(&window).w);
    try testing.expectEqual(3, window.core.styles.?.stats.requeried);
    try testing.expectEqual(2, runs);
}

test "container query units with no container measure the window" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Swatch, .{}, .{
        .size = .{ .w = 400, .h = 300 },
        .sheet = ".swatch { width: 10cqw; height: 5cqh; min-width: max(1cqw, 50px) }",
    });
    defer window.deinit();
    try window.frame();
    // `max()` takes the larger of its arguments, each a blend of the
    // container's sizes (css-values-4 §comp-func): 50px over 4px, then the
    // width of 60px over 50px.
    try testing.expectEqual(geometry.Rect{ .x = 0, .y = 0, .w = 50, .h = 15 }, window.core.views.items(.tape)[0].nodes.items(.rect)[0]);
    try resize(&window, 600, 200, 1);
    try testing.expectEqual(geometry.Rect{ .x = 0, .y = 0, .w = 60, .h = 10 }, window.core.views.items(.tape)[0].nodes.items(.rect)[0]);
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqual(0, window.core.styles.?.rules.skipped.len);
}

test "a gradient, a clamp(), a var() and a length beside an em in container query units follow the container" {
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Panel, .{ .runs = &runs }, .{
        .size = .{ .w = 400, .h = 300 },
        .sheet =
        \\.panel { container-type: inline-size; width: 50%; flex-direction: column }
        \\.item { --pad: 1cqw; font-size: 10px; padding: var(--pad); width: clamp(10px, 50cqw, 120px); height: calc(1em + 10cqw); background: linear-gradient(red 25cqw, blue) }
        ,
    });
    defer window.deinit();
    try window.frame();
    for ([_]u32{ 0, 1 }, [_]u32{ 2, 0 }) |view, node| {
        const found = try Style.declared(window.core.styles.?.rare.allocator(), &window.core.views.items(.tape)[view], node);
        try testing.expectEqual(geometry.Edges.all(2), found.padding);
        try testing.expectEqual(50, found.rare(.layers).backgrounds[0].image.linear.stops[0].at.?.px);
    }
    try testing.expectEqual(geometry.Rect{ .x = 0, .y = 0, .w = 100, .h = 30 }, itemRect(&window, 2));

    try resize(&window, 600, 300, 1);
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqual(geometry.Rect{ .x = 0, .y = 0, .w = 120, .h = 40 }, itemRect(&window, 2));
    try testing.expectEqual(120, innerItemRect(&window).w);
    const found = try Style.declared(window.core.styles.?.rare.allocator(), &window.core.views.items(.tape)[0], 2);
    try testing.expectEqual(75, found.rare(.layers).backgrounds[0].image.linear.stops[0].at.?.px);
    // Only the custom property is passed over.
    for (window.core.styles.?.rules.skipped) |skipped| try testing.expectEqual(.custom, skipped.reason);
}

test "min() of container query units takes the smaller of its arguments as the container changes" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Swatch, .{}, .{
        .size = .{ .w = 400, .h = 300 },
        .sheet = ".swatch { width: min(20cqw, calc(100px + 1cqh)); height: 10px }",
    });
    defer window.deinit();
    try window.frame();
    // 80px under 103px.
    try testing.expectEqual(80, window.core.views.items(.tape)[0].nodes.items(.rect)[0].w);
    try resize(&window, 800, 200, 1);
    // 160px over 102px.
    try testing.expectEqual(102, window.core.views.items(.tape)[0].nodes.items(.rect)[0].w);
}

test "a style() query reads the custom property its container computes, as it inherits, css-conditional-5 §style-container" {
    var runs: u32 = 0;
    const sheet =
        \\.panel { flex-direction: column }
        \\.item { width: 40px; height: 10px }
        \\@container style(--theme: dark) { .item { width: 30px } }
        \\@container style(--dense) { .item { height: 4px } }
    ;
    var window: TestWindow = try .init(testing.allocator, testing.io, Panel, .{ .runs = &runs }, .{
        .size = .{ .w = 400, .h = 300 },
        .sheet = sheet ++ "\n.panel { --theme: dark } .item { --theme: light }",
    });
    defer window.deinit();
    try window.frame();
    // An item asks the panel, its nearest ancestor, and not itself.
    try testing.expectEqual(geometry.Rect{ .x = 0, .y = 0, .w = 30, .h = 10 }, itemRect(&window, 2));
    try testing.expectEqual(30, innerItemRect(&window).w);

    try window.setSheet(sheet ++ "\n.page { --theme: dark; --dense: yes }", null);
    try window.frame();
    try testing.expectEqual(geometry.Rect{ .x = 0, .y = 0, .w = 30, .h = 4 }, itemRect(&window, 2));
    try window.setSheet(sheet ++ "\n* { --dense: 1 } .page, .panel { --theme: dark } .panel { --theme: initial }", null);
    try window.frame();
    try testing.expectEqual(geometry.Rect{ .x = 0, .y = 0, .w = 40, .h = 4 }, itemRect(&window, 2));
    try window.setSheet(sheet ++ "\n.page { --theme: dark } .panel { --theme: inherit }", null);
    try window.frame();
    try testing.expectEqual(geometry.Rect{ .x = 0, .y = 0, .w = 30, .h = 10 }, itemRect(&window, 2));
    try testing.expectEqual(2, runs);
}

/// A list of five rows that scrolls in 50 pixels.
const Scroller = struct {
    pub const Props = struct {};

    pub fn render(_: *Scroller, ui: *Ui, _: Props) !void {
        const list = ui.open(.{ .classes = &.{.named("list")}, .height = .{ .fixed = 50 }, .scroll = .vertical });
        defer ui.close(list);
        for (0..5) |_| ui.close(ui.open(.{ .classes = &.{.named("row")} }));
    }
};

test "a scroll-state() query follows a scroll container's offset, with no body, css-conditional-5 §scroll-state-container" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Scroller, .{}, .{
        .size = .{ .w = 400, .h = 300 },
        .sheet =
        \\.list { container-type: scroll-state }
        \\.row { width: 10px; height: 20px }
        \\@container scroll-state(scrollable: bottom) { .row { width: 20px } }
        \\@container scroll-state(scrollable: top) { .row { height: 30px } }
        ,
    });
    defer window.deinit();
    try window.frame();
    const rows = window.core.views.items(.tape)[0].nodes.items(.rect);
    // At the top of 100 pixels in 50: down, and not up.
    try testing.expectEqual(geometry.Rect{ .x = 0, .y = 0, .w = 20, .h = 20 }, rows[1]);

    window.core.styles.?.stats = .{};
    try testing.expect(window.core.scrollTo(0, 0, .{ .y = 10 }));
    try window.frame();
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqual(5, window.core.styles.?.stats.requeried);
    const moved = window.core.views.items(.tape)[0].nodes.items(.rect);
    try testing.expectEqual(geometry.Rect{ .x = 0, .y = 0, .w = 20, .h = 30 }, moved[1]);

    // At the bottom of 150 pixels: up only.
    try testing.expect(window.core.scrollTo(0, 0, .{ .y = 100 }));
    try window.frame();
    try testing.expectEqual(geometry.Rect{ .x = 0, .y = 0, .w = 10, .h = 30 }, window.core.views.items(.tape)[0].nodes.items(.rect)[1]);
    try testing.expectEqual(0, window.core.stats.views_rendered);
}

/// A list that scrolls in 50 pixels, with a sticky header and its label
/// above five rows.
const Headed = struct {
    pub const Props = struct {};

    pub fn render(_: *Headed, ui: *Ui, _: Props) !void {
        const list = ui.open(.{ .classes = &.{.named("list")}, .height = .{ .fixed = 50 }, .scroll = .vertical });
        defer ui.close(list);
        ui.close(ui.open(.{ .classes = &.{.named("row")} }));
        {
            const header = ui.open(.{ .classes = &.{.named("header")} });
            defer ui.close(header);
            ui.close(ui.open(.{ .classes = &.{.named("label")} }));
        }
        for (0..5) |_| ui.close(ui.open(.{ .classes = &.{.named("row")} }));
    }
};

test "scroll-state(stuck) holds for a sticky element its inset holds in, and follows a scroll with no body, css-conditional-5 §stuck" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Headed, .{}, .{
        .size = .{ .w = 400, .h = 300 },
        .sheet =
        \\.header { position: sticky; top: 0; container-type: scroll-state }
        \\.label { width: 10px; height: 10px }
        \\.row { width: 10px; height: 20px }
        \\@container scroll-state(stuck: top) { .label { width: 20px } }
        \\@container scroll-state(stuck: bottom) { .label { height: 5px } }
        \\@container not scroll-state(stuck) { .label { min-width: 15px } }
        ,
    });
    defer window.deinit();
    try window.frame();
    // The header lies 20 down, where the scroll leaves it.
    const label = 3;
    try testing.expectEqual(15, window.core.views.items(.tape)[0].nodes.items(.rect)[label].w);
    try testing.expectEqual(10, window.core.views.items(.tape)[0].nodes.items(.rect)[label].h);

    // Scrolled by 30, it would show 10 above the top, and its inset holds
    // it at the top: stuck there, and not at the bottom.
    try testing.expect(window.core.scrollTo(0, 0, .{ .y = 30 }));
    try window.frame();
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqual(20, window.core.views.items(.tape)[0].nodes.items(.rect)[label].w);
    try testing.expectEqual(10, window.core.views.items(.tape)[0].nodes.items(.rect)[label].h);

    try testing.expect(window.core.scrollTo(0, 0, .{ .y = 0 }));
    try window.frame();
    try testing.expectEqual(15, window.core.views.items(.tape)[0].nodes.items(.rect)[label].w);
}

test "a container is found by its name and by its containment, nearest first" {
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Panel, .{ .runs = &runs }, .{
        .size = .{ .w = 800, .h = 300 },
        .sheet =
        \\.panel { container: side / inline-size; width: 50%; flex-direction: column }
        \\.item { width: 10px; height: 10px; container-type: inline-size }
        \\@container side (width > 300px) { .item { width: 20px } }
        \\@container main (width > 1px) { .item { height: 40px } }
        \\@container (height > 1px) { .item { height: 50px } }
        ,
    });
    defer window.deinit();
    try window.frame();
    // Each item is a container itself, but no query asks for its own; the
    // nearest named `side` is the panel. No container is named `main`,
    // and none has containment along the block axis.
    try testing.expectEqual(20, itemRect(&window, 2).w);
    try testing.expectEqual(10, itemRect(&window, 2).h);
    try testing.expectEqual(20, innerItemRect(&window).w);
}

test "rules inside @supports apply when zui supports what they test" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Swatch, .{}, .{
        .sheet =
        \\.swatch { width: 10px; height: 10px }
        \\@supports (display: grid) and (gap: 4px) { .swatch { width: 20px } }
        \\@supports (initial-letter: 3) { .swatch { height: 30px } }
        \\@supports not (initial-letter: 3) { .swatch { background-color: #00ff00 } }
        ,
    });
    defer window.deinit();
    try window.frame();
    const rect = window.core.views.items(.tape)[0].nodes.items(.rect)[0];
    try testing.expectEqual(20, rect.w);
    try testing.expectEqual(10, rect.h);
    try testing.expectEqual(Color.rgb(0x00ff00), swatchColor(&window));
}

test "a warm frame allocates nothing while media and container queries style the window" {
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    var runs: u32 = 0;
    var window: TestWindow = try .init(failing.allocator(), testing.io, Panel, .{ .runs = &runs }, .{
        .size = .{ .w = 600, .h = 300 },
        .sheet = panel_sheet ++ "\n@media (width > 500px) { .panel { padding: 7px } }",
    });
    defer window.deinit();
    try window.frame();
    for (0..4) |round| {
        const before = failing;
        window.invalidate();
        for (window.core.views.items(.dirty)[1..]) |*marks| marks.render = true;
        try window.frame();
        try window.dispatch(.{ .resize = .{ .size = .{ .w = 600 + @as(f32, @floatFromInt(round % 2)), .h = 300 }, .scale = 1 } });
        try window.frame();
        if (round < 2) continue;
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.deallocations, failing.deallocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    }
    try testing.expectEqual(200, itemRect(&window, 2).w);
}

test "a warm frame allocates nothing while nested queries, container units, style queries and containment style the window" {
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    var runs: u32 = 0;
    var window: TestWindow = try .init(failing.allocator(), testing.io, Panel, .{ .runs = &runs }, .{
        .size = .{ .w = 600, .h = 300 },
        .sheet =
        \\.page { --theme: dark }
        \\.panel { container-type: inline-size; width: 50%; padding: 5px; @media (width > 500px) { padding: 7px } }
        \\.item { width: 50cqw; height: 4px; contain: size }
        \\@container style(--theme: dark) { .item { height: 6px } }
        ,
    });
    defer window.deinit();
    try window.frame();
    for (0..4) |round| {
        const before = failing;
        window.invalidate();
        for (window.core.views.items(.dirty)[1..]) |*marks| marks.render = true;
        try window.frame();
        try window.dispatch(.{ .resize = .{ .size = .{ .w = 600 + @as(f32, @floatFromInt(round % 2)), .h = 300 }, .scale = 1 } });
        try window.frame();
        if (round < 2) continue;
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.deallocations, failing.deallocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    }
    try testing.expectEqual(6, itemRect(&window, 2).h);
}

const picked_styles = classes.sheet(
    \\.card { width: 50px; height: 20px }
    \\@media (width >= 600px) { .card { width: 120px } }
    \\.note { width: 10px; height: 5px }
    \\@media (width >= 1000px) { .note { height: 9px } }
);

/// A page that mounts a view that picks `.card`, one that picks nothing,
/// and one that picks `.note`, each counting its runs in its slot.
const Picks = struct {
    pub const Props = struct { runs: *[4]u32 };

    pub fn render(_: *Picks, ui: *Ui, props: Props) !void {
        props.runs[0] += 1;
        const page = ui.open(.{ .width = .fill });
        defer ui.close(page);
        _ = ui.mount(Picker("card", 1), .{ .runs = props.runs }, .{});
        _ = ui.mount(Picker(null, 2), .{ .runs = props.runs }, .{});
        _ = ui.mount(Picker("note", 3), .{ .runs = props.runs }, .{});
    }

    fn Picker(comptime name: ?[]const u8, comptime slot: usize) type {
        return struct {
            pub const Props = struct { runs: *[4]u32 };

            pub fn render(_: *@This(), ui: *Ui, props: @This().Props) !void {
                props.runs[slot] += 1;
                const box: style.Box = .{ .width = .{ .fixed = 1 }, .height = .{ .fixed = 1 } };
                const class = if (name) |found| query.pick(ui, comptime picked_styles.queried(found)) else classes.Class{};
                ui.close(ui.open(box.with(class.box)));
            }
        };
    }
};

fn resizeBare(window: *TestWindow, width: f32) !void {
    try window.dispatch(.{ .resize = .{ .size = .{ .w = width, .h = 300 }, .scale = 1 } });
    try window.frame();
}

fn pickedRect(window: *const TestWindow, row: u32) geometry.Rect {
    return window.core.views.items(.tape)[row].nodes.items(.rect)[0];
}

test "crossing a condition of a compiled class runs again the body that picked its outcome, and no other" {
    var runs: [4]u32 = @splat(0);
    var window: TestWindow = try .init(testing.allocator, testing.io, Picks, .{ .runs = &runs }, .{ .size = .{ .w = 400, .h = 300 } });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual([4]u32{ 1, 1, 1, 1 }, runs);
    try testing.expectEqual(50, pickedRect(&window, 1).w);

    // Past 600, the card's outcome changes: its view runs, and the page,
    // which mounts it, and neither of the others.
    try resizeBare(&window, 700);
    try testing.expectEqual(2, window.core.stats.views_rendered);
    try testing.expectEqual([4]u32{ 2, 2, 1, 1 }, runs);
    try testing.expectEqual(120, pickedRect(&window, 1).w);

    try resizeBare(&window, 800);
    try testing.expectEqual(0, window.core.stats.views_rendered);

    try resizeBare(&window, 1100);
    try testing.expectEqual([4]u32{ 3, 2, 1, 2 }, runs);
    try testing.expectEqual(9, pickedRect(&window, 3).h);

    try resizeBare(&window, 500);
    try testing.expectEqual(3, window.core.stats.views_rendered);
    try testing.expectEqual([4]u32{ 4, 3, 1, 3 }, runs);
    try testing.expectEqual(50, pickedRect(&window, 1).w);
    try testing.expectEqual(5, pickedRect(&window, 3).h);
    // One record for each view that picks, reused at each run.
    try testing.expectEqual(2, window.core.picked.items.len);
}

test "a warm frame allocates nothing while bodies pick the outcomes of compiled classes" {
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    var runs: [4]u32 = @splat(0);
    var window: TestWindow = try .init(failing.allocator(), testing.io, Picks, .{ .runs = &runs }, .{ .size = .{ .w = 400, .h = 300 } });
    defer window.deinit();
    try window.frame();
    for (0..4) |round| {
        const before = failing;
        window.invalidate();
        for (window.core.views.items(.dirty)[1..]) |*marks| marks.render = true;
        try window.frame();
        if (round < 2) continue;
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    }
    try testing.expectEqual(2, window.core.picked.items.len);
}

test "the last of the @keyframes rules of a name whose @media holds applies, and a new width picks another (css-conditional-3 §contents-of)" {
    const root: examples.Element = .{ .children = &.{.{ .box = .{ .id = .named("a"), .classes = examples.classes(&.{"a"}) } }} };
    var window = try examples.open(&root,
        \\@keyframes grow { from, to { width: 10px } }
        \\@media (width >= 500px) { @keyframes grow { from, to { width: 20px } } }
        \\@media (width >= 600px) { @layer low { @keyframes grow { from, to { width: 30px } } } @keyframes other { from, to { width: 40px } } }
        \\@media print { @keyframes grow { from, to { width: 50px } } }
        \\@container (width > 90000px) { @keyframes last { from, to { height: 7px } } }
        \\.a { height: 5px; animation: grow 4s paused, last 4s paused, other 4s paused }
    );
    defer window.deinit();
    for ([_]f32{ 400, 550, 700, 550, 400 }, [_]f32{ 10, 20, 40, 20, 10 }) |width, shown| {
        try resize(&window, width, 300, 1);
        const rect = examples.rect(&window, .named("a"));
        try testing.expectEqual([2]f32{ shown, 7 }, .{ rect.w, rect.h });
    }
}

/// An element that hands its own color down, then one drawn in what a
/// custom property holds.
const Sent = struct {
    pub const Props = struct {};

    pub fn render(_: *Sent, ui: *Ui, _: Props) !void {
        const box = ui.open(.{});
        defer ui.close(box);
        const sender = ui.open(.{ .classes = &.{.named("sender")} });
        ui.close(ui.open(.{}));
        ui.close(sender);
        ui.close(ui.open(.{ .classes = &.{.named("body")} }));
    }
};

/// Views one inside another, `Sent` in the innermost. The outermost has the
/// class that `is_dark` picks.
const Around = struct {
    pub const Props = struct { depth: u32, is_dark: ?*const bool = null };

    pub fn render(_: *Around, ui: *Ui, props: Props) !void {
        const is_dark = if (props.is_dark) |read| read.* else false;
        const box = ui.open(.{ .width = .fill, .clickable = true, .classes = if (is_dark) &.{.named("dark")} else &.{} });
        defer ui.close(box);
        const slot: style.Box = .{ .classes = &.{.named("slot")} };
        _ = if (props.depth == 0) ui.mount(Sent, .{}, slot) else ui.mount(Around, .{ .depth = props.depth - 1 }, slot);
    }
};

/// Expects that the body of the `Sent` inside `depth` views has the custom
/// property and its sender the color of a condition that holds or not.
fn expectSent(window: *const TestWindow, depth: u32, holds: bool) !void {
    const paints = window.core.views.items(.tape)[depth + 1].nodes.items(.paint);
    try testing.expectEqual(Color.rgb(if (holds) 0x101010 else 0xffffff), paints[paints.len - 1].background);
}

// The sender's color restyles its view before the one between has what the
// custom property of the outermost changed to.
test "a view takes the custom properties that a flipped media query changed two views around it" {
    for (0..3) |depth| {
        var window: TestWindow = try .init(testing.allocator, testing.io, Around, .{ .depth = @intCast(depth) }, .{
            .sheet =
            \\:root { --ink: #ffffff }
            \\.body { width: 10px; height: 10px; background-color: var(--ink) }
            \\.sender { color: #ffffff }
            \\@media (prefers-color-scheme: dark) { :root { --ink: #101010 } .sender { color: #101010 } }
            ,
        });
        defer window.deinit();
        try window.frame();
        for ([_]query.Preferences.ColorScheme{ .dark, .light, .dark }) |scheme| {
            const views = window.core.styles.?.stats.views;
            window.setPreferences(.{ .color_scheme = scheme });
            try window.frame();
            try expectSent(&window, @intCast(depth), scheme == .dark);
            try testing.expectEqual(0, window.core.stats.views_rendered);
            // Each view is restyled once, however many the change reaches.
            try testing.expectEqual(depth + 2, window.core.styles.?.stats.views - views);
        }
    }
}

test "a view takes the custom properties that a container query changed two views around it" {
    for (0..3) |depth| {
        var window: TestWindow = try .init(testing.allocator, testing.io, Around, .{ .depth = @intCast(depth) }, .{
            .size = .{ .w = 300, .h = 300 },
            .sheet =
            \\:root { container-type: inline-size; --ink: #ffffff }
            \\.body { width: 10px; height: 10px; background-color: var(--ink) }
            \\.sender { color: #ffffff }
            \\@container (width > 500px) { :root > .slot { --ink: #101010 } .sender { color: #101010 } }
            ,
        });
        defer window.deinit();
        try window.frame();
        for ([_]f32{ 600, 300, 600 }) |width| {
            try resize(&window, width, 300, 1);
            try expectSent(&window, @intCast(depth), width > 500);
            try testing.expectEqual(0, window.core.stats.views_rendered);
        }
    }
}

test "a view takes the custom properties that a scroll changed two views around it" {
    for (0..3) |depth| {
        var window: TestWindow = try .init(testing.allocator, testing.io, Around, .{ .depth = @intCast(depth) }, .{
            .size = .{ .w = 300, .h = 50 },
            .sheet =
            \\:root { container-type: scroll-state; height: 50px; overflow: auto; --ink: #ffffff }
            \\.body { width: 10px; height: 100px; background-color: var(--ink) }
            \\.sender { color: #ffffff }
            \\@container scroll-state(scrollable: top) { :root > .slot { --ink: #101010 } .sender { color: #101010 } }
            ,
        });
        defer window.deinit();
        try window.frame();
        for ([_]f32{ 10, 0, 10 }) |y| {
            try testing.expect(window.core.scrollTo(0, 0, .{ .y = y }));
            try window.frame();
            try expectSent(&window, @intCast(depth), y > 0);
            try testing.expectEqual(0, window.core.stats.views_rendered);
        }
    }
}

test "a view takes the custom properties that a hover changed two views around it" {
    for (0..3) |depth| {
        var window: TestWindow = try .init(testing.allocator, testing.io, Around, .{ .depth = @intCast(depth) }, .{
            .size = .{ .w = 300, .h = 50 },
            .sheet =
            \\:root { height: 20px; --ink: #ffffff }
            \\.body { width: 10px; height: 10px; background-color: var(--ink) }
            \\.sender { color: #ffffff }
            \\:root:hover { --ink: #101010 }
            \\:root:hover .sender { color: #101010 }
            ,
        });
        defer window.deinit();
        try window.frame();
        for ([_]f32{ 5, 40, 5 }) |y| {
            try window.dispatch(.{ .pointer_move = .{ .x = 5, .y = y } });
            try window.frame();
            try expectSent(&window, @intCast(depth), y < 20);
            try testing.expectEqual(0, window.core.stats.views_rendered);
        }
    }
}

test "a view takes the custom properties that a body two views around it changed" {
    for (0..3) |depth| {
        var is_dark = false;
        var window: TestWindow = try .init(testing.allocator, testing.io, Around, .{ .depth = @intCast(depth), .is_dark = &is_dark }, .{
            .sheet =
            \\:root { --ink: #ffffff }
            \\.body { width: 10px; height: 10px; background-color: var(--ink) }
            \\.sender { color: #ffffff }
            \\:root.dark { --ink: #101010 }
            \\:root.dark .sender { color: #101010 }
            ,
        });
        defer window.deinit();
        try window.frame();
        for ([_]bool{ true, false, true }) |now| {
            is_dark = now;
            window.core.invalidate(0);
            try window.frame();
            try expectSent(&window, @intCast(depth), now);
            try testing.expectEqual(1, window.core.stats.views_rendered);
        }
    }
}
