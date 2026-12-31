//! A pop-up window: an `xdg_popup` that the compositor places beside a
//! rectangle of its window by an `xdg_positioner`, flipping or sliding it to
//! stay on the display. It reaches the app under its own id, but its pointer
//! events come as the window's, in its coordinates. It lives at one address
//! from `create` to `destroy`, since its listeners point at it.

const Popup = @This();

const std = @import("std");
const assert = std.safety.assert;
const Allocator = std.mem.Allocator;

const protocols = @import("wayland_protocols");
const wl = protocols.client.wl;
const wp = protocols.client.wp;
const xdg = protocols.client.xdg;
const zui = @import("zui");
const geometry = zui.geometry;
const input = zui.input;
const style = zui.style;

const Connection = @import("Connection.zig");
const Window = @import("Window.zig");
const libwayland = @import("ffi/libwayland.zig");
const listen = @import("listen.zig").listen;

connection: *Connection,
parent: *Window,
number: input.WindowId,
wl_surface: *wl.Surface,
xdg_surface: *xdg.Surface,
xdg_popup: *xdg.Popup,
/// Shows a buffer at the pop-up's logical size, as a window's does.
viewport: ?*wp.Viewport,
/// The size of its element in logical pixels, as asked for and then as
/// configured. The compositor places the pop-up by it.
extent: Window.Extent,
/// How far the surface reaches past each side of `extent`, in whole logical
/// pixels.
outset: geometry.Edges,
/// Where the top-left corner of its element is in the window, in logical
/// pixels, as the compositor last configured it.
origin: geometry.Point,
/// What the last `xdg_popup.configure` proposed, which the next
/// `xdg_surface.configure` takes on.
proposed: struct { origin: geometry.Point, extent: Window.Extent },
/// The scale the compositor was last told the buffers have, with no
/// viewport.
buffer_scale: u31 = 1,
is_configured: bool = false,
frame_callback: ?*wl.Callback = null,
/// Whether a commit of the pop-up's own has carried `frame_callback`.
is_frame_committed: bool = false,

pub fn create(parent: *Window, placement: zui.backend.PopupPlacement) Allocator.Error!*Popup {
    const connection = parent.connection;
    const gpa = connection.gpa;
    const popup = try gpa.create(Popup);
    errdefer gpa.destroy(popup);
    try connection.popups.ensureUnusedCapacity(gpa, 1);

    const extent: Window.Extent = .{ .width = wholeSize(placement.size.w), .height = wholeSize(placement.size.h) };
    const positioner = try connection.wm_base.?.createPositioner();
    defer positioner.destroy();
    positioner.setSize(extent.width, extent.height);
    // The gap widens the rectangle on both sides of its axis, and not the
    // offset, which a compositor does not turn around when it flips the
    // pop-up to the other side.
    const gap = placement.gap;
    const is_vertical = placement.side == .top or placement.side == .bottom;
    const rect = placement.anchor;
    positioner.setAnchorRect(
        wholePixels(if (is_vertical) rect.x else rect.x - gap),
        wholePixels(if (is_vertical) rect.y - gap else rect.y),
        wholeSize(if (is_vertical) rect.w else rect.w + 2 * gap),
        wholeSize(if (is_vertical) rect.h + 2 * gap else rect.h),
    );
    const rule = ruleOf(placement.side, placement.alignment);
    positioner.setAnchor(rule.anchor);
    positioner.setGravity(rule.gravity);
    positioner.setConstraintAdjustment(.{ .flip_x = true, .flip_y = true, .slide_x = true, .slide_y = true });

    const wl_surface = try connection.compositor.?.createSurface();
    errdefer wl_surface.destroy();
    const xdg_surface = try connection.wm_base.?.getXdgSurface(wl_surface);
    errdefer xdg_surface.destroy();
    const xdg_popup = try xdg_surface.getPopup(parent.xdg_surface, positioner);
    errdefer xdg_popup.destroy();
    const viewport = if (connection.viewporter) |viewporter| try viewporter.getViewport(wl_surface) else null;

    popup.* = .{
        .connection = connection,
        .parent = parent,
        .number = @fromBackingInt(connection.next_window_id),
        .wl_surface = wl_surface,
        .xdg_surface = xdg_surface,
        .xdg_popup = xdg_popup,
        .viewport = viewport,
        .extent = extent,
        .outset = placement.outset,
        .origin = .{ .x = placement.anchor.x, .y = placement.anchor.y + placement.anchor.h },
        .proposed = .{ .origin = .{}, .extent = extent },
    };
    connection.next_window_id += 1;
    connection.popups.appendAssumeCapacity(popup);
    listen(xdg_surface, popup, onXdgSurface);
    listen(xdg_popup, popup, onPopup);
    // A commit with no buffer asks the compositor to configure it.
    wl_surface.commit();
    return popup;
}

