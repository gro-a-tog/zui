//! css-ui-4's `pointer-events` (§6.2) as tests of windows that a sheet read
//! at run time styles and that a pointer is sent to: what the pointer finds
//! in a view however it is painted, what it does there, and what the property
//! leaves as it is.

const std = @import("std");
const testing = std.testing;
const focus = @import("../../focus.zig");
const geometry = @import("../../geometry.zig");
const Core = @import("../../Window.zig");
const hit = @import("../../hit.zig");
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const Harness = @import("../../testing.zig").Harness;
const Ui = @import("../../Ui.zig");
const windowing = @import("../../windowing.zig");
const Files = @import("../../Pointer.zig").Files;
const Point = geometry.Point;

/// One element of a test page, and what is declared inside it.
const Part = struct {
    /// Its id, and its class for the sheet.
    name: []const u8,
    box: style.Box = .{},
    inside: []const Part = &.{},
    /// Whether a view of its own declares what is inside it.
    is_view: bool = false,
    text: ?[]const u8 = null,
};

/// The classes that a sheet of a test tells one state from another by.
const on: Tape.Class = .named("on");
const off: Tape.Class = .named("off");

/// What the parts of a page heard.
const Log = struct {
    /// The part the last click landed on.
    clicked: []const u8 = "",
    clicks: u32 = 0,
    /// The part that the last drag began on.
    dragged: []const u8 = "",
    /// The part the last drop landed on.
    dropped: []const u8 = "",
    /// How many bodies ran.
    renders: u32 = 0,
    /// A class that every part has beside its own.
    state: Tape.Class = on,

    /// The part that a click lands on in the middle of `target`, or nothing.
    fn clickOn(log: *Log, driver: *Harness.Driver, target: Harness.Target) ![]const u8 {
        log.clicked = "";
        try driver.click(target);
        return log.clicked;
    }
};

/// A page of parts, which its sheet places and styles.
const Page = struct {
    pub const Props = struct { part: *const Part, log: *Log };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        if (ui.mode == .render) props.log.renders += 1;
        declare(ui, props.part, props.log);
    }

    /// What is inside a part that is a view.
    const Inside = struct {
        pub const Props = struct { part: *const Part, log: *Log };

        pub fn render(_: *Inside, ui: *Ui, props: Inside.Props) !void {
            if (ui.mode == .render) props.log.renders += 1;
            const root = ui.open(.{ .classes = &.{.named("inside")} });
            defer ui.close(root);
            for (props.part.inside) |*part| declare(ui, part, props.log);
        }
    };

    fn declare(ui: *Ui, part: *const Part, log: *Log) void {
        const classes = [_]Tape.Class{ .fromName(part.name), log.state };
        var box = part.box;
        box.id = idOf(part.name);
        box.classes = &classes;
        if (part.is_view) {
            _ = ui.mount(Inside, .{ .part = part, .log = log }, box);
            return;
        }
        const node = ui.open(box);
        defer ui.close(node);
        if (ui.wasClicked(node)) {
            log.clicked = part.name;
            log.clicks += 1;
        }
        if (ui.dragged(node)) |drag| if (drag.phase == .start) {
            log.dragged = part.name;
        };
        for (part.inside) |*inner| declare(ui, inner, log);
        if (part.text) |words| ui.write(words, .{});
    }
};

/// The id of the element that a test calls `name`.
fn idOf(name: []const u8) Tape.Id {
    return .index(std.hash.Wyhash.hash(0, name));
}

fn id(name: []const u8) Harness.Target {
    return .{ .id = idOf(name) };
}

/// Whether the pointer is over the part `name`.
fn isOver(driver: *const Harness.Driver, name: []const u8) !bool {
    return driver.window.core.pointer.isOver((try driver.find(id(name))).key);
}

/// Takes the focus from the element that has it.
fn blur(driver: *Harness.Driver) !void {
    driver.window.core.focus_request = .blur;
    try focus.settle(&driver.window.core);
    try driver.settle();
}

fn openPage(harness: *Harness, part: *const Part, log: *Log, sheet: []const u8) !*Harness.Driver {
    return harness.openWindow(Page, .{ .part = part, .log = log }, .{ .size = .{ .w = 200, .h = 200 }, .sheet = sheet });
}

const clickable: style.Box = .{ .clickable = true };

/// A button under a pane of glass that the pointer passes over, which holds
/// a knob and a plate that take the pointer again and a pin that does not.
/// What the glass holds is in a view of its own when `is_view`.
fn pile(comptime is_view: bool) Part {
    return .{ .name = "page", .inside = &.{
        .{ .name = "under", .box = clickable },
        .{ .name = "glass", .box = clickable, .inside = &.{
            .{ .name = "held", .is_view = is_view, .inside = &.{
                .{ .name = "knob", .box = clickable },
                .{ .name = "plate" },
                .{ .name = "pin", .box = clickable },
            } },
        } },
        .{ .name = "after" },
    } };
}

