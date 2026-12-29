//! The look of a component as rules of the user agent origin
//! (css-cascade-5 §cascading-origins and §default), as computed-style
//! tests: a page declares a component that offers a look, a sheet is
//! given, changed and taken away, and each test reads what the element
//! computed back from its tape, as `examples.zig` does.

const std = @import("std");
const testing = std.testing;
const examples = @import("examples.zig");
const geometry = @import("../../geometry.zig");
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const Ui = @import("../../Ui.zig");
const Core = @import("../../Window.zig");
const TestWindow = @import("../../testing.zig").Window;
const Diagnostics = @import("../Diagnostics.zig");
const Look = @import("Look.zig");
const Edges = geometry.Edges;

/// A look whose selector is more specific than any rule the tests set
/// against it, and which holds an important declaration.
const meter_look: Look = .{ .css =
    \\.meter.meter.meter { padding: 4px; gap: 3px; flex-direction: row }
    \\.meter { border-width: 5px !important }
    \\.meter.meter.meter:state(full) { padding: 6px }
};

/// A look written over `meter_look`, with a rule of the specificity of
/// one of its rules.
const gauge_look: Look = .{ .css = ".meter { border-width: 1px }", .over = &.{&meter_look} };

/// The padding a meter declares itself in a window with no sheet.
const plain_padding = 2;

/// What the page declares.
const Shown = struct {
    has_meter: bool = true,
    has_gauge: bool = false,
    is_full: bool = false,
    /// A padding the meter sets itself, over any look.
    own_padding: ?f32 = null,
    bodies: u32 = 0,
};

const Page = struct {
    pub const Props = struct { shown: *Shown, revision: u32 };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const shown = props.shown;
        if (ui.mode == .render) shown.bodies += 1;
        const page = ui.open(.{ .id = .named("page") });
        defer ui.close(page);
        ui.close(ui.open(.{ .id = .named("other"), .classes = examples.classes(&.{"other"}) }));
        if (!shown.has_meter) return;
        // The gauge is offered first, and its look still comes second.
        if (shown.has_gauge) _ = gauge_look.offer(ui);
        const is_styled = meter_look.offer(ui);
        var box: style.Box = if (is_styled) .{} else .{ .padding = .all(plain_padding) };
        box.id = .named("meter");
        box.classes = if (shown.is_full) &.{ .named("meter"), Tape.custom_state.named("full") } else examples.classes(&.{"meter"});
        if (shown.own_padding) |padding| box.padding = .all(padding);
        ui.close(ui.open(box));
    }
};

fn open(shown: *Shown, sheet: ?[]const u8) !TestWindow {
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{ .shown = shown, .revision = 0 }, .{ .sheet = sheet });
    errdefer window.deinit();
    try window.frame();
    return window;
}

/// The insets layout gave the element named `id`, its padding and its
/// border, under a sheet or none.
fn paddingOf(window: *const TestWindow, id: Tape.Id) Edges {
    return window.core.views.items(.tape)[Core.root].nodes.items(.layout)[examples.find(window, id)].padding;
}

test "an author rule of any layer and any specificity wins over a component's look" {
    var shown: Shown = .{};
    var window = try open(&shown,
        \\@layer low { .meter { padding: 9px } }
    );
    defer window.deinit();
    const meter = examples.computed(&window, .named("meter"));
    // One class in the first layer, against three classes in no layer.
    try testing.expectEqual(Edges.all(9), meter.padding);
    // What the program's sheet leaves alone is the look's.
    try testing.expectEqual(style.Distance.pixels(3), meter.column_gap);
    try testing.expectEqual(style.Direction.row, meter.direction);
    // An element the look does not name takes none of it.
    try testing.expectEqual(Edges.all(0), examples.computed(&window, .named("other")).padding);
    try testing.expect(window.core.styles.?.rules.hasAgentRules());
}

test "an important declaration of a look loses to a normal one of the program's" {
    var shown: Shown = .{};
    var window = try open(&shown, ".meter { border-width: 2px }");
    defer window.deinit();
    try testing.expectEqual(Edges.all(2), examples.computed(&window, .named("meter")).border_widths);

    var alone: Shown = .{};
    var bare = try open(&alone, "");
    defer bare.deinit();
    try testing.expectEqual(Edges.all(5), examples.computed(&bare, .named("meter")).border_widths);
}