pub fn destroy(popup: *Popup) void {
    const connection = popup.connection;
    connection.forgetPopup(popup);
    if (popup.frame_callback) |callback| callback.destroy();
    if (popup.viewport) |viewport| viewport.destroy();
    popup.xdg_popup.destroy();
    popup.xdg_surface.destroy();
    popup.wl_surface.destroy();
    connection.gpa.destroy(popup);
}

pub fn id(popup: *const Popup) input.WindowId {
    return popup.number;
}

/// The size of its surface in logical pixels, which the first `resize` event of
/// the pop-up says it has.
pub fn size(popup: *const Popup) geometry.Size {
    return .{
        .w = @as(f32, @floatFromInt(popup.extent.width)) + popup.outset.left + popup.outset.right,
        .h = @as(f32, @floatFromInt(popup.extent.height)) + popup.outset.top + popup.outset.bottom,
    };
}

/// Has the surface reach `outset` past its element from the next frame on.
pub fn setOutset(popup: *Popup, outset: geometry.Edges) void {
    popup.outset = outset;
    popup.stretch();
}

/// The scale of the window it belongs to, which it draws at.
pub fn scale(popup: *const Popup) f32 {
    return popup.parent.scale();
}

/// Where the top-left corner of its element is in the window, in logical pixels,
/// as the compositor last configured it. It may lie outside the window.
pub fn position(popup: *const Popup) geometry.Point {
    return popup.origin;
}

/// Where the top-left corner of its surface is in the window, which the
/// compositor counts the pointer from.
pub fn corner(popup: *const Popup) geometry.Point {
    return .{ .x = popup.origin.x - popup.outset.left, .y = popup.origin.y - popup.outset.top };
}

pub fn surface(popup: *Popup) zui.backend.Surface {
    return libwayland.toBackend(popup.connection.display, popup.wl_surface);
}

/// Asks the compositor to say when it takes another frame of the pop-up,
/// as `Window.requestFrame` does for a window.
pub fn requestFrame(popup: *Popup) void {
    if (popup.frame_callback == null) popup.askFrame() catch |err| return popup.connection.fail(err);
    if (popup.is_frame_committed) return;
    popup.wl_surface.commit();
    popup.is_frame_committed = true;
}

/// Asks for the frame that the renderer presents next, as
/// `Window.requestFrameOnPresent` does for a window.
pub fn requestFrameOnPresent(popup: *Popup) void {
    if (popup.frame_callback != null) return;
    popup.askFrame() catch |err| return popup.connection.fail(err);
}

fn askFrame(popup: *Popup) Allocator.Error!void {
    assert(popup.frame_callback == null);
    const callback = try popup.wl_surface.frame();
    listen(callback, popup, onFrame);
    popup.frame_callback = callback;
    popup.is_frame_committed = false;
}

fn onFrame(popup: *Popup, event: wl.Callback.Event) void {
    switch (event) {
        .done => {
            popup.frame_callback.?.destroy();
            popup.frame_callback = null;
            popup.connection.pushId(popup.number, .frame_ready);
        },
    }
}

fn onPopup(popup: *Popup, event: xdg.Popup.Event) void {
    switch (event) {
        .configure => |configure| popup.proposed = .{
            .origin = .{ .x = @floatFromInt(configure.x), .y = @floatFromInt(configure.y) },
            .extent = .{ .width = @max(1, std.math.lossyCast(u31, configure.width)), .height = @max(1, std.math.lossyCast(u31, configure.height)) },
        },
        .popup_done => popup.connection.pushId(popup.number, .close_requested),
        .repositioned => {},
    }
}

fn onXdgSurface(popup: *Popup, event: xdg.Surface.Event) void {
    switch (event) {
        .configure => |configure| {
            popup.xdg_surface.ackConfigure(configure.serial);
            popup.configured();
        },
    }
}

/// Takes on where the compositor put the pop-up and how big, tells the
/// compositor how its buffers map to that size, and reports it.
fn configured(popup: *Popup) void {
    popup.origin = popup.proposed.origin;
    popup.extent = popup.proposed.extent;
    popup.is_configured = true;
    popup.stretch();
    if (popup.viewport == null) {
        const buffer_scale: u31 = @intCast(@max(1, popup.parent.scale_120 / 120));
        if (buffer_scale != popup.buffer_scale) {
            popup.wl_surface.setBufferScale(buffer_scale);
            popup.buffer_scale = buffer_scale;
        }
    }
    popup.connection.pushId(popup.number, .{ .resize = .{ .size = popup.size(), .scale = popup.scale() } });
}

/// Tells the compositor how large the surface shows, which part of it is the
/// element that it places, and that the pointer is over the pop-up there alone.
/// The commit of the next frame carries it.
fn stretch(popup: *Popup) void {
    const logical = popup.size();
    if (popup.viewport) |viewport| viewport.setDestination(@trunc(logical.w), @trunc(logical.h));
    if (std.meta.eql(popup.outset, .{})) return;
    const x: i32 = @trunc(popup.outset.left);
    const y: i32 = @trunc(popup.outset.top);
    popup.xdg_surface.setWindowGeometry(x, y, popup.extent.width, popup.extent.height);
    const region = popup.connection.compositor.?.createRegion() catch |err| return popup.connection.fail(err);
    defer region.destroy();
    region.add(x, y, popup.extent.width, popup.extent.height);
    popup.wl_surface.setInputRegion(region);
}

