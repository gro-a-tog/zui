//! The desktop against a fake portal and a fake secret service on a real
//! bus. `zig build test-portal` runs these, since they need `dbus-daemon`.

const std = @import("std");
const testing = std.testing;
const io = testing.io;
const gpa = testing.allocator;

const dbus = @import("dbus");
const portal = @import("portal");
const zui = @import("zui");
const Connection = dbus.Connection;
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

const NoDesktopFiles = struct {
    fn apply(_: NoDesktopFiles, fake: *portal.testing.Portal) void {
        fake.has_desktop_files = false;
        fake.color_scheme = 1;
    }
};

test "the program tells the portal its application id before anything else" {
    var fixture: Fixture = undefined;
    try fixture.start(Plain{});
    defer fixture.stop();
    var desktop: Desktop = try .initWith(gpa, io, .{ .app_id = "dev.zui.Test", .session_bus_address = fixture.bus.address() });
    defer desktop.deinit();
    try awaitLogged(&fixture, "ReadAll");
    const logged = try fixture.fake.logged(gpa);
    defer gpa.free(logged);
    try testing.expectEqualStrings("Register dev.zui.Test\nReadAll\n", logged);
}

test "a program whose desktop file the portal does not find still follows the desktop's settings" {
    var fixture: Fixture = undefined;
    try fixture.start(NoDesktopFiles{});
    defer fixture.stop();
    var desktop: Desktop = try .initWith(gpa, io, .{ .app_id = "dev.zui.Test", .session_bus_address = fixture.bus.address() });
    defer desktop.deinit();
    var woken: Woken = .{};
    var window = try desktop.open(&woken.wake);
    defer window.close();
    try testing.expectEqual(.dark, (try awaitPreferences(&window)).color_scheme);
    try testing.expect(try fixture.hasLogged("Register dev.zui.Test"));
}

test "a program with no application id, or a name that is none, registers nothing" {
    for ([_]?[]const u8{ null, "zui" }) |app_id| {
        var fixture: Fixture = undefined;
        try fixture.start(Plain{});
        defer fixture.stop();
        var desktop: Desktop = try .initWith(gpa, io, .{ .app_id = app_id, .session_bus_address = fixture.bus.address() });
        defer desktop.deinit();
        try awaitLogged(&fixture, "ReadAll");
        try testing.expect(!try fixture.hasLogged("Register"));
    }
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
    try window.ask(&.{ .view = @fromBackingInt(3), .id = .none, .request = .{ .link = "https://ziglang.org/" }, .activation_token = "raise" }, "wayland:abc");
    try awaitLogged(&fixture, "OpenURI");
    const opened = try fixture.line("OpenURI");
    defer gpa.free(opened);
    try testing.expectEqualStrings("OpenURI https://ziglang.org/ parent='wayland:abc' activation_token='raise'", opened);
    try io.sleep(.fromMilliseconds(50), .awake);
    try testing.expectEqual(null, window.takeAnswer());
}

/// Polls until the fake has logged `count` lines that start with `prefix`.
fn awaitLoggedTimes(fixture: *Fixture, prefix: []const u8, count: usize) !void {
    for (0..1000) |_| {
        const logged = try fixture.fake.logged(gpa);
        defer gpa.free(logged);
        var found: usize = 0;
        var lines = std.mem.splitScalar(u8, logged, '\n');
        while (lines.next()) |each| found += @intFromBool(std.mem.startsWith(u8, each, prefix));
        if (found >= count) return;
        try io.sleep(.fromMilliseconds(5), .awake);
    }
    return error.TimedOut;
}

/// The request of a window to keep the screen awake, or to let it blank.
fn awake(is_awake: bool) zui.desktop.Asked {
    return .{ .view = @fromBackingInt(0), .id = .none, .request = .{ .awake = is_awake } };
}

