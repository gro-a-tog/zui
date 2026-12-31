//! The top layer of a window: the anchored elements its views declare, in
//! the order they opened, which draw above every view and which the pointer
//! reaches first. An element opens when a body first declares it anchored
//! and closes when its view no longer declares it, so zui keeps no state of
//! the app's.

const std = @import("std");
const Allocator = std.mem.Allocator;
const event_pass = @import("../event_pass.zig");
const focus = @import("../focus.zig");
const geometry = @import("../geometry.zig");
const hit = @import("../hit.zig");
const input = @import("../input.zig");
const position = @import("../layout/position.zig");
const css_anchor = @import("../layout/anchor.zig");
const Pointer = @import("../Pointer.zig");
const scene = @import("../scene.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const Core = @import("../Window.zig");
const anchor = @import("anchor.zig");
const dialog = @import("../dialog.zig");
const tooltip = @import("tooltip.zig");
const Point = geometry.Point;
const Rect = geometry.Rect;
const Layer = @This();

/// The anchored elements that are open, in the order they opened.
open: std.ArrayList(Open) = .empty,
/// The anchored elements that bodies declared since the last `sync`.
declared: std.ArrayList(Declared) = .empty,
/// The element that the event pass under way dismisses, which
/// `Ui.wasDismissed` names, or null.
dismissing: ?Tape.Key = null,
/// An element a body asked to pop out before it first opened, which the
/// next `sync` gives the wish when it opens it.
pending_popup: ?Pointer.Ref = null,
/// Whether `sync` has anything to do: a body declared an anchored element
/// since, or one is open.
is_active: bool = false,
/// Whether a body declared the backdrop of a modal dialog since the last
/// `sync`, or one is open, so that matching gives a view the rules of
/// `::backdrop`.
has_backdrop: bool = false,
/// Whether the window's platform opens pop-up windows, which the app says.
has_popups: bool = false,
/// Whether a frame leaves the atlas texels it added in the scene, for the
/// app's `Popups` to hand its pop-ups' renderers, which empties them.
keeps_uploads: bool = false,
/// The tooltips that bodies ask for, which src/overlay/tooltip.zig shows
/// and hides.
tooltips: tooltip.Store = .empty,
/// The questions that bodies ask, which src/dialog.zig shows.
dialogs: dialog.Store = .empty,

pub const empty: Layer = .{};

pub fn deinit(layer: *Layer, gpa: Allocator) void {
    layer.open.deinit(gpa);
    layer.declared.deinit(gpa);
    layer.tooltips.deinit(gpa);
    layer.dialogs.deinit(gpa);
    layer.* = undefined;
}

/// An open anchored element.
pub const Open = struct {
    /// The view that declares it, and its own key, which find it again in
    /// each frame.
    view_key: Tape.Key,
    key: Tape.Key,
    /// Found again by each `sync`: the view's row, the element's node in
    /// its tape, and what it is anchored to.
    view: u32,
    node: u32,
    anchored: style.Anchor,
    dismiss: style.Dismiss,
    /// Whether the next `sync` gives its first focusable element the focus,
    /// or the element its `modal` names.
    wants_focus: bool,
    /// What makes it modal, or null for an element that is not.
    modal: ?Modal = null,
    /// The element that had the focus when it opened, which takes it back
    /// once it closes.
    focus_before: ?Pointer.Ref,
    /// Where its view's origin is in the window, by the last `sync`.
    origin: Point = .{},
    /// Its top run in `scene.top_layer` at the last `compose`, or null.
    top: ?u32 = null,
    /// Whether its body asked for a pop-up window with `Ui.popOut`.
    wants_popup: bool = false,
    /// Whether it shows in a pop-up window, by the last `sync`.
    is_popup: bool = false,
    /// Where the system put its pop-up window, in the window's logical
    /// pixels, or null before it said.
    popup_at: ?Point = null,
    /// What of the window it covered when it was last composed, and its
    /// segment's generation then, which tell what to add to the damage.
    covered: Rect = .{},
    generation: u32 = 0,

    /// Whether it names an element that the last layout placed: its view
    /// is mounted in the row it names and has the element there. A view
    /// that waits for its layout between frames, after a restyle, still
    /// holds the rectangle the last layout gave the element, which is where
    /// the screen shows it, so a press outside that rectangle dismisses it.
    pub fn isPlaced(entry: Open, core: *const Core) bool {
        const views = core.views.slice();
        if (entry.view >= views.len or views.items(.key)[entry.view] != entry.view_key) return false;
        const keys = views.items(.tape)[entry.view].nodes.items(.key);
        return entry.node < keys.len and keys[entry.node] == entry.key;
    }

    /// Whether it shows the payload of the drag under way, which the
    /// pointer passes through.
    pub fn isPreview(entry: Open, core: *const Core) bool {
        const preview = core.pointer.payload.preview orelse return false;
        return preview.view == entry.view_key and preview.element == entry.key;
    }
};

/// An anchored element that a body declared: its view's row, its node, and
/// what it asked for.
pub const Declared = struct {
    view: u32,
    node: u32,
    dismiss: style.Dismiss,
    autofocus: bool,
    modal: ?Modal = null,
};

/// What makes an anchored element modal, as `showModal()` makes a dialog.
pub const Modal = struct {
    /// The element inside it that takes the focus when it opens, or null
    /// for the first focusable element inside it, or it where none is, as
    /// HTML's dialog focusing steps choose.
    focus: ?Tape.Key = null,
    /// What it shows, by a number its declarer counts. A new one gives
    /// `focus` the focus again, as a dialog that opens again does.
    serial: u32 = 0,
    /// Whether it is the question of src/dialog.zig, which the action
    /// `dismiss` cancels with no event pass. Any other takes `dismiss` in
    /// an event pass of its view, where `Ui.wasDismissed` names it.
    is_question: bool = false,
};

/// Makes the anchored element at node `node` of view `view`, which the
/// body that is rendering declared, modal. src/dialog.zig calls this for
/// its backdrop, and src/modal.zig for each dialog.
pub fn makeModal(core: *Core, view: u32, node: u32, modal: Modal) void {
    const found = declaredAt(core, view, node) orelse return;
    found.modal = modal;
}

/// Names the element with `key` as the one that takes the focus when the
/// modal element at node `node` of view `view` opens, which the body that
/// is rendering declared, and returns whether that element is a modal one.
/// src/modal.zig calls this for `Ui.autofocus`.
pub fn nameFocus(core: *Core, view: u32, node: u32, key: Tape.Key) bool {
    const found = declaredAt(core, view, node) orelse return false;
    const modal = &(found.modal orelse return false);
    modal.focus = key;
    return true;
}

/// The declaration of the anchored element at node `node` of view `view`
/// since the last `sync`, the last if the view rendered twice.
fn declaredAt(core: *Core, view: u32, node: u32) ?*Declared {
    const declared = core.overlays.declared.items;
    var i = declared.len;
    while (i != 0) {
        i -= 1;
        if (declared[i].view == view and declared[i].node == node) return &declared[i];
    }
    return null;
}

/// The modal element that is open, the last opened if more than one, or
/// null.
pub fn modalOf(core: *const Core) ?*const Open {
    const open = core.overlays.open.items;
    var i = open.len;
    while (i != 0) {
        i -= 1;
        if (open[i].modal != null) return &open[i];
    }
    return null;
}

/// Whether the element at `at` is the open element `entry`, or inside it.
pub fn holds(core: *const Core, entry: *const Open, at: hit.Hit) bool {
    var ancestors: hit.Ancestors = .init(core, at);
    while (ancestors.next()) |around| {
        if (around.view == entry.view and hit.keyOf(core, around) == entry.key) return true;
    }
    return false;
}

/// Notes that the body of view `view`, rendering, declared node `node`
/// anchored, with `dismiss` and `autofocus`. `Ui` calls this.
pub fn declare(core: *Core, view: u32, node: u32, dismiss: style.Dismiss, autofocus: bool) Allocator.Error!void {
    const layer = &core.overlays;
    try layer.declared.append(core.gpa, .{ .view = view, .node = node, .dismiss = dismiss, .autofocus = autofocus });
    layer.is_active = true;
}

/// Brings the open elements up to date with what the bodies declared and
/// layout placed: opens and closes elements, moves each where
/// `anchor.place` puts it, and gives the focus to the first focusable
/// element of each that opened with `autofocus`. `Window` calls this before
/// it paints, while `is_active` holds.
pub fn sync(core: *Core) Allocator.Error!void {
    const layer = &core.overlays;
    const views = core.views.slice();
    for (layer.declared.items) |declared| {
        // A row that a later render of the frame let go has another view.
        const view_key = views.items(.key)[declared.view];
        if (core.by_key.get(view_key) != declared.view) continue;
        const tape = &views.items(.tape)[declared.view];
        if (declared.node >= tape.nodes.len) continue;
        const key = tape.nodes.items(.key)[declared.node];
        if (layer.find(view_key, key)) |found| {
            const entry = &layer.open.items[found];
            entry.dismiss = declared.dismiss;
            if (declared.modal) |modal| if (entry.modal == null or entry.modal.?.serial != modal.serial) {
                entry.modal = modal;
                entry.wants_focus = true;
            };
            continue;
        }
        try layer.open.append(core.gpa, .{
            .view_key = view_key,
            .key = key,
            .view = declared.view,
            .node = declared.node,
            .anchored = undefined,
            .dismiss = declared.dismiss,
            .wants_focus = declared.autofocus or declared.modal != null,
            .modal = declared.modal,
            .focus_before = core.focused,
            .wants_popup = if (layer.pending_popup) |asked| asked.view == view_key and asked.element == key else false,
        });
    }
    layer.declared.clearRetainingCapacity();
    layer.pending_popup = null;

    var i = layer.open.items.len;
    while (i != 0) {
        i -= 1;
        if (!refind(core, &layer.open.items[i])) close(core, i);
    }
    for (layer.open.items) |*entry| try place(core, entry);
    for (layer.open.items) |*entry| {
        if (!entry.wants_focus) continue;
        entry.wants_focus = false;
        if (entry.modal) |modal| {
            if (modal.focus) |key| {
                focus.set(core, .{ .view = entry.view_key, .element = key });
            } else focus.set(core, firstFocusable(core, entry));
        } else if (focus.firstInside(core, entry.view, entry.node)) |first| focus.set(core, first);
    }
    layer.is_active = layer.open.items.len != 0;
    if (!layer.is_active) {
        core.scene.top_layer.clearRetainingCapacity();
        core.scene.popped.clearRetainingCapacity();
    }
    layer.has_backdrop = for (layer.open.items) |entry| {
        if (entry.anchored.is_fixed) break true;
    } else false;
}

/// The element that takes the focus when the modal element `entry` opens
/// and names none: the first focusable element inside it in declaration
/// order, or it, as HTML's dialog focusing steps take the first focusable
/// descendant and else the dialog. Null where neither takes the focus.
fn firstFocusable(core: *const Core, entry: *const Open) ?Pointer.Ref {
    const ends = core.views.items(.tape)[entry.view].nodes.items(.end);
    var child = entry.node + 1;
    while (child < ends[entry.node]) : (child = ends[child]) {
        if (focus.firstInside(core, entry.view, child)) |first| return first;
    }
    return focus.firstInside(core, entry.view, entry.node);
}

/// The element that takes the focus of one that went while a modal element
/// is open: the innermost modal element, or the first focusable element
/// inside it when it takes no focus itself. Null where no modal element is
/// open.
pub fn heirOf(core: *const Core) ?Pointer.Ref {
    const entry = modalOf(core) orelse return null;
    return focus.firstInside(core, entry.view, entry.node);
}

/// The open element with `key` in the view with `view_key`, as an index
/// into `open`.
fn find(layer: *const Layer, view_key: Tape.Key, key: Tape.Key) ?usize {
    for (layer.open.items, 0..) |entry, i| {
        if (entry.view_key == view_key and entry.key == key) return i;
    }
    return null;
}

/// Finds `entry` in its view's tape as the last render left it, and
/// returns whether it is still declared anchored there.
fn refind(core: *const Core, entry: *Open) bool {
    const view = core.by_key.get(entry.view_key) orelse return false;
    const tape = &core.views.items(.tape)[view];
    const keys = tape.nodes.items(.key);
    for (tape.declaredPositions()) |record| {
        switch (record.position) {
            .anchored => |anchored| if (keys[record.node] == entry.key) {
                entry.view = view;
                entry.node = record.node;
                entry.anchored = anchored;
                return true;
            },
            else => {},
        }
    }
    return false;
}

/// Closes open element `index`: what it covered is damaged, and when the
/// focus was inside it, it goes back to where it was when the element
/// opened, if that element is still there.
fn close(core: *Core, index: usize) void {
    const entry = core.overlays.open.orderedRemove(index);
    if (core.scene.has_damage) core.scene.damageRect(entry.covered);
    const before = entry.focus_before orelse return;
    // The element that had the focus is gone, as everything inside the
    // closed element is.
    if (core.focused) |ref| if (Pointer.locate(core, ref) != null) return;
    if (Pointer.locate(core, before) == null) return;
    focus.set(core, before);
}

/// Moves `entry` to where `anchor.place` puts it against its anchor inside
/// the window, on device pixels, and marks its view to paint when that
/// moves it. Where the window opens pop-ups and the entry asks for one or
/// fits on no side inside the window, it is a pop-up, which stands where
/// the system put it, or against its anchor as asked until the system says.
fn place(core: *Core, entry: *Open) Allocator.Error!void {
    const views = core.views.slice();
    if (views.items(.dirty)[entry.view].layout) return;
    const tape = &views.items(.tape)[entry.view];
    const nodes = tape.nodes.slice();
    const rects = nodes.items(.rect);
    const scale = core.scene.scale;
    entry.origin = hit.viewOrigin(core, entry.view);
    const size: geometry.Size = .{ .w = rects[entry.node].w, .h = rects[entry.node].h };
    const window: Rect = .{ .w = core.scene.viewport.w, .h = core.scene.viewport.h };
    // An element that stands against the window is never a pop-up.
    const at = if (entry.anchored.is_fixed) fixedAt(entry, tape, size, window) else anchoredAt(core, tape, entry, size, window);
    const by = position.wayTo(at, .{ .x = entry.origin.x + rects[entry.node].x, .y = entry.origin.y + rects[entry.node].y }, scale);
    if (by.x == 0 and by.y == 0) return;
    for (rects[entry.node..nodes.items(.end)[entry.node]]) |*rect| {
        rect.x += by.x;
        rect.y += by.y;
    }
    const marks = &views.items(.dirty)[entry.view];
    if (!marks.paint) {
        try core.repaint.append(core.gpa, entry.view);
        marks.paint = true;
    }
}

/// Where the anchored element of `entry`, of `size`, stands in `window`:
/// on the side of its anchor that keeps it inside, or where a sheet places it,
/// or over the window from its origin for a modal one, or where the system put
/// its pop-up window.
fn anchoredAt(core: *const Core, tape: *const Tape, entry: *Open, size: geometry.Size, window: Rect) Point {
    const asks_popup = entry.wants_popup and core.overlays.has_popups;
    if (entry.modal == null and !asks_popup) if (css_anchor.cornerOf(tape, entry.node, core.scene.scale)) |corner| {
        entry.is_popup = false;
        return .{ .x = entry.origin.x + corner.x, .y = entry.origin.y + corner.y };
    };
    const anchor_rect = anchorRect(core, tape, entry.*);
    const spacing = position.spacingOf(tape.positionScratch().?, tape, entry.node, window);
    // A modal element covers the window from its origin.
    var at: Point = if (entry.modal != null) .{} else anchor.placeSpaced(anchor_rect, size, entry.anchored, window, spacing);
    entry.is_popup = entry.modal == null and core.overlays.has_popups and (entry.wants_popup or !isInside(.{ .x = at.x, .y = at.y, .w = size.w, .h = size.h }, window));
    if (entry.is_popup) {
        // No bound stops the first option, the one the body asked for.
        const unbounded: Rect = .{ .x = -std.math.floatMax(f32) / 4, .y = -std.math.floatMax(f32) / 4, .w = std.math.floatMax(f32) / 2, .h = std.math.floatMax(f32) / 2 };
        const asked = anchor.placeSpaced(anchor_rect, size, entry.anchored, unbounded, spacing);
        at = entry.popup_at orelse asked;
    }
    return at;
}

fn isInside(rect: Rect, bounds: Rect) bool {
    return rect.x >= bounds.x and rect.y >= bounds.y and rect.x + rect.w <= bounds.x + bounds.w and rect.y + rect.h <= bounds.y + bounds.h;
}

/// Where the anchor of `entry` is in the window, moved by the scrolls
/// around it, since no clip moves the anchored element, or where the window
/// places it.
fn anchorRect(core: *const Core, tape: *const Tape, entry: Open) Rect {
    const anchor_node = position.anchorOf(tape, entry.node, entry.anchored);
    const moved = hit.shift(tape, anchor_node, core.scene.scale);
    const target = tape.nodes.items(.rect)[anchor_node];
    const origin = hit.pastFixed(tape, anchor_node, entry.origin);
    return .{ .x = origin.x + target.x - moved.x, .y = origin.y + target.y - moved.y, .w = target.w, .h = target.h };
}

/// Where the element of `entry`, which stands against the window and is no
/// pop-up, has its top-left corner in `window`: by its insets and margins in
/// `tape`, as CSS 2.2 §10.3.7 and §10.6.4 place a `fixed` box of `size`.
fn fixedAt(entry: *Open, tape: *const Tape, size: geometry.Size, window: Rect) Point {
    entry.is_popup = false;
    const node = entry.node;
    var inset: style.Inset = .{};
    for (tape.declaredPositions()) |record| {
        if (record.node == node) inset = position.topInset(record.inset);
    }
    var margin = position.topMargin(.{});
    var offsets: style.Lengths = .{};
    for (tape.rare_layouts.items) |*record| {
        if (record.node != node) continue;
        margin = position.topMargin(record.margin);
        if (tape.lengthsOf(record)) |lengths| offsets = lengths.*;
    }
    return .{
        .x = window.x + fixedAlong(window.w, size.w, .{
            lengthIn(inset.left, offsets.inset.left, window.w),
            lengthIn(inset.right, offsets.inset.right, window.w),
        }, .{
            lengthIn(margin.left, offsets.margin.left, window.w),
            lengthIn(margin.right, offsets.margin.right, window.w),
        }, true),
        .y = window.y + fixedAlong(window.h, size.h, .{
            lengthIn(inset.top, offsets.inset.top, window.h),
            lengthIn(inset.bottom, offsets.inset.bottom, window.h),
        }, .{
            lengthIn(margin.top, offsets.margin.top, window.w),
            lengthIn(margin.bottom, offsets.margin.bottom, window.w),
        }, false),
    };
}

/// `length` in logical pixels, where a percent is of `basis` and adds
/// `offset`, or null for `auto`.
fn lengthIn(length: style.Length, offset: f32, basis: f32) ?f32 {
    return switch (length) {
        .auto, .min_content, .max_content, .fit_content => null,
        .fixed => |value| value,
        .percent => |fraction| fraction * basis + offset,
    };
}

/// Where a `fixed` box of `size` starts along an axis of length `extent`,
/// whose leading and trailing insets and margins are null for `auto`. With
/// both insets, the `auto` margins share the room left, as CSS 2.2
/// §10.3.7 and §10.6.4 have it, which across is never below zero, and with
/// neither, it stands at the start.
fn fixedAlong(extent: f32, size: f32, insets: [2]?f32, margins: [2]?f32, is_across: bool) f32 {
    const lead = insets[0] orelse {
        const trail = insets[1] orelse return margins[0] orelse 0;
        return extent - trail - (margins[1] orelse 0) - size;
    };
    const trail = insets[1] orelse return lead + (margins[0] orelse 0);
    if (margins[0] != null) return lead + margins[0].?;
    var free = extent - lead - trail - size - (margins[1] orelse 0);
    if (is_across and free < 0) free = 0;
    return lead + if (margins[1] == null) free / 2 else free;
}

/// Where the anchored element of `entry` stands against its anchor, in the
/// window's logical pixels, as a pop-up's placement names it.
pub fn popupPlacement(core: *const Core, entry: Open) ?@import("../backend.zig").PopupPlacement {
    if (!entry.isPlaced(core)) return null;
    const tape = &core.views.items(.tape)[entry.view];
    const rects = tape.nodes.items(.rect);
    const spacing = position.spacingOf(tape.positionScratch() orelse return null, tape, entry.node, .{ .w = core.scene.viewport.w, .h = core.scene.viewport.h });
    return .{
        .anchor = anchor.spaced(anchorRect(core, tape, entry), entry.anchored, spacing),
        .size = .{ .w = rects[entry.node].w, .h = rects[entry.node].h },
        .side = entry.anchored.side,
        .alignment = entry.anchored.alignment,
        .gap = entry.anchored.gap,
    };
}

/// Where the anchored element of `entry` is now, in the window's logical
/// pixels: its top-left corner.
pub fn placedAt(core: *const Core, entry: Open) Point {
    const rect = core.views.items(.tape)[entry.view].nodes.items(.rect)[entry.node];
    return .{ .x = entry.origin.x + rect.x, .y = entry.origin.y + rect.y };
}

/// Says that the system put the pop-up of the open element with `key` in
/// the view with `view_key` at `at`, in the window's logical pixels. The
/// next `sync` moves the element there.
pub fn setPopupAt(core: *Core, view_key: Tape.Key, key: Tape.Key, at: Point) void {
    const layer = &core.overlays;
    const found = layer.find(view_key, key) orelse return;
    const entry = &layer.open.items[found];
    if (entry.popup_at) |was| if (std.meta.eql(was, at)) return;
    entry.popup_at = at;
    layer.is_active = true;
    core.is_stale = true;
}

/// Asks that the anchored element with `key` in the view with `view_key`,
/// which a body is declaring, show in a pop-up window where the platform
/// opens them. `Ui.popOut` calls this.
pub fn askPopup(core: *Core, view_key: Tape.Key, key: Tape.Key) void {
    const layer = &core.overlays;
    const found = layer.find(view_key, key) orelse {
        layer.pending_popup = .{ .view = view_key, .element = key };
        return;
    };
    layer.open.items[found].wants_popup = true;
}

/// Dismisses the open element with `key` in the view with `view_key`, as
/// a press outside it does, because the system took its pop-up away.
pub fn dismissPopup(core: *Core, view_key: Tape.Key, key: Tape.Key) Allocator.Error!void {
    const found = core.overlays.find(view_key, key) orelse return;
    const entry = core.overlays.open.items[found];
    try dismissEntry(core, entry, entry.view);
}

/// Hands the run of each open element that is no pop-up to `scene.composeTop`,
/// in the order they opened, with where its view's origin is, and adds what each covers
/// to the damage when it moved or its segment changed. `Window` calls this
/// after `scene.compose`, while an element is open.
pub fn compose(core: *Core) Allocator.Error!void {
    const views = core.views.slice();
    const tops = &core.scene.top_layer;
    tops.clearRetainingCapacity();
    core.scene.popped.clearRetainingCapacity();
    for (core.overlays.open.items) |*entry| {
        entry.top = null;
        const scratch = views.items(.tape)[entry.view].positionScratch() orelse continue;
        for (scratch.tops.items) |top| {
            if (top.node != entry.node) continue;
            if (entry.is_popup) {
                try core.scene.popped.append(core.gpa, .{ .segment = views.items(.segment)[entry.view], .run = top.run, .offset = entry.origin });
                break;
            }
            entry.top = @intCast(tops.items.len);
            var offset = entry.origin;
            if (entry.isPreview(core)) if (core.pointer.previewShift()) |shift| {
                offset.x += shift.x;
                offset.y += shift.y;
            };
            try tops.append(core.gpa, .{ .segment = views.items(.segment)[entry.view], .run = top.run, .offset = offset });
            break;
        }
    }
    if (!core.scene.has_damage) return scene.composeTop(&core.scene, core.gpa, false);
    try scene.composeTop(&core.scene, core.gpa, true);
    for (core.overlays.open.items) |*entry| {
        const top = tops.items[entry.top orelse continue];
        const covered = scene.topCovered(&core.scene, top);
        const generation = core.scene.segments.items[top.segment].generation;
        if (std.meta.eql(covered, entry.covered) and generation == entry.generation) continue;
        core.scene.damageRect(entry.covered);
        core.scene.damageRect(covered);
        entry.covered = covered;
        entry.generation = generation;
    }
}

/// A press of a pointer button at `at`: dismisses each open element that
/// asks for it and that the press does not hit, from the last opened back to
/// the first that it hits, each in an event pass of its own. Returns whether
/// it dismissed one. The press then reaches nothing, though one of the right
/// button still asks for a menu.
pub fn pressOutside(core: *Core, at: Point) Allocator.Error!bool {
    var dismissed = false;
    var i = core.overlays.open.items.len;
    while (i != 0) {
        i -= 1;
        const entry = core.overlays.open.items[i];
        if (!entry.isPlaced(core) or entry.isPreview(core)) continue;
        if (hit.isInOpen(core, entry, at)) break;
        if (entry.dismiss != .outside_press) continue;
        try dismissEntry(core, entry, entry.view);
        dismissed = true;
    }
    return dismissed;
}

/// The action `dismiss` that a key binding matched, while the element at
/// `focused` has the focus, or nothing does. Dismisses the innermost open
/// element that holds the focus, or the last opened when none does, in an
/// event pass on the way to the focused element's view, or to the
/// element's own view when the focus is outside it. Returns whether an
/// element was open.
pub fn dismissFocused(core: *Core, focused: ?hit.Hit) Allocator.Error!bool {
    const open = core.overlays.open.items;
    if (open.len == 0) return false;
    // The last opened is the question of a dialog, which cancels and runs
    // no body but its asker's.
    if (open[open.len - 1].modal) |modal| if (modal.is_question) {
        dialog.answer(core, .cancelled);
        try dialog.deliver(core);
        return true;
    };
    if (focused) |at| {
        var ancestors: hit.Ancestors = .init(core, at);
        while (ancestors.next()) |around| {
            const key = hit.keyOf(core, around);
            for (open) |entry| {
                if (entry.view != around.view or entry.key != key) continue;
                try dismissEntry(core, entry, at.view);
                return true;
            }
        }
    }
    const last = open[open.len - 1];
    try dismissEntry(core, last, last.view);
    return true;
}

/// Runs the event pass that dismisses `entry`, on the way to view `view`,
/// with the action `dismiss`, in which `Ui.wasDismissed` names the element.
fn dismissEntry(core: *Core, entry: Open, view: u32) Allocator.Error!void {
    core.overlays.dismissing = entry.key;
    defer core.overlays.dismissing = null;
    try event_pass.run(core, view, .{ .action = input.actions.dismiss });
}

/// The innermost open element that holds the element at `at`, as its view
/// and node, or null when none does.
pub fn holding(core: *const Core, at: hit.Hit) ?Holder {
    const open = core.overlays.open.items;
    if (open.len == 0) return null;
    var ancestors: hit.Ancestors = .init(core, at);
    while (ancestors.next()) |around| {
        const key = hit.keyOf(core, around);
        for (open) |entry| {
            if (entry.view == around.view and entry.key == key) return .{ .view = entry.view, .node = entry.node };
        }
    }
    return null;
}

/// Whether an open element holds the element at `at` and not the one at
/// `other`, as the menu that `other` opened holds its items.
pub fn isInOneWithout(core: *const Core, at: hit.Hit, other: ?hit.Hit) bool {
    for (core.overlays.open.items) |entry| {
        if (!entry.isPlaced(core) or !isAround(core, entry, at)) continue;
        if (other == null or !isAround(core, entry, other.?)) return true;
    }
    return false;
}

/// Whether the element at `at` is that of `entry`, which is placed, or stands
/// inside it.
fn isAround(core: *const Core, entry: Open, at: hit.Hit) bool {
    const views = core.views.slice();
    var view = at.view;
    var node = views.items(.tape)[view].targets.items[at.target].node;
    while (view != entry.view) {
        if (view == Core.root) return false;
        node = views.items(.slot)[view];
        view = views.items(.parent)[view];
    }
    return node >= entry.node and node < views.items(.tape)[view].nodes.items(.end)[entry.node];
}

/// An open element, by its view's row and its node.
pub const Holder = struct { view: u32, node: u32 };

/// Whether action `action` is one that a binding of the key context of the
/// element with `key` in view `view` names, while the focus is on that
/// element or inside it.
pub fn isBound(core: *const Core, view: u32, key: Tape.Key, action: input.Action) bool {
    const focused = core.focused orelse return false;
    const at = Pointer.locate(core, focused) orelse return false;
    var ancestors: hit.Ancestors = .init(core, at);
    while (ancestors.next()) |around| {
        if (around.view != view or hit.keyOf(core, around) != key) continue;
        const context = core.views.items(.tape)[view].targets.items[around.target].key_context;
        if (context == .none) return false;
        for (core.keymap) |binding| {
            if (binding.action == action and binding.context == context) return true;
        }
        return false;
    }
    return false;
}

const testing = std.testing;
const Harness = @import("../testing/Harness.zig");
const Ui = @import("../Ui.zig");
const Color = geometry.Color;

const gray: Color = .rgb(0x808080);
const surface: Color = .rgb(0x202020);
const row: Color = .rgb(0x404040);
const lit: Color = .rgb(0x6060ff);
const page_color: Color = .rgb(0xf0f0f0);

const rename: input.Action = .named("test.rename");
const keymap = input.default_keymap ++ input.keymap(.{
    .{ "escape", input.actions.dismiss, "menu" },
    .{ "down", input.actions.focus_next, "menu" },
    .{ "up", input.actions.focus_prev, "menu" },
    .{ "f2", rename, "menu" },
});

/// What the views of these tests report.
const Log = struct {
    page_clicks: u32 = 0,
    dismissals: u32 = 0,
    picked: ?input.Action = null,
    /// Whether the menu's row sits near the bottom of the window.
    is_low: bool = false,
    /// Whether the menu's first item has a transform that moves it
    /// nowhere, which gives it a plane.
    has_transform: bool = false,
    /// Whether the menu's items say what they do and take the class `item`
    /// in place of a look of their own, as the items of a menu that a
    /// sheet styles do.
    is_classed: bool = false,
};

/// A window 200 wide and 200 high: a shell view 30 high whose menu view
/// holds a trigger and the menu it opens, over a page view that fills the
/// rest with a clickable box. The menu opens under the trigger, over the
/// page, which its parent's tape declares after the shell.
const Root = struct {
    pub const Props = struct { log: *Log };

    pub fn render(_: *Root, ui: *Ui, props: Props) !void {
        const column = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(column);
        if (props.log.is_low) ui.close(ui.open(.{ .height = .{ .fixed = 160 } }));
        _ = ui.mount(Shell, .{ .log = props.log }, .{ .id = .named("shell"), .width = .fill, .height = .{ .fixed = 30 } });
        _ = ui.mount(Page, .{ .log = props.log }, .{ .id = .named("page"), .width = .fill, .height = .fill });
    }
};

const Shell = struct {
    pub const Props = struct { log: *Log };

    pub fn render(_: *Shell, ui: *Ui, props: Props) !void {
        const bar = ui.open(.{ .direction = .row, .width = .fill, .height = .fill, .padding = .all(5) });
        defer ui.close(bar);
        _ = ui.mount(Menu, .{ .log = props.log }, .{ .id = .named("menu-view") });
    }
};

const Page = struct {
    pub const Props = struct { log: *Log };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const box = ui.open(.{ .id = .named("page-box"), .width = .fill, .height = .fill, .background = page_color, .clickable = true, .focusable = true });
        ui.close(box);
        if (ui.wasClicked(box)) props.log.page_clicks += 1;
    }
};

