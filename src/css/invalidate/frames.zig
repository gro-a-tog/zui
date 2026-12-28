//! Tests of what a frame does when the pointer and the keyboard change what a
//! sheet's rules match: a rule that only colors rewrites records, one that
//! changes a box restyles and lays out with no body, and a rule on an ancestor
//! of the hovered or focused element restyles that ancestor alone.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const Ui = @import("../../Ui.zig");
const TestWindow = @import("../../testing.zig").Window;
const Styles = @import("../cascade/Styles.zig");
const Color = geometry.Color;

/// A bar of three buttons, 40 by 20 and 10 apart from x = 10 and y = 10,
/// once the sheet sizes them, whose body counts its runs.
const Bar = struct {
    pub const Props = struct { runs: *u32 };

    pub fn render(_: *Bar, ui: *Ui, props: Props) !void {
        props.runs.* += 1;
        const bar = ui.open(.{ .direction = .row, .classes = &.{.named("bar")} });
        defer ui.close(bar);
        for (0..3) |i| ui.close(ui.open(.{ .id = .index(i), .classes = &.{.named("button")} }));
    }
};

const bar_sheet = ".bar { gap: 10px; padding: 10px } .button { width: 40px; height: 20px; background-color: #202020 }";

fn colorCount(window: *const TestWindow, color: Color) !usize {
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var count: usize = 0;
    for (records) |record| {
        if (record.kind == .quad and std.meta.eql(record.color, color)) count += 1;
    }
    return count;
}

fn moveTo(window: *TestWindow, x: f32, y: f32) !void {
    try window.dispatch(.{ .pointer_move = .{ .x = x, .y = y } });
    try window.frame();
}

test "hover over a rule that changes only a color rewrites records with no body, layout or paint" {
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Bar, .{ .runs = &runs }, .{
        .sheet = bar_sheet ++ " .button:hover { background-color: #404040 }",
    });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(3, try colorCount(&window, .rgb(0x202020)));

    try moveTo(&window, 20, 20);
    const stats = window.core.stats;
    try testing.expectEqual(0, stats.views_rendered);
    try testing.expectEqual(0, stats.layouts);
    try testing.expectEqual(0, stats.segments_painted);
    try testing.expectEqual(1, stats.records_patched);
    try testing.expectEqual(0, window.core.styles.?.stats.alone);
    try testing.expectEqual(1, try colorCount(&window, .rgb(0x404040)));

    try moveTo(&window, 70, 20);
    try testing.expectEqual(2, window.core.stats.records_patched);
    try testing.expectEqual(0, window.core.stats.segments_painted);
    try moveTo(&window, 400, 400);
    try testing.expectEqual(3, try colorCount(&window, .rgb(0x202020)));
    try testing.expectEqual(1, runs);
    try testing.expectEqual(0, window.core.styles.?.stats.alone);
}

test "a rule of :is() on hover that no element of the page can match leaves the page with no more to follow" {
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Bar, .{ .runs = &runs }, .{
        .sheet = bar_sheet ++ " .button:hover { background-color: #404040 } :is(.row, .card):hover .button { color: #f00 } .row { &:hover .button { color: #0f0 } }",
        .has_damage = true,
    });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(3, window.core.views.items(.tape)[0].targets.items.len);
    try moveTo(&window, 20, 20);
    window.core.scene.damage.clear();
    try moveTo(&window, 70, 20);
    for (window.core.scene.damage.rects()) |rect| try testing.expect(rect.h <= 22);
}

/// How many quads have a border of `color`.
fn borderCount(window: *const TestWindow, color: Color) !usize {
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var count: usize = 0;
    for (records) |record| {
        if (record.kind == .quad and std.meta.eql(record.border_color, color)) count += 1;
    }
    return count;
}

test "hover over a rule that sets the color moves a border that takes currentcolor with it" {
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Bar, .{ .runs = &runs }, .{
        .sheet = bar_sheet ++ " .button { border: 2px solid; color: #000000 } .button:hover { color: #ff0000 }",
    });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(3, try borderCount(&window, .rgb(0x000000)));

    try moveTo(&window, 20, 20);
    try testing.expectEqual(1, try borderCount(&window, .rgb(0xff0000)));
    try testing.expectEqual(2, try borderCount(&window, .rgb(0x000000)));
    try testing.expectEqual(1, runs);
}

test "hover over a rule that changes padding restyles and lays out, and runs no body" {
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Bar, .{ .runs = &runs }, .{
        .sheet = bar_sheet ++ " .button:hover { padding: 6px; background-color: #404040 }",
    });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(0, window.core.views.items(.tape)[0].nodes.items(.layout)[1].padding.top);

    try moveTo(&window, 20, 20);
    const stats = window.core.stats;
    try testing.expectEqual(0, stats.views_rendered);
    try testing.expect(stats.layouts >= 1);
    try testing.expectEqual(1, window.core.styles.?.stats.alone);
    try testing.expectEqual(6, window.core.views.items(.tape)[0].nodes.items(.layout)[1].padding.top);
    try testing.expectEqual(1, try colorCount(&window, .rgb(0x404040)));

    try moveTo(&window, 400, 400);
    try testing.expectEqual(0, window.core.views.items(.tape)[0].nodes.items(.layout)[1].padding.top);
    try testing.expectEqual(0, try colorCount(&window, .rgb(0x404040)));
    try testing.expectEqual(1, runs);
}

