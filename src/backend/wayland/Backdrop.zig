//! What a window asks of the compositor behind its page: that no part of
//! it is opaque, and that what lies behind it is blurred.
//!
//! The blur goes through `ext_background_effect_v1` where the compositor
//! offers it with the capability `blur`, else through KDE's
//! `org_kde_kwin_blur`, else nowhere, and the window keeps the page's tint
//! over what lies behind it. Both take a
//! region, which is the window's rectangle with its corners rounded as far
//! as a region allows (`Region.zig`) while the window floats, and square
//! while it is maximized, fullscreen or tiled.
//!
//! A see-through window's opaque region is empty, which is what every
//! window of zui's has told the compositor, so that a solid window keeps
//! what it had and costs what it did: a solid window sends nothing here.
//!
//! What it sends is double-buffered state of the surface, which the next
//! commit applies: the renderer's present of the next frame, or the commit
//! of `Window.requestFrame`. It sends again only what a configure changed,
//! as `Window.resized` tells the compositor of a new size only when there
//! is one.

const Backdrop = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;

const protocols = @import("wayland_protocols");
const ext = protocols.client.ext;
const org = protocols.client.org;
const wl = protocols.client.wl;
const zui = @import("zui");
const windowing = zui.windowing;

const Connection = @import("Connection.zig");
const Region = @import("Region.zig");

/// What the window asks for.
asked: windowing.Backdrop = .solid,
/// The radius of the page's corners while the window floats, in logical
/// pixels.
corner_radius: f32 = 0,
/// The surface's background effect, while the window's blur goes through
/// ext-background-effect.
effect: ?*ext.BackgroundEffectSurfaceV1 = null,
/// The surface's blur object, while it goes through KDE's protocol.
kde_blur: ?*org.KdeKwinBlur = null,
/// What the last `apply` sent.
sent: Sent = .{},

/// How a window's blur reaches the compositor.
pub const Way = enum {
    none,
    background_effect,
    kde,
};

const Sent = struct {
    way: Way = .none,
    width: u31 = 0,
    height: u31 = 0,
    radius: f32 = 0,
};

/// The way a window that asks for blur gets it on `connection`'s
/// compositor, in the order of preference.
pub fn way(connection: *const Connection) Way {
    if (connection.background_effect_manager != null and connection.background_effects.blur) return .background_effect;
    if (connection.blur_manager != null) return .kde;
    return .none;
}

/// Whether the compositor blurs what lies behind the window.
pub fn isBlurred(backdrop: *const Backdrop, connection: *const Connection) bool {
    return backdrop.asked == .blur and way(connection) != .none;
}

/// Sends what the window asks for, at `width` by `height` logical pixels,
/// with rounded corners when `is_floating`, where it differs from what the
/// last call sent.
pub fn apply(
    backdrop: *Backdrop,
    connection: *const Connection,
    surface: *wl.Surface,
    width: u31,
    height: u31,
    is_floating: bool,
) Allocator.Error!void {
    const wanted: Sent = .{
        .way = if (backdrop.asked == .blur) way(connection) else .none,
        .width = width,
        .height = height,
        .radius = if (is_floating) backdrop.corner_radius else 0,
    };
    if (wanted.way == .none and backdrop.sent.way == .none) return;
    if (std.meta.eql(wanted, backdrop.sent)) return;
    if (wanted.way != backdrop.sent.way) backdrop.drop(connection, surface);
    backdrop.sent = .{};
    const region: Region = .init(width, height, wanted.radius);
    switch (wanted.way) {
        .none => {},
        .background_effect => {
            const effect = backdrop.effect orelse try connection.background_effect_manager.?.getBackgroundEffect(surface);
            backdrop.effect = effect;
            const made = try region.create(connection.compositor.?);
            defer made.destroy();
            effect.setBlurRegion(made);
        },
        .kde => {
            const blur = backdrop.kde_blur orelse try connection.blur_manager.?.create(surface);
            backdrop.kde_blur = blur;
            const made = try region.create(connection.compositor.?);
            defer made.destroy();
            blur.setRegion(made);
            // KDE's blur takes its region at this commit of its own, and
            // the surface's next commit applies it.
            blur.commit();
        },
    }
    backdrop.sent = wanted;
}

