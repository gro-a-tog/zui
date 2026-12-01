//! The input method of the seat, through `zwp_text_input_v3` where the
//! compositor offers it.
//!
//! The compositor says which surface the input method is on, which follows
//! the keyboard. While the window of that surface asks for text input, the
//! input method is enabled, with the caret as its cursor rectangle. What the
//! input method sends between two `done` events applies at the second, in
//! the order the protocol gives: the window gets a `commit` event with the
//! committed text, then a `preedit` event with what is being composed now.
//!
//! The platform sends no surrounding text, which tells the input method that
//! it has none, so a request to delete some is ignored.
//!
//! An input method lives in its connection, at a fixed address, because its
//! listener points at it, as `Seat` does.

const InputMethod = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;

const protocols = @import("wayland_protocols");
const wl = protocols.client.wl;
const zwp = protocols.client.zwp;
const zui = @import("zui");
const input = zui.input;

const Connection = @import("Connection.zig");
const listen = @import("listen.zig").listen;
const Window = @import("Window.zig");

connection: *Connection,
manager: ?*zwp.TextInputManagerV3 = null,
proxy: ?*zwp.TextInputV3 = null,
/// The window whose surface the compositor put the input method on.
focus: ?*Window = null,
/// What the compositor was told last: the element and the cursor
/// rectangle, while the input method is enabled.
sent: ?Sent = null,
/// How many times this client committed state. A `done` whose serial is
/// this number has seen it all.
commits: u32 = 0,
/// The serial of the last `done`.
seen: u32 = 0,
/// Whether a new cursor rectangle waits for a `done` that has seen every
/// commit, as the protocol asks.
is_waiting: bool = false,
/// What arrived since the last `done`.
pending: Pending = .{},
/// Whether the focused window shows a preedit, so that its end is
/// reported.
is_composing: bool = false,

const Sent = struct {
    element: zui.Tape.Key,
    rect: [4]i32,
};

const Pending = struct {
    commit: std.ArrayList(u8) = .empty,
    preedit: std.ArrayList(u8) = .empty,
    cursor: ?input.Preedit.Span = null,

    fn clear(pending: *Pending) void {
        pending.commit.clearRetainingCapacity();
        pending.preedit.clearRetainingCapacity();
        pending.cursor = null;
    }
};

pub fn deinit(method: *InputMethod, gpa: Allocator) void {
    method.detach();
    method.pending.commit.deinit(gpa);
    method.pending.preedit.deinit(gpa);
    if (method.manager) |manager| manager.destroy();
    method.* = undefined;
}

/// Binds the manager the registry numbers `name`, unless one is bound
/// already.
pub fn bind(method: *InputMethod, registry: *wl.Registry, name: u32, version: u32) Allocator.Error!void {
    if (method.manager == null) method.manager = try registry.bind(name, zwp.TextInputManagerV3, version);
}

/// Makes the seat's text input, where the compositor offers the manager.
pub fn attach(method: *InputMethod, seat: *wl.Seat) Allocator.Error!void {
    if (method.proxy != null) return;
    const manager = method.manager orelse return;
    const proxy = try manager.getTextInput(seat);
    listen(proxy, method, onTextInput);
    method.proxy = proxy;
}

/// Lets go of the seat's text input, because the seat is going away.
pub fn detach(method: *InputMethod) void {
    const proxy = method.proxy orelse return;
    proxy.destroy();
    method.proxy = null;
    method.focus = null;
    method.sent = null;
    method.is_waiting = false;
    method.is_composing = false;
    method.pending.clear();
}

/// Drops what the input method knows about `window`, which is closing.
pub fn forget(method: *InputMethod, window: *const Window) void {
    if (method.focus != window) return;
    method.focus = null;
    method.is_composing = false;
    method.update();
}

/// Tells the compositor what the window that has the input method asks for
/// now: the input method on with its caret, or off.
pub fn update(method: *InputMethod) void {
    const proxy = method.proxy orelse return;
    const wanted = if (method.focus) |window| window.text_input else null;
    switch (plan(method.sent, wanted, method.seen == method.commits)) {
        .none => {},
        .disable => {
            proxy.disable();
            method.commit(proxy, null);
        },
        .wait => method.is_waiting = true,
        .move => |sent| {
            proxy.setCursorRectangle(sent.rect[0], sent.rect[1], sent.rect[2], sent.rect[3]);
            method.commit(proxy, sent);
        },
        .enable => |sent| {
            proxy.enable();
            proxy.setCursorRectangle(sent.rect[0], sent.rect[1], sent.rect[2], sent.rect[3]);
            method.commit(proxy, sent);
        },
    }
}

/// What to tell the compositor.
const Step = union(enum) {
    none,
    disable,
    /// Hold a new cursor rectangle until a `done` has seen every commit.
    wait,
    move: Sent,
    /// Start afresh, for another element or for one after none.
    enable: Sent,
};

