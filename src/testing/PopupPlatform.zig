//! A platform with no display that opens pop-up windows. A test says where a
//! pop-up went and when, with the events it lists in `wakes`.

const PopupPlatform = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const backend = @import("../backend.zig");
const geometry = @import("../geometry.zig");
const input = @import("../input.zig");
const Point = geometry.Point;

gpa: Allocator,
options: Options,
/// The wakes still to come. Each is the events one `wait` returns.
wakes: []const []const input.Envelope = &.{},
/// What numbers the next window or pop-up.
next_id: u32 = 0,
/// The pop-ups open now.
popups: std.ArrayList(*Popup) = .empty,
closed_popups: u32 = 0,

pub const Options = struct {
    /// The device pixels in a logical one, of every window and pop-up.
    scale: f32 = 1,
};

pub const Window = struct {
    number: input.WindowId,
    logical_size: geometry.Size,
    pixel_ratio: f32,

    pub fn id(window: *const Window) input.WindowId {
        return window.number;
    }

    pub fn size(window: *const Window) geometry.Size {
        return window.logical_size;
    }

    pub fn scale(window: *const Window) f32 {
        return window.pixel_ratio;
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
        _ = window;
        _ = shape;
    }

    pub fn copy(window: *Window, selection: input.Selection, text: []const u8) Allocator.Error!void {
        _ = .{ window, selection, text };
    }

    pub fn requestPaste(window: *Window, selection: input.Selection) void {
        _ = .{ window, selection };
    }

    pub fn setTextInput(window: *Window, text_input: ?input.TextInput) void {
        _ = .{ window, text_input };
    }
};

pub const Popup = struct {
    number: input.WindowId,
    placement: backend.PopupPlacement,
    /// Where the platform put it, which a test sets.
    at: Point,
    pixel_ratio: f32,
    frame_requests: u32 = 0,
    /// How many of its frames were asked to bring the request.
    present_requests: u32 = 0,

    pub fn id(popup: *const Popup) input.WindowId {
        return popup.number;
    }

    pub fn size(popup: *const Popup) geometry.Size {
        const outset = popup.placement.outset;
        return .{ .w = popup.placement.size.w + outset.left + outset.right, .h = popup.placement.size.h + outset.top + outset.bottom };
    }

    pub fn setOutset(popup: *Popup, outset: geometry.Edges) void {
        popup.placement.outset = outset;
    }

    pub fn scale(popup: *const Popup) f32 {
        return popup.pixel_ratio;
    }

    pub fn position(popup: *const Popup) Point {
        return popup.at;
    }

    pub fn surface(popup: *Popup) backend.Surface {
        _ = popup;
        return .headless;
    }

    pub fn requestFrame(popup: *Popup) void {
        popup.frame_requests += 1;
    }

    pub fn requestFrameOnPresent(popup: *Popup) void {
        popup.present_requests += 1;
    }
};

pub fn init(gpa: Allocator, io: Io, options: Options) error{}!PopupPlatform {
    _ = io;
    return .{ .gpa = gpa, .options = options };
}

pub fn deinit(platform: *PopupPlatform) void {
    std.safety.assert(platform.popups.items.len == 0);
    platform.popups.deinit(platform.gpa);
    platform.* = undefined;
}

pub fn openWindow(platform: *PopupPlatform, options: backend.WindowOptions) Allocator.Error!*Window {
    const window = try platform.gpa.create(Window);
    window.* = .{ .number = @fromBackingInt(platform.next_id), .logical_size = options.size, .pixel_ratio = platform.options.scale };
    platform.next_id += 1;
    return window;
}

pub fn closeWindow(platform: *PopupPlatform, window: *Window) void {
    platform.gpa.destroy(window);
}

pub fn wait(platform: *PopupPlatform, timeout: Io.Timeout, out: []input.Envelope) error{}!usize {
    _ = timeout;
    if (platform.wakes.len == 0) return 0;
    const events = platform.wakes[0];
    platform.wakes = platform.wakes[1..];
    @memcpy(out[0..events.len], events);
    return events.len;
}

pub fn openPopup(platform: *PopupPlatform, parent: *Window, placement: backend.PopupPlacement) Allocator.Error!*Popup {
    _ = parent;
    try platform.popups.ensureUnusedCapacity(platform.gpa, 1);
    const popup = try platform.gpa.create(Popup);
    popup.* = .{
        .number = @fromBackingInt(platform.next_id),
        .placement = placement,
        .at = .{ .x = placement.anchor.x, .y = placement.anchor.y + placement.anchor.h + placement.gap },
        .pixel_ratio = platform.options.scale,
    };
    platform.next_id += 1;
    platform.popups.appendAssumeCapacity(popup);
    return popup;
}

pub fn closePopup(platform: *PopupPlatform, popup: *Popup) void {
    const index = std.mem.findScalar(*Popup, platform.popups.items, popup).?;
    _ = platform.popups.orderedRemove(index);
    platform.closed_popups += 1;
    platform.gpa.destroy(popup);
}