/// A form with a row around a focusable field, beside a plain box.
const Form = struct {
    pub const Props = struct { runs: *u32 };

    pub fn render(_: *Form, ui: *Ui, props: Props) !void {
        props.runs.* += 1;
        const form = ui.open(.{ .classes = &.{.named("form")} });
        defer ui.close(form);
        {
            const row = ui.open(.{ .classes = &.{.named("row")} });
            defer ui.close(row);
            ui.close(ui.open(.{ .classes = &.{.named("field")}, .width = .{ .fixed = 60 }, .height = .{ .fixed = 20 }, .focusable = true }));
        }
        ui.close(ui.open(.{ .classes = &.{.named("aside")}, .width = .{ .fixed = 60 }, .height = .{ .fixed = 20 } }));
    }
};

test "a :focus-within rule restyles the ancestors it names, and runs no body" {
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Form, .{ .runs = &runs }, .{
        .sheet = ".form:focus-within { padding: 8px } .aside { padding: 1px }",
    });
    defer window.deinit();
    try window.frame();
    const nodes = window.core.views.items(.tape)[0].nodes;
    try testing.expectEqual(0, nodes.items(.layout)[0].padding.top);

    try window.dispatch(.{ .key = .{ .keystroke = .{ .key = .tab }, .pressed = true, .repeat = false } });
    try window.frame();
    try testing.expectEqual(0, window.core.stats.views_rendered);
    // The form alone: the row and the aside have no rule that reads the
    // focus.
    try testing.expectEqual(1, window.core.styles.?.stats.alone);
    try testing.expectEqual(8, window.core.views.items(.tape)[0].nodes.items(.layout)[0].padding.top);
    try testing.expectEqual(8, window.core.views.items(.tape)[0].nodes.items(.rect)[1].x);

    try window.dispatch(.{ .pointer_button = .{ .position = .{ .x = 700, .y = 500 }, .button = .left, .pressed = true } });
    try window.frame();
    try testing.expectEqual(0, window.core.views.items(.tape)[0].nodes.items(.layout)[0].padding.top);
    try testing.expectEqual(1, runs);
}

test "an element that loses the focus right after a new sheet loses what :focus-within gave it" {
    const sheet = ".form:focus-within { padding: 8px }";
    for ([_]?[]const u8{ null, sheet }) |before| {
        var runs: u32 = 0;
        var window: TestWindow = try .init(testing.allocator, testing.io, Form, .{ .runs = &runs }, .{ .sheet = before });
        defer window.deinit();
        try window.frame();
        try window.dispatch(.{ .key = .{ .keystroke = .{ .key = .tab }, .pressed = true, .repeat = false } });
        try window.frame();
        try Styles.setSheet(&window.core, sheet, null);
        try testing.expectEqual(8, window.core.views.items(.tape)[0].nodes.items(.layout)[0].padding.top);
        try window.dispatch(.{ .pointer_button = .{ .position = .{ .x = 700, .y = 500 }, .button = .left, .pressed = true } });
        try window.frame();
        try testing.expectEqual(0, window.core.views.items(.tape)[0].nodes.items(.layout)[0].padding.top);
    }
}

/// A card that mounts its title as a view of its own, so that a rule on the
/// card's hover reaches a view whose body does not run.
const Deck = struct {
    pub const Props = struct { runs: *u32 };

    pub fn render(_: *Deck, ui: *Ui, props: Props) !void {
        props.runs.* += 1;
        const deck = ui.open(.{ .direction = .row, .gap = 10, .padding = .all(10) });
        defer ui.close(deck);
        for (0..2) |i| {
            const card = ui.open(.{ .id = .index(i), .classes = &.{.named("card")}, .width = .{ .fixed = 100 }, .height = .{ .fixed = 60 } });
            defer ui.close(card);
            _ = ui.mount(Title, .{ .runs = props.runs }, .{});
        }
    }

    const Title = struct {
        pub const Props = struct { runs: *u32 };

        pub fn render(_: *Title, ui: *Ui, props: Title.Props) !void {
            props.runs.* += 1;
            ui.close(ui.open(.{ .classes = &.{.named("title")}, .width = .{ .fixed = 20 }, .height = .{ .fixed = 10 } }));
        }
    };
};