/// The trigger at 5,5, 40 by 20, toggles a menu 60 wide anchored 4 under
/// it, with two items 20 high inside a padding of 5: in the window, the
/// menu runs from 5,29 to 65,79, `rename` from 10,34 and `duplicate` from
/// 10,54, each 50 by 20.
const Menu = struct {
    is_open: bool = false,

    pub const Props = struct { log: *Log };

    pub fn render(self: *Menu, ui: *Ui, props: Props) !void {
        const column = ui.open(.{});
        defer ui.close(column);
        const trigger = ui.open(.{ .id = .named("trigger"), .width = .{ .fixed = 40 }, .height = .{ .fixed = 20 }, .background = gray, .clickable = true, .focusable = true });
        ui.close(trigger);
        if (ui.wasClicked(trigger)) self.is_open = !self.is_open;
        if (!self.is_open) return;
        const menu = ui.open(.{
            .id = .named("menu"),
            .position = .{ .anchored = .{ .to = trigger, .side = .bottom, .alignment = .start, .gap = 4 } },
            .dismiss = .outside_press,
            .key_context = .named("menu"),
            .autofocus = true,
            .width = .{ .fixed = 60 },
            .padding = .all(5),
            .background = surface,
        });
        defer ui.close(menu);
        var chosen = ui.takeAction(menu);
        if (ui.wasDismissed(menu)) {
            props.log.dismissals += 1;
            chosen = input.actions.dismiss;
        }
        if (item(ui, .named("rename"), "Rename", props.log.has_transform, props.log.is_classed)) chosen = rename;
        if (item(ui, .named("duplicate"), "Duplicate", false, props.log.is_classed)) chosen = .named("test.duplicate");
        const action = chosen orelse return;
        self.is_open = false;
        props.log.picked = action;
    }

    fn item(ui: *Ui, id: Tape.Id, label: []const u8, has_transform: bool, is_classed: bool) bool {
        var box: style.Box = .{
            .id = id,
            .width = .fill,
            .height = .{ .fixed = 20 },
            .transform = if (has_transform) .translation(.{ .x = 0, .y = 0, .z = 1 }) else null,
            .background = row,
            .hover = .{ .background = lit },
            .focus = .{ .background = lit },
            .clickable = true,
            .focusable = true,
        };
        if (is_classed) {
            box.background = .transparent;
            box.hover = .{};
            box.focus = .{};
            box.classes = comptime &.{.named("item")};
        }
        const node = ui.open(box);
        if (is_classed) ui.write(label, .{});
        ui.close(node);
        return ui.wasClicked(node);
    }
};

