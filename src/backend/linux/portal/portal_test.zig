//! The desktop against a fake portal on a real bus, which each test starts
//! with `dbus.testing.Bus`: the settings read at start and followed when
//! they change, a file chosen and one cancelled, a link opened, and a
//! desktop with no portal at all. The build runs these with
//! `zig build test-portal`, since they need `dbus-daemon`.

const std = @import("std");
const testing = std.testing;
const io = testing.io;
const gpa = testing.allocator;

const dbus = @import("dbus");
const portal = @import("portal");
const zui = @import("zui");
const Desktop = portal.Desktop;
const Preferences = zui.css.query.Preferences;

/// A window's side of its wake queue: it counts the posts.
const Woken = struct {
    wake: zui.input.Wake = .init(notify),
    posts: std.atomic.Value(u32) = .init(0),

    fn notify(wake: *zui.input.Wake, _: std.Io) void {
        const woken: *Woken = @fieldParentPtr("wake", wake);
        _ = woken.posts.fetchAdd(1, .monotonic);
    }
};

/// A bus, a fake portal that serves on it from a task of its own, and a
/// connection that controls the fake.
const Fixture = struct {
    bus: dbus.testing.Bus,
    fake: portal.testing.Portal,
    serving: std.Io.Future(@typeInfo(@TypeOf(portal.testing.Portal.serve)).@"fn".return_type.?),
    control: portal.testing.Control,

    /// Starts them. `set` gives the fake what it says before it serves.
    fn start(fixture: *Fixture, set: anytype) !void {
        fixture.bus = try .start(io, .abstract);
        errdefer fixture.bus.stop(io);
        fixture.fake = try .connect(gpa, io, fixture.bus.address());
        errdefer fixture.fake.deinit();
        set.apply(&fixture.fake);
        fixture.serving = try io.concurrent(portal.testing.Portal.serve, .{&fixture.fake});
        fixture.control = try .connect(gpa, io, fixture.bus.address());
    }

    fn stop(fixture: *Fixture) void {
        fixture.control.quit() catch {};
        fixture.serving.await(io) catch {};
        fixture.control.deinit();
        fixture.fake.deinit();
        fixture.bus.stop(io);
    }

    /// Whether the fake logged a line that starts with `prefix`.
    fn hasLogged(fixture: *Fixture, prefix: []const u8) !bool {
        const logged = try fixture.fake.logged(gpa);
        defer gpa.free(logged);
        var lines = std.mem.splitScalar(u8, logged, '\n');
        while (lines.next()) |each| {
            if (std.mem.startsWith(u8, each, prefix)) return true;
        }
        return false;
    }

    /// The line the fake logged that starts with `prefix`, which `gpa`
    /// allocated.
    fn line(fixture: *Fixture, prefix: []const u8) ![]u8 {
        const logged = try fixture.fake.logged(gpa);
        defer gpa.free(logged);
        var lines = std.mem.splitScalar(u8, logged, '\n');
        while (lines.next()) |each| {
            if (std.mem.startsWith(u8, each, prefix)) return gpa.dupe(u8, each);
        }
        return error.NotLogged;
    }
};

const Plain = struct {
    fn apply(_: Plain, _: *portal.testing.Portal) void {}
};

const DarkAndStill = struct {
    fn apply(_: DarkAndStill, fake: *portal.testing.Portal) void {
        fake.color_scheme = 1;
        fake.contrast = 1;
        fake.reduced_motion = 1;
        fake.accent_color = .{ 0.2078, 0.5176, 0.8941 };
    }
};

/// Polls until the desktop has preferences for `window`, for five seconds
/// at most.
fn awaitPreferences(window: *Desktop.Window) !Preferences {
    for (0..1000) |_| {
        if (window.takePreferences()) |preferences| return preferences;
        try io.sleep(.fromMilliseconds(5), .awake);
    }
    return error.TimedOut;
}

