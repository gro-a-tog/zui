//! A platform with no display. It hands out windows that are only a size
//! and a scale. Its one source of events is a clipboard of its own: a paste
//! that a window asks for comes back from the next `wait`, with the text
//! that the last `copy` put on that selection.
//!
//! The platform is a handle and may be moved, so the clipboard that its
//! windows point at lives on the heap, as the Wayland platform's connection
//! does.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const backend = @import("../backend.zig");
const geometry = @import("../geometry.zig");
const input = @import("../input.zig");
const Platform = @This();

gpa: Allocator,
/// How many windows it has opened, which numbers the next one.
opened: u32 = 0,
clipboard: *Clipboard,

pub const Options = struct {};

/// What `copy` put on each selection, and the pastes that wait for `wait`.
pub const Clipboard = struct {
    selections: std.EnumArray(input.Selection, std.ArrayList(u8)) = .initFill(.empty),
    /// The pastes asked for, oldest first.
    requests: std.ArrayList(Request) = .empty,
    /// The text of the pastes the last `wait` handed out, which their events
    /// point into until the next one.
    handed: std.ArrayList(u8) = .empty,

    pub const Request = struct { window: input.WindowId, selection: input.Selection };

    fn deinit(clipboard: *Clipboard, gpa: Allocator) void {
        for (&clipboard.selections.values) |*text| text.deinit(gpa);
        clipboard.requests.deinit(gpa);
        clipboard.handed.deinit(gpa);
    }
};

pub const Window = struct {
    number: input.WindowId,
    logical_size: geometry.Size,
    /// The shape the last `setCursor` gave the pointer.
    cursor: backend.Cursor = .default,
    gpa: Allocator,
    clipboard: *Clipboard,
    /// What the last `setTextInput` asked for. Null while the input method
    /// is off.
    text_input: ?input.TextInput = null,

    pub fn id(window: *const Window) input.WindowId {
        return window.number;
    }

    pub fn size(window: *const Window) geometry.Size {
        return window.logical_size;
    }

    pub fn scale(window: *const Window) f32 {
        _ = window;
        return 1;
    }

    pub fn surface(window: *Window) backend.Surface {
        _ = window;
        return .headless;
    }

    pub fn requestFrame(window: *Window) void {
        _ = window;
    }

    pub fn wake(window: *Window) void {
        _ = window;
    }

    pub fn setCursor(window: *Window, shape: backend.Cursor) void {
        window.cursor = shape;
    }

    /// Puts a copy of `text` on `selection`.
    pub fn copy(window: *Window, selection: input.Selection, text: []const u8) Allocator.Error!void {
        const kept = window.clipboard.selections.getPtr(selection);
        kept.clearRetainingCapacity();
        try kept.appendSlice(window.gpa, text);
    }

    /// Asks for the text on `selection`. The next `wait` reports it.
    pub fn requestPaste(window: *Window, selection: input.Selection) void {
        // A paste that finds no room is dropped, as one whose source went
        // away is on a real platform.
        window.clipboard.requests.append(window.gpa, .{ .window = window.number, .selection = selection }) catch {};
    }

    pub fn setTextInput(window: *Window, text_input: ?input.TextInput) void {
        window.text_input = text_input;
    }
};

pub fn init(gpa: Allocator, io: Io, options: Options) Allocator.Error!Platform {
    _ = io;
    _ = options;
    const clipboard = try gpa.create(Clipboard);
    clipboard.* = .{};
    return .{ .gpa = gpa, .clipboard = clipboard };
}

pub fn deinit(platform: *Platform) void {
    platform.clipboard.deinit(platform.gpa);
    platform.gpa.destroy(platform.clipboard);
    platform.* = undefined;
}

pub fn openWindow(platform: *Platform, options: backend.WindowOptions) !*Window {
    const window = try platform.gpa.create(Window);
    window.* = .{
        .number = @fromBackingInt(platform.opened),
        .logical_size = options.size,
        .gpa = platform.gpa,
        .clipboard = platform.clipboard,
    };
    platform.opened += 1;
    return window;
}