/// A window 200 by 200: a list 200 by 40 that clips, whose one row is the
/// menu view, over a page view that fills the rest. The trigger stands at
/// 0,0, and the menu it opens runs from 0,24 to 60,74, past the list's
/// bottom: `rename` from 5,29 and `duplicate` from 5,49, each 50 by 20.
const Listed = struct {
    pub const Props = struct { log: *Log };

    pub fn render(_: *Listed, ui: *Ui, props: Props) !void {
        const column = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(column);
        const list = ui.scroll(.{ .id = .named("list"), .width = .fill, .height = .{ .fixed = 40 } });
        _ = ui.mount(Menu, .{ .log = props.log }, .{ .id = .named("menu-view") });
        ui.close(list);
        _ = ui.mount(Page, .{ .log = props.log }, .{ .id = .named("page"), .width = .fill, .height = .fill });
    }
};

const window_options: Core.Options = .{ .size = .{ .w = 200, .h = 200 }, .keymap = &keymap };

fn press(driver: *Harness.Driver, x: f32, y: f32) !void {
    const at: Point = .{ .x = x, .y = y };
    try driver.act(&.{
        .{ .pointer_move = at },
        .{ .pointer_button = .{ .position = at, .button = .left, .pressed = true } },
        .{ .pointer_button = .{ .position = at, .button = .left, .pressed = false } },
    });
}

