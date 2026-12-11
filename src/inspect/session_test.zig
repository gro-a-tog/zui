//! An inspector over a window, as `inspect.Session` runs one: a pick reads
//! the last layout and runs no body, the panel explains the picked
//! element, outlines draw over every element only while they are on, and
//! a sheet file read again restyles with no body run and keeps the last
//! good sheet when it does not parse.

const std = @import("std");
const testing = std.testing;
const Io = std.Io;
const Harness = @import("../testing/Harness.zig");
const Tape = @import("../Tape.zig");
const Ui = @import("../Ui.zig");
const input = @import("../input.zig");
const Core = @import("../Window.zig");
const css_tree = @import("../css/tree.zig");
const Session = @import("Session.zig");
const SheetFile = @import("SheetFile.zig");

/// What the app holds: how many times each body ran, and how many clicks
/// the row heard.
const State = struct {
    page_runs: u32 = 0,
    row_runs: u32 = 0,
    clicks: u32 = 0,
};

/// A title and a row, the row a view of its own that counts its clicks.
const Page = struct {
    pub const Props = struct { state: *State };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        props.state.page_runs += 1;
        const page = ui.open(.{ .id = .named("page"), .width = .fill, .height = .fill, .gap = 10 });
        defer ui.close(page);
        ui.close(ui.open(.{ .id = .named("title"), .width = .{ .fixed = 200 }, .height = .{ .fixed = 40 } }));
        _ = ui.mount(Row, .{ .state = props.state }, .{ .id = .named("row"), .width = .{ .fixed = 200 }, .height = .{ .fixed = 40 } });
    }
};

const Row = struct {
    pub const Props = struct { state: *State };

    pub fn render(_: *Row, ui: *Ui, props: Props) !void {
        props.state.row_runs += 1;
        const button = ui.open(.{ .id = .named("button"), .width = .fill, .height = .fill, .clickable = true });
        defer ui.close(button);
        if (ui.wasClicked(button)) props.state.clicks += 1;
    }
};

const sheet = "#title { background-color: #00ff00; }\n";

const Fixture = struct {
    harness: Harness,
    state: State = .{},
    driver: *Harness.Driver = undefined,
    session: *Session = undefined,
    /// The window that shows the panel, as the app opens it.
    panel: *Harness.Driver = undefined,

    fn open(fixture: *Fixture, options: Session.Options, core_options: Core.Options) !void {
        fixture.harness = .init(testing.allocator, testing.io, .{});
        errdefer fixture.harness.deinit();
        fixture.driver = try fixture.harness.openWindow(Page, .{ .state = &fixture.state }, core_options);
        fixture.session = try .create(testing.allocator, testing.io, &fixture.driver.window.core, options);
        fixture.panel = try fixture.harness.openWindow(Session.Panel, .{ .session = fixture.session }, .{});
        fixture.session.showPanel(&fixture.panel.window.core);
    }

    fn deinit(fixture: *Fixture) void {
        fixture.session.destroy();
        fixture.harness.deinit();
    }

    /// Hands `event` to the window through the inspector, as the app's
    /// loop does, and draws the frames it asks for.
    fn send(fixture: *Fixture, event: input.Event) !void {
        try fixture.session.dispatch(&fixture.driver.window, event);
        try fixture.frames();
    }

    fn frames(fixture: *Fixture) !void {
        const window = &fixture.driver.window;
        var count: u32 = 0;
        while (window.needsFrame() or fixture.session.needsFrame() or fixture.panel.window.needsFrame()) : (count += 1) {
            if (count == Harness.max_frames) return error.FrameLoop;
            try window.frameInspected(fixture.session);
            try fixture.panel.window.frame();
        }
    }

    /// Picks the element `id` names: the pointer moves onto it, and the left
    /// button goes down and up there.
    fn pick(fixture: *Fixture, id: Tape.Id) !void {
        const at = (try fixture.driver.find(.{ .id = id })).center();
        try fixture.send(.{ .pointer_move = at });
        try fixture.send(.{ .pointer_button = .{ .position = at, .button = .left, .pressed = true } });
        try fixture.send(.{ .pointer_button = .{ .position = at, .button = .left, .pressed = false } });
    }

    fn element(fixture: *const Fixture, id: Tape.Id) !css_tree.Element {
        const found = try fixture.driver.find(.{ .id = id });
        const core = &fixture.driver.window.core;
        const index = core.by_key.get(found.view).?;
        const keys = core.views.items(.tape)[index].nodes.items(.key);
        return .{ .view = index, .node = @intCast(std.mem.findScalar(Tape.Key, keys, found.key).?) };
    }

    /// Whether a text of the panel holds `needle`.
    fn panelShows(fixture: *const Fixture, needle: []const u8) bool {
        const panel = &fixture.panel.window.core;
        const views = panel.views.slice();
        for (0..views.len) |index| {
            const tape = &views.items(.tape)[index];
            for (tape.texts.items) |text| {
                if (std.mem.find(u8, tape.textBytes(text), needle) != null) return true;
            }
        }
        return false;
    }

    fn printPanel(fixture: *const Fixture) void {
        const panel = &fixture.panel.window.core;
        const views = panel.views.slice();
        for (0..views.len) |index| {
            const tape = &views.items(.tape)[index];
            for (tape.texts.items) |text| std.debug.print("panel: {s}\n", .{tape.textBytes(text)});
        }
    }
};