/// Takes the blur off the surface from its next commit, and destroys the
/// object it went through.
fn drop(backdrop: *Backdrop, connection: *const Connection, surface: *wl.Surface) void {
    if (backdrop.effect) |effect| {
        // The protocol takes the region away with the object.
        effect.destroy();
        backdrop.effect = null;
    }
    if (backdrop.kde_blur) |blur| {
        // KWin keeps a blur that `commit` set until `unset` takes it off.
        if (connection.blur_manager) |manager| manager.unset(surface);
        blur.release();
        backdrop.kde_blur = null;
    }
}

/// Destroys what the window made. Call it before the surface goes, which
/// takes the blur with it.
pub fn deinit(backdrop: *Backdrop) void {
    if (backdrop.effect) |effect| effect.destroy();
    if (backdrop.kde_blur) |blur| blur.release();
    backdrop.* = undefined;
}

const testing = std.testing;
const display_test = @import("test.zig");
const FakeCompositor = @import("FakeCompositor.zig");
const Platform = @import("Platform.zig");

/// A platform connected to a fake compositor that offers `offers` and
/// serves from a task of its own, on a socket in a directory of the test's.
const Session = struct {
    tmp: testing.TmpDir,
    fake: FakeCompositor,
    serving: Io.Future(FakeCompositor.ServeError!void),
    platform: Platform,

    fn start(session: *Session, offers: FakeCompositor.Offers) !void {
        const io = testing.io;
        session.tmp = testing.tmpDir(.{});
        errdefer session.tmp.cleanup();
        var buffer: [Io.Dir.max_path_bytes]u8 = undefined;
        const dir = buffer[0..try session.tmp.dir.realPath(io, &buffer)];
        const path = try std.Io.Dir.path.join(testing.allocator, &.{ dir, "wayland" });
        defer testing.allocator.free(path);
        session.fake = try .listen(testing.allocator, io, path, offers);
        errdefer session.fake.deinit();
        session.serving = try io.concurrent(FakeCompositor.serve, .{&session.fake});
        errdefer _ = session.serving.cancel(io) catch {};
        session.platform = try .init(testing.allocator, io, .{ .app_id = "dev.zui.test", .display = path });
    }

    /// Disconnects, which ends the fake's task, and returns its error.
    fn stop(session: *Session) !void {
        session.platform.deinit();
        defer {
            session.fake.deinit();
            session.tmp.cleanup();
        }
        return session.serving.await(testing.io);
    }

    /// The lines the fake logged, after a round trip that sees every
    /// request sent so far handled. `testing.allocator` owns them.
    fn logged(session: *Session) ![]u8 {
        try display_test.roundtrip(&session.platform);
        return session.fake.logged(testing.allocator);
    }
};

const Io = std.Io;

/// Fails unless each of `lines` is a line of `log`, in this order.
fn expectInOrder(log: []const u8, lines: []const []const u8) !void {
    var rest = log;
    for (lines) |line| {
        var it = std.mem.splitScalar(u8, rest, '\n');
        while (it.next()) |each| {
            if (std.mem.eql(u8, each, line)) break;
        } else {
            std.debug.print("no line \"{s}\" in order in:\n{s}", .{ line, log });
            return error.TestExpectedLine;
        }
        rest = it.rest();
    }
}

/// Fails if a line of `log` starts with `prefix`.
fn expectNoLine(log: []const u8, prefix: []const u8) !void {
    var it = std.mem.splitScalar(u8, log, '\n');
    while (it.next()) |each| {
        if (std.mem.startsWith(u8, each, prefix)) {
            std.debug.print("a line \"{s}\" in:\n{s}", .{ each, log });
            return error.TestUnexpectedLine;
        }
    }
}