/// What takes the compositor from `sent` to `wanted`. `is_current` says
/// whether the last `done` saw every commit.
fn plan(sent: ?Sent, wanted: ?input.TextInput, is_current: bool) Step {
    const state = wanted orelse return if (sent == null) .none else .disable;
    const next: Sent = .{ .element = state.element, .rect = cursorRectangle(state.caret) };
    const before = sent orelse return .{ .enable = next };
    if (before.element != next.element) return .{ .enable = next };
    if (std.mem.eql(i32, &before.rect, &next.rect)) return .none;
    return if (is_current) .{ .move = next } else .wait;
}

fn commit(method: *InputMethod, proxy: *zwp.TextInputV3, sent: ?Sent) void {
    proxy.commit();
    method.commits +%= 1;
    method.sent = sent;
    method.is_waiting = false;
}

/// The caret as the protocol takes a rectangle: whole logical pixels of the
/// surface, and never empty.
fn cursorRectangle(caret: zui.geometry.Rect) [4]i32 {
    return .{
        std.math.lossyCast(i32, @floor(caret.x)),
        std.math.lossyCast(i32, @floor(caret.y)),
        @max(1, std.math.lossyCast(i32, @ceil(caret.w))),
        @max(1, std.math.lossyCast(i32, @ceil(caret.h))),
    };
}

fn onTextInput(method: *InputMethod, event: zwp.TextInputV3.Event) void {
    const owner = method.connection;
    switch (event) {
        .enter => |entered| {
            method.focus = owner.windowOf(entered.surface);
            // The protocol resets the state with the focus.
            method.sent = null;
            method.update();
        },
        .leave => {
            if (method.focus) |window| {
                if (method.is_composing) owner.pushText(window.id(), .{ .preedit = .{} }, "");
            }
            method.focus = null;
            method.sent = null;
            method.is_waiting = false;
            method.is_composing = false;
            method.pending.clear();
        },
        .preedit_string => |preedit| {
            const pending = &method.pending;
            pending.preedit.clearRetainingCapacity();
            if (preedit.text) |text| pending.preedit.appendSlice(owner.gpa, std.mem.span(text)) catch |err| return owner.fail(err);
            pending.cursor = span(preedit.cursor_begin, preedit.cursor_end, pending.preedit.items.len);
        },
        .commit_string => |committed| {
            const pending = &method.pending;
            pending.commit.clearRetainingCapacity();
            if (committed.text) |text| pending.commit.appendSlice(owner.gpa, std.mem.span(text)) catch |err| return owner.fail(err);
        },
        .delete_surrounding_text => {},
        .done => |done| {
            method.seen = done.serial;
            method.apply();
            if (method.is_waiting and method.seen == method.commits) method.update();
        },
    }
}

/// Hands the window what the input method sent since the last `done`.
fn apply(method: *InputMethod) void {
    defer method.pending.clear();
    const window = method.focus orelse return;
    const owner = method.connection;
    const pending = &method.pending;
    if (pending.commit.items.len != 0) owner.pushText(window.id(), .{ .commit = "" }, pending.commit.items);
    if (pending.preedit.items.len == 0 and !method.is_composing) return;
    owner.pushText(window.id(), .{ .preedit = .{ .cursor = pending.cursor } }, pending.preedit.items);
    method.is_composing = pending.preedit.items.len != 0;
}

/// The cursor that the protocol gives as two byte offsets into a text of
/// `len` bytes, where -1 for both hides it. Offsets out of the text are
/// kept in it.
fn span(begin: i32, end: i32, len: usize) ?input.Preedit.Span {
    if (begin == -1 and end == -1) return null;
    const limit: u32 = @intCast(@min(len, std.math.maxInt(u32)));
    const first: u32 = @intCast(std.math.clamp(@min(begin, end), 0, limit));
    const last: u32 = @intCast(std.math.clamp(@max(begin, end), 0, limit));
    return .{ .begin = first, .end = last };
}

test span {
    try std.testing.expectEqual(null, span(-1, -1, 4));
    try std.testing.expectEqual(input.Preedit.Span{ .begin = 1, .end = 3 }, span(1, 3, 4).?);
    try std.testing.expectEqual(input.Preedit.Span{ .begin = 1, .end = 3 }, span(3, 1, 4).?);
    try std.testing.expectEqual(input.Preedit.Span{ .begin = 0, .end = 4 }, span(-5, 9, 4).?);
    try std.testing.expectEqual(input.Preedit.Span{ .begin = 2, .end = 2 }, span(2, 2, 4).?);
}