const pile_sheet =
    \\.page { width: 200px; height: 150px }
    \\.under { width: 100px; height: 80px }
    \\.glass { width: 100px; height: 80px; margin-top: -80px; pointer-events: none }
    \\.held { width: 100px; height: 20px }
    \\.held, .inside { display: flex; flex-direction: row }
    \\.inside > *, .held > * { width: 20px; height: 20px }
    \\.knob, .plate { pointer-events: auto }
    \\.after { height: 200px }
    \\.glass:hover { background-color: #00ff00 }
    \\.glass:active { background-color: #0000ff }
;

/// The sheets that have the pile painted, and so hit, each in a way of its
/// own.
const paints = [_]struct { name: []const u8, sheet: []const u8 }{
    .{ .name = "in declaration order", .sheet = "" },
    .{ .name = "in stacking contexts", .sheet = ".glass { position: relative; z-index: 1 }" },
    .{ .name = "with elements that a view hands to the one around it", .sheet = ".knob, .plate, .pin { position: relative }" },
    .{ .name = "with the glass in a plane", .sheet = ".glass { transform: perspective(180px) translateZ(0px) }" },
    .{ .name = "with the page in a plane", .sheet = ".page { transform: perspective(180px) translateZ(0px) }" },
    .{ .name = "with stacking contexts in a plane", .sheet = ".page { transform: perspective(180px) translateZ(0px) } .glass, .knob, .plate, .pin { position: relative }" },
    .{ .name = "with a plane among stacking contexts", .sheet = ".page { position: relative } .glass { transform: perspective(180px) translateZ(0px) }" },
    .{ .name = "in a scroll area", .sheet = ".page { overflow: scroll; height: 100px }" },
    .{ .name = "in a scroll area with a rounded clip", .sheet = ".page { overflow: hidden; border-radius: 4px }" },
};

test "the pointer passes over an element of none to what is under it, and finds one of auto inside it, whose events the first hears" {
    const piles = comptime [_]Part{ pile(false), pile(true) };
    for (paints) |paint| for (&piles) |*page| {
        errdefer std.debug.print("{s}, in a view of its own: {}\n", .{ paint.name, page == &piles[1] });
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var log: Log = .{};
        const sheet = try std.mem.concat(testing.allocator, u8, &.{ pile_sheet, paint.sheet });
        defer testing.allocator.free(sheet);
        const driver = try openPage(&harness, page, &log, sheet);

        try testing.expectEqualStrings("under", try log.clickOn(driver, id("glass")));
        try testing.expect(!try isOver(driver, "glass"));
        try testing.expect(try isOver(driver, "under"));
        // It inherits `none`.
        try testing.expectEqualStrings("under", try log.clickOn(driver, id("pin")));

        try testing.expectEqualStrings("knob", try log.clickOn(driver, id("knob")));
        try testing.expect(try isOver(driver, "knob"));
        try testing.expect(try isOver(driver, "glass"));
        try testing.expect(!try isOver(driver, "under"));
        // The plate asks for nothing itself, so the click goes up from it.
        try testing.expectEqualStrings("glass", try log.clickOn(driver, id("plate")));
        try testing.expect(try isOver(driver, "glass"));
        try testing.expect(!try isOver(driver, "under"));
    };
}

test "a sheet that turns an element to none and back moves the hover in the next frame, under a pointer at rest and with no body run" {
    const page = comptime pile(true);
    const sheet = pile_sheet ++
        \\.glass { pointer-events: auto }
        \\@media (prefers-color-scheme: dark) { .glass { pointer-events: none } }
        \\.glass:focus { pointer-events: none }
        \\.glass.off { pointer-events: none }
    ;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Log = .{};
    var focusable = page;
    var inside: [3]Part = page.inside[0..3].*;
    inside[1].box.focusable = true;
    focusable.inside = &inside;
    const driver = try openPage(&harness, &focusable, &log, sheet);
    const window = &driver.window;
    // The middle of the glass, past what it holds.
    try driver.hover(id("glass"));
    try testing.expect(try isOver(driver, "glass"));
    const renders = log.renders;

    // A media query.
    for ([_]bool{ true, false }) |is_dark| {
        window.core.setPreferences(.{ .color_scheme = if (is_dark) .dark else .light });
        try window.frame();
        try testing.expectEqual(!is_dark, try isOver(driver, "glass"));
        try testing.expectEqual(is_dark, try isOver(driver, "under"));
        try driver.settle();
    }
    // A look, which lays nothing out.
    try driver.focus(id("glass"));
    try testing.expect(!try isOver(driver, "glass"));
    try testing.expect(try isOver(driver, "under"));
    try testing.expectEqual(0, driver.lastFrame().stats.layouts);
    try testing.expect(!window.needsFrame());
    try testing.expectEqual(renders, log.renders);

    // A class, which the body gives.
    try blur(driver);
    try testing.expect(try isOver(driver, "glass"));
    for ([_]Tape.Class{ off, on }) |state| {
        log.state = state;
        window.invalidate();
        try driver.settle();
        try testing.expectEqual(state == on, try isOver(driver, "glass"));
        try testing.expectEqual(state == off, try isOver(driver, "under"));
    }
}

test "an element with no look of its own that turns to none lets the hover through in a frame that paints nothing" {
    const page: Part = .{ .name = "page", .inside = &.{
        .{ .name = "key", .box = .{ .focusable = true } },
        .{ .name = "under", .box = clickable },
        .{ .name = "veil", .box = clickable },
    } };
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Log = .{};
    const driver = try openPage(&harness, &page, &log,
        \\.page { width: 200px; height: 200px }
        \\.key { width: 100px; height: 20px }
        \\.under, .veil { width: 100px; height: 80px }
        \\.veil { margin-top: -80px }
        \\.key:focus ~ .veil { pointer-events: none }
    );
    try driver.hover(id("veil"));
    try testing.expect(try isOver(driver, "veil"));
    try driver.focus(id("key"));
    try testing.expect(!try isOver(driver, "veil"));
    try testing.expect(try isOver(driver, "under"));
    try testing.expectEqual(0, driver.lastFrame().stats.layouts);
    try testing.expectEqual(0, driver.lastFrame().stats.segments_painted);
    try blur(driver);
    try testing.expect(try isOver(driver, "veil"));
}

test "an element that turns to none while it is pressed keeps the press, and clicks only when it is auto again at the release" {
    const page = comptime pile(false);
    const sheet = pile_sheet ++ ".glass { pointer-events: auto } .glass.off { pointer-events: none }";
    for ([_]bool{ false, true }) |is_back| {
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var log: Log = .{};
        const driver = try openPage(&harness, &page, &log, sheet);
        const window = &driver.window;
        const glass = try driver.find(id("glass"));
        try driver.press(id("glass"));
        for ([_]Tape.Class{ off, on }) |state| {
            if (state == on and !is_back) break;
            log.state = state;
            window.invalidate();
            try driver.settle();
            try testing.expectEqual(glass.key, window.core.pointer.held.?.over.ref.element);
        }
        try driver.release();
        // What is under it took no press, so it hears no click either.
        try testing.expectEqualStrings(if (is_back) "glass" else "", log.clicked);
        try testing.expectEqual(null, window.core.pointer.held);
        // The next press is a new one.
        try testing.expectEqualStrings(if (is_back) "glass" else "under", try log.clickOn(driver, id("glass")));
    }
}

/// A list under a veil that scrolls too, with a grip that takes the pointer
/// again and a key that takes the focus.
const veiled: Part = .{ .name = "page", .inside = &.{
    .{ .name = "list", .inside = &.{.{ .name = "long" }} },
    .{ .name = "veil", .inside = &.{
        .{ .name = "grip" },
        .{ .name = "key", .box = .{ .clickable = true, .focusable = true } },
        .{ .name = "long" },
    } },
} };

const veiled_sheet =
    \\.page { width: 200px; height: 200px }
    \\.list, .veil { width: 100px; height: 80px; overflow: scroll }
    \\.veil { margin-top: -80px; pointer-events: none }
    \\.grip, .key { width: 20px; height: 20px }
    \\.grip { pointer-events: auto }
    \\.long { height: 400px }
;

test "the wheel scrolls what lies under a scroll area of none, which the wheel on an element of auto in it, a key and a program scroll" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Log = .{};
    const driver = try openPage(&harness, &veiled, &log, veiled_sheet);
    const list = id("list");
    const veil = id("veil");
    try driver.scroll(veil, .{ .x = 0, .y = 30 });
    try testing.expectEqual(30, (try driver.scrollOffset(list)).y);
    try testing.expectEqual(0, (try driver.scrollOffset(veil)).y);

    try driver.scroll(id("grip"), .{ .x = 0, .y = 5 });
    try testing.expectEqual(30, (try driver.scrollOffset(list)).y);
    try testing.expectEqual(5, (try driver.scrollOffset(veil)).y);

    try driver.focus(id("key"));
    try driver.key("page_down");
    try testing.expectEqual(30, (try driver.scrollOffset(list)).y);
    try testing.expect((try driver.scrollOffset(veil)).y > 5);

    const tape = &driver.window.core.views.items(.tape)[Core.root];
    const node = for (tape.nodes.items(.key), 0..) |key, n| {
        if (key == (try driver.find(veil)).key) break n;
    } else unreachable;
    try testing.expect(driver.window.core.scrollTo(Core.root, tape.clipOf(@intCast(node)).?, .{ .x = 0, .y = 60 }));
    try driver.settle();
    try testing.expectEqual(60, (try driver.scrollOffset(veil)).y);
}

test "pointer-events: none changes neither where an element stands, nor the focus, nor the click of a key, nor what a screen reader reads" {
    const page: Part = .{ .name = "page", .inside = &.{
        .{ .name = "first", .box = .{ .clickable = true, .focusable = true }, .text = "first" },
        .{ .name = "second", .box = .{ .clickable = true, .focusable = true }, .text = "second" },
    } };
    const sheet = ".page { width: 200px; height: 200px } .page.off { pointer-events: none }";
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Log = .{};
    const driver = try openPage(&harness, &page, &log, sheet);
    try driver.enableAccessibility();
    var rects: [2]geometry.Rect = undefined;
    for ([_]Tape.Class{ on, off }, 0..) |state, pass| {
        const is_none = pass == 1;
        log.state = state;
        driver.window.invalidate();
        try driver.settle();
        for ([_][]const u8{ "first", "second" }, &rects) |name, *rect| {
            const found = (try driver.find(id(name))).rect;
            if (is_none) try testing.expectEqual(rect.*, found) else rect.* = found;
            try testing.expectEqualStrings(if (is_none) "" else name, try log.clickOn(driver, id(name)));
            _ = try driver.findAccessible(.{ .role = .label, .name = name });
        }
        try blur(driver);
        try driver.key("tab");
        try testing.expect(try driver.isFocused(id("first")));
        try driver.key("tab");
        try testing.expect(try driver.isFocused(id("second")));
        log.clicked = "";
        try driver.key("enter");
        try testing.expectEqualStrings("second", log.clicked);
    }
}

/// A card to drag, a bin that takes it and files, and a cover over both that
/// takes every kind of pointer event itself.
const Desk = struct {
    pub const Props = struct { log: *DeskLog };

    const DeskLog = struct {
        dragged: []const u8 = "",
        dropped: []const u8 = "",
        files: usize = 0,
    };

    const Card = struct { id: u32 };

    fn part(ui: *Ui, name: []const u8, is_draggable: bool, cursor: style.Cursor) Ui.Node {
        const classes = [_]Tape.Class{.fromName(name)};
        return ui.open(.{ .id = idOf(name), .classes = &classes, .clickable = true, .draggable = is_draggable, .cursor = cursor });
    }

    pub fn render(_: *Desk, ui: *Ui, props: Props) !void {
        const log = props.log;
        const page = ui.open(.{ .classes = &.{.named("page")} });
        defer ui.close(page);
        for ([_][]const u8{ "card", "bin", "cover" }, [_]style.Cursor{ .grab, .crosshair, .wait }) |name, cursor| {
            const node = part(ui, name, true, cursor);
            defer ui.close(node);
            if (ui.dragged(node)) |drag| if (drag.phase == .start) {
                log.dragged = name;
                ui.carry(node, Card{ .id = 7 });
            };
            if (std.mem.eql(u8, name, "card")) {
                ui.tooltip(node, "a card", .{});
                continue;
            }
            ui.acceptDrops(node);
            if (ui.dropped(node, Card) != null) log.dropped = name;
            if (ui.dropped(node, Files)) |files| {
                log.dropped = name;
                log.files = files.count();
            }
            if (std.mem.eql(u8, name, "cover")) ui.tooltip(node, "a cover", .{});
        }
    }
};

test "a drag, its drop, a drop of files, the pointer's shape and a tooltip go to what lies under an element of none" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Desk.DeskLog = .{};
    const driver = try harness.openWindow(Desk, .{ .log = &log }, .{ .size = .{ .w = 300, .h = 200 }, .sheet =
        \\.page { width: 300px; height: 100px }
        \\.card, .bin { width: 100px; height: 40px }
        \\.cover { width: 100px; height: 80px; margin-top: -80px; pointer-events: none }
    });
    try driver.hover(id("card"));
    try testing.expectEqual(.grab, driver.cursor());
    try harness.advance(.fromMilliseconds(500));
    try driver.expectText("a card");
    try driver.expectNoText("a cover");

    try driver.drag(id("card"), .{ .x = 0, .y = 40 }, 4);
    try testing.expectEqualStrings("card", log.dragged);
    try testing.expectEqualStrings("bin", log.dropped);

    log.dropped = "";
    const over = (try driver.find(id("bin"))).center();
    try driver.act(&.{.{ .drag_over = .{ .position = over, .offer = .files } }});
    try driver.act(&.{.{ .drop = .{ .position = over, .offer = .files, .bytes = "/tmp/a\x00/tmp/b\x00" } }});
    try testing.expectEqualStrings("bin", log.dropped);
    try testing.expectEqual(2, log.files);
}