test "revert rolls back to a component's look, and to zui's default where no look names the element" {
    var shown: Shown = .{};
    var window = try open(&shown,
        \\.meter { padding: 9px; gap: 8px }
        \\.meter { padding: revert; gap: revert !important }
        \\.other { padding: 7px }
        \\.other { padding: revert }
    );
    defer window.deinit();
    const meter = examples.computed(&window, .named("meter"));
    try testing.expectEqual(Edges.all(4), meter.padding);
    try testing.expectEqual(style.Distance.pixels(3), meter.column_gap);
    try testing.expectEqual(Edges.all(0), examples.computed(&window, .named("other")).padding);
}

test "revert in a keyframe is what a component's look says, and revert-layer what the program does" {
    for ([_][]const u8{ "revert", "revert-layer" }, [_]f32{ 4, 9 }) |word, padding| {
        const sheet = try testing.allocator.print(".meter {{ padding: 9px; animation: move 4s linear paused }} @keyframes move {{ from {{ padding: {s} }} to {{ padding: 100px }} }}", .{word});
        defer testing.allocator.free(sheet);
        var shown: Shown = .{};
        var window = try open(&shown, sheet);
        defer window.deinit();
        const border = 5;
        try testing.expectEqual(Edges.all(padding + border), paddingOf(&window, .named("meter")));
    }
}

test "revert-layer in the lowest layer of the program's sheet rolls back to a component's look" {
    var shown: Shown = .{};
    var window = try open(&shown,
        \\@layer low { .meter { padding: revert-layer } }
        \\.meter { gap: revert-layer }
        \\@layer low { .meter { gap: 8px } }
    );
    defer window.deinit();
    const meter = examples.computed(&window, .named("meter"));
    try testing.expectEqual(Edges.all(4), meter.padding);
    // The layer under the declaration's own says it before the look does.
    try testing.expectEqual(style.Distance.pixels(8), meter.column_gap);
}

test "a field an element sets itself wins over a component's look" {
    var shown: Shown = .{ .own_padding = 11 };
    var window = try open(&shown, "");
    defer window.deinit();
    try testing.expectEqual(Edges.all(11), examples.computed(&window, .named("meter")).padding);
}

test "a rule of a look follows a custom state of its component" {
    var shown: Shown = .{};
    var window = try open(&shown, "");
    defer window.deinit();
    try testing.expectEqual(Edges.all(4), examples.computed(&window, .named("meter")).padding);
    shown.is_full = true;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(Edges.all(6), examples.computed(&window, .named("meter")).padding);
}

test "a look comes after the looks it is written over, whichever a body offers first, and is taken once" {
    var shown: Shown = .{ .has_gauge = true };
    var window = try open(&shown, "");
    defer window.deinit();
    const styles = window.core.styles.?;
    try testing.expectEqualSlices(*const Look, &.{ &meter_look, &gauge_look }, window.core.component_looks.list.items);
    // The gauge's rule has the specificity of the meter's important one,
    // which ranks with the look's normal ones, and comes later.
    try testing.expectEqual(Edges.all(1), examples.computed(&window, .named("meter")).border_widths);

    // A body that offers the looks again reads no sheet.
    const rules_before = styles.rules.sheet.source.ptr;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(rules_before, styles.rules.sheet.source.ptr);
    try testing.expectEqual(2, window.core.component_looks.list.items.len);
}

test "a window whose bodies offer no look holds none, and one that does keeps the program's text where it was" {
    const text = ".other { padding: 7px; colour: red }\n.meter { gap: 8px }";
    var shown: Shown = .{ .has_meter = false };
    var diagnostics: Diagnostics = .{};
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{ .shown = &shown, .revision = 0 }, .{});
    defer window.deinit();
    try window.core.setSheet(text, &diagnostics);
    try window.frame();
    const styles = window.core.styles.?;
    try testing.expect(!styles.rules.hasAgentRules());
    try testing.expectEqual(0, window.core.component_looks.list.items.len);
    try testing.expectEqualStrings(text, styles.rules.sheet.source);
    try testing.expectEqual(1, diagnostics.errors.len);
    const rules_alone = styles.rules.sheet.rules.len;
    const declarations_alone = styles.rules.sheet.declarations.len;

    // A meter shows later and brings its look with it.
    shown.has_meter = true;
    window.invalidate();
    try window.frame();
    try testing.expect(styles.rules.hasAgentRules());
    try testing.expectEqual(rules_alone, styles.rules.agent_start);
    try testing.expectEqualStrings(text, styles.rules.written());
    try testing.expect(styles.rules.sheet.declarations.len > declarations_alone);
    try testing.expectEqual(style.Distance.pixels(8), examples.computed(&window, .named("meter")).column_gap);
    try testing.expectEqual(Edges.all(4), examples.computed(&window, .named("meter")).padding);
    try testing.expectEqual(Edges.all(7), examples.computed(&window, .named("other")).padding);

    // The program's error is where it was, in what the window says now
    // and in what the program was given before the look came.
    const now = window.core.sheetDiagnostics();
    try testing.expectEqual(1, now.errors.len);
    try testing.expectEqual(diagnostics.errors[0], now.errors[0]);
    try testing.expectEqualStrings(text, diagnostics.source);
}