/// Polls until the desktop has an answer for `window`.
fn awaitAnswer(window: *Desktop.Window) !zui.desktop.Answered {
    for (0..1000) |_| {
        if (window.takeAnswer()) |answered| return answered;
        try io.sleep(.fromMilliseconds(5), .awake);
    }
    return error.TimedOut;
}

fn awaitLogged(fixture: *Fixture, prefix: []const u8) !void {
    for (0..1000) |_| {
        if (try fixture.hasLogged(prefix)) return;
        try io.sleep(.fromMilliseconds(5), .awake);
    }
    return error.TimedOut;
}

test "the settings the portal holds at start reach a window, and one that opens later takes them at once" {
    var fixture: Fixture = undefined;
    try fixture.start(DarkAndStill{});
    defer fixture.stop();
    var desktop: Desktop = try .initWith(gpa, io, .{ .session_bus_address = fixture.bus.address() });
    defer desktop.deinit();
    var woken: Woken = .{};
    var window = try desktop.open(&woken.wake);
    defer window.close();

    const said = try awaitPreferences(&window);
    try testing.expectEqual(Preferences{ .color_scheme = .dark, .contrast = .more, .is_motion_reduced = true, .accent_color = .rgb(0x3584e4) }, said);
    try testing.expect(woken.posts.load(.monotonic) >= 1);
    try testing.expectEqual(null, window.takePreferences());
    try testing.expect(try fixture.hasLogged("ReadAll"));

    var later_woken: Woken = .{};
    var later = try desktop.open(&later_woken.wake);
    defer later.close();
    try testing.expectEqual(said, later.takePreferences().?);
}