test "a window keeps the screen awake through the portal's Inhibit with the idle flag, once however often it asks, until it lets go or closes" {
    var fixture: Fixture = undefined;
    try fixture.start(Plain{});
    defer fixture.stop();
    var desktop: Desktop = try .initWith(gpa, io, .{ .session_bus_address = fixture.bus.address() });
    defer desktop.deinit();
    var woken: Woken = .{};
    var window = try desktop.open(&woken.wake);
    var is_open = true;
    defer if (is_open) window.close();

    try window.ask(&awake(true), "wayland:abc");
    try window.ask(&awake(true), "wayland:abc");
    try awaitLogged(&fixture, "Inhibit");
    const held = try fixture.line("Inhibit");
    defer gpa.free(held);
    try testing.expectEqualStrings("Inhibit parent='wayland:abc' flags=8 reason='Keeping the screen awake' held 1", held);
    try window.ask(&awake(false), "wayland:abc");
    try awaitLogged(&fixture, "Close inhibition");
    const released = try fixture.line("Close inhibition");
    defer gpa.free(released);
    try testing.expectEqualStrings("Close inhibition, held 0", released);
    const logged = try fixture.fake.logged(gpa);
    defer gpa.free(logged);
    try testing.expectEqual(1, std.mem.count(u8, logged, "Inhibit parent"));
    try testing.expectEqual(null, window.takeAnswer());

    try window.ask(&awake(true), "wayland:abc");
    try awaitLoggedTimes(&fixture, "Inhibit parent", 2);
    window.close();
    is_open = false;
    try awaitLoggedTimes(&fixture, "Close inhibition", 2);
}

const NoInhibit = struct {
    fn apply(_: NoInhibit, fake: *portal.testing.Portal) void {
        fake.has_inhibit = false;
    }
};