test "hover on an element restyles what a rule reaches from it in a view whose body does not run" {
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Deck, .{ .runs = &runs }, .{
        .sheet = ".card:hover .title { padding: 5px }",
    });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(3, runs);
    const styles = window.core.styles.?;
    styles.stats = .{};

    try moveTo(&window, 30, 30);
    try testing.expectEqual(0, window.core.stats.views_rendered);
    // The title of the first card, and none of the second.
    try testing.expectEqual(1, styles.stats.rematched);
    try testing.expectEqual(1, styles.stats.alone);
    const first = window.core.views.items(.tape)[0].nodes.items(.payload)[2];
    const second = window.core.views.items(.tape)[0].nodes.items(.payload)[4];
    try testing.expectEqual(5, window.core.views.items(.tape)[first].nodes.items(.layout)[0].padding.top);
    try testing.expectEqual(0, window.core.views.items(.tape)[second].nodes.items(.layout)[0].padding.top);

    try moveTo(&window, 150, 30);
    try testing.expectEqual(0, window.core.views.items(.tape)[first].nodes.items(.layout)[0].padding.top);
    try testing.expectEqual(5, window.core.views.items(.tape)[second].nodes.items(.layout)[0].padding.top);
    try testing.expectEqual(3, runs);
}

test "moving the pointer over a sheet's hover rules allocates nothing once warm" {
    // A look, a rule that reaches inside, and a rule whose element's
    // columns follow its hover.
    const sources = [_][]const u8{
        ".card { background-color: #101010 } .card:hover { background-color: #303030 } .card:hover .title { padding: 5px }",
        ".card { background-color: #101010 } .card:hover { padding: 4px; background-color: #303030 }",
    };
    for (sources) |source| {
        var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
        var runs: u32 = 0;
        var window: TestWindow = try .init(failing.allocator(), testing.io, Deck, .{ .runs = &runs }, .{ .sheet = source });
        defer window.deinit();
        try window.frame();
        for (0..6) |round| {
            const before = failing;
            try moveTo(&window, 30, 30);
            try moveTo(&window, 150, 30);
            try moveTo(&window, 400, 400);
            if (round < 2) continue;
            try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
            try testing.expectEqual(before.deallocations, failing.deallocations);
        }
        try testing.expectEqual(3, runs);
    }
}

/// A card with a title and a note inside it in the same view.
const Cover = struct {
    pub const Props = struct {};

    pub fn render(_: *Cover, ui: *Ui, _: Props) !void {
        const card = ui.open(.{ .classes = &.{.named("card")}, .width = .{ .fixed = 60 }, .height = .{ .fixed = 20 }, .cursor = .pointer });
        defer ui.close(card);
        ui.close(ui.open(.{ .classes = &.{.named("title")}, .width = .{ .fixed = 20 }, .height = .{ .fixed = 5 } }));
        ui.close(ui.open(.{ .classes = &.{.named("note")}, .width = .{ .fixed = 20 }, .height = .{ .fixed = 5 } }));
    }
};

test "hover restyles every element it reaches when the first takes a new text color" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Cover, .{}, .{
        .sheet = ".note { background-color: #202020 } .card:hover .title { color: #ff0000 } .card:hover .note { background-color: #ffff00 }",
    });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(1, try colorCount(&window, .rgb(0x202020)));
    try moveTo(&window, 5, 5);
    try testing.expectEqual(1, try colorCount(&window, .rgb(0xffff00)));
    try moveTo(&window, 400, 400);
    try testing.expectEqual(1, try colorCount(&window, .rgb(0x202020)));
}

test "a hover inside :not() that changes an inherited property restyles what other rules reach from it" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Cover, .{}, .{
        .sheet = ".note { background-color: #ffff00 } .card:not(:hover) { color: #ff0000 } .card:not(:hover) .note { background-color: #202020 }",
    });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(1, try colorCount(&window, .rgb(0x202020)));
    try moveTo(&window, 5, 5);
    try testing.expectEqual(1, try colorCount(&window, .rgb(0xffff00)));
}

/// A card around a space of its own that its body declared.
const Space = struct {
    pub const Props = struct {};

    pub fn render(_: *Space, ui: *Ui, _: Props) !void {
        const card = ui.open(.{ .classes = &.{.named("card")}, .width = .{ .fixed = 60 }, .height = .{ .fixed = 20 } });
        defer ui.close(card);
        ui.close(ui.open(.{ .classes = &.{.named("space")}, .width = .{ .fixed = 20 }, .height = .{ .fixed = 5 }, .transform_style = .preserve_3d }));
    }
};

test "an opacity that a hover sets flattens the space an element's body declared, and no longer (css-transforms-2 §grouping-property-values)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Space, .{}, .{ .sheet = ".card:hover .space { opacity: 0.5 }" });
    defer window.deinit();
    try window.frame();
    const transforms = &window.core.views.items(.tape)[0].transforms;
    try testing.expectEqual(.preserve_3d, transforms.*.?.items[0].style);
    try moveTo(&window, 5, 5);
    try testing.expectEqual(.flat, transforms.*.?.items[0].style);
    try moveTo(&window, 400, 400);
    try testing.expectEqual(.preserve_3d, transforms.*.?.items[0].style);
}