test "a menu from a nested view draws above a later sibling of its parent and every other view, and takes the pointer first" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Log = .{};
    const driver = try harness.openWindow(Root, .{ .log = &log }, window_options);
    try driver.click(.{ .id = .named("trigger") });

    // The menu and its two items draw last, over the page, at 5,29 though
    // their view is 40 by 20 at 5,5. Paint left the focused item lit.
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    try testing.expect(records.len >= 4);
    const last = records[records.len - 3 ..];
    try testing.expectEqual(surface, last[0].color);
    try testing.expectEqual(Rect{ .x = 5, .y = 29, .w = 60, .h = 50 }, last[0].rect);
    try testing.expectEqual(Rect{ .x = 10, .y = 34, .w = 50, .h = 20 }, last[1].rect);
    try testing.expectEqual(Rect{ .x = 10, .y = 54, .w = 50, .h = 20 }, last[2].rect);

    try press(driver, 30, 64);
    try testing.expectEqual(@as(?input.Action, .named("test.duplicate")), log.picked);
    try testing.expectEqual(0, log.page_clicks);
    try driver.expectNoText("never");
}

test "a menu whose item has a transform draws above the list that clips its view, whole and after the page, and takes the pointer there" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Log = .{ .has_transform = true };
    const driver = try harness.openWindow(Listed, .{ .log = &log }, window_options);
    try driver.click(.{ .id = .named("trigger") });

    const placed = try driver.window.renderer.placed(testing.allocator);
    defer testing.allocator.free(placed);
    var page: ?usize = null;
    var menu: ?usize = null;
    var plane: ?usize = null;
    for (placed, 0..) |drawn, i| {
        if (std.meta.eql(drawn.record.color, page_color)) page = i;
        if (std.meta.eql(drawn.record.color, surface)) menu = i;
        if (drawn.record.contextIndex() != null) plane = i;
    }
    try testing.expect(page.? < menu.?);
    try testing.expect(menu.? < plane.?);
    try testing.expectEqual(Rect{ .y = 24, .w = 60, .h = 50 }, placed[menu.?].shown());
    try testing.expectEqual(Rect{ .x = 5, .y = 49, .w = 50, .h = 20 }, placed[menu.? + 1].shown());

    try press(driver, 30, 45);
    try testing.expectEqual(@as(?input.Action, rename), log.picked);
    try testing.expectEqual(0, log.page_clicks);
}