/// A line of text with two links that wrap, over a button.
const Prose = struct {
    pub const Props = struct { log: *Log };

    pub fn render(_: *Prose, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .classes = &.{.named("page")} });
        defer ui.close(page);
        const under = ui.open(.{ .id = idOf("under"), .classes = &.{.named("under")}, .clickable = true });
        ui.close(under);
        if (ui.wasClicked(under)) props.log.clicked = "under";
        const prose = ui.openParagraph(.{ .id = idOf("prose"), .classes = &.{.named("prose")} }, .{});
        defer ui.closeParagraph(prose);
        ui.styleText(.{ .size = 20, .line_height = 20 });
        ui.write("aa ", .{});
        inline for (.{ "dead", "live" }) |name| {
            const link = ui.open(.{ .id = idOf(name), .classes = &.{.named(name)}, .clickable = true });
            defer ui.close(link);
            if (ui.wasClicked(link)) props.log.clicked = name;
            ui.write("bbbb cccc ", .{});
        }
    }
};

const prose_sheet =
    \\.page { width: 100px; height: 200px }
    \\.under { width: 100px; height: 100px }
    \\.prose { width: 100px; margin-top: -100px; pointer-events: none }
    \\.live { pointer-events: auto }
;

test "a click on a link inside text of none goes to what is under it, and one of auto takes it on each of its lines" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Log = .{};
    const driver = try harness.openWindow(Prose, .{ .log = &log }, .{ .size = .{ .w = 200, .h = 200 }, .sheet = prose_sheet });
    // Letters are 10 wide, so the lines are "aa bbbb", "cccc bbbb" and
    // "cccc", of which "live" has the end of the second and the third.
    const points = [_]struct { Point, []const u8 }{
        .{ .{ .x = 45, .y = 10 }, "under" },
        .{ .{ .x = 15, .y = 30 }, "under" },
        .{ .{ .x = 65, .y = 30 }, "live" },
        .{ .{ .x = 15, .y = 50 }, "live" },
        .{ .{ .x = 15, .y = 10 }, "under" },
    };
    for (points) |each| {
        log.clicked = "";
        try driver.moveTo(each[0]);
        try driver.act(&.{
            .{ .pointer_button = .{ .position = each[0], .button = .left, .pressed = true } },
            .{ .pointer_button = .{ .position = each[0], .button = .left, .pressed = false } },
        });
        try testing.expectEqualStrings(each[1], log.clicked);
    }
}

