//! The pop-up windows of one window: an anchored element that the window's
//! `Layer` made a pop-up shows in a surface of its own, which the platform
//! opens with `openPopup` and places past the window's edges where it must,
//! and which a renderer of its own draws.
//!
//! A pop-up draws the element's run of its view's segment, which paint
//! already wrote for the top layer, with the window's segments and no copy
//! of them: its scene takes the window's scene and puts its own lists of
//! placements, items and uploads in place of the window's, as
//! `std.heap.ArenaAllocator.State` hands out its own memory behind the
//! interface of another. The texels of an atlas reach a renderer once, in
//! the frame that adds them, so the first pop-up of a window starts the
//! window's atlas over, which paints every text again and uploads every
//! glyph, and from then on each pop-up takes a copy of the uploads of each
//! frame of the window.
//!
//! The app keeps one `Popups` in each window and hands it each event of a
//! pop-up's id, which say when the platform placed the pop-up, when it
//! takes a frame, and when the system took it away, which dismisses the
//! element as a press outside it does. A backend whose platform opens no
//! pop-ups gets a `Popups` that does nothing, and its windows show every
//! anchored element inside them.
//!
//! Each pop-up lives on the heap, at one address, because a renderer may
//! keep a pointer to the scene it drew, as the testing renderer does.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const backend = @import("../backend.zig");
const input = @import("../input.zig");
const scene = @import("../scene.zig");
const Tape = @import("../Tape.zig");
const Core = @import("../Window.zig");
const Layer = @import("Layer.zig");