test "a press on an open menu where no element takes it reaches nothing under it" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Log = .{};
    const driver = try harness.openWindow(Root, .{ .log = &log }, window_options);
    try driver.click(.{ .id = .named("trigger") });
    // The menu's padding, over the page.
    try press(driver, 7, 76);
    try testing.expectEqual(0, log.page_clicks);
    try testing.expectEqual(0, log.dismissals);
    _ = try driver.find(.{ .id = .named("menu") });
}

/// A window 200 by 200: a card 100 by 20 that takes clicks and the focus and
/// lights up under the pointer, by a look of its own or by a sheet, over a page
/// that fills the rest. What opens in a view inside the card hangs under it, 60 by
/// 40, over the page, with an item 20 high inside a padding of 10.
const Card = struct {
    pub const Props = struct { state: *State };

    const State = struct {
        shows: enum { popover, dialog },
        is_classed: bool,
        item_box: style.Box,
        clicks: u32 = 0,
        page_clicks: u32 = 0,
        is_hovered: bool = false,
    };

    pub fn render(_: *Card, ui: *Ui, props: Props) !void {
        const state = props.state;
        const column = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(column);
        var box: style.Box = .{ .id = .named("card"), .width = .{ .fixed = 100 }, .height = .{ .fixed = 20 }, .clickable = true, .focusable = true, .cursor = .pointer };
        if (state.is_classed) {
            box.classes = comptime &.{.named("card")};
        } else {
            box.background = row;
            box.hover = .{ .background = lit };
        }
        const card = ui.open(box);
        _ = ui.mount(Hanging, .{ .state = state }, .{ .width = .fill, .height = .fill });
        ui.close(card);
        if (ui.wasClicked(card)) state.clicks += 1;
        state.is_hovered = ui.isHovered(card);
        const page = ui.open(.{ .id = .named("page"), .width = .fill, .height = .fill, .background = page_color, .clickable = true });
        ui.close(page);
        if (ui.wasClicked(page)) state.page_clicks += 1;
    }

    const Hanging = struct {
        pub const Props = struct { state: *State };

        pub fn render(_: *Hanging, ui: *Ui, props: Hanging.Props) !void {
            const around = ui.open(.{ .width = .fill, .height = .fill });
            defer ui.close(around);
            const box: style.Box = .{ .id = .named("hanging"), .width = .{ .fixed = 60 }, .padding = .all(10), .background = surface };
            const hanging = switch (props.state.shows) {
                .popover => ui.open(box.with(.{ .position = .{ .anchored = .{ .to = around, .side = .bottom, .alignment = .start } } })),
                .dialog => ui.openModal(box, .{}).node,
            };
            defer ui.close(hanging);
            ui.close(ui.open(props.state.item_box.with(.{ .id = .named("item"), .width = .fill, .height = .{ .fixed = 20 } })));
        }
    };
};