pub fn closeWindow(platform: *Platform, window: *Window) void {
    // No event may name a window after it closed.
    const requests = &platform.clipboard.requests;
    var i: usize = 0;
    while (i < requests.items.len) {
        if (requests.items[i].window == window.number) {
            _ = requests.orderedRemove(i);
        } else {
            i += 1;
        }
    }
    platform.gpa.destroy(window);
}

/// Reports the pastes asked for since the last call, oldest first, and
/// never sleeps. The text of each is good until the next call.
pub fn wait(platform: *Platform, timeout: Io.Timeout, out: []input.Envelope) Allocator.Error!usize {
    _ = timeout;
    const clipboard = platform.clipboard;
    const count = @min(out.len, clipboard.requests.items.len);
    const requests = clipboard.requests.items[0..count];
    // The events point into `handed`, which must not move once they do.
    var total: usize = 0;
    for (requests) |request| total += clipboard.selections.getPtrConst(request.selection).items.len;
    clipboard.handed.clearRetainingCapacity();
    try clipboard.handed.ensureTotalCapacity(platform.gpa, total);
    for (requests, out[0..count]) |request, *envelope| {
        const start = clipboard.handed.items.len;
        clipboard.handed.appendSliceAssumeCapacity(clipboard.selections.getPtrConst(request.selection).items);
        envelope.* = .{ .window = request.window, .event = .{ .paste = .{
            .selection = request.selection,
            .text = clipboard.handed.items[start..],
        } } };
    }
    clipboard.requests.replaceRangeAssumeCapacity(0, count, &.{});
    return count;
}

test Platform {
    var platform: Platform = try .init(std.testing.allocator, std.testing.io, .{});
    defer platform.deinit();
    const window = try platform.openWindow(.{ .size = .{ .w = 320, .h = 200 } });
    defer platform.closeWindow(window);
    try std.testing.expectEqual(geometry.Size{ .w = 320, .h = 200 }, window.size());
    try std.testing.expectEqual(.headless, std.meta.activeTag(window.surface()));
    var events: [4]input.Envelope = undefined;
    try std.testing.expectEqual(0, try platform.wait(.none, &events));
}

test "a paste brings what the last copy put on its selection" {
    var platform: Platform = try .init(std.testing.allocator, std.testing.io, .{});
    defer platform.deinit();
    const first = try platform.openWindow(.{});
    defer platform.closeWindow(first);
    const second = try platform.openWindow(.{});
    defer platform.closeWindow(second);

    try first.copy(.clipboard, "old");
    try first.copy(.clipboard, "copied");
    try first.copy(.primary, "selected");
    second.requestPaste(.clipboard);
    second.requestPaste(.primary);
    first.requestPaste(.clipboard);
    // A copy before the `wait` that answers a paste is what the paste gets.
    try second.copy(.clipboard, "newer");

    var events: [2]input.Envelope = undefined;
    try std.testing.expectEqual(2, try platform.wait(.none, &events));
    try std.testing.expectEqual(second.id(), events[0].window);
    try std.testing.expectEqual(.clipboard, events[0].event.paste.selection);
    try std.testing.expectEqualStrings("newer", events[0].event.paste.text);
    try std.testing.expectEqualStrings("selected", events[1].event.paste.text);
    // What did not fit comes from the next call.
    try std.testing.expectEqual(1, try platform.wait(.none, &events));
    try std.testing.expectEqual(first.id(), events[0].window);
    try std.testing.expectEqualStrings("newer", events[0].event.paste.text);
    try std.testing.expectEqual(0, try platform.wait(.none, &events));
}

test "an empty selection pastes empty text, and a closed window gets nothing" {
    var platform: Platform = try .init(std.testing.allocator, std.testing.io, .{});
    defer platform.deinit();
    const window = try platform.openWindow(.{});
    defer platform.closeWindow(window);
    const closing = try platform.openWindow(.{});
    closing.requestPaste(.clipboard);
    platform.closeWindow(closing);
    window.requestPaste(.primary);

    var events: [4]input.Envelope = undefined;
    try std.testing.expectEqual(1, try platform.wait(.none, &events));
    try std.testing.expectEqual(window.id(), events[0].window);
    try std.testing.expectEqualStrings("", events[0].event.paste.text);
}
