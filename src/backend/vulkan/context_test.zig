//! Tests of the renderers of one context, the way an app's windows use
//! them: many come and go in one process, and some are alive at once.
//!
//! A renderer that loaded the driver for itself failed on about its 30th in
//! a process built with `-Doptimize=fast`, as `Context.zig` explains. These
//! tests run in `zig build test-vulkan` as a program of their own, because
//! the renderer's other tests keep an instance alive the whole time, and
//! while one lives the driver is never unloaded and the fault cannot show.

const std = @import("std");
const testing = std.testing;
const gpa = testing.allocator;
const zui = @import("zui");
const Color = zui.geometry.Color;
const scene = zui.scene;
const Renderer = Headless.Renderer;

/// A scene `side` logical pixels square whose left half is `color`.
fn halfFilled(side: f32, color: Color) !scene.Scene {
    var drawn: scene.Scene = .empty;
    errdefer drawn.deinit(gpa);
    drawn.viewport = .{ .w = side, .h = side };
    try drawn.segments.append(gpa, .{});
    try drawn.segments.items[0].records.append(gpa, .quad(.{ .rect = .{ .w = side / 2, .h = side }, .background = color }));
    try drawn.placements.append(gpa, .{ .clip = .{ .w = side, .h = side } });
    try drawn.items.append(gpa, .{ .segment = 0, .first = 0, .len = 1, .placement = 0 });
    return drawn;
}

/// Checks that `renderer` shows `color` on the left of its picture, and
/// nothing on the right.
fn expectHalfFilled(renderer: *Renderer, side: usize, color: Color) !void {
    const pixels = try renderer.readPixels(gpa);
    defer gpa.free(pixels);
    const row = side / 2 * side * 4;
    try testing.expectEqualSlices(u8, &.{ color.r, color.g, color.b, 255 }, pixels[row..][0..4]);
    try testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0 }, pixels[row + (side - 1) * 4 ..][0..4]);
}

/// Windows of the testing platform, which are headless, drawn by this
/// renderer.
const Headless = struct {
    pub const Platform = zui.testing.Backend.Platform;
    // The renderer comes as the module a project imports, so that this
    // process holds no instance but the ones these tests make.
    pub const Renderer: type = @import("vulkan");
    pub const Text = zui.testing.Backend.Text;
};

/// A view that fills its window with orange.
const Fill = struct {
    pub const Props = struct {};

    pub fn render(_: *Fill, ui: *zui.Ui, _: Props) !void {
        ui.close(ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(0xff8000) }));
    }
};

test "an app opens, draws and closes a hundred windows" {
    var app: zui.App(Headless) = try .init(gpa, testing.io, .{});
    defer app.deinit();
    for (0..100) |_| {
        const window = try app.openWindow(Fill, .{}, .{ .size = .{ .w = 16, .h = 16 } });
        defer app.closeWindow(window);
        try window.content.frame();
        const pixels = try window.content.renderer.readPixels(gpa);
        defer gpa.free(pixels);
        try testing.expectEqualSlices(u8, &.{ 0xff, 0x80, 0x00, 0xff }, pixels[(8 * 16 + 8) * 4 ..][0..4]);
    }
}

test "one context makes and destroys a hundred renderers" {
    var context: Renderer.Context = try .init(gpa, testing.io);
    defer context.deinit();
    var drawn = try halfFilled(16, .rgb(0xff8000));
    defer drawn.deinit(gpa);
    for (0..100) |_| {
        var renderer: Renderer = try .init(gpa, testing.io, &context, .headless, .{ 16, 16 });
        defer renderer.deinit();
        try renderer.draw(&drawn);
        try expectHalfFilled(&renderer, 16, .rgb(0xff8000));
    }
}

/// How late the kernel may fire a timer of the calling thread, in
/// nanoseconds. Another thread's slack is out of reach: even a thread of the
/// same process needs `CAP_SYS_NICE` to read it.
fn ownTimerSlack() usize {
    const linux = std.os.linux;
    return linux.prctl(@backingInt(linux.PR.GET_TIMERSLACK), 0, 0, 0, 0);
}

fn setOwnTimerSlack(nanoseconds: usize) void {
    const linux = std.os.linux;
    _ = linux.prctl(@backingInt(linux.PR.SET_TIMERSLACK), nanoseconds, 0, 0, 0);
}

test "making a context leaves the caller's timer slack as it was" {
    // A slack of the test's own, so that what an earlier test left cannot
    // pass for it.
    const outside = ownTimerSlack();
    defer setOwnTimerSlack(outside);
    const chosen = 123_457;
    setOwnTimerSlack(chosen);

    var context: Renderer.Context = try .init(gpa, testing.io);
    defer context.deinit();
    try testing.expectEqual(chosen, ownTimerSlack());
}

test "renderers of one context that are alive at once each keep their own picture" {
    var context: Renderer.Context = try .init(gpa, testing.io);
    defer context.deinit();
    var first_scene = try halfFilled(16, .rgb(0x2040c0));
    defer first_scene.deinit(gpa);
    var second_scene = try halfFilled(8, .rgb(0xffcc00));
    defer second_scene.deinit(gpa);

    var first: Renderer = try .init(gpa, testing.io, &context, .headless, .{ 16, 16 });
    defer first.deinit();
    {
        var second: Renderer = try .init(gpa, testing.io, &context, .headless, .{ 8, 8 });
        defer second.deinit();
        try first.draw(&first_scene);
        try second.draw(&second_scene);
        try expectHalfFilled(&first, 16, .rgb(0x2040c0));
        try expectHalfFilled(&second, 8, .rgb(0xffcc00));
    }
    // The second has closed, as a window does, and the first draws on.
    try first.draw(&first_scene);
    try expectHalfFilled(&first, 16, .rgb(0x2040c0));
}