test "the elements around a popover are hovered where the pointer is on it and nothing in it takes it, and a press there reaches none of them" {
    for ([_]style.Box{ .{}, .{ .hover = .{ .background = lit } } }) |item| for ([_]bool{ false, true }) |is_classed| {
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var state: Card.State = .{ .shows = .popover, .is_classed = is_classed, .item_box = item };
        var options = window_options;
        options.sheet = ".card { background-color: #404040 } .card:hover { background-color: #6060ff }";
        const driver = try harness.openWindow(Card, .{ .state = &state }, options);
        const Look = struct {
            fn of(shown: *Harness.Driver) !Color {
                const records = try shown.records(testing.allocator);
                defer testing.allocator.free(records);
                for (records) |record| {
                    if (std.meta.eql(record.rect, Rect{ .w = 100, .h = 20 })) return record.color;
                }
                return error.TestUnexpectedResult;
            }
        };
        for ([_]Point{ .{ .x = 150, .y = 150 }, .{ .x = 5, .y = 55 }, .{ .x = 30, .y = 40 }, .{ .x = 50, .y = 10 }, .{ .x = 5, .y = 55 }, .{ .x = 150, .y = 150 } }, [_]bool{ false, true, true, true, true, false }) |at, is_over| {
            try driver.act(&.{.{ .pointer_move = at }});
            try testing.expectEqual(if (is_over) lit else row, try Look.of(driver));
            try testing.expectEqual(is_over, state.is_hovered);
        }
        // The popover's padding.
        try press(driver, 5, 55);
        try testing.expectEqual(0, state.clicks);
        try testing.expectEqual(0, state.page_clicks);
        try testing.expectEqual(null, driver.window.core.focused);
        try testing.expectEqual(style.Cursor.default, driver.cursor());
        try press(driver, 90, 10);
        try testing.expectEqual(1, state.clicks);
    };
}