/// The pop-ups of a window of `Backend`.
pub fn Popups(comptime Backend: type) type {
    if (!backend.hasPopups(Backend.Platform)) return None(Backend);
    return struct {
        const Self = @This();
        const Platform = Backend.Platform;
        const Content = Core.Window(Backend);
        const Renderer = Backend.Renderer;

        list: std.ArrayList(*Entry) = .empty,
        /// The frame of the window that the pop-ups last drew after.
        frame: u32 = 0,

        pub const empty: Self = .{};

        const Entry = struct {
            /// The open element it shows.
            view_key: Tape.Key,
            key: Tape.Key,
            popup: *Platform.Popup,
            /// Made once the platform has placed the pop-up.
            renderer: ?Renderer = null,
            /// What it draws: the window's scene, with its own lists.
            drawn: scene.Scene = .empty,
            /// The atlas texels that the renderer has not had yet.
            uploads: std.ArrayList(scene.AtlasUpload) = .empty,
            upload_bytes: std.ArrayList(u8) = .empty,
            is_placed: bool = false,
            pace: Pace = .ready,
            needs_draw: bool = true,
        };

        const Pace = enum {
            ready,
            /// It asked for a frame and the platform has not said.
            waiting,
        };

        pub fn deinit(popups: *Self, gpa: Allocator, platform: *Platform) void {
            for (popups.list.items) |entry| close(gpa, platform, entry);
            popups.list.deinit(gpa);
            popups.* = undefined;
        }

        /// After the window's turn of drawing: hands each pop-up the atlas
        /// texels that its frames added, opens a pop-up for each element
        /// that became one and closes each whose element closed or fits
        /// again, and draws each one that the platform has placed and that
        /// has something new to show.
        pub fn update(
            popups: *Self,
            gpa: Allocator,
            io: Io,
            platform: *Platform,
            parent: *Platform.Window,
            content: *Content,
            contexts: *Content.RendererContext,
        ) !void {
            const core = &content.core;
            if (popups.list.items.len == 0 and !hasPopupEntry(core)) return;
            try popups.takeUploads(gpa, core);
            if (core.frame != popups.frame) {
                popups.frame = core.frame;
                for (popups.list.items) |entry| entry.needs_draw = true;
            }

            var i = popups.list.items.len;
            while (i != 0) {
                i -= 1;
                const entry = popups.list.items[i];
                const open = findOpen(core, entry.view_key, entry.key);
                if (open != null and open.?.is_popup) continue;
                close(gpa, platform, entry);
                _ = popups.list.orderedRemove(i);
            }
            for (core.overlays.open.items) |open| {
                if (!open.is_popup or popups.find(open.view_key, open.key) != null) continue;
                const placement = Layer.popupPlacement(core, open) orelse continue;
                try popups.list.ensureUnusedCapacity(gpa, 1);
                const entry = try gpa.create(Entry);
                errdefer gpa.destroy(entry);
                entry.* = .{ .view_key = open.view_key, .key = open.key, .popup = try platform.openPopup(parent, placement) };
                if (popups.list.items.len == 0) {
                    // The pop-up's renderer has none of the texels the
                    // window's has, and the atlas keeps none of them.
                    content.text.atlas.clear();
                    core.is_stale = true;
                }
                popups.list.appendAssumeCapacity(entry);
            }
            core.overlays.keeps_uploads = popups.list.items.len != 0;

            for (popups.list.items) |entry| try draw(gpa, io, core, contexts, entry);
        }

        /// Takes `envelope` when it names one of the pop-ups, and returns
        /// whether it did.
        pub fn deliver(popups: *Self, content: *Content, envelope: input.Envelope) !bool {
            for (popups.list.items) |entry| {
                if (entry.popup.id() != envelope.window) continue;
                switch (envelope.event) {
                    .resize => {
                        entry.is_placed = true;
                        entry.needs_draw = true;
                        Layer.setPopupAt(&content.core, entry.view_key, entry.key, entry.popup.position());
                        if (entry.renderer) |*renderer| try renderer.resize(deviceSize(entry.popup));
                    },
                    .frame_ready => entry.pace = .ready,
                    .close_requested => try Layer.dismissPopup(&content.core, entry.view_key, entry.key),
                    else => {},
                }
                return true;
            }
            return false;
        }

        /// Hands each pop-up a copy of the texels that the window's frames
        /// added to an atlas since the last call, and empties the window's
        /// list, which the window keeps for them while it has pop-ups.
        fn takeUploads(popups: *Self, gpa: Allocator, core: *Core) Allocator.Error!void {
            const uploads = &core.scene.uploads;
            const bytes = &core.scene.upload_bytes;
            if (uploads.items.len == 0) return;
            defer {
                uploads.clearRetainingCapacity();
                bytes.clearRetainingCapacity();
            }
            for (popups.list.items) |entry| {
                const start: u32 = @intCast(entry.upload_bytes.items.len);
                try entry.uploads.ensureUnusedCapacity(gpa, uploads.items.len);
                try entry.upload_bytes.appendSlice(gpa, bytes.items);
                for (uploads.items) |upload| {
                    var moved = upload;
                    moved.start += start;
                    entry.uploads.appendAssumeCapacity(moved);
                }
                entry.needs_draw = true;
            }
        }

        fn find(popups: *const Self, view_key: Tape.Key, key: Tape.Key) ?*Entry {
            for (popups.list.items) |entry| {
                if (entry.view_key == view_key and entry.key == key) return entry;
            }
            return null;
        }

        /// Draws the pop-up of `entry` when the platform has placed it,
        /// takes a frame, and something changed since it last drew.
        fn draw(gpa: Allocator, io: Io, core: *Core, contexts: *Content.RendererContext, entry: *Entry) !void {
            if (!entry.is_placed or entry.pace != .ready or !entry.needs_draw) return;
            const open = findOpen(core, entry.view_key, entry.key) orelse return;
            const run = topRun(core, open) orelse return;
            if (entry.renderer == null) {
                const surface = entry.popup.surface();
                entry.renderer = if (Content.RendererContext == void)
                    try .init(gpa, io, surface, deviceSize(entry.popup))
                else
                    try .init(gpa, io, contexts, surface, deviceSize(entry.popup));
            }
            const at = entry.popup.position();
            var drawn = core.scene;
            drawn.viewport = entry.popup.size();
            drawn.background = .transparent;
            drawn.has_damage = false;
            drawn.placements = entry.drawn.placements;
            drawn.items = entry.drawn.items;
            drawn.top_layer = entry.drawn.top_layer;
            drawn.curves = entry.drawn.curves;
            drawn.placement_curves = entry.drawn.placement_curves;
            drawn.uploads = entry.uploads;
            drawn.upload_bytes = entry.upload_bytes;
            drawn.placements.clearRetainingCapacity();
            drawn.items.clearRetainingCapacity();
            drawn.top_layer.clearRetainingCapacity();
            drawn.curves.clearRetainingCapacity();
            drawn.placement_curves.clearRetainingCapacity();
            drawn.damage.clear();
            drawn.damageAll();
            try drawn.top_layer.append(gpa, .{ .segment = core.views.items(.segment)[open.view], .run = run, .offset = .{ .x = open.origin.x - at.x, .y = open.origin.y - at.y } });
            entry.drawn = drawn;
            try scene.composeTop(&entry.drawn, gpa, false);
            const is_on_present = backend.requestFrameOnPresent(entry.popup);
            try entry.renderer.?.draw(&entry.drawn);
            entry.uploads = entry.drawn.uploads;
            entry.upload_bytes = entry.drawn.upload_bytes;
            entry.uploads.clearRetainingCapacity();
            entry.upload_bytes.clearRetainingCapacity();
            entry.needs_draw = false;
            if (!(is_on_present and backend.takePresent(&entry.renderer.?))) entry.popup.requestFrame();
            entry.pace = .waiting;
        }

        fn close(gpa: Allocator, platform: *Platform, entry: *Entry) void {
            // The renderer draws on the pop-up's surface, so it goes first.
            if (entry.renderer) |*renderer| renderer.deinit();
            platform.closePopup(entry.popup);
            entry.drawn.placements.deinit(gpa);
            entry.drawn.items.deinit(gpa);
            entry.drawn.top_layer.deinit(gpa);
            entry.drawn.curves.deinit(gpa);
            entry.drawn.placement_curves.deinit(gpa);
            entry.uploads.deinit(gpa);
            entry.upload_bytes.deinit(gpa);
            gpa.destroy(entry);
        }

        fn deviceSize(popup: *const Platform.Popup) [2]u32 {
            const size = popup.size();
            const ratio = popup.scale();
            const w: u32 = @round(size.w * ratio);
            const h: u32 = @round(size.h * ratio);
            return .{ @max(1, w), @max(1, h) };
        }
    };
}