test "text of none is selected by a drag that starts on it or crosses it and by a double click, as css-ui-4 §6.2 leaves it to user-select" {
    const page: Part = .{ .name = "page", .inside = &.{
        .{ .name = "before", .text = "first line" },
        .{ .name = "words", .text = "hello world" },
        .{ .name = "after", .text = "third line" },
    } };
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Log = .{};
    const driver = try openPage(&harness, &page, &log, ".page { width: 200px; font-size: 20px } .words { pointer-events: none }");
    // Letters are 10 wide.
    const starts = try driver.find(id("words"));
    const ends = try driver.find(id("after"));
    const first = try driver.find(id("before"));
    const middle = starts.rect.h / 2;
    const drags = [_]struct { Harness.Found, f32, Harness.Found, f32, []const u8 }{
        .{ starts, 1, starts, 51, "hello" },
        .{ starts, 61, ends, 51, "world\nthird" },
        .{ first, 61, ends, 51, "line\nhello world\nthird" },
    };
    for (drags) |drag| {
        const from: Point = .{ .x = drag[0].rect.x + drag[1], .y = drag[0].rect.y + middle };
        try driver.moveTo(from);
        try driver.act(&.{.{ .pointer_button = .{ .position = from, .button = .left, .pressed = true } }});
        try driver.moveTo(.{ .x = drag[2].rect.x + drag[3], .y = drag[2].rect.y + middle });
        try driver.release();
        try testing.expectEqualStrings(drag[4], driver.takeCopy(.primary) orelse return error.TestExpectedCopy);
    }
    const word: Point = .{ .x = starts.rect.x + 75, .y = starts.rect.y + middle };
    for (0..2) |_| try driver.act(&.{
        .{ .pointer_move = word },
        .{ .pointer_button = .{ .position = word, .button = .left, .pressed = true } },
        .{ .pointer_button = .{ .position = word, .button = .left, .pressed = false } },
    });
    try testing.expectEqualStrings("world", driver.takeCopy(.primary) orelse return error.TestExpectedCopy);
}