test "no element around a modal dialog is hovered where the pointer is on the dialog" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Card.State = .{ .shows = .dialog, .is_classed = false, .item_box = .{} };
    const driver = try harness.openWindow(Card, .{ .state = &state }, window_options);
    const shown = (try driver.find(.{ .id = .named("hanging") })).rect;
    for ([_]f32{ 2, 20 }) |inside| {
        try driver.act(&.{.{ .pointer_move = .{ .x = shown.x + inside, .y = shown.y + inside } }});
        try testing.expect(!state.is_hovered);
    }
}

test "a press outside an open menu dismisses it, and reaches nothing under it" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Log = .{};
    const driver = try harness.openWindow(Root, .{ .log = &log }, window_options);
    try driver.click(.{ .id = .named("trigger") });
    _ = try driver.find(.{ .id = .named("menu") });

    try press(driver, 150, 150);
    try testing.expectEqual(1, log.dismissals);
    try testing.expectEqual(@as(?input.Action, input.actions.dismiss), log.picked);
    try testing.expectEqual(0, log.page_clicks);
    try testing.expectError(error.TargetNotFound, driver.find(.{ .id = .named("menu") }));
    try press(driver, 150, 150);
    try testing.expectEqual(1, log.page_clicks);

    try driver.click(.{ .id = .named("trigger") });
    _ = try driver.find(.{ .id = .named("menu") });
    try driver.click(.{ .id = .named("trigger") });
    try testing.expectEqual(2, log.dismissals);
    try testing.expectError(error.TargetNotFound, driver.find(.{ .id = .named("menu") }));
}

test "Escape, through the menu's key context, dismisses it" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Log = .{};
    const driver = try harness.openWindow(Root, .{ .log = &log }, window_options);
    try driver.click(.{ .id = .named("trigger") });
    try driver.key("escape");
    try testing.expectEqual(1, log.dismissals);
    try testing.expectError(error.TargetNotFound, driver.find(.{ .id = .named("menu") }));
    try driver.key("escape");
    try testing.expectEqual(1, log.dismissals);
}

test "an action the menu's key context binds reaches it through takeAction" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Log = .{};
    const driver = try harness.openWindow(Root, .{ .log = &log }, window_options);
    try driver.click(.{ .id = .named("trigger") });
    try driver.key("f2");
    try testing.expectEqual(@as(?input.Action, rename), log.picked);
    try testing.expectEqual(0, log.dismissals);
    try testing.expectError(error.TargetNotFound, driver.find(.{ .id = .named("menu") }));
}

test "autofocus gives the menu's first item the focus, the arrows stay inside it, and the focus returns to the trigger when it closes" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Log = .{};
    const driver = try harness.openWindow(Root, .{ .log = &log }, window_options);
    try driver.click(.{ .id = .named("trigger") });
    try testing.expect(try driver.isFocused(.{ .id = .named("rename") }));
    try driver.key("down");
    try testing.expect(try driver.isFocused(.{ .id = .named("duplicate") }));
    try driver.key("down");
    try testing.expect(try driver.isFocused(.{ .id = .named("rename") }));
    try driver.key("up");
    try testing.expect(try driver.isFocused(.{ .id = .named("duplicate") }));

    try driver.key("escape");
    try testing.expect(try driver.isFocused(.{ .id = .named("trigger") }));
    try driver.click(.{ .id = .named("trigger") });
    try driver.click(.{ .id = .named("rename") });
    try testing.expectEqual(@as(?input.Action, rename), log.picked);
    try testing.expect(try driver.isFocused(.{ .id = .named("trigger") }));
}

test "a menu that would leave the window at its bottom opens above its trigger" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Log = .{ .is_low = true };
    const driver = try harness.openWindow(Root, .{ .log = &log }, window_options);
    // The trigger is at 5,165. Under it, the menu would end at 239.
    try driver.click(.{ .id = .named("trigger") });
    const menu = try driver.find(.{ .id = .named("menu") });
    try testing.expectEqual(Rect{ .x = 5, .y = 111, .w = 60, .h = 50 }, menu.rect);
    try testing.expectEqual(Rect{ .x = 10, .y = 116, .w = 50, .h = 20 }, (try driver.find(.{ .id = .named("rename") })).rect);
    try press(driver, 30, 146);
    try testing.expectEqual(@as(?input.Action, .named("test.duplicate")), log.picked);
}