test "a portal with no Inhibit keeps nothing awake, answers nothing, and the window's other requests still go" {
    var fixture: Fixture = undefined;
    try fixture.start(NoInhibit{});
    defer fixture.stop();
    var desktop: Desktop = try .initWith(gpa, io, .{ .session_bus_address = fixture.bus.address() });
    defer desktop.deinit();
    var woken: Woken = .{};
    var window = try desktop.open(&woken.wake);
    defer window.close();
    try window.ask(&awake(true), "wayland:abc");
    try window.ask(&.{ .view = @fromBackingInt(3), .id = .none, .request = .{ .link = "https://ziglang.org/" } }, "wayland:abc");
    try awaitLogged(&fixture, "OpenURI");
    try window.ask(&awake(false), "wayland:abc");
    try window.ask(&.{ .view = @fromBackingInt(3), .id = .none, .request = .{ .link = "https://ziglang.org/learn/" } }, "wayland:abc");
    try awaitLoggedTimes(&fixture, "OpenURI", 2);
    try testing.expect(!try fixture.hasLogged("Inhibit"));
    try testing.expect(!try fixture.hasLogged("Close inhibition"));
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
    var desktop: Desktop = try .init(gpa, io, "dev.zui.Test");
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

/// Polls until the desktop has an event for the app, for five seconds at
/// most.
fn awaitEvent(desktop: *Desktop) !zui.desktop.Event {
    for (0..1000) |_| {
        if (desktop.takeEvent()) |event| return event;
        try io.sleep(.fromMilliseconds(5), .awake);
    }
    return error.TimedOut;
}

/// Hands `desktop` a request of the app, as `App.ask` does.
fn ask(desktop: *Desktop, id: zui.Tape.Id, request: zui.desktop.Request) !void {
    try desktop.request(&.{ .view = @fromBackingInt(0), .id = id, .request = request });
}

/// A desktop of a program of its own, with the wake of its app's loop.
const Program = struct {
    woken: Woken = .{},
    desktop: Desktop,

    fn start(program: *Program, address: []const u8) !void {
        program.* = .{ .desktop = try .initWith(gpa, io, .{ .session_bus_address = address }) };
        program.desktop.attach(&program.woken.wake);
    }

    fn stop(program: *Program) void {
        program.desktop.deinit();
    }
};

test "a second launch hands its links to the first and is told to end, and the first gets its own arguments as an activation too" {
    var bus: dbus.testing.Bus = try .start(io, .abstract);
    defer bus.stop(io);
    var first: Program = undefined;
    try first.start(bus.address());
    defer first.stop();
    try ask(&first.desktop, .none, .{ .claim = .{ .id = "dev.zui.Test", .arguments = &.{"matrix:r/first:example.org"} } });
    var own = try awaitEvent(&first.desktop);
    defer own.deinit(gpa);
    try testing.expectEqual(null, own.activate.err);
    try testing.expectEqualStrings("matrix:r/first:example.org\x00", own.activate.uris.bytes);
    // The token the build started the test with.
    try testing.expectEqualStrings("zui-test-token", own.activate.token);
    try testing.expect(first.woken.posts.load(.monotonic) >= 1);

    var second: Program = undefined;
    try second.start(bus.address());
    defer second.stop();
    try ask(&second.desktop, .none, .{ .claim = .{ .id = "dev.zui.Test", .arguments = &.{ "matrix:r/room:example.org", "notes/a b.txt" } } });
    var ended = try awaitEvent(&second.desktop);
    defer ended.deinit(gpa);
    try testing.expectEqual(.handed_over, std.meta.activeTag(ended));
    var handed = try awaitEvent(&first.desktop);
    defer handed.deinit(gpa);
    try testing.expectEqual(null, handed.activate.err);
    try testing.expectEqual(2, handed.activate.uris.count());
    var uris = handed.activate.uris.iterator();
    try testing.expectEqualStrings("matrix:r/room:example.org", uris.next().?);
    const file = uris.next().?;
    try testing.expectStringStartsWith(file, "file:///");
    try testing.expectStringEndsWith(file, "/notes/a%20b.txt");
    try testing.expectEqualStrings("zui-test-token", handed.activate.token);

    var third: Program = undefined;
    try third.start(bus.address());
    defer third.stop();
    try ask(&third.desktop, .none, .{ .claim = .{ .id = "dev.zui.Test" } });
    var ended_too = try awaitEvent(&third.desktop);
    defer ended_too.deinit(gpa);
    try testing.expectEqual(.handed_over, std.meta.activeTag(ended_too));
    var shown = try awaitEvent(&first.desktop);
    defer shown.deinit(gpa);
    try testing.expectEqual(0, shown.activate.uris.count());
    try testing.expectEqual(null, first.desktop.takeEvent());
}

test "a program whose other instance does not answer in time runs alone, and says why" {
    var bus: dbus.testing.Bus = try .start(io, .abstract);
    defer bus.stop(io);
    // It owns the name, and reads the launch only later.
    var still: Connection = try .connect(gpa, io, bus.address());
    defer still.deinit();
    try still.hello();
    const requested = try still.beginCall(Connection.bus_name, Connection.bus_path, Connection.bus_interface, "RequestName", "su");
    try still.out.writeString("dev.zui.Test");
    try still.out.writeInt(u32, 0);
    try still.send();
    _ = try still.waitReply(requested, Connection.Refuse{});

    var program: Program = .{ .desktop = try .initWith(gpa, io, .{ .session_bus_address = bus.address(), .launch_limit = .fromMilliseconds(50) }) };
    program.desktop.attach(&program.woken.wake);
    defer program.stop();
    try ask(&program.desktop, .none, .{ .claim = .{ .id = "dev.zui.Test", .arguments = &.{"matrix:r/room:example.org"} } });
    var alone = try awaitEvent(&program.desktop);
    defer alone.deinit(gpa);
    try testing.expectEqual(error.Timeout, alone.activate.err.?);
    try testing.expectEqualStrings("matrix:r/room:example.org\x00", alone.activate.uris.bytes);

    // An answer that comes after all starts nothing more.
    while (true) {
        const message = try still.receive();
        if (!message.isCall("org.freedesktop.Application", "Open")) continue;
        try still.beginReply(&message, "");
        try still.send();
        break;
    }
    try ask(&program.desktop, .none, .{ .notify = .{ .id = "message", .title = "" } });
    var next = try awaitEvent(&program.desktop);
    defer next.deinit(gpa);
    try testing.expectEqual(.notification_failed, std.meta.activeTag(next));
}

test "a program that gives its name back takes no later launch, and the next launch owns the name" {
    var bus: dbus.testing.Bus = try .start(io, .abstract);
    defer bus.stop(io);
    var first: Program = undefined;
    try first.start(bus.address());
    defer first.stop();
    try ask(&first.desktop, .none, .{ .claim = .{ .id = "dev.zui.Test" } });
    var own = try awaitEvent(&first.desktop);
    defer own.deinit(gpa);
    try testing.expectEqual(null, own.activate.err);
    try ask(&first.desktop, .none, .release);
    // No portal shows it, and the bus says so after it took the name back.
    try ask(&first.desktop, .none, .{ .notify = .{ .id = "message", .title = "" } });
    var failed = try awaitEvent(&first.desktop);
    defer failed.deinit(gpa);
    try testing.expectEqual(.notification_failed, std.meta.activeTag(failed));

    var second: Program = undefined;
    try second.start(bus.address());
    defer second.stop();
    try ask(&second.desktop, .none, .{ .claim = .{ .id = "dev.zui.Test" } });
    var started = try awaitEvent(&second.desktop);
    defer started.deinit(gpa);
    try testing.expectEqual(null, started.activate.err);
    // The first can claim it again, and finds the second.
    try ask(&first.desktop, .none, .{ .claim = .{ .id = "dev.zui.Test" } });
    var ended = try awaitEvent(&first.desktop);
    defer ended.deinit(gpa);
    try testing.expectEqual(.handed_over, std.meta.activeTag(ended));
}

test "a program whose name is no application id runs alone, and says why" {
    var bus: dbus.testing.Bus = try .start(io, .abstract);
    defer bus.stop(io);
    var program: Program = undefined;
    try program.start(bus.address());
    defer program.stop();
    try ask(&program.desktop, .none, .{ .claim = .{ .id = "background", .arguments = &.{"matrix:r/room:example.org"} } });
    var alone = try awaitEvent(&program.desktop);
    defer alone.deinit(gpa);
    try testing.expectEqual(error.Refused, alone.activate.err.?);
    try testing.expectEqualStrings("matrix:r/room:example.org\x00", alone.activate.uris.bytes);
}

test "a notification is shown, replaced under its id and withdrawn, and what a person does with it reaches the app with a token" {
    var fixture: Fixture = undefined;
    try fixture.start(Plain{});
    defer fixture.stop();
    var program: Program = undefined;
    try program.start(fixture.bus.address());
    defer program.stop();

    try ask(&program.desktop, .none, .{ .notify = .{
        .id = "message",
        .title = "A message",
        .body = "from a room",
        .icon = "mail-unread",
        .priority = .high,
        .buttons = &.{ .{ .label = "Open", .action = "open" }, .{ .label = "Mark read", .action = "read" } },
    } });
    try awaitLogged(&fixture, "AddNotification message ");
    const shown = try fixture.line("AddNotification message ");
    defer gpa.free(shown);
    try testing.expectEqualStrings("AddNotification message title='A message' body='from a room' icon=mail-unread priority='high' default-action='default' buttons=Open:open,Mark read:read,", shown);

    try ask(&program.desktop, .none, .{ .notify = .{ .id = "message", .title = "Two messages" } });
    try awaitLogged(&fixture, "AddNotification message replaced");
    const replaced = try fixture.line("AddNotification message replaced");
    defer gpa.free(replaced);
    try testing.expectEqualStrings("AddNotification message replaced title='Two messages' priority='normal' default-action='default'", replaced);

    try fixture.control.invokeAction("message", "open");
    var pressed = try awaitEvent(&program.desktop);
    defer pressed.deinit(gpa);
    try testing.expectEqualStrings("message", pressed.notification.id);
    try testing.expectEqualStrings("open", pressed.notification.action);
    try testing.expectEqualStrings("fake-token-1", pressed.notification.token);
    try testing.expect(program.woken.posts.load(.monotonic) >= 1);
    try fixture.control.invokeAction("message", "default");
    var clicked = try awaitEvent(&program.desktop);
    defer clicked.deinit(gpa);
    try testing.expectEqualStrings("default", clicked.notification.action);
    try testing.expectEqualStrings("fake-token-2", clicked.notification.token);

    try ask(&program.desktop, .none, .{ .withdraw = "message" });
    try awaitLogged(&fixture, "RemoveNotification message");
    try testing.expect(!try fixture.hasLogged("RemoveNotification message unknown"));
    try testing.expectEqual(null, program.desktop.takeEvent());
    // A notification with no picture, category or hint asks the portal
    // for nothing more.
    try testing.expect(!try fixture.hasLogged("Get version"));
}

const FirstVersion = struct {
    fn apply(_: FirstVersion, fake: *portal.testing.Portal) void {
        fake.notification_version = 1;
    }
};

const RefusingPictures = struct {
    fn apply(_: RefusingPictures, fake: *portal.testing.Portal) void {
        fake.is_refusing_pictures = true;
    }
};

/// The bytes of a PNG of 300 by 200, an avatar as a program may hold one,
/// which `gpa` allocated: a lighter square in the middle of a darker
/// field.
fn avatarFile() ![]u8 {
    const width = 300;
    const height = 200;
    var pixels: [width * height * 4]u8 = undefined;
    for (0..height) |y| for (0..width) |x| {
        const is_inside = x >= 100 and x < 200 and y >= 50 and y < 150;
        pixels[(y * width + x) * 4 ..][0..4].* = if (is_inside) .{ 0xf0, 0xc0, 0x90, 0xff } else .{ 0x30, 0x40, 0x80, 0xff };
    };
    return zui.image.encodePng(gpa, width, height, &pixels);
}

/// A chat's notification of a message from the person whose avatar
/// `file` holds.
fn chatMessage(id: []const u8, file: []const u8, icon: []const u8) zui.desktop.Notification {
    return .{
        .id = id,
        .title = "Ada",
        .body = "Are you coming?",
        .icon = icon,
        .picture = .{ .encoded = file },
        .category = .im_received,
        .display = .{ .is_content_hidden_when_locked = true, .is_shown_as_new = true },
    };
}

test "a picture reaches a portal of version 2 as a sealed file, square and small, byte for byte, with the category and the display hints" {
    var fixture: Fixture = undefined;
    try fixture.start(Plain{});
    defer fixture.stop();
    var program: Program = undefined;
    try program.start(fixture.bus.address());
    defer program.stop();

    const file = try avatarFile();
    defer gpa.free(file);
    try ask(&program.desktop, .none, .{ .notify = chatMessage("message", file, "avatar-default") });
    try awaitLogged(&fixture, "AddNotification message ");
    try testing.expect(try fixture.hasLogged("Get version 2"));
    // What zui makes of the picture: the square at its center, 200 a
    // side, averaged down to 128.
    const expected = try zui.desktop.Notification.Image.encode(.{ .encoded = file }, gpa);
    defer gpa.free(expected);
    const shown = try fixture.line("AddNotification message ");
    defer gpa.free(shown);
    const wanted = try gpa.print("AddNotification message title='Ada' body='Are you coming?' icon=file-descriptor:sealed,png,128x128,{d} bytes priority='normal' default-action='default' category='im.received' display-hint=hide-content-on-lockscreen,show-as-new,", .{expected.len});
    defer gpa.free(wanted);
    try testing.expectEqualStrings(wanted, shown);
    const taken = try fixture.fake.lastPicture(gpa);
    defer gpa.free(taken);
    try testing.expectEqualSlices(u8, expected, taken);

    try testing.expectEqual(null, program.desktop.takeEvent());
}

test "a portal of version 1 gets the picture as bytes, and no category or display hint" {
    var fixture: Fixture = undefined;
    try fixture.start(FirstVersion{});
    defer fixture.stop();
    var program: Program = undefined;
    try program.start(fixture.bus.address());
    defer program.stop();

    const file = try avatarFile();
    defer gpa.free(file);
    try ask(&program.desktop, .none, .{ .notify = chatMessage("message", file, "avatar-default") });
    try awaitLogged(&fixture, "AddNotification message ");
    try testing.expect(try fixture.hasLogged("Get version 1"));
    const expected = try zui.desktop.Notification.Image.encode(.{ .encoded = file }, gpa);
    defer gpa.free(expected);
    const shown = try fixture.line("AddNotification message ");
    defer gpa.free(shown);
    const wanted = try gpa.print("AddNotification message title='Ada' body='Are you coming?' icon=bytes:png,128x128,{d} bytes priority='normal' default-action='default'", .{expected.len});
    defer gpa.free(wanted);
    try testing.expectEqualStrings(wanted, shown);
    const taken = try fixture.fake.lastPicture(gpa);
    defer gpa.free(taken);
    try testing.expectEqualSlices(u8, expected, taken);
    try testing.expectEqual(null, program.desktop.takeEvent());
}

test "a portal that refuses the picture shows the theme icon instead, or none, and the app hears no failure" {
    var fixture: Fixture = undefined;
    try fixture.start(RefusingPictures{});
    defer fixture.stop();
    var program: Program = undefined;
    try program.start(fixture.bus.address());
    defer program.stop();

    const file = try avatarFile();
    defer gpa.free(file);
    try ask(&program.desktop, .none, .{ .notify = chatMessage("message", file, "avatar-default") });
    try awaitLogged(&fixture, "AddNotification message title=");
    try testing.expect(try fixture.hasLogged("AddNotification message refused: invalid icon: this portal takes no picture: title='Ada' body='Are you coming?' icon=file-descriptor:sealed,png,128x128,"));
    const shown = try fixture.line("AddNotification message title=");
    defer gpa.free(shown);
    try testing.expectEqualStrings("AddNotification message title='Ada' body='Are you coming?' icon=avatar-default priority='normal' default-action='default' category='im.received' display-hint=hide-content-on-lockscreen,show-as-new,", shown);

    try ask(&program.desktop, .none, .{ .notify = chatMessage("other", file, "") });
    try awaitLogged(&fixture, "AddNotification other title=");
    const bare = try fixture.line("AddNotification other title=");
    defer gpa.free(bare);
    try testing.expectEqualStrings("AddNotification other title='Ada' body='Are you coming?' priority='normal' default-action='default' category='im.received' display-hint=hide-content-on-lockscreen,show-as-new,", bare);
    try testing.expectEqual(null, program.desktop.takeEvent());

    try ask(&program.desktop, .none, .{ .notify = chatMessage("broken", "not a picture", "avatar-default") });
    try awaitLogged(&fixture, "AddNotification broken ");
    const broken = try fixture.line("AddNotification broken ");
    defer gpa.free(broken);
    try testing.expectEqualStrings("AddNotification broken title='Ada' body='Are you coming?' icon=avatar-default priority='normal' default-action='default' category='im.received' display-hint=hide-content-on-lockscreen,show-as-new,", broken);
    try testing.expectEqual(null, program.desktop.takeEvent());
}

/// A bus, a fake secret service that serves on it from a task of its own,
/// and a connection that controls the fake.
const Keyring = struct {
    bus: dbus.testing.Bus,
    fake: portal.testing.Secrets,
    serving: std.Io.Future(@typeInfo(@TypeOf(portal.testing.Secrets.serve)).@"fn".return_type.?),
    control: portal.testing.Secrets.Control,

    fn start(keyring: *Keyring) !void {
        keyring.bus = try .start(io, .abstract);
        errdefer keyring.bus.stop(io);
        keyring.fake = try .connect(gpa, io, keyring.bus.address());
        errdefer keyring.fake.deinit();
        keyring.serving = try io.concurrent(portal.testing.Secrets.serve, .{&keyring.fake});
        keyring.control = try .connect(gpa, io, keyring.bus.address());
    }

    fn stop(keyring: *Keyring) void {
        keyring.control.quit() catch {};
        keyring.serving.await(io) catch {};
        keyring.control.deinit();
        keyring.fake.deinit();
        keyring.bus.stop(io);
    }

    /// Whether the fake logged `needle` anywhere.
    fn hasLogged(keyring: *Keyring, needle: []const u8) !bool {
        const logged = try keyring.fake.logged(gpa);
        defer gpa.free(logged);
        return std.mem.find(u8, logged, needle) != null;
    }
};

const account = [_]zui.desktop.Secret.Attribute{ .{ .name = "service", .value = "matrix" }, .{ .name = "account", .value = "@me:example.org" } };

/// Asks `desktop` for the secret of `account` and returns the answer's
/// event.
fn lookup(desktop: *Desktop) !zui.desktop.Event {
    try ask(desktop, .named("read"), .{ .lookup = &account });
    const event = try awaitEvent(desktop);
    try testing.expectEqual(zui.Tape.Id.named("read"), event.secret.id);
    return event;
}

test "a secret is stored, read back by a second connection, replaced, and deleted, and its bytes reach no log" {
    var keyring: Keyring = undefined;
    try keyring.start();
    defer keyring.stop();
    var writer: Program = undefined;
    try writer.start(keyring.bus.address());
    defer writer.stop();

    try ask(&writer.desktop, .named("token"), .{ .store = .{ .label = "Matrix token of @me:example.org", .attributes = &account, .bytes = "made-up-secret-one" } });
    var stored = try awaitEvent(&writer.desktop);
    defer stored.deinit(gpa);
    try testing.expectEqual(zui.Tape.Id.named("token"), stored.secret.id);
    try testing.expectEqual(.stored, std.meta.activeTag(stored.secret.result));
    try testing.expect(try keyring.hasLogged("CreateItem 2 label='Matrix token of @me:example.org' attributes=2 bytes=18\n"));

    var reader: Program = undefined;
    try reader.start(keyring.bus.address());
    defer reader.stop();
    var found = try lookup(&reader.desktop);
    defer found.deinit(gpa);
    try testing.expectEqualStrings("made-up-secret-one", found.secret.result.found);

    try ask(&writer.desktop, .named("token"), .{ .store = .{ .label = "Matrix token of @me:example.org", .attributes = &account, .bytes = "made-up-secret-two, longer than a block" } });
    var stored_again = try awaitEvent(&writer.desktop);
    defer stored_again.deinit(gpa);
    try testing.expectEqual(.stored, std.meta.activeTag(stored_again.secret.result));
    try testing.expect(try keyring.hasLogged("bytes=39 replaced\n"));
    var replaced = try lookup(&reader.desktop);
    defer replaced.deinit(gpa);
    try testing.expectEqualStrings("made-up-secret-two, longer than a block", replaced.secret.result.found);

    try ask(&writer.desktop, .named("other"), .{ .lookup = &.{.{ .name = "account", .value = "@you:example.org" }} });
    var other = try awaitEvent(&writer.desktop);
    defer other.deinit(gpa);
    try testing.expectEqual(.missing, std.meta.activeTag(other.secret.result));

    try ask(&writer.desktop, .named("forget"), .{ .delete = &account });
    var deleted = try awaitEvent(&writer.desktop);
    defer deleted.deinit(gpa);
    try testing.expectEqual(zui.Tape.Id.named("forget"), deleted.secret.id);
    try testing.expectEqual(.deleted, std.meta.activeTag(deleted.secret.result));
    var gone = try lookup(&reader.desktop);
    defer gone.deinit(gpa);
    try testing.expectEqual(.missing, std.meta.activeTag(gone.secret.result));
    try ask(&writer.desktop, .named("forget"), .{ .delete = &account });
    var deleted_again = try awaitEvent(&writer.desktop);
    defer deleted_again.deinit(gpa);
    try testing.expectEqual(.missing, std.meta.activeTag(deleted_again.secret.result));

    const logged = try keyring.fake.logged(gpa);
    defer gpa.free(logged);
    try testing.expectEqual(2, std.mem.count(u8, logged, "OpenSession dh-ietf1024-sha256-aes128-cbc-pkcs7\n"));
    try testing.expectEqual(null, std.mem.find(u8, logged, "made-up"));
}

test "a locked keyring is unlocked through its prompt, and a prompt the person dismisses fails the request" {
    var keyring: Keyring = undefined;
    try keyring.start();
    defer keyring.stop();
    var program: Program = undefined;
    try program.start(keyring.bus.address());
    defer program.stop();

    try keyring.control.lock();
    try ask(&program.desktop, .named("token"), .{ .store = .{ .label = "A token", .attributes = &account, .bytes = "made-up-secret-one" } });
    var stored = try awaitEvent(&program.desktop);
    defer stored.deinit(gpa);
    try testing.expectEqual(.stored, std.meta.activeTag(stored.secret.result));
    try testing.expect(try keyring.hasLogged("CreateItem locked\nUnlock prompt\nPrompt completed\nCreateItem "));

    try keyring.control.lock();
    var unlocked = try lookup(&program.desktop);
    defer unlocked.deinit(gpa);
    try testing.expectEqualStrings("made-up-secret-one", unlocked.secret.result.found);

    try keyring.control.lock();
    try keyring.control.setDismisses(true);
    var dismissed = try lookup(&program.desktop);
    defer dismissed.deinit(gpa);
    try testing.expectEqual(error.Dismissed, dismissed.secret.result.failed);
    try testing.expect(try keyring.hasLogged("Prompt dismissed\n"));
    try testing.expectEqual(null, program.desktop.takeEvent());
}

test "on a bus with no portal and no secret service a notification and a secret fail with an error that says so, and the program still owns its name" {
    var bus: dbus.testing.Bus = try .start(io, .abstract);
    defer bus.stop(io);
    var program: Program = undefined;
    try program.start(bus.address());
    defer program.stop();

    try ask(&program.desktop, .none, .{ .notify = .{ .id = "message", .title = "A message" } });
    var unshown = try awaitEvent(&program.desktop);
    defer unshown.deinit(gpa);
    try testing.expectEqualStrings("message", unshown.notification_failed.id);
    try testing.expectEqual(error.ServiceUnknown, unshown.notification_failed.err);

    try ask(&program.desktop, .named("token"), .{ .store = .{ .label = "A token", .attributes = &account, .bytes = "made-up-secret-one" } });
    var unkept = try awaitEvent(&program.desktop);
    defer unkept.deinit(gpa);
    try testing.expectEqual(error.ServiceUnknown, unkept.secret.result.failed);
    var unread = try lookup(&program.desktop);
    defer unread.deinit(gpa);
    try testing.expectEqual(error.ServiceUnknown, unread.secret.result.failed);

    try ask(&program.desktop, .none, .{ .withdraw = "message" });
    try ask(&program.desktop, .none, .{ .claim = .{ .id = "dev.zui.Test" } });
    var own = try awaitEvent(&program.desktop);
    defer own.deinit(gpa);
    try testing.expectEqual(null, own.activate.err);
}

const NoNotifications = struct {
    fn apply(_: NoNotifications, fake: *portal.testing.Portal) void {
        fake.has_notifications = false;
    }
};

test "a portal that shows no notifications fails one with an error that says so" {
    var fixture: Fixture = undefined;
    try fixture.start(NoNotifications{});
    defer fixture.stop();
    var program: Program = undefined;
    try program.start(fixture.bus.address());
    defer program.stop();
    try ask(&program.desktop, .none, .{ .notify = .{ .id = "message", .title = "A message" } });
    var unshown = try awaitEvent(&program.desktop);
    defer unshown.deinit(gpa);
    try testing.expectEqual(error.ServiceUnknown, unshown.notification_failed.err);
}

test "with no session bus at all a program that claims its name runs alone, and a notification and a secret fail with an error that says so" {
    // The build gives this test a session bus address that nothing serves.
    var desktop: Desktop = try .init(gpa, io, "dev.zui.Test");
    defer desktop.deinit();
    var woken: Woken = .{};
    desktop.attach(&woken.wake);
    try ask(&desktop, .none, .{ .claim = .{ .id = "dev.zui.Test", .arguments = &.{"matrix:r/room:example.org"} } });
    var alone = try awaitEvent(&desktop);
    defer alone.deinit(gpa);
    try testing.expectEqual(error.NoSessionBus, alone.activate.err.?);
    try testing.expectEqualStrings("matrix:r/room:example.org\x00", alone.activate.uris.bytes);

    try ask(&desktop, .none, .{ .notify = .{ .id = "message", .title = "A message" } });
    var unshown = try awaitEvent(&desktop);
    defer unshown.deinit(gpa);
    try testing.expectEqual(error.NoSessionBus, unshown.notification_failed.err);
    try ask(&desktop, .named("token"), .{ .store = .{ .label = "A token", .attributes = &account, .bytes = "made-up-secret-one" } });
    var unkept = try awaitEvent(&desktop);
    defer unkept.deinit(gpa);
    try testing.expectEqual(error.NoSessionBus, unkept.secret.result.failed);
    try ask(&desktop, .none, .{ .withdraw = "message" });
    try testing.expect(woken.posts.load(.monotonic) >= 1);
}
