//! The pop-up windows of one window: an anchored element that the window's
//! `Layer` made a pop-up shows in a surface of its own, which the platform
//! opens with `openPopup`. Each pop-up stays at one address, since a
//! renderer may keep a pointer to the scene it drew.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const backend = @import("../backend.zig");
const input = @import("../input.zig");
const scene = @import("../scene.zig");
const Tape = @import("../Tape.zig");
const Core = @import("../Window.zig");
const LastDrawn = @import("LastDrawn.zig");
const Layer = @import("Layer.zig");
const Under = @import("Under.zig");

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
        /// The segments that the window's scene keeps for `Under`, one for each
        /// pop-up that was open at once and filtered what is under it.
        segments: std.ArrayList(u32) = .empty,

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
            /// The generations of the segments that it last drew, added up.
            generations: u64 = 0,
            /// What the window shows through it.
            under: Under = .empty,
            last: LastDrawn = .empty,
        };

        const Pace = enum {
            ready,
            /// It asked for a frame and the platform has not said.
            waiting,
            /// As `waiting`, where the present of its last frame asks.
            presenting,
        };

        pub fn deinit(popups: *Self, gpa: Allocator, platform: *Platform) void {
            for (popups.list.items) |entry| close(gpa, platform, entry);
            popups.list.deinit(gpa);
            popups.segments.deinit(gpa);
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
            } else for (popups.list.items) |entry| {
                // Looks change records with no frame of the window's core.
                if (entry.generations != sumGenerations(&core.scene, entry.drawn.items.items)) entry.needs_draw = true;
            }
            // A video moves on with no frame of the window's core.
            if (core.scene.videos.has_moved) for (popups.list.items) |entry| {
                entry.needs_draw = true;
            };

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
                // The pop-up's renderer has none of the texels the others have,
                // and the atlas keeps none of them.
                content.text.atlas.clear();
                core.is_stale = true;
                popups.list.appendAssumeCapacity(entry);
            }
            core.overlays.keeps_uploads = popups.list.items.len != 0;

            for (popups.list.items) |entry| try popups.draw(gpa, io, core, contexts, entry);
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
                        entry.last.forget();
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

        /// Draws what of the pop-up of `entry` changed since it last drew, when
        /// the platform has placed it and takes a frame, and nothing where
        /// nothing did.
        fn draw(popups: *Self, gpa: Allocator, io: Io, core: *Core, contexts: *Content.RendererContext, entry: *Entry) !void {
            if (!entry.is_placed) return;
            var must_draw = false;
            if (entry.renderer) |*renderer| {
                if (entry.pace == .presenting and backend.takeMissedPresent(renderer)) {
                    // Nothing it was to commit reached the surface.
                    entry.popup.requestFrame();
                    entry.pace = .waiting;
                    entry.last.forget();
                    entry.needs_draw = true;
                }
                must_draw = backend.needsRedraw(renderer);
            }
            if (entry.pace != .ready or !(entry.needs_draw or must_draw)) return;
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
            const backdrop = Under.Backdrop.of(core, open, run);
            if (backdrop != null) try popups.readyUnder(gpa, &core.scene, &entry.under) else entry.under.segment = Under.none;
            var drawn = core.scene;
            drawn.viewport = entry.popup.size();
            drawn.background = .transparent;
            drawn.has_damage = false;
            drawn.arrangement = 0;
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
            const top: scene.Top = .{ .segment = core.views.items(.segment)[open.view], .run = run, .offset = .{ .x = open.origin.x - at.x, .y = open.origin.y - at.y } };
            try drawn.top_layer.append(gpa, top);
            entry.drawn = drawn;
            const is_filtered = if (backdrop) |found| try entry.under.compose(gpa, &core.scene, &entry.drawn, found, top, at) else false;
            {
                defer handBack(&core.scene, &entry.drawn);
                try scene.composeTop(&entry.drawn, gpa, false);
            }
            // The element's own filter would filter once more what the pop-up
            // drew filtered.
            const filters = if (backdrop) |found| found.group.backdrop_filter else &.{};
            if (is_filtered) backdrop.?.group.backdrop_filter = &.{};
            defer if (backdrop) |found| {
                found.group.backdrop_filter = filters;
            };
            errdefer {
                entry.last.forget();
                entry.needs_draw = true;
            }
            try entry.last.damage(gpa, &entry.drawn, core.atlas_generation);
            entry.needs_draw = false;
            entry.generations = sumGenerations(&core.scene, entry.drawn.items.items);
            // Texels that nothing here draws go to the renderer all the same.
            if (entry.drawn.damage.isEmpty() and entry.uploads.items.len == 0 and !must_draw) {
                if (core.scene.videos.has_moved) backend.releaseVideos(&entry.renderer.?);
                return;
            }
            const is_on_present = backend.requestFrameOnPresent(entry.popup);
            try entry.renderer.?.draw(&entry.drawn);
            entry.uploads = entry.drawn.uploads;
            entry.upload_bytes = entry.drawn.upload_bytes;
            entry.uploads.clearRetainingCapacity();
            entry.upload_bytes.clearRetainingCapacity();
            entry.pace = if (is_on_present and backend.takePresent(&entry.renderer.?)) .presenting else .waiting;
            if (entry.pace == .waiting) entry.popup.requestFrame();
        }

        /// Gives `under` a segment of `window` that no other pop-up has.
        fn readyUnder(popups: *Self, gpa: Allocator, window: *scene.Scene, under: *Under) Allocator.Error!void {
            if (under.segment == Under.none) under.segment = for (popups.segments.items) |segment| {
                const is_taken = for (popups.list.items) |entry| {
                    if (entry.under.segment == segment) break true;
                } else false;
                if (!is_taken) break segment;
            } else added: {
                try popups.segments.ensureUnusedCapacity(gpa, 1);
                const segment = try window.addSegment(gpa);
                popups.segments.appendAssumeCapacity(segment);
                break :added segment;
            };
            if (window.effects.items.len <= under.segment) try scene.growEffects(window, gpa, under.segment);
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
            entry.under.deinit(gpa);
            entry.last.deinit(gpa);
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

/// Gives `window` the lists that it shares with `drawn`, a pop-up's scene, which
/// may have moved them to add to them.
fn handBack(window: *scene.Scene, drawn: *const scene.Scene) void {
    inline for (.{ "segments", "drawn", "spatial", "effects", "contours", "inserted", "extras" }) |name| @field(window, name) = @field(drawn, name);
}

/// The generations of the segments that `items` draw, added up, which each
/// change of one moves on.
fn sumGenerations(window: *const scene.Scene, items: []const scene.DrawItem) u64 {
    var sum: u64 = 0;
    for (items) |item| sum += window.segments.items[item.segment].generation;
    return sum;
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