/// What the positioner's anchor and gravity are for a pop-up on `side` of
/// its rectangle, lined up by `alignment`: the point of the rectangle it
/// hangs from, and the way it grows from there.
fn ruleOf(side: style.Anchor.Side, alignment: style.Anchor.Alignment) struct { anchor: xdg.Positioner.Anchor, gravity: xdg.Positioner.Gravity } {
    return switch (side) {
        .bottom => switch (alignment) {
            .start => .{ .anchor = .bottom_left, .gravity = .bottom_right },
            .center => .{ .anchor = .bottom, .gravity = .bottom },
            .end => .{ .anchor = .bottom_right, .gravity = .bottom_left },
        },
        .top => switch (alignment) {
            .start => .{ .anchor = .top_left, .gravity = .top_right },
            .center => .{ .anchor = .top, .gravity = .top },
            .end => .{ .anchor = .top_right, .gravity = .top_left },
        },
        .right => switch (alignment) {
            .start => .{ .anchor = .top_right, .gravity = .bottom_right },
            .center => .{ .anchor = .right, .gravity = .right },
            .end => .{ .anchor = .bottom_right, .gravity = .top_right },
        },
        .left => switch (alignment) {
            .start => .{ .anchor = .top_left, .gravity = .bottom_left },
            .center => .{ .anchor = .left, .gravity = .left },
            .end => .{ .anchor = .bottom_left, .gravity = .top_left },
        },
    };
}

/// `logical` rounded to whole logical pixels, as xdg-shell counts them.
fn wholePixels(logical: f32) i32 {
    return std.math.lossyCast(i32, @round(logical));
}

/// A size in whole logical pixels, at least one, as a positioner asks.
fn wholeSize(logical: f32) u31 {
    return @max(1, std.math.lossyCast(u31, @round(logical)));
}

test ruleOf {
    try std.testing.expectEqual(xdg.Positioner.Anchor.bottom_left, ruleOf(.bottom, .start).anchor);
    try std.testing.expectEqual(xdg.Positioner.Gravity.bottom_right, ruleOf(.bottom, .start).gravity);
    try std.testing.expectEqual(xdg.Positioner.Gravity.top_left, ruleOf(.top, .end).gravity);
    try std.testing.expectEqual(xdg.Positioner.Anchor.right, ruleOf(.right, .center).anchor);
}

const display_test = @import("test.zig");

test "a pop-up opens beside its rectangle, and its configure says where the compositor put it" {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "pop-up parent" });
    defer platform.closeWindow(window);
    const shown = try display_test.expectEvent(&platform, window, .resize);
    try window.fill(.rgb(0x445566));
    try display_test.roundtrip(&platform);

    // A menu of 200 by 120 under a button at 100,50 of 80 by 30, 4 below it.
    const popup = try platform.openPopup(window, .{
        .anchor = .{ .x = 100, .y = 50, .w = 80, .h = 30 },
        .size = .{ .w = 200, .h = 120 },
        .side = .bottom,
        .alignment = .start,
        .gap = 4,
    });
    defer platform.closePopup(popup);
    try std.testing.expect(popup.id() != window.id());
    const configured_size = try expectPopupEvent(&platform, popup, .resize);
    try std.testing.expectEqual(geometry.Size{ .w = 200, .h = 120 }, configured_size.size);
    try std.testing.expectEqual(geometry.Point{ .x = 100, .y = 84 }, popup.position());

    // One that would leave the display under its rectangle flips above it.
    const low = try platform.openPopup(window, .{
        .anchor = .{ .x = 100, .y = shown.size.h - 40, .w = 80, .h = 30 },
        .size = .{ .w = 200, .h = 120 },
        .side = .bottom,
        .alignment = .start,
        .gap = 4,
    });
    defer platform.closePopup(low);
    _ = try expectPopupEvent(&platform, low, .resize);
    try std.testing.expectEqual(shown.size.h - 40 - 4 - 120, low.position().y);
}

/// Waits for the next event of `popup` with the tag `tag`, as
/// `display_test.expectEvent` waits for one of a window.
fn expectPopupEvent(platform: anytype, popup: *const Popup, comptime tag: std.meta.Tag(input.Event)) !@FieldType(input.Event, @tagName(tag)) {
    const deadline = display_test.milliseconds(5000).toDeadline(std.testing.io);
    var envelopes: [1]input.Envelope = undefined;
    while (try platform.wait(deadline, &envelopes) != 0) {
        const envelope = envelopes[0];
        if (envelope.window == popup.id() and envelope.event == tag) return @field(envelope.event, @tagName(tag));
    }
    return error.TestExpectedEvent;
}