test "a pick runs no body of the app" {
    var fixture: Fixture = .{ .harness = undefined };
    try fixture.open(.{ .is_picking = true }, .{});
    defer fixture.deinit();
    try fixture.frames();
    const page_runs = fixture.state.page_runs;
    const row_runs = fixture.state.row_runs;
    try fixture.pick(.named("button"));
    // The press and the release reached no view, so no body ran and the
    // row heard no click.
    try testing.expectEqual(page_runs, fixture.state.page_runs);
    try testing.expectEqual(row_runs, fixture.state.row_runs);
    try testing.expectEqual(0, fixture.state.clicks);
    const core = &fixture.driver.window.core;
    try testing.expectEqual(0, core.stats.views_rendered);
    try testing.expectEqual(0, core.stats.event_views);
    const found = try fixture.driver.find(.{ .id = .named("button") });
    try testing.expectEqual(found.key, fixture.session.selected.?.element);
    try testing.expect(fixture.panelShows("selected box"));
}

test "with picking off, the events reach the app" {
    var fixture: Fixture = .{ .harness = undefined };
    try fixture.open(.{}, .{});
    defer fixture.deinit();
    try fixture.frames();
    const at = (try fixture.driver.find(.{ .id = .named("button") })).center();
    try fixture.send(.{ .pointer_move = at });
    try fixture.send(.{ .pointer_button = .{ .position = at, .button = .left, .pressed = true } });
    try fixture.send(.{ .pointer_button = .{ .position = at, .button = .left, .pressed = false } });
    try testing.expectEqual(1, fixture.state.clicks);
    try testing.expectEqual(null, fixture.session.selected);
}

test "the panel shows the picked element's value with the rule of the sheet that set it" {
    var fixture: Fixture = .{ .harness = undefined };
    try fixture.open(.{ .is_picking = true }, .{ .sheet = sheet });
    defer fixture.deinit();
    try fixture.frames();
    try fixture.pick(.named("title"));
    if (!fixture.panelShows("    from background-color: #00ff00  line 1  #title")) {
        fixture.printPanel();
        return error.TestExpectedText;
    }
}

test "the panel shows why the picked element's view last ran, after a click" {
    var fixture: Fixture = .{ .harness = undefined };
    try fixture.open(.{}, .{});
    defer fixture.deinit();
    try fixture.frames();
    const at = (try fixture.driver.find(.{ .id = .named("button") })).center();
    try fixture.send(.{ .pointer_move = at });
    try fixture.send(.{ .pointer_button = .{ .position = at, .button = .left, .pressed = true } });
    try fixture.send(.{ .pointer_button = .{ .position = at, .button = .left, .pressed = false } });
    try testing.expectEqual(1, fixture.state.clicks);
    const frame = fixture.driver.window.core.frame;
    // F12 turns picking on.
    try fixture.send(.{ .key = .{ .keystroke = .{ .key = .f12 }, .pressed = true, .repeat = false } });
    try fixture.send(.{ .key = .{ .keystroke = .{ .key = .f12 }, .pressed = false, .repeat = false } });
    try testing.expect(fixture.session.is_picking);
    try fixture.pick(.named("button"));
    var buffer: [64]u8 = undefined;
    const wanted = try std.mem.print(&buffer, "frame {d}: event (click)", .{frame});
    if (!fixture.panelShows(wanted)) {
        fixture.printPanel();
        return error.TestExpectedText;
    }
}