/// A view mounted 40 down and 30 across its window, which opens a menu 60 by
/// 50 at a spot fixed at 20,10 of the window.
const Spotted = struct {
    pub const Props = struct {};

    pub fn render(_: *Spotted, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .padding = .{ .top = 40, .left = 30 } });
        defer ui.close(root);
        _ = ui.mount(Opener, .{}, .{ .id = .named("opener") });
    }

    const Opener = struct {
        pub const Props = struct {};

        pub fn render(_: *Opener, ui: *Ui, _: Opener.Props) !void {
            const root = ui.open(.{ .width = .{ .fixed = 50 }, .height = .{ .fixed = 50 } });
            defer ui.close(root);
            const spot = ui.open(.{ .position = .fixed, .inset = &.{ .left = .{ .fixed = 20 }, .top = .{ .fixed = 10 } } });
            ui.close(spot);
            ui.close(ui.open(.{ .id = .named("menu"), .position = .{ .anchored = .{ .to = spot } }, .width = .{ .fixed = 60 }, .height = .{ .fixed = 50 } }));
            // It keeps its place in the view across, and the window's down.
            const mark = ui.open(.{ .position = .fixed, .inset = &.{ .top = .{ .fixed = 10 } } });
            ui.close(mark);
            ui.close(ui.open(.{ .id = .named("hint"), .position = .{ .anchored = .{ .to = mark } }, .width = .{ .fixed = 60 }, .height = .{ .fixed = 50 } }));
        }
    };
};

test "an element anchored to one that a mounted view fixes to the window stands beside it in the window" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Spotted, .{}, window_options);
    try testing.expectEqual(Rect{ .x = 20, .y = 10, .w = 60, .h = 50 }, (try driver.find(.{ .id = .named("menu") })).rect);
    try testing.expectEqual(Rect{ .x = 30, .y = 10, .w = 60, .h = 50 }, (try driver.find(.{ .id = .named("hint") })).rect);
}

/// Opens the menu of `Root`, whose items take the class `item` under
/// `sheet`, then moves the pointer onto `duplicate`, whose hover restyles
/// it, and presses and releases the left button there before any frame.
/// Returns what the menu picked, once the page has heard no click.
fn pickRestyled(sheet: []const u8) !?input.Action {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Log = .{ .is_classed = true };
    var options = window_options;
    options.sheet = sheet;
    const driver = try harness.openWindow(Root, .{ .log = &log }, options);
    try driver.click(.{ .id = .named("trigger") });
    // `click` sends the move, the press and the release with no frame
    // between them. `rename` has the focus, and the pointer is on the
    // trigger.
    try driver.click(.{ .id = .named("duplicate") });
    try testing.expectEqual(0, log.page_clicks);
    return log.picked;
}

/// A `:focus-visible` rule, which no look stands for, so that a change of
/// an item's hover restyles it.
const ring = ".item:focus-visible { outline: 2px solid #2563eb; } ";

test "a press with its move onto a menu item whose hover changes its color and its background picks the item" {
    try testing.expectEqual(@as(?input.Action, .named("test.duplicate")), try pickRestyled(ring ++ ".item:hover, .item:focus { background-color: #16a34a; color: #dc2626; }"));
}

test "a press with its move onto a menu item whose hover changes its color picks the item" {
    try testing.expectEqual(@as(?input.Action, .named("test.duplicate")), try pickRestyled(ring ++ ".item:hover { color: #dc2626; }"));
}

test "a press with its move onto a menu item whose hover changes its background picks the item" {
    try testing.expectEqual(@as(?input.Action, .named("test.duplicate")), try pickRestyled(ring ++ ".item:hover { background-color: #16a34a; }"));
}

test "a press with its move onto a menu item whose hover changes its size picks the item" {
    try testing.expectEqual(@as(?input.Action, .named("test.duplicate")), try pickRestyled(".item:hover { padding: 2px; }"));
}

test "a press with its move off a menu item whose hover changes its color and its background dismisses the menu, and reaches nothing under it" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Log = .{ .is_classed = true };
    var options = window_options;
    options.sheet = ring ++ ".item:hover, .item:focus { background-color: #16a34a; color: #dc2626; }";
    const driver = try harness.openWindow(Root, .{ .log = &log }, options);
    try driver.click(.{ .id = .named("trigger") });
    try driver.moveTo((try driver.find(.{ .id = .named("duplicate") })).center());
    // The move leaves the item for the page, which restyles the item, and
    // the menu's view waits for its layout when the button goes down.
    try press(driver, 150, 150);
    try testing.expectEqual(1, log.dismissals);
    try testing.expectEqual(0, log.page_clicks);
    try testing.expectError(error.TargetNotFound, driver.find(.{ .id = .named("menu") }));
    try testing.expect(try driver.isFocused(.{ .id = .named("trigger") }));
}

/// Two elements of the top layer that half a pixel of room centers, in a view
/// whose body runs once: a dialog 100 by 101, and a menu 61 wide under a
/// trigger 40 wide at 50,5.
const Centered = struct {
    pub const Props = struct { has_dialog: bool };

    pub fn render(_: *Centered, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        _ = ui.mount(CenteredTop, .{ .has_dialog = props.has_dialog }, .{ .id = .named("top"), .width = .fill });
    }
};

const CenteredTop = struct {
    pub const Props = struct { has_dialog: bool };

    pub fn render(_: *CenteredTop, ui: *Ui, props: Props) !void {
        const row_box = ui.open(.{ .padding = .{ .left = 50, .top = 5 } });
        defer ui.close(row_box);
        if (props.has_dialog) {
            const dialog_box = ui.openModal(.{ .id = .named("centered"), .width = .{ .fixed = 100 }, .height = .{ .fixed = 101 } }, .{});
            return ui.close(dialog_box.node);
        }
        const trigger = ui.open(.{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 20 } });
        ui.close(trigger);
        ui.close(ui.open(.{
            .id = .named("centered"),
            .position = .{ .anchored = .{ .to = trigger, .side = .bottom, .alignment = .center } },
            .width = .{ .fixed = 61 },
            .height = .{ .fixed = 30 },
        }));
    }
};

test "an element of the top layer that half a pixel centers stands still from one layout to the next" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    for ([_]bool{ true, false }, [_]Rect{
        .{ .x = 50, .y = 50, .w = 100, .h = 101 },
        .{ .x = 40, .y = 25, .w = 61, .h = 30 },
    }) |has_dialog, expected| {
        const driver = try harness.openWindow(Centered, .{ .has_dialog = has_dialog }, window_options);
        for (0..4) |_| {
            try testing.expectEqual(expected, (try driver.find(.{ .id = .named("centered") })).rect);
            driver.window.invalidate();
            try driver.settle();
        }
    }
}

test "a warm frame with an open menu allocates nothing" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Log = .{};
    const driver = try harness.openWindow(Root, .{ .log = &log }, window_options);
    try driver.click(.{ .id = .named("trigger") });
    driver.window.invalidate();
    try driver.settle();
    driver.window.invalidate();
    try driver.settle();
    try testing.expectEqual(1, driver.lastFrame().frames);
    try testing.expectEqual(0, driver.lastFrame().allocated_bytes);
    try driver.moveTo(.{ .x = 30, .y = 44 });
    try driver.moveTo(.{ .x = 30, .y = 64 });
    try testing.expectEqual(0, driver.lastFrame().allocated_bytes);
}