test "a look styles the parts after a sheet whose end cuts a rule off" {
    var shown: Shown = .{};
    var window = try open(&shown, ".other { padding: 7px");
    defer window.deinit();
    try testing.expectEqual(Edges.all(7), examples.computed(&window, .named("other")).padding);
    try testing.expectEqual(Edges.all(4), examples.computed(&window, .named("meter")).padding);
    // The end of the text is still an error of the program's sheet.
    try testing.expect(window.core.sheetDiagnostics().errors.len != 0);
    try testing.expect(window.core.styles.?.rules.sheet.isCutOff());
}

test "a sheet set after the first frame, changed and taken away leaves a component as a window started with it" {
    const first = ".meter { gap: 8px }";
    const second = ".meter { padding: 9px }";

    var shown: Shown = .{};
    var window = try open(&shown, null);
    defer window.deinit();
    try testing.expectEqual(Edges.all(plain_padding), paddingOf(&window, .named("meter")));

    for ([_]?[]const u8{ first, second, null, second, first, null }) |sheet| {
        try window.core.setSheet(sheet, null);
        try window.frame();
        var fresh_shown: Shown = .{};
        var fresh = try open(&fresh_shown, sheet);
        defer fresh.deinit();
        try testing.expectEqual(paddingOf(&fresh, .named("meter")), paddingOf(&window, .named("meter")));
        try testing.expectEqual(examples.rect(&fresh, .named("meter")), examples.rect(&window, .named("meter")));
        if (sheet != null) {
            try testing.expectEqual(examples.computed(&fresh, .named("meter")).column_gap, examples.computed(&window, .named("meter")).column_gap);
            try testing.expectEqualStrings(fresh.core.styles.?.rules.sheet.source, window.core.styles.?.rules.sheet.source);
        }
    }
    // The plain look's padding is under no sheet's rule: the first sheet
    // sets no padding, and the look's shows.
    try window.core.setSheet(first, null);
    try window.frame();
    try testing.expectEqual(Edges.all(4), examples.computed(&window, .named("meter")).padding);
}

test "a body that offers a look runs when the window gains its first sheet or loses its last, and for no other sheet" {
    var shown: Shown = .{};
    var window = try open(&shown, null);
    defer window.deinit();
    try testing.expectEqual(1, shown.bodies);
    try window.core.setSheet(".meter { gap: 8px }", null);
    try window.frame();
    try testing.expectEqual(2, shown.bodies);
    try window.core.setSheet(".meter { gap: 9px }", null);
    try window.frame();
    try testing.expectEqual(2, shown.bodies);
    try testing.expectEqual(style.Distance.pixels(9), examples.computed(&window, .named("meter")).column_gap);
    try window.core.setSheet(null, null);
    try window.frame();
    try testing.expectEqual(3, shown.bodies);

    // A window that holds no component runs no body for a sheet.
    var bare: Shown = .{ .has_meter = false };
    var other = try open(&bare, null);
    defer other.deinit();
    try other.core.setSheet(".other { padding: 7px }", null);
    try other.frame();
    try testing.expectEqual(1, bare.bodies);
    try testing.expectEqual(Edges.all(7), paddingOf(&other, .named("other")));
}

test "a warm frame of a window that holds a component's look allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var shown: Shown = .{ .has_gauge = true };
    var window: TestWindow = try .init(failing.allocator(), testing.io, Page, .{ .shown = &shown, .revision = 0 }, .{ .sheet = ".meter { gap: 8px }" });
    defer window.deinit();
    try window.frame();
    for ([_]bool{ true, false, false }) |is_full| {
        shown.is_full = is_full;
        window.invalidate();
        try window.frame();
    }
    for ([_]bool{ true, false, false }) |is_full| {
        shown.is_full = is_full;
        const before = failing;
        window.invalidate();
        try window.frame();
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.deallocations, failing.deallocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
        try testing.expectEqual(before.freed_bytes, failing.freed_bytes);
    }
}