/// The pop-ups of a window whose platform opens none: nothing.
fn None(comptime Backend: type) type {
    return struct {
        const Self = @This();
        const Content = Core.Window(Backend);

        pub const empty: Self = .{};

        pub fn deinit(popups: *Self, gpa: Allocator, platform: *Backend.Platform) void {
            _ = gpa;
            _ = platform;
            popups.* = undefined;
        }

        pub fn update(popups: *Self, gpa: Allocator, io: Io, platform: *Backend.Platform, parent: *Backend.Platform.Window, content: *Content, contexts: *Content.RendererContext) !void {
            _ = .{ popups, gpa, io, platform, parent, content, contexts };
        }

        pub fn deliver(popups: *Self, content: *Content, envelope: input.Envelope) !bool {
            _ = .{ popups, content, envelope };
            return false;
        }
    };
}

/// Whether an open element of the window is a pop-up.
fn hasPopupEntry(core: *const Core) bool {
    for (core.overlays.open.items) |open| {
        if (open.is_popup) return true;
    }
    return false;
}

fn findOpen(core: *const Core, view_key: Tape.Key, key: Tape.Key) ?Layer.Open {
    for (core.overlays.open.items) |open| {
        if (open.view_key == view_key and open.key == key) return open;
    }
    return null;
}

/// The run of its view's segment that paint wrote for the element of
/// `open`, or null before paint wrote one.
fn topRun(core: *const Core, open: Layer.Open) ?u32 {
    if (!open.isPlaced(core)) return null;
    const scratch = core.views.items(.tape)[open.view].positionScratch() orelse return null;
    for (scratch.tops.items) |top| {
        if (top.node == open.node) return top.run;
    }
    return null;
}