/// A swatch that a sheet colors by the color scheme.
const Swatch = struct {
    pub const Props = struct {};

    pub fn render(_: *Swatch, ui: *zui.Ui, _: Props) !void {
        ui.close(ui.open(.{ .classes = &.{.named("swatch")} }));
    }

    const sheet =
        \\.swatch { width: 40px; height: 40px; background-color: #ffffff }
        \\@media (prefers-color-scheme: dark) { .swatch { background-color: #101010 } }
        \\@media (prefers-contrast: more) { .swatch { border: 2px solid #000000 } }
    ;

    fn color(window: *const zui.testing.Window) zui.geometry.Color {
        return window.core.views.items(.tape)[0].nodes.items(.paint)[0].background;
    }
};

test "a change of the portal's settings restyles a window's sheet with no body run" {
    var fixture: Fixture = undefined;
    try fixture.start(Plain{});
    defer fixture.stop();
    var desktop: Desktop = try .initWith(gpa, io, .{ .session_bus_address = fixture.bus.address() });
    defer desktop.deinit();
    var woken: Woken = .{};
    var window = try desktop.open(&woken.wake);
    defer window.close();
    var shown: zui.testing.Window = try .init(gpa, io, Swatch, .{}, .{ .sheet = Swatch.sheet });
    defer shown.deinit();

    shown.setDesktopPreferences(try awaitPreferences(&window));
    try shown.frame();
    try testing.expectEqual(zui.geometry.Color.rgb(0xffffff), Swatch.color(&shown));

    try fixture.control.setUint("SetColorScheme", 1);
    const dark = try awaitPreferences(&window);
    try testing.expectEqual(.dark, dark.color_scheme);
    shown.setDesktopPreferences(dark);
    try shown.frame();
    try testing.expectEqual(zui.geometry.Color.rgb(0x101010), Swatch.color(&shown));
    try testing.expectEqual(0, shown.core.stats.views_rendered);

    try fixture.control.setUint("SetContrast", 1);
    const more = try awaitPreferences(&window);
    try testing.expectEqual(Preferences.Contrast.more, more.contrast);
    try testing.expectEqual(.dark, more.color_scheme);
    try fixture.control.setAccentColor(.{ 1, 0, 0.5 });
    try testing.expectEqual(zui.geometry.Color.rgb(0xff0080), (try awaitPreferences(&window)).accent_color.?);
    try fixture.control.setUint("SetColorScheme", 2);
    try testing.expectEqual(.light, (try awaitPreferences(&window)).color_scheme);
    try testing.expect(try fixture.hasLogged("SettingChanged color-scheme"));
}

test "a file chosen and one cancelled come back as the dialog's answer, and the portal hears the dialog's title, filters and parent" {
    var fixture: Fixture = undefined;
    try fixture.start(Plain{});
    defer fixture.stop();
    var desktop: Desktop = try .initWith(gpa, io, .{ .session_bus_address = fixture.bus.address() });
    defer desktop.deinit();
    var woken: Woken = .{};
    var window = try desktop.open(&woken.wake);
    defer window.close();

    try fixture.control.setAnswer(0, &.{ "file:///home/me/a%20note.txt", "file:///home/me/b.txt" });
    const patterns = [_]zui.desktop.Filter.Pattern{ .{ .glob = "*.txt" }, .{ .mime = "text/plain" } };
    const filters = [_]zui.desktop.Filter{.{ .name = "Notes", .patterns = &patterns }};
    const view: zui.Tape.Key = @fromBackingInt(11);
    try window.ask(&.{ .view = view, .id = .named("open"), .request = .{ .file = .{ .title = "Open notes", .is_multiple = true, .filters = &filters } } }, "wayland:abc");
    var chosen = try awaitAnswer(&window);
    defer chosen.deinit(gpa);
    try testing.expectEqual(view, chosen.view);
    try testing.expectEqual(zui.Tape.Id.named("open"), chosen.id);
    try testing.expectEqual(.chosen, std.meta.activeTag(chosen.answer));
    try testing.expectEqualStrings("/home/me/a note.txt\x00/home/me/b.txt\x00", chosen.answer.chosen.bytes);
    const asked = try fixture.line("OpenFile");
    defer gpa.free(asked);
    try testing.expectEqualStrings("OpenFile parent='wayland:abc' title='Open notes' multiple=true filters=Notes:*.txt,mime text/plain,", asked);

    try fixture.control.setAnswer(1, &.{});
    try window.ask(&.{ .view = view, .id = .named("save"), .request = .{ .file = .{ .kind = .save, .title = "Save the note", .suggested_name = "note.txt" } } }, "");
    var cancelled = try awaitAnswer(&window);
    defer cancelled.deinit(gpa);
    try testing.expectEqual(.cancelled, std.meta.activeTag(cancelled.answer));
    try testing.expectEqual(zui.Tape.Id.named("save"), cancelled.id);
    const saved = try fixture.line("SaveFile");
    defer gpa.free(saved);
    try testing.expectEqualStrings("SaveFile parent='' title='Save the note' current_name='note.txt'", saved);
}

/// A view with a button that asks for a note, and keeps the path it gets.
const Opener = struct {
    pub const Props = struct { chosen: *std.ArrayList(u8) };

    pub fn render(_: *Opener, ui: *zui.Ui, props: Props) !void {
        const button = ui.open(.{ .id = .named("open"), .width = .{ .fixed = 100 }, .height = .{ .fixed = 40 }, .clickable = true });
        defer ui.close(button);
        if (ui.wasClicked(button)) ui.chooseFile(.named("open"), .{ .kind = .folder, .title = "Pick a folder" });
        if (ui.fileChosen(.named("open"))) |answer| switch (answer) {
            .chosen => |paths| try props.chosen.appendSlice(gpa, paths.first()),
            .cancelled, .failed => try props.chosen.appendSlice(gpa, "none"),
        };
    }
};

test "a body's request goes through the portal and its answer reaches that body in an event pass" {
    var fixture: Fixture = undefined;
    try fixture.start(Plain{});
    defer fixture.stop();
    try fixture.control.setAnswer(0, &.{"file:///srv/notes"});
    var desktop: Desktop = try .initWith(gpa, io, .{ .session_bus_address = fixture.bus.address() });
    defer desktop.deinit();
    var harness: zui.testing.Harness = .init(gpa, io, .{});
    defer harness.deinit();
    var chosen: std.ArrayList(u8) = .empty;
    defer chosen.deinit(gpa);
    const page = try harness.openWindow(Opener, .{ .chosen = &chosen }, .{});
    var woken: Woken = .{};
    var window = try desktop.open(&woken.wake);
    defer window.close();

    try page.click(.{ .id = .named("open") });
    const exchange = &page.window.core.exchange;
    try testing.expectEqual(1, exchange.asked.items.len);
    for (exchange.asked.items) |*asked| try window.ask(asked, "");
    exchange.clear(page.window.core.gpa);
    var answered = try awaitAnswer(&window);
    defer answered.deinit(gpa);
    try page.window.answer(&answered);
    try testing.expectEqualStrings("/srv/notes", chosen.items);
    const asked = try fixture.line("OpenFile");
    defer gpa.free(asked);
    try testing.expectEqualStrings("OpenFile parent='' title='Pick a folder' directory=true", asked);
}

test "a link reaches the portal's OpenURI, and nothing answers it" {
    var fixture: Fixture = undefined;
    try fixture.start(Plain{});
    defer fixture.stop();
    var desktop: Desktop = try .initWith(gpa, io, .{ .session_bus_address = fixture.bus.address() });
    defer desktop.deinit();
    var woken: Woken = .{};
    var window = try desktop.open(&woken.wake);
    defer window.close();
    try window.ask(&.{ .view = @fromBackingInt(3), .id = .none, .request = .{ .link = "https://ziglang.org/" } }, "wayland:abc");
    try awaitLogged(&fixture, "OpenURI");
    const opened = try fixture.line("OpenURI");
    defer gpa.free(opened);
    try testing.expectEqualStrings("OpenURI https://ziglang.org/ parent='wayland:abc'", opened);
    try io.sleep(.fromMilliseconds(50), .awake);
    try testing.expectEqual(null, window.takeAnswer());
}

test "on a bus with no portal a dialog fails, and the window keeps zui's defaults" {
    var bus: dbus.testing.Bus = try .start(io, .abstract);
    defer bus.stop(io);
    var desktop: Desktop = try .initWith(gpa, io, .{ .session_bus_address = bus.address() });
    defer desktop.deinit();
    var woken: Woken = .{};
    var window = try desktop.open(&woken.wake);
    defer window.close();
    try window.ask(&.{ .view = @fromBackingInt(3), .id = .named("open"), .request = .{ .file = .{} } }, "");
    var failed = try awaitAnswer(&window);
    defer failed.deinit(gpa);
    try testing.expectEqual(.failed, std.meta.activeTag(failed.answer));
    // The bus answered ReadAll before the dialog, both with an error.
    try testing.expectEqual(null, window.takePreferences());
}

test "with no session bus at all a dialog fails, a link goes nowhere, and the window keeps zui's defaults" {
    // The build gives this test a session bus address that nothing serves.
    var desktop: Desktop = try .init(gpa, io);
    defer desktop.deinit();
    var woken: Woken = .{};
    var window = try desktop.open(&woken.wake);
    defer window.close();
    try window.ask(&.{ .view = @fromBackingInt(3), .id = .none, .request = .{ .link = "https://ziglang.org/" } }, "");
    try window.ask(&.{ .view = @fromBackingInt(3), .id = .named("open"), .request = .{ .file = .{} } }, "");
    var failed = try awaitAnswer(&window);
    defer failed.deinit(gpa);
    try testing.expectEqual(.failed, std.meta.activeTag(failed.answer));
    try testing.expectEqual(null, window.takeAnswer());
    try testing.expectEqual(null, window.takePreferences());
}