/// A bar that moves the window, over a button.
const Barred = struct {
    pub const Props = struct { log: *Log };

    pub fn render(_: *Barred, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .classes = &.{.named("page")} });
        defer ui.close(page);
        const under = ui.open(.{ .id = idOf("under"), .classes = &.{.named("under")}, .clickable = true });
        ui.close(under);
        if (ui.wasClicked(under)) props.log.clicked = "under";
        const bar = ui.open(.{ .id = idOf("bar"), .classes = &.{ .named("bar"), props.log.state }, .clickable = true, .draggable = true });
        windowing.TitleBar.drive(ui, bar);
        ui.close(bar);
    }
};

test "a window's drag region of none moves no window, and what is under it takes the click" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Log = .{};
    const driver = try harness.openWindow(Barred, .{ .log = &log }, .{ .size = .{ .w = 200, .h = 200 }, .sheet =
        \\.page { width: 200px; height: 200px }
        \\.under { width: 200px; height: 40px }
        \\.bar { width: 200px; height: 40px; margin-top: -40px }
        \\.bar.off { pointer-events: none }
    });
    const asked = &driver.window.core.shell.asked;
    try driver.drag(id("bar"), .{ .x = 30, .y = 0 }, 3);
    try testing.expect(asked.move);
    try testing.expectEqualStrings("", try log.clickOn(driver, id("bar")));

    asked.* = .{};
    log.state = off;
    driver.window.invalidate();
    try driver.settle();
    try driver.drag(id("bar"), .{ .x = 30, .y = 0 }, 3);
    try testing.expect(!asked.move);
    try testing.expectEqualStrings("under", try log.clickOn(driver, id("bar")));
}

/// A button, and over it a pop-up or a dialog in the top layer that holds a
/// knob and a plate, each in the view or in one of its own.
const Topped = struct {
    const Kind = enum { popup, dialog };

    pub const Props = struct { kind: Kind, is_clickable: bool, is_mounted: bool, log: *Log };

    pub fn render(_: *Topped, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .classes = &.{.named("page")} });
        defer ui.close(page);
        const anchor = ui.open(.{ .classes = &.{.named("anchor")} });
        ui.close(anchor);
        const under = ui.open(.{ .id = idOf("under"), .classes = &.{.named("under")}, .clickable = true });
        ui.close(under);
        if (ui.wasClicked(under)) props.log.clicked = "under";
        if (!props.is_mounted) return declareTop(ui, anchor, props);
        _ = ui.mount(Around, .{ .props = props }, .{ .classes = &.{.named("slot")} });
    }

    const Around = struct {
        pub const Props = struct { props: Topped.Props };

        pub fn render(_: *Around, ui: *Ui, outer: Around.Props) !void {
            const root = ui.open(.{});
            defer ui.close(root);
            const anchor = ui.open(.{ .classes = &.{.named("anchor")} });
            ui.close(anchor);
            declareTop(ui, anchor, outer.props);
        }
    };

    fn declareTop(ui: *Ui, anchor: Ui.Node, props: Props) void {
        const log = props.log;
        const box: style.Box = .{ .id = idOf("top"), .classes = &.{.named("top")}, .clickable = props.is_clickable };
        const node = switch (props.kind) {
            .popup => popup: {
                var anchored = box;
                anchored.position = .{ .anchored = .{ .to = anchor } };
                break :popup ui.open(anchored);
            },
            .dialog => ui.openModal(box, .{}).node,
        };
        defer ui.close(node);
        if (ui.wasClicked(node)) log.clicked = "top";
        const knob = ui.open(.{ .id = idOf("knob"), .classes = &.{.named("knob")}, .clickable = true });
        ui.close(knob);
        if (ui.wasClicked(knob)) log.clicked = "knob";
        ui.close(ui.open(.{ .id = idOf("plate"), .classes = &.{.named("plate")} }));
    }
};

const topped_sheet =
    \\.page { width: 200px; height: 200px }
    \\.anchor { width: 20px; height: 20px }
    \\.under { width: 200px; height: 180px }
    \\.slot { width: 200px; height: 20px; margin-top: -180px }
    \\.top { width: 100px; height: 60px; pointer-events: none }
    \\.knob, .plate { width: 20px; height: 20px; pointer-events: auto }
;

test "the pointer passes over an open pop-up of none, and an element of auto in it keeps the pointer from what is under it" {
    for ([_]bool{ false, true }) |is_clickable| for ([_]bool{ false, true }) |is_mounted| {
        // In a view, the pop-up inherits `none` from the slot.
        const sheet = if (is_mounted) topped_sheet ++ ".top { pointer-events: inherit } .slot { pointer-events: none }" else topped_sheet;
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var log: Log = .{};
        const driver = try harness.openWindow(Topped, .{ .kind = .popup, .is_clickable = is_clickable, .is_mounted = is_mounted, .log = &log }, .{ .size = .{ .w = 200, .h = 200 }, .sheet = sheet });
        try testing.expectEqual(1, driver.window.core.overlays.open.items.len);
        try testing.expectEqualStrings("under", try log.clickOn(driver, id("top")));
        try testing.expectEqualStrings("knob", try log.clickOn(driver, id("knob")));
        try testing.expectEqualStrings(if (is_clickable) "top" else "", try log.clickOn(driver, id("plate")));
        try testing.expect(!try isOver(driver, "under"));
    };
}