/// The line that `wl_region.add` logs for `rect`.
fn addLine(buffer: []u8, rect: Region.Rect) ![]const u8 {
    return std.mem.print(buffer, "wl_region.add {d} {d} {d} {d}", .{ rect.x, rect.y, rect.w, rect.h });
}

test "a window that asks for blur gets it through ext-background-effect, with its corners rounded, and not through KDE's" {
    var session: Session = undefined;
    try session.start(.{ .background_effect = .{ .blur = true }, .kde_blur = true });
    defer session.stop() catch |err| std.debug.panic("the fake compositor failed: {t}", .{err});
    const window = try session.platform.openWindow(.{ .title = "glass", .size = .{ .w = 320, .h = 200 } });
    defer session.platform.closeWindow(window);
    try window.setBackdrop(.blur, 14);
    const state = try display_test.expectEvent(&session.platform, window, .state);
    try testing.expect(state.blurred);

    const log = try session.logged();
    defer testing.allocator.free(log);
    var region: Region = .init(320, 200, 14);
    var first: [64]u8 = undefined;
    var middle: [64]u8 = undefined;
    const top = try addLine(&first, region.next().?);
    while (region.next()) |rect| if (rect.x == 0) break;
    const centre = try addLine(&middle, .{ .x = 0, .y = 14, .w = 320, .h = 200 - 28 });
    try expectInOrder(log, &.{
        "wl_registry.bind ext_background_effect_manager_v1 1",
        "wl_registry.bind org_kde_kwin_blur_manager 1",
        "ext_background_effect_manager_v1.get_background_effect",
        "wl_compositor.create_region",
        top,
        centre,
        "ext_background_effect_surface_v1.set_blur_region region",
        "wl_region.destroy",
    });
    try expectNoLine(log, "org_kde_kwin_blur");
    // A see-through window has no opaque part, which a compositor assumes
    // of a surface that names none.
    try expectNoLine(log, "wl_surface.set_opaque_region");

    // The configure changed neither the size nor the state, so nothing is
    // sent again.
    var sets: usize = 0;
    var lines = std.mem.splitScalar(u8, log, '\n');
    while (lines.next()) |line| sets += @intFromBool(std.mem.startsWith(u8, line, "ext_background_effect_surface_v1.set_blur_region"));
    try testing.expectEqual(1, sets);

    // Without the blur, the object goes, and its region with it.
    try window.setBackdrop(.see_through, 14);
    const plain = try display_test.expectEvent(&session.platform, window, .state);
    try testing.expect(!plain.blurred);
    const after = try session.logged();
    defer testing.allocator.free(after);
    try expectInOrder(after[log.len..], &.{"ext_background_effect_surface_v1.destroy"});
}

test "a window that asks for blur gets KDE's where ext-background-effect is missing or cannot blur" {
    for ([_]FakeCompositor.Offers{
        .{ .kde_blur = true },
        .{ .background_effect = .{}, .kde_blur = true },
    }) |offers| {
        var session: Session = undefined;
        try session.start(offers);
        defer session.stop() catch |err| std.debug.panic("the fake compositor failed: {t}", .{err});
        const window = try session.platform.openWindow(.{ .title = "glass", .size = .{ .w = 300, .h = 180 } });
        defer session.platform.closeWindow(window);
        try window.setBackdrop(.blur, 12);
        try testing.expect((try display_test.expectEvent(&session.platform, window, .state)).blurred);

        const log = try session.logged();
        defer testing.allocator.free(log);
        try expectInOrder(log, &.{
            "org_kde_kwin_blur_manager.create",
            "wl_compositor.create_region",
            "org_kde_kwin_blur.set_region region",
            "org_kde_kwin_blur.commit",
            "wl_region.destroy",
        });
        try expectNoLine(log, "ext_background_effect_manager_v1.get_background_effect");

        try window.setBackdrop(.solid, 12);
        try testing.expect(!(try display_test.expectEvent(&session.platform, window, .state)).blurred);
        const after = try session.logged();
        defer testing.allocator.free(after);
        try expectInOrder(after[log.len..], &.{ "org_kde_kwin_blur_manager.unset", "org_kde_kwin_blur.release" });
    }
}