test "outlines draw a record for every element while on, and nothing once off" {
    var fixture: Fixture = .{ .harness = undefined };
    try fixture.open(.{ .is_outlined = true }, .{});
    defer fixture.deinit();
    try fixture.frames();
    const core = &fixture.driver.window.core;
    var elements: usize = 0;
    for (core.views.items(.tape)) |*tape| elements += tape.nodes.len;
    try testing.expectEqual(elements, fixture.session.marks.items.len);

    // The outlines lie over the window for the draw, and come off after.
    const items = core.scene.items.items.len;
    const segments = core.scene.segments.items.len;
    try fixture.session.push(&core.scene);
    try testing.expectEqual(items + 1, core.scene.items.items.len);
    try testing.expectEqual(elements, core.scene.items.items[items].len);
    try testing.expect(core.scene.segments.items[segments].generation >= 1 << 31);
    fixture.session.pop(&core.scene);
    try testing.expectEqual(items, core.scene.items.items.len);
    try testing.expectEqual(segments, core.scene.segments.items.len);

    // Shift+F12 turns them off, and the frame after draws nothing of them.
    try fixture.send(.{ .key = .{ .keystroke = .{ .key = .f12, .mods = .{ .shift = true } }, .pressed = true, .repeat = false } });
    try testing.expect(!fixture.session.is_outlined);
    try testing.expectEqual(0, fixture.session.marks.items.len);
    const undrawn = fixture.driver.window.undrawn_frames;
    try fixture.driver.window.frameInspected(fixture.session);
    try testing.expectEqual(undrawn + 1, fixture.driver.window.undrawn_frames);
}

test "F12 with Ctrl held is the window's, so the frame overlay's key leaves the outlines and the pick alone" {
    var fixture: Fixture = .{ .harness = undefined };
    try fixture.open(.{ .is_outlined = true }, .{});
    defer fixture.deinit();
    try fixture.frames();
    const core = &fixture.driver.window.core;
    const overlay_key: input.Event = .{ .key = .{ .keystroke = .{ .key = .f12, .mods = .{ .ctrl = true, .shift = true } }, .pressed = true, .repeat = false } };
    try testing.expect(!fixture.session.take(core, overlay_key));
    try fixture.send(overlay_key);
    try testing.expect(fixture.session.is_outlined);
    try testing.expect(!fixture.session.is_picking);
    // F12 alone, with Caps Lock on, is still the inspector's.
    const pick_key: input.Event = .{ .key = .{ .keystroke = .{ .key = .f12, .mods = .{ .caps_lock = true } }, .pressed = true, .repeat = false } };
    try testing.expect(fixture.session.take(core, pick_key));
    try testing.expect(fixture.session.is_picking);
}

test "a sheet file read again restyles with no body run, and one with an error styles the window with what CSS keeps of it" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    try tmp.dir.writeFile(io, .{ .sub_path = "app.css", .data = "#title { background-color: #ff0000; }\n" });

    var fixture: Fixture = .{ .harness = undefined };
    try fixture.open(.{ .is_picking = true }, .{});
    defer fixture.deinit();
    fixture.session.sheet = .init(tmp.dir, "app.css");
    try testing.expectEqual(.reloaded, try fixture.session.load(&fixture.driver.window));
    try fixture.frames();
    const core = &fixture.driver.window.core;
    const title = try fixture.element(.named("title"));
    const paints = core.views.items(.tape)[title.view].nodes.items(.paint);
    try testing.expectEqual(0xff, paints[title.node].background.r);

    const page_runs = fixture.state.page_runs;
    const row_runs = fixture.state.row_runs;
    try tmp.dir.writeFile(io, .{ .sub_path = "app.css", .data = "#title {\n  background-color: #00ff00;\n}\n" });
    var now: Io.Timestamp = .{ .nanoseconds = 0 };
    try fixture.session.poll(&fixture.driver.window, now);
    try fixture.frames();
    try testing.expectEqual(0, paints[title.node].background.r);
    try testing.expectEqual(0xff, paints[title.node].background.g);
    try testing.expectEqual(page_runs, fixture.state.page_runs);
    try testing.expectEqual(row_runs, fixture.state.row_runs);

    try tmp.dir.writeFile(io, .{ .sub_path = "app.css", .data = "#title {\n  background-color: #0000ff;\n  colour: red;\n}\n" });
    now = now.addDuration(SheetFile.interval);
    try fixture.session.poll(&fixture.driver.window, now);
    try fixture.frames();
    // The window takes the blue of the sheet and drops the declaration it
    // cannot read, and the panel says where the error is and what it cost.
    try testing.expectEqual(0, paints[title.node].background.g);
    try testing.expectEqual(0xff, paints[title.node].background.b);
    try testing.expectEqual(1, fixture.session.sheet.?.errors.len);
    try testing.expectEqual(page_runs, fixture.state.page_runs);
    if (!fixture.panelShows("app.css:3:3:") or !fixture.panelShows("which drops the declaration")) {
        fixture.printPanel();
        return error.TestExpectedText;
    }
}