test plan {
    const field: zui.Tape.Key = @fromBackingInt(7);
    const other: zui.Tape.Key = @fromBackingInt(8);
    const at: zui.geometry.Rect = .{ .x = 10, .y = 20, .w = 1, .h = 16 };
    const sent: Sent = .{ .element = field, .rect = .{ 10, 20, 1, 16 } };

    try std.testing.expectEqual(Step.none, plan(null, null, true));
    try std.testing.expectEqual(Step{ .enable = sent }, plan(null, .{ .element = field, .caret = at }, true));
    try std.testing.expectEqual(Step.none, plan(sent, .{ .element = field, .caret = at }, true));
    try std.testing.expectEqual(Step.disable, plan(sent, null, true));
    try std.testing.expectEqual(Step.disable, plan(sent, null, false));

    const moved: zui.geometry.Rect = .{ .x = 30, .y = 20, .w = 1, .h = 16 };
    const sent_moved: Sent = .{ .element = field, .rect = .{ 30, 20, 1, 16 } };
    try std.testing.expectEqual(Step{ .move = sent_moved }, plan(sent, .{ .element = field, .caret = moved }, true));
    // The compositor has not answered every commit yet.
    try std.testing.expectEqual(Step.wait, plan(sent, .{ .element = field, .caret = moved }, false));
    // Another element starts afresh, answered or not.
    const sent_other: Sent = .{ .element = other, .rect = .{ 10, 20, 1, 16 } };
    try std.testing.expectEqual(Step{ .enable = sent_other }, plan(sent, .{ .element = other, .caret = at }, false));
}

test cursorRectangle {
    try std.testing.expectEqual([4]i32{ 10, 20, 1, 17 }, cursorRectangle(.{ .x = 10.6, .y = 20.2, .w = 0.5, .h = 16.1 }));
}

// No compositor here offers `zwp_text_input_manager_v3`, and no input method
// runs in the verification session, so these tests hand the listener what a
// compositor would send. The window is real, and so is the path from there
// to `wait`.
const display_test = @import("test.zig");

test "what an input method sends between two dones reaches the window at the second, the commit first" {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "compose" });
    defer platform.closeWindow(window);
    _ = try display_test.expectEvent(&platform, window, .resize);
    const method = &platform.connection.input_method;

    onTextInput(method, .{ .enter = .{ .surface = window.wl_surface } });
    try std.testing.expectEqual(window, method.focus.?);
    onTextInput(method, .{ .preedit_string = .{ .text = "にほ", .cursor_begin = 3, .cursor_end = 6 } });
    try display_test.expectNoEvent(&platform, window, .preedit);
    onTextInput(method, .{ .done = .{ .serial = 0 } });
    const composing = try display_test.expectEvent(&platform, window, .preedit);
    try std.testing.expectEqualStrings("にほ", composing.text);
    try std.testing.expectEqual(input.Preedit.Span{ .begin = 3, .end = 6 }, composing.cursor.?);

    // A commit longer than a key's text, and the composition it ends.
    const long = "日本語の文章を入力すると三十二バイトを超えます";
    onTextInput(method, .{ .commit_string = .{ .text = long } });
    onTextInput(method, .{ .preedit_string = .{ .text = null, .cursor_begin = 0, .cursor_end = 0 } });
    onTextInput(method, .{ .done = .{ .serial = 0 } });
    var envelopes: [2]input.Envelope = undefined;
    try std.testing.expectEqual(2, try platform.wait(display_test.milliseconds(1000), &envelopes));
    try std.testing.expectEqualStrings(long, envelopes[0].event.commit);
    try std.testing.expectEqualStrings("", envelopes[1].event.preedit.text);

    // A done that brings nothing new reports nothing.
    onTextInput(method, .{ .done = .{ .serial = 0 } });
    try display_test.expectNoEvent(&platform, window, .preedit);
    try display_test.expectNoEvent(&platform, window, .commit);
}

test "a composition ends when the input method leaves the window" {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "leave" });
    defer platform.closeWindow(window);
    _ = try display_test.expectEvent(&platform, window, .resize);
    const method = &platform.connection.input_method;

    onTextInput(method, .{ .enter = .{ .surface = window.wl_surface } });
    onTextInput(method, .{ .preedit_string = .{ .text = "ka", .cursor_begin = -1, .cursor_end = -1 } });
    onTextInput(method, .{ .done = .{ .serial = 0 } });
    const composing = try display_test.expectEvent(&platform, window, .preedit);
    try std.testing.expectEqual(null, composing.cursor);
    // What arrives without a done is dropped with the focus.
    onTextInput(method, .{ .commit_string = .{ .text = "lost" } });
    onTextInput(method, .{ .leave = .{ .surface = window.wl_surface } });
    try std.testing.expectEqualStrings("", (try display_test.expectEvent(&platform, window, .preedit)).text);
    onTextInput(method, .{ .done = .{ .serial = 0 } });
    try display_test.expectNoEvent(&platform, window, .commit);
}

test "an input method on no window of this client reports nothing" {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "elsewhere" });
    defer platform.closeWindow(window);
    _ = try display_test.expectEvent(&platform, window, .resize);
    const method = &platform.connection.input_method;

    onTextInput(method, .{ .enter = .{ .surface = null } });
    onTextInput(method, .{ .commit_string = .{ .text = "nowhere" } });
    onTextInput(method, .{ .done = .{ .serial = 0 } });
    try display_test.expectNoEvent(&platform, window, .commit);

    // A window that closes takes the input method's focus with it.
    onTextInput(method, .{ .enter = .{ .surface = window.wl_surface } });
    const closing = try platform.openWindow(.{ .title = "closing" });
    onTextInput(method, .{ .enter = .{ .surface = closing.wl_surface } });
    platform.closeWindow(closing);
    try std.testing.expectEqual(null, method.focus);
}