test "a compositor with neither protocol: the window binds neither, sends no region, and keeps the tint" {
    var session: Session = undefined;
    try session.start(.{});
    defer session.stop() catch |err| std.debug.panic("the fake compositor failed: {t}", .{err});
    const window = try session.platform.openWindow(.{ .title = "glass", .size = .{ .w = 300, .h = 180 } });
    defer session.platform.closeWindow(window);
    try window.setBackdrop(.blur, 12);
    try testing.expect(!(try display_test.expectEvent(&session.platform, window, .state)).blurred);
    try testing.expectEqual(.none, way(session.platform.connection));

    const log = try session.logged();
    defer testing.allocator.free(log);
    try expectNoLine(log, "wl_registry.bind ext_");
    try expectNoLine(log, "wl_registry.bind org_kde");
    try expectNoLine(log, "wl_compositor.create_region");
    try expectInOrder(log, &.{"wl_surface.commit"});
}

test "a solid window asks for nothing, though the compositor offers both" {
    var session: Session = undefined;
    try session.start(.{ .background_effect = .{ .blur = true }, .kde_blur = true });
    defer session.stop() catch |err| std.debug.panic("the fake compositor failed: {t}", .{err});
    const window = try session.platform.openWindow(.{ .title = "paper", .size = .{ .w = 300, .h = 180 } });
    defer session.platform.closeWindow(window);
    try testing.expect(!(try display_test.expectEvent(&session.platform, window, .state)).blurred);

    const log = try session.logged();
    defer testing.allocator.free(log);
    try expectNoLine(log, "wl_compositor.create_region");
    try expectNoLine(log, "wl_surface.set_opaque_region");
    try expectNoLine(log, "ext_background_effect_manager_v1.get_background_effect");
    try expectNoLine(log, "org_kde_kwin_blur");
}

test "a maximized window's blur has square corners" {
    var session: Session = undefined;
    try session.start(.{ .background_effect = .{ .blur = true }, .is_maximized = true });
    defer session.stop() catch |err| std.debug.panic("the fake compositor failed: {t}", .{err});
    const window = try session.platform.openWindow(.{ .title = "glass", .size = .{ .w = 300, .h = 180 } });
    defer session.platform.closeWindow(window);
    try window.setBackdrop(.blur, 14);
    const state = try display_test.expectEvent(&session.platform, window, .state);
    try testing.expect(state.maximized and state.blurred);

    // Asked before the configure, the window floated and its region was
    // rounded. Maximized, the region is the whole window.
    const log = try session.logged();
    defer testing.allocator.free(log);
    const last = std.mem.findLast(u8, log, "wl_compositor.create_region").?;
    try expectInOrder(log[last..], &.{
        "wl_compositor.create_region",
        "wl_region.add 0 0 300 180",
        "ext_background_effect_surface_v1.set_blur_region region",
    });
    try testing.expect(last != std.mem.find(u8, log, "wl_compositor.create_region").?);
}

test "a window that asks for blur takes the way the compositor of the tests offers, or none and keeps its tint" {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "glass" });
    defer platform.closeWindow(window);
    try window.setBackdrop(.blur, 14);
    const state = try display_test.expectEvent(&platform, window, .state);
    const offered = way(platform.connection);
    try testing.expectEqual(offered != .none, state.blurred);
    try testing.expectEqual(offered == .background_effect, window.backdrop.effect != null);
    try testing.expectEqual(offered == .kde, window.backdrop.kde_blur != null);
    try window.fill(.rgb(0x445566));
    try display_test.roundtrip(&platform);
}