test "what is under a modal dialog stays inert, where the pointer passes over the dialog and over its backdrop" {
    for ([_][]const u8{ "", "::backdrop { pointer-events: none }", ".top::backdrop { pointer-events: none }" }) |more| {
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var log: Log = .{};
        const sheet = try std.mem.concat(testing.allocator, u8, &.{ topped_sheet, more });
        defer testing.allocator.free(sheet);
        const driver = try harness.openWindow(Topped, .{ .kind = .dialog, .is_clickable = true, .is_mounted = false, .log = &log }, .{ .size = .{ .w = 200, .h = 200 }, .sheet = sheet });
        try testing.expectEqualStrings("", try log.clickOn(driver, id("top")));
        try testing.expect(!try isOver(driver, "under"));
        try testing.expect(!try isOver(driver, "top"));
        try testing.expectEqualStrings("knob", try log.clickOn(driver, id("knob")));
        try testing.expectEqualStrings("top", try log.clickOn(driver, id("plate")));
        try testing.expectEqual(null, hit.find(&driver.window.core, .{ .x = 5, .y = 195 }, .pointer));
    }
}

/// A button, and over it two pop-ups that an outside press closes: a wide
/// one, and over its corner a small one that holds a knob, and a tab that
/// stands out of it.
const Dismissed = struct {
    pub const Props = struct { log: *Log, closed: *Closed };

    /// Which of the two the last press closed.
    const Closed = struct { wide: bool = false, small: bool = false };

    pub fn render(_: *Dismissed, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .classes = &.{.named("page")} });
        defer ui.close(page);
        const anchor = ui.open(.{ .classes = &.{.named("anchor")} });
        ui.close(anchor);
        button(ui, "under", props.log);
        var box: style.Box = .{ .position = .{ .anchored = .{ .to = anchor, .alignment = .start } }, .dismiss = .outside_press };
        box.classes = &.{.named("wide")};
        const wide = ui.open(box);
        ui.close(wide);
        if (ui.wasDismissed(wide)) props.closed.wide = true;
        box.classes = &.{.named("small")};
        const small = ui.open(box);
        defer ui.close(small);
        if (ui.wasDismissed(small)) props.closed.small = true;
        button(ui, "knob", props.log);
        button(ui, "tab", props.log);
    }

    fn button(ui: *Ui, name: []const u8, log: *Log) void {
        const node = ui.open(.{ .classes = &.{.fromName(name)}, .clickable = true });
        ui.close(node);
        if (ui.wasClicked(node)) log.clicked = name;
    }
};

test "a press that goes through a pop-up closes it where an outside press does, and one on what is in it does not, as light dismiss asks what the press hit" {
    const base =
        \\.page { width: 200px; height: 200px }
        \\.anchor { width: 20px; height: 20px }
        \\.under { width: 200px; height: 180px }
        \\.wide { width: 150px; height: 100px }
        \\.small { width: 100px; height: 60px }
        \\.knob, .tab { width: 20px; height: 20px }
        \\.tab { position: absolute; left: 100px; top: 0 }
    ;
    const in_small: Point = .{ .x = 50, .y = 60 };
    const on_knob: Point = .{ .x = 10, .y = 30 };
    const on_tab: Point = .{ .x = 110, .y = 30 };
    const in_wide: Point = .{ .x = 110, .y = 70 };
    const outside: Point = .{ .x = 180, .y = 180 };
    const none: Dismissed.Closed = .{};
    const small: Dismissed.Closed = .{ .small = true };
    const both: Dismissed.Closed = .{ .small = true, .wide = true };
    const cases = [_]struct { more: []const u8, at: Point, closed: Dismissed.Closed, clicked: []const u8 = "" }{
        .{ .more = "", .at = in_small, .closed = none },
        .{ .more = "", .at = on_knob, .closed = none, .clicked = "knob" },
        .{ .more = "", .at = on_tab, .closed = none, .clicked = "tab" },
        .{ .more = "", .at = in_wide, .closed = small },
        .{ .more = "", .at = outside, .closed = both },
        .{ .more = ".small { pointer-events: none }", .at = in_small, .closed = small },
        .{ .more = ".small { pointer-events: none }", .at = on_knob, .closed = small },
        .{ .more = ".small { pointer-events: none } .knob { pointer-events: auto }", .at = on_knob, .closed = none, .clicked = "knob" },
        .{ .more = ".small, .wide { pointer-events: none }", .at = in_small, .closed = both },
        .{ .more = ".small { visibility: hidden }", .at = in_small, .closed = small },
    };
    for (cases) |case| {
        const sheet = try std.mem.concat(testing.allocator, u8, &.{ base, case.more });
        defer testing.allocator.free(sheet);
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var log: Log = .{};
        var closed: Dismissed.Closed = .{};
        const driver = try harness.openWindow(Dismissed, .{ .log = &log, .closed = &closed }, .{ .size = .{ .w = 200, .h = 200 }, .sheet = sheet });
        try driver.act(&.{
            .{ .pointer_move = case.at },
            .{ .pointer_button = .{ .position = case.at, .button = .left, .pressed = true } },
            .{ .pointer_button = .{ .position = case.at, .button = .left, .pressed = false } },
        });
        errdefer std.debug.print("{s} at {d},{d}\n", .{ case.more, case.at.x, case.at.y });
        try testing.expectEqual(case.closed, closed);
        try testing.expectEqualStrings(case.clicked, log.clicked);
    }
}

/// A button under a pane in a box, and beside them one whose focus a sheet
/// turns the box to `none` by, with no body run.
const moving_page: Part = .{ .name = "page", .inside = &.{
    .{ .name = "under", .box = clickable },
    .{ .name = "switch", .box = .{ .focusable = true } },
    .{ .name = "around", .inside = &.{
        .{ .name = "glass", .box = clickable, .inside = &.{.{ .name = "plate" }} },
    } },
} };

const moving_sheet =
    \\.page { width: 200px; height: 200px }
    \\.under { width: 200px; height: 80px }
    \\.switch { width: 200px; height: 20px }
    \\.around { width: 200px; height: 80px; margin-top: -100px }
    \\.glass { width: 200px; height: 80px }
    \\.plate { width: 20px; height: 20px }
    \\.switch:focus + .around { pointer-events: none }
    \\@keyframes off { to { pointer-events: none } }
    \\@keyframes on { to { pointer-events: auto } }
;

test "keyframes flip pointer-events half way with no body run and nothing painted, and an element whose animation is over follows the one around it" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Log = .{};
    const driver = try openPage(&harness, &moving_page, &log, moving_sheet ++ ".glass { animation: off 1s linear }");
    try driver.hover(id("glass"));
    const renders = log.renders;
    try harness.advance(.fromMilliseconds(400));
    try testing.expect(try isOver(driver, "glass"));
    for (0..2) |_| {
        try harness.advance(.fromMilliseconds(200));
        try testing.expect(!try isOver(driver, "glass"));
        try testing.expect(try isOver(driver, "under"));
        try testing.expectEqual(0, driver.lastFrame().stats.segments_painted);
    }
    try harness.advance(.fromMilliseconds(400));
    try testing.expect(try isOver(driver, "glass"));
    try testing.expect(!driver.window.hasFrameTimers());

    _ = try log.clickOn(driver, id("switch"));
    try driver.hover(id("glass"));
    try testing.expect(!try isOver(driver, "glass"));
    try testing.expect(try isOver(driver, "under"));
    try testing.expectEqual(renders, log.renders);
}

test "a transition moves pointer-events only where the item that names it last allows discrete motion, and flips it half way" {
    const cases = [_]struct { transition: []const u8, flips: bool }{
        .{ .transition = "pointer-events 1s linear allow-discrete", .flips = true },
        .{ .transition = "all 1s linear allow-discrete", .flips = true },
        .{ .transition = "all 1s linear, pointer-events 1s linear allow-discrete", .flips = true },
        .{ .transition = "pointer-events 1s linear", .flips = false },
        .{ .transition = "all 1s linear", .flips = false },
        .{ .transition = "pointer-events 1s linear allow-discrete, all 1s linear", .flips = false },
        .{ .transition = "opacity 1s linear allow-discrete", .flips = false },
    };
    for (cases) |case| {
        errdefer std.debug.print("{s}\n", .{case.transition});
        const sheet = try testing.allocator.print("{s} .glass {{ transition: {s} }} .glass.off {{ pointer-events: none }}", .{ moving_sheet, case.transition });
        defer testing.allocator.free(sheet);
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var log: Log = .{};
        const driver = try openPage(&harness, &moving_page, &log, sheet);
        for ([_]Tape.Class{ off, on }, [_][2][]const u8{ .{ "glass", "under" }, .{ "under", "glass" } }) |state, ends| {
            log.state = state;
            driver.window.invalidate();
            try harness.advance(.zero);
            try harness.advance(.fromMilliseconds(400));
            try testing.expectEqualStrings(ends[@intFromBool(!case.flips)], try log.clickOn(driver, id("glass")));
            try testing.expectEqual(case.flips, driver.window.hasFrameTimers());
            const has_entry = for (driver.window.core.scene.animations.entries.keys()) |key| {
                if (key.property == .pointer_events) break true;
            } else false;
            try testing.expectEqual(case.flips, has_entry);
            try harness.advance(.fromMilliseconds(200));
            try testing.expectEqualStrings(ends[1], try log.clickOn(driver, id("glass")));
            try harness.advance(.fromMilliseconds(600));
            try testing.expectEqualStrings(ends[1], try log.clickOn(driver, id("glass")));
        }
    }
}

test "an element whose transition moves pointer-events flips half way when the one around it takes others, and has its own in between" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Log = .{};
    const driver = try openPage(&harness, &moving_page, &log, moving_sheet ++ ".glass { transition: pointer-events 1s linear allow-discrete }");
    _ = try log.clickOn(driver, id("switch"));
    try driver.hover(id("glass"));
    try harness.advance(.fromMilliseconds(400));
    try testing.expect(try isOver(driver, "glass"));
    try harness.advance(.fromMilliseconds(200));
    try testing.expect(!try isOver(driver, "glass"));
    try harness.advance(.fromMilliseconds(600));
    try testing.expect(!try isOver(driver, "glass"));
    try testing.expect(!driver.window.hasFrameTimers());
}

test "a transition of pointer-events flips under an animation of the element that is over and holds its value" {
    for ([_]struct { held: []const u8, clicked: []const u8 }{
        .{ .held = "opacity: 0.5", .clicked = "under" },
        .{ .held = "pointer-events: auto", .clicked = "glass" },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case.held});
        const sheet = try testing.allocator.print("{s} @keyframes hold {{ to {{ {s} }} }} .glass {{ animation: hold 100ms linear forwards; transition: pointer-events 1s linear allow-discrete }} .glass.off {{ pointer-events: none }}", .{ moving_sheet, case.held });
        defer testing.allocator.free(sheet);
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var log: Log = .{};
        const driver = try openPage(&harness, &moving_page, &log, sheet);
        try harness.advance(.fromMilliseconds(200));
        log.state = off;
        driver.window.invalidate();
        try harness.advance(.zero);
        for (0..3) |_| try harness.advance(.fromMilliseconds(400));
        try testing.expectEqualStrings(case.clicked, try log.clickOn(driver, id("glass")));
        try testing.expect(!driver.window.hasFrameTimers());
    }
}

test "an element that comes to declare the pointer-events it inherited starts no transition of it" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Log = .{};
    const driver = try openPage(&harness, &moving_page, &log, moving_sheet ++ ".glass { transition: pointer-events 1s allow-discrete } .glass.off { pointer-events: auto }");
    log.state = off;
    driver.window.invalidate();
    try harness.advance(.zero);
    try testing.expectEqual(.auto, try givenTo(driver, "glass"));
    try testing.expect(!driver.window.hasFrameTimers());
}

test "an element whose keyframes of visibility are over hides with the one around it" {
    const visibility = @import("../../visibility.zig");
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Log = .{};
    const driver = try openPage(&harness, &moving_page, &log, moving_sheet ++
        \\@keyframes hide { from { visibility: hidden } }
        \\.glass { animation: hide 1s linear }
        \\.switch:focus + .around { visibility: hidden }
    );
    try harness.advance(.fromMilliseconds(500));
    try harness.advance(.fromMilliseconds(700));
    const key = (try driver.find(id("glass"))).key;
    _ = try log.clickOn(driver, id("switch"));
    const tape = &driver.window.core.views.items(.tape)[Core.root];
    const node: u32 = @intCast(std.mem.findScalar(Tape.Key, tape.nodes.items(.key), key).?);
    try testing.expectEqual(.hidden, visibility.visibilityOf(tape, node));
}

test "an element that keyframes turn to auto hands the pointer to the one of none around it, and an important declaration holds against keyframes" {
    const cases = [_]struct { more: []const u8, clicked: []const u8 }{
        .{ .more = ".glass { pointer-events: none }", .clicked = "under" },
        .{ .more = ".glass { pointer-events: none } .plate { animation: on 1s linear -0.4s paused }", .clicked = "under" },
        .{ .more = ".glass { pointer-events: none } .plate { animation: on 1s linear -0.6s paused }", .clicked = "glass" },
        .{ .more = ".glass { animation: off 1s linear -0.6s paused }", .clicked = "under" },
        .{ .more = ".glass { animation: off 1s linear -0.6s paused; pointer-events: auto !important }", .clicked = "glass" },
    };
    for (cases) |case| {
        errdefer std.debug.print("{s}\n", .{case.more});
        const sheet = try std.mem.concat(testing.allocator, u8, &.{ moving_sheet, case.more });
        defer testing.allocator.free(sheet);
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var log: Log = .{};
        const driver = try openPage(&harness, &moving_page, &log, sheet);
        try testing.expectEqualStrings(case.clicked, try log.clickOn(driver, id("plate")));
    }
}

/// The `pointer-events` the sheet gave the part `name` of the root view.
fn givenTo(driver: *const Harness.Driver, name: []const u8) !?style.PointerEvents {
    const tape = &driver.window.core.views.items(.tape)[Core.root];
    const key = (try driver.find(id(name))).key;
    for (tape.nodes.items(.key), 0..) |each, node| {
        if (each == key) return tape.pointerEventsOf(@intCast(node));
    }
    return error.TargetNotFound;
}

test "each value of SVG is auto outside SVG, and a value CSS does not know leaves the rule below it" {
    const svg = [_][]const u8{ "bounding-box", "visiblePainted", "visibleFill", "visibleStroke", "visible", "painted", "fill", "stroke", "all", "AUTO" };
    const page: Part = .{ .name = "page", .inside = &.{
        .{ .name = "svg" }, .{ .name = "unknown" }, .{ .name = "initial" }, .{ .name = "unset" },
    } };
    for (svg) |value| {
        const sheet = try testing.allocator.print(
            \\.svg, .unknown, .initial, .unset {{ pointer-events: NONE }}
            \\.svg {{ pointer-events: {s} }}
            \\.unknown {{ pointer-events: some; pointer-events: none auto; pointer-events: 0 }}
            \\.initial {{ pointer-events: initial }}
            \\.unset {{ pointer-events: unset }}
        , .{value});
        defer testing.allocator.free(sheet);
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var log: Log = .{};
        const driver = try openPage(&harness, &page, &log, sheet);
        try testing.expectEqual(.auto, try givenTo(driver, "svg"));
        try testing.expectEqual(.none, try givenTo(driver, "unknown"));
        try testing.expectEqual(.auto, try givenTo(driver, "initial"));
        try testing.expectEqual(null, try givenTo(driver, "unset"));
    }
}

test "a sheet that never names pointer-events keeps nothing for it, and one that goes takes back what it gave" {
    const page = comptime pile(false);
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Log = .{};
    const driver = try openPage(&harness, &page, &log, pile_sheet);
    const core = &driver.window.core;
    const tape = &core.views.items(.tape)[Core.root];
    try testing.expectEqualStrings("under", try log.clickOn(driver, id("glass")));

    try driver.window.setSheet(".page { width: 200px } .under, .glass { width: 100px; height: 80px }", null);
    try driver.settle();
    try testing.expect(!core.styles.?.rules.features.contains(.pointer_events));
    for (tape.inherited.items) |record| try testing.expectEqual(.inherit, record.pointer_events);
    for (tape.targets.items) |target| try testing.expect(!target.flags.restores);
    try testing.expectEqualStrings("glass", try log.clickOn(driver, id("glass")));

    var bare: Harness = .init(testing.allocator, testing.io, .{});
    defer bare.deinit();
    const other = try openPage(&bare, &page, &log, ".page { width: 200px }");
    const others = &other.window.core.views.items(.tape)[Core.root];
    try testing.expectEqual(0, others.inherited.items.len);
    try testing.expectEqual(null, others.transforms);
}

test "a warm frame, a move and a wheel of a window with elements of none allocate nothing" {
    const page = comptime pile(true);
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Log = .{};
    const driver = try openPage(&harness, &page, &log, pile_sheet);
    for (0..3) |pass| {
        var allocations: usize = 0;
        driver.window.invalidate();
        try driver.settle();
        allocations += driver.lastFrame().allocations;
        for ([_][]const u8{ "glass", "knob", "plate" }) |name| {
            try driver.hover(id(name));
            allocations += driver.lastFrame().allocations;
        }
        try driver.scroll(id("glass"), .{ .x = 0, .y = 10 });
        allocations += driver.lastFrame().allocations;
        if (pass == 2) try testing.expectEqual(0, allocations);
    }
}
