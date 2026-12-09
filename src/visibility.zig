//! CSS's `visibility`: an element that is hidden keeps its place in layout
//! and paints nothing of its own, takes no pointer, leaves the focus order
//! and the accessibility tree, and a descendant that is visible shows
//! (CSS 2.2 §11.2, css-display-3 §4).
//!
//! The property inherits, so an element declares it only where it changes:
//! with `Ui.styleVisibility`, or by a sheet's rule, each of which keeps it in
//! the element's record of `Tape.Inherited`, as `Ui.styleDirection` keeps a
//! direction. The visibility of any element is that of the nearest element
//! at or above it that declares one, and past the first element of a view,
//! that of the slot the view is mounted in. A tape that declares one has a
//! list of transforms too, empty or not, as one that declares a custom
//! property has, so that paint, hit testing, focus and accessibility test
//! for it only behind the test they make for a tape with transforms, and a
//! tape that declares none pays nothing.
//!
//! Paint is the same walk for a tape that hides elements, of whichever kind
//! its layout asks for. `mute` first makes the hidden elements' paint draw
//! nothing: no background or border, no shadow, gradient, picture or layer,
//! and texts and icons in a color with no alpha. `unmute` then puts every
//! value back, and turns the records of their texts and icons into empty
//! quads, so that no look can color them again.
//!
//! A view mounted in a hidden element hides element by element, as the
//! tape around it does: an element of the view that declares `visible`
//! shows, takes the pointer and the focus, and joins the accessibility
//! tree. The paint of the view around it notes the view in
//! `Scratch.inherits` with the visibility its slot hands it, and the view
//! paints as a tape that hides elements does, from that visibility down.
//! A paint that finds a slot handing its view another visibility than at
//! the paint before lists the view in `Scratch.changed`, and the window
//! paints that view again in the same frame, which hands the views it
//! mounts their new visibility in turn. No body runs for it. Hit testing,
//! focus and accessibility read the same notes, so they agree with what
//! the last paint drew. A window in which no view inherits a visibility
//! pays one test of an empty list for each segment it paints.
//!
//! The walk that finds the hidden elements keeps a stack of the elements
//! that declared one, as `std.zig.Ast` walks its nodes, and the lists of
//! `Scratch` keep their capacity, as `std.ArrayList.clearRetainingCapacity`
//! lets them, so a steady frame allocates nothing. `mute` reserves the room
//! that `unmute` fills, as `std.ArrayList.ensureUnusedCapacity` comes
//! before `appendAssumeCapacity` in std/array_list.zig, since `unmute`
//! runs in a `defer` and cannot fail.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("geometry.zig");
const inherit = @import("inherit.zig");
const scene = @import("scene.zig");
const style = @import("style.zig");
const Tape = @import("Tape.zig");
const Core = @import("Window.zig");
const Color = geometry.Color;

/// Whether an element shows, as CSS's `visibility` says.
pub const Visibility = enum(u2) {
    visible,
    /// It keeps its place, paints nothing of its own, and takes no input.
    hidden,
    /// A table's row, column or group of them goes, as css-tables-3 §8
    /// says. Elsewhere it is `hidden`, as zui treats it everywhere: its
    /// tables keep the space of a collapsed row.
    collapse,

    /// Whether an element with this visibility shows.
    pub fn isShown(visibility: Visibility) bool {
        return visibility == .visible;
    }
};

/// Whether `tape` hides an element: one of its records of `Tape.Inherited`
/// declares a visibility other than `visible`. A tape that declares none has
/// no list of transforms, or one with no such record.
pub fn hasHidden(tape: *const Tape) bool {
    if (tape.transforms == null) return false;
    for (tape.inherited.items) |record| {
        const visibility = record.visibility orelse continue;
        if (!visibility.isShown()) return true;
    }
    return false;
}

/// Whether an element of `tape` declares `visible`, which shows it inside a
/// hidden element.
fn hasVisible(tape: *const Tape) bool {
    if (tape.transforms == null) return false;
    for (tape.inherited.items) |record| {
        const visibility = record.visibility orelse continue;
        if (visibility.isShown()) return true;
    }
    return false;
}

/// Whether element `node` of `tape` is hidden: the nearest element at or
/// above it that declares a visibility declares one other than `visible`.
pub fn isHidden(tape: *const Tape, node: u32) bool {
    if (tape.transforms == null or tape.inherited.items.len == 0) return false;
    return !visibilityOf(tape, node).isShown();
}

/// Whether element `node` of `tape` is hidden in a view whose first element
/// inherits `inherited` from its slot.
pub fn isHiddenUnder(tape: *const Tape, node: u32, inherited: Visibility) bool {
    if (inherited.isShown()) return isHidden(tape, node);
    return !visibilityUnder(tape, node, inherited).isShown();
}

/// The visibility of element `node` of `tape`, from the nearest element at
/// or above it that declares one.
pub fn visibilityOf(tape: *const Tape, node: u32) Visibility {
    return visibilityUnder(tape, node, .visible);
}

/// The visibility of element `node` of `tape`, from the nearest element at
/// or above it that declares one, or `inherited` when none does.
pub fn visibilityUnder(tape: *const Tape, node: u32, inherited: Visibility) Visibility {
    if (tape.transforms == null or tape.inherited.items.len == 0) return inherited;
    const parents = tape.nodes.items(.parent);
    var at = node;
    while (true) : (at = parents[at]) {
        if (declaredBy(tape, at)) |visibility| return visibility;
        if (parents[at] == at) return inherited;
    }
}

/// The visibility that element `node` of `tape` declares, or null.
fn declaredBy(tape: *const Tape, node: u32) ?Visibility {
    const records = tape.inherited.items;
    const index = std.sort.binarySearch(Tape.Inherited, records, node, struct {
        fn order(key: u32, record: Tape.Inherited) std.math.Order {
            return std.math.order(key, record.node);
        }
    }.order) orelse return null;
    return records[index].visibility;
}

/// The visibility that the first element of view `index` inherits from the
/// slot it is mounted in, as the last paint of the view around it found.
pub fn inheritedBy(core: *const Core, index: u32) Visibility {
    return core.scene.hiding.inheritedOf(core.views.items(.segment)[index]);
}

/// Whether element `node` of view `index` is hidden, from what its tape
/// declares and what its slot hands it.
pub fn isHiddenIn(core: *const Core, index: u32, node: u32) bool {
    return isHiddenUnder(&core.views.items(.tape)[index], node, inheritedBy(core, index));
}

/// Whether anything of view `index` shows: its slot shows, an element of
/// its tape declares `visible`, or a view it mounts shows something.
pub fn showsAny(core: *const Core, index: u32) bool {
    if (inheritedBy(core, index).isShown()) return true;
    const views = core.views.slice();
    if (hasVisible(&views.items(.tape)[index])) return true;
    for (views.items(.children)[index].items) |child| {
        if (showsAny(core, child)) return true;
    }
    return false;
}

/// A view whose first element inherits a visibility other than `visible`
/// from the slot it is mounted in.
pub const Inherits = struct {
    /// The segment of the view around it, whose tape holds the slot.
    parent: u32,
    /// The view, as a row of the window's views.
    view: u32,
    /// The view's segment.
    segment: u32,
    visibility: Visibility,
};

/// What paint keeps while it paints a tape that hides elements, to put
/// back after, the room to find them in, and what the slots of each tape
/// hand the views mounted in them.
pub const Scratch = struct {
    /// The hidden elements, in declaration order.
    hidden: std.ArrayList(u32) = .empty,
    /// The paint columns of the hidden elements, in the same order.
    paints: std.ArrayList(Tape.Paint) = .empty,
    /// The colors of the hidden texts and icons, in the same order, which an
    /// element of another kind keeps a place in.
    colors: std.ArrayList(Color) = .empty,
    /// What the decors of the hidden elements paint of their own.
    decors: std.ArrayList(MutedDecor) = .empty,
    /// The elements that declare a visibility around the walk, innermost
    /// last.
    stack: std.ArrayList(Declared) = .empty,
    /// What the first element of the tape being painted inherits.
    inherited: Visibility = .visible,
    /// Each view that inherits a visibility other than `visible`, as the
    /// last paint of the view around it found, in no order.
    inherits: std.ArrayList(Inherits) = .empty,
    /// What `inherits` held of the views mounted in the tape being painted
    /// before its paint, which the paint compares with what it finds.
    previous: std.ArrayList(Inherits) = .empty,
    /// The views whose slot hands them another visibility than at their
    /// last paint, which the window paints again.
    changed: std.ArrayList(u32) = .empty,

    const Declared = struct { end: u32, visibility: Visibility };

    pub const empty: Scratch = .{};

    pub fn deinit(scratch: *Scratch, gpa: Allocator) void {
        scratch.hidden.deinit(gpa);
        scratch.paints.deinit(gpa);
        scratch.colors.deinit(gpa);
        scratch.decors.deinit(gpa);
        scratch.stack.deinit(gpa);
        scratch.inherits.deinit(gpa);
        scratch.previous.deinit(gpa);
        scratch.changed.deinit(gpa);
        scratch.* = undefined;
    }

    /// The visibility that the first element of the view whose segment is
    /// `segment` inherits from its slot.
    pub fn inheritedOf(scratch: *const Scratch, segment: u32) Visibility {
        for (scratch.inherits.items) |entry| {
            if (entry.segment == segment) return entry.visibility;
        }
        return .visible;
    }

    /// Whether a view inherits a visibility other than `visible`, which
    /// each paint of a segment then asks about.
    pub inline fn isInheriting(scratch: *const Scratch) bool {
        return scratch.inherits.items.len != 0;
    }
};

/// The fields of a decor that paint its element's own pixels, which `mute`
/// clears and `unmute` puts back. What applies to the descendants, the
/// opacity, a group's effects and the lines across their texts, stays.
pub const MutedDecor = struct {
    /// The decor, as an index into the tape's `decors`.
    index: u32,
    shadow: ?style.Shadow,
    gradient: ?style.Gradient,
    image: ?Tape.Image,
    path: u32,
    border_colors: ?style.BorderColors,
    outline: ?style.Outline,
    backgrounds: []const style.Background,
    more_shadows_len: u32,
};

/// Takes out of `scratch.inherits` what the last paint of the view whose
/// segment is `segment` found of the views it mounts, to compare with what
/// this paint finds, and returns the visibility the view inherits. A paint
/// calls it while `Scratch.isInheriting`, and then `mute` and `unmute`
/// when the view hides elements or inherits a visibility other than
/// `visible`, or `endPaint` when it does neither.
pub fn beginPaint(scratch: *Scratch, gpa: Allocator, segment: u32) Allocator.Error!Visibility {
    scratch.previous.clearRetainingCapacity();
    try scratch.previous.ensureTotalCapacity(gpa, scratch.inherits.items.len);
    try scratch.changed.ensureUnusedCapacity(gpa, scratch.inherits.items.len);
    const inherited = scratch.inheritedOf(segment);
    var kept: usize = 0;
    for (scratch.inherits.items) |entry| {
        if (entry.parent == segment) {
            scratch.previous.appendAssumeCapacity(entry);
            continue;
        }
        scratch.inherits.items[kept] = entry;
        kept += 1;
    }
    scratch.inherits.items.len = kept;
    return inherited;
}

/// Ends the paint that `beginPaint` began of a view that hides nothing and
/// inherits `visible`: every view it mounts inherits `visible` now.
pub fn endPaint(scratch: *Scratch) void {
    for (scratch.previous.items) |entry| scratch.changed.appendAssumeCapacity(entry.view);
    scratch.previous.clearRetainingCapacity();
}

/// Forgets what `scratch` noted of the view whose segment is `segment` and
/// of the views mounted in it, once the window destroys the view, so that
/// the next view in its row inherits nothing of it.
pub fn forget(scratch: *Scratch, segment: u32) void {
    var kept: usize = 0;
    for (scratch.inherits.items) |entry| {
        if (entry.parent == segment or entry.segment == segment) continue;
        scratch.inherits.items[kept] = entry;
        kept += 1;
    }
    scratch.inherits.items.len = kept;
}

/// Marks to paint again each view that `Scratch.changed` lists, whose slot
/// hands it another visibility than at its last paint, as a restyle marks
/// a view it changed, and empties the list. A view gone since is passed
/// over.
pub fn markChanged(core: *Core) Allocator.Error!void {
    const hiding = &core.scene.hiding;
    defer hiding.changed.clearRetainingCapacity();
    const keys = core.views.items(.key);
    for (hiding.changed.items) |child| {
        if (child >= keys.len or core.by_key.get(keys[child]) != child) continue;
        try inherit.mark(core, child, .paint);
    }
}

/// Finds the hidden elements of `tape`, whose first element inherits
/// `inherited`, and makes their paint draw nothing of their own until
/// `unmute`.
pub fn mute(scratch: *Scratch, gpa: Allocator, tape: *Tape, inherited: Visibility) Allocator.Error!void {
    try findHidden(scratch, gpa, tape, inherited);
    scratch.inherited = inherited;
    const nodes = tape.nodes.slice();
    const hidden = scratch.hidden.items;
    scratch.paints.clearRetainingCapacity();
    scratch.colors.clearRetainingCapacity();
    scratch.decors.clearRetainingCapacity();
    try scratch.paints.ensureTotalCapacity(gpa, hidden.len);
    try scratch.colors.ensureTotalCapacity(gpa, hidden.len);
    try scratch.decors.ensureTotalCapacity(gpa, @min(hidden.len, tape.decors.items.len));
    const paints = nodes.items(.paint);
    const kinds = nodes.items(.kind);
    const payloads = nodes.items(.payload);
    var slots: usize = 0;
    var decor: usize = 0;
    for (hidden) |n| {
        scratch.paints.appendAssumeCapacity(paints[n]);
        paints[n].background.a = 0;
        paints[n].border_color.a = 0;
        const color = switch (kinds[n]) {
            .text => &tape.texts.items[payloads[n]].color,
            .icon => &tape.icons.items[payloads[n]].color,
            .box => null,
            .slot => slot: {
                slots += 1;
                break :slot null;
            },
        };
        scratch.colors.appendAssumeCapacity(if (color) |found| found.* else .transparent);
        if (color) |found| found.a = 0;
        while (decor < tape.decors.items.len and tape.decors.items[decor].node < n) decor += 1;
        if (decor < tape.decors.items.len and tape.decors.items[decor].node == n) {
            const d = &tape.decors.items[decor];
            scratch.decors.appendAssumeCapacity(.{
                .index = @intCast(decor),
                .shadow = d.shadow,
                .gradient = d.gradient,
                .image = d.image,
                .path = d.path,
                .border_colors = d.effect.border_colors,
                .outline = d.effect.outline,
                .backgrounds = d.effect.backgrounds,
                .more_shadows_len = d.effect.more_shadows_len,
            });
            d.shadow = null;
            d.gradient = null;
            d.image = null;
            d.path = Tape.Decor.none;
            d.effect.border_colors = null;
            d.effect.outline = null;
            d.effect.backgrounds = &.{};
            d.effect.more_shadows_len = 0;
        }
    }
    // The room `unmute` notes the views of the hidden slots in, and the
    // views whose visibility changed.
    try scratch.inherits.ensureUnusedCapacity(gpa, slots);
    try scratch.changed.ensureUnusedCapacity(gpa, slots + scratch.previous.items.len);
}

/// Puts back what `mute` cleared, once paint has written `segment` from
/// `tape`, and makes sure that nothing of a hidden element shows: the
/// records of its texts and icons in the segment become empty quads, and
/// its look rewrites no record. Each view mounted in a hidden slot is
/// noted with the visibility the slot hands it, and each view whose
/// visibility that changed is listed to paint again. `segments` gives the
/// segment of each view, and `index` is the segment of `tape`.
pub fn unmute(scratch: *Scratch, tape: *Tape, segment: *scene.Segment, segments: []const u32, index: u32) void {
    const nodes = tape.nodes.slice();
    const paints = nodes.items(.paint);
    const kinds = nodes.items(.kind);
    const payloads = nodes.items(.payload);
    const records = segment.records.items;
    for (scratch.hidden.items, scratch.paints.items, scratch.colors.items) |n, paint, color| {
        paints[n] = paint;
        switch (kinds[n]) {
            .text => {
                const shown = &tape.texts.items[payloads[n]];
                shown.color = color;
                if (shown.first_record <= shown.end_record and shown.end_record <= records.len) {
                    for (records[shown.first_record..shown.end_record]) |*record| record.* = .quad(.{ .rect = .{} });
                }
            },
            .icon => {
                const shown = &tape.icons.items[payloads[n]];
                shown.color = color;
                if (shown.record < records.len) records[shown.record] = .quad(.{ .rect = .{} });
            },
            .slot => {
                const child = payloads[n];
                // A body that failed in a mount leaves a slot that names no
                // view.
                if (child != Core.root and child < segments.len) scratch.inherits.appendAssumeCapacity(.{
                    .parent = index,
                    .view = child,
                    .segment = segments[child],
                    .visibility = visibilityUnder(tape, n, scratch.inherited),
                });
            },
            .box => {},
        }
        if (tape.targetOf(n)) |at| tape.targets.items[at].record = Tape.Target.no_record;
    }
    for (scratch.decors.items) |muted| {
        const d = &tape.decors.items[muted.index];
        d.shadow = muted.shadow;
        d.gradient = muted.gradient;
        d.image = muted.image;
        d.path = muted.path;
        d.effect.border_colors = muted.border_colors;
        d.effect.outline = muted.outline;
        d.effect.backgrounds = muted.backgrounds;
        d.effect.more_shadows_len = muted.more_shadows_len;
    }
    noteChanged(scratch, index);
}

/// Lists in `scratch.changed` each view mounted in the tape whose segment
/// is `index` that its paint just noted with another visibility than the
/// paint before, or no longer noted, and empties `scratch.previous`.
fn noteChanged(scratch: *Scratch, index: u32) void {
    const inherits = scratch.inherits.items;
    const previous = scratch.previous.items;
    for (inherits) |entry| {
        if (entry.parent != index) continue;
        if (!holds(previous, entry.view, entry.visibility)) scratch.changed.appendAssumeCapacity(entry.view);
    }
    for (previous) |entry| {
        if (!holdsView(inherits, index, entry.view)) scratch.changed.appendAssumeCapacity(entry.view);
    }
    scratch.previous.clearRetainingCapacity();
}

fn holds(entries: []const Inherits, view: u32, visibility: Visibility) bool {
    for (entries) |entry| {
        if (entry.view == view and entry.visibility == visibility) return true;
    }
    return false;
}

fn holdsView(entries: []const Inherits, parent: u32, view: u32) bool {
    for (entries) |entry| {
        if (entry.parent == parent and entry.view == view) return true;
    }
    return false;
}

/// Fills `scratch.hidden` with the hidden elements of `tape`, whose first
/// element inherits `inherited`, in declaration order.
fn findHidden(scratch: *Scratch, gpa: Allocator, tape: *const Tape, inherited: Visibility) Allocator.Error!void {
    scratch.hidden.clearRetainingCapacity();
    scratch.stack.clearRetainingCapacity();
    const ends = tape.nodes.items(.end);
    const records = tape.inherited.items;
    var record: usize = 0;
    for (0..ends.len) |i| {
        const n: u32 = @intCast(i);
        while (scratch.stack.items.len != 0 and scratch.stack.items[scratch.stack.items.len - 1].end <= n) scratch.stack.items.len -= 1;
        while (record < records.len and records[record].node < n) record += 1;
        if (record < records.len and records[record].node == n) {
            if (records[record].visibility) |visibility| try scratch.stack.append(gpa, .{ .end = ends[n], .visibility = visibility });
        }
        const visibility: Visibility = if (scratch.stack.items.len != 0) scratch.stack.items[scratch.stack.items.len - 1].visibility else inherited;
        if (!visibility.isShown()) try scratch.hidden.append(gpa, n);
    }
}

const testing = std.testing;
const Harness = @import("testing.zig").Harness;
const Ui = @import("Ui.zig");

/// A column of three bands, the middle one hidden, with a child that shows
/// again, one that stays hidden, a button that takes clicks and the focus,
/// and a view mounted inside it.
const Bands = struct {
    pub const Props = struct { log: *Log };

    const Log = struct {
        hides: bool = true,
        clicks: u32 = 0,
        view_clicks: u32 = 0,
    };

    const red: Color = .rgb(0xff0000);
    const green: Color = .rgb(0x00ff00);
    const blue: Color = .rgb(0x0000ff);
    const yellow: Color = .rgb(0xffff00);

    pub fn render(_: *Bands, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        ui.close(ui.open(.{ .id = .named("top"), .width = .fill, .height = .{ .fixed = 20 }, .background = red }));
        {
            const band = ui.open(.{ .id = .named("band"), .width = .fill, .background = green, .padding = .all(2) });
            defer ui.close(band);
            if (props.log.hides) ui.styleVisibility(.hidden);
            {
                const shown = ui.open(.{ .id = .named("shown"), .width = .{ .fixed = 50 }, .height = .{ .fixed = 10 }, .background = blue });
                defer ui.close(shown);
                ui.styleVisibility(.visible);
            }
            const button = ui.open(.{ .id = .named("button"), .width = .{ .fixed = 50 }, .height = .{ .fixed = 10 }, .background = yellow, .clickable = true, .focusable = true });
            if (ui.wasClicked(button)) props.log.clicks += 1;
            ui.close(button);
            ui.write("words", .{});
            _ = ui.mount(Inner, .{ .log = props.log }, .{ .id = .named("inner"), .width = .{ .fixed = 50 }, .height = .{ .fixed = 10 } });
        }
        ui.close(ui.open(.{ .id = .named("bottom"), .width = .fill, .height = .{ .fixed = 20 }, .background = red }));
    }

    const Inner = struct {
        pub const Props = struct { log: *Log };

        pub fn render(_: *Inner, ui: *Ui, props: Inner.Props) !void {
            const box = ui.open(.{ .id = .named("pad"), .width = .fill, .height = .fill, .background = blue, .clickable = true });
            if (ui.wasClicked(box)) props.log.view_clicks += 1;
            ui.close(box);
        }
    };
};

fn countColor(records: []const scene.Record, color: Color) usize {
    var count: usize = 0;
    for (records) |record| {
        if (record.kind == .quad and record.rect.w > 0 and std.meta.eql(record.color, color)) count += 1;
    }
    return count;
}

fn countGlyphs(records: []const scene.Record) usize {
    var count: usize = 0;
    for (records) |record| {
        if (record.kind == .glyph and record.rect.w > 0 and record.color.a != 0) count += 1;
    }
    return count;
}

test "a hidden element keeps its space and paints nothing of its own, and a visible child shows" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Bands.Log = .{};
    const driver = try harness.openWindow(Bands, .{ .log = &log }, .{ .size = .{ .w = 200, .h = 200 } });
    const gpa = testing.allocator;
    {
        const records = try driver.records(gpa);
        defer gpa.free(records);
        try testing.expectEqual(0, countColor(records, Bands.green));
        try testing.expectEqual(0, countColor(records, Bands.yellow));
        try testing.expectEqual(0, countGlyphs(records));
        // The child that shows again. The view's pad inherits the band's
        // visibility through its slot.
        try testing.expectEqual(1, countColor(records, Bands.blue));
        try testing.expectEqual(2, countColor(records, Bands.red));
    }
    // The band keeps its height, so the bottom band stands below it.
    const band = (try driver.find(.{ .id = .named("band") })).rect;
    try testing.expect(band.h > 30);
    try testing.expectEqual(band.y + band.h, (try driver.find(.{ .id = .named("bottom") })).rect.y);

    // Shown, it paints everything, in the same place.
    log.hides = false;
    driver.window.invalidate();
    try driver.settle();
    const records = try driver.records(gpa);
    defer gpa.free(records);
    try testing.expectEqual(1, countColor(records, Bands.green));
    try testing.expectEqual(1, countColor(records, Bands.yellow));
    try testing.expect(countGlyphs(records) > 0);
    try testing.expectEqual(band, (try driver.find(.{ .id = .named("band") })).rect);
}

test "a hidden element takes no click, nor does a view inside it, and an element under it does" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Bands.Log = .{};
    const driver = try harness.openWindow(Bands, .{ .log = &log }, .{ .size = .{ .w = 200, .h = 200 } });
    try driver.click(.{ .id = .named("button") });
    try driver.click(.{ .id = .named("pad") });
    try testing.expectEqual(0, log.clicks);
    try testing.expectEqual(0, log.view_clicks);

    log.hides = false;
    driver.window.invalidate();
    try driver.settle();
    try driver.click(.{ .id = .named("button") });
    try driver.click(.{ .id = .named("pad") });
    try testing.expectEqual(1, log.clicks);
    try testing.expectEqual(1, log.view_clicks);
}

test "a hidden element leaves the focus, and the focus order passes over it" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Bands.Log = .{ .hides = false };
    const driver = try harness.openWindow(Bands, .{ .log = &log }, .{ .size = .{ .w = 200, .h = 200 } });
    try driver.key("tab");
    try testing.expect(try driver.isFocused(.{ .id = .named("button") }));

    // Hidden, it loses the focus, and a tab finds nothing to focus.
    log.hides = true;
    driver.window.invalidate();
    try driver.settle();
    try testing.expect(!try driver.isFocused(.{ .id = .named("button") }));
    try driver.key("tab");
    try testing.expect(!try driver.isFocused(.{ .id = .named("button") }));
    try testing.expectEqual(null, driver.window.core.focused);
}

test "a hidden element drops out of the accessibility tree, and what shows inside it stays" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Bands.Log = .{ .hides = false };
    const driver = try harness.openWindow(Bands, .{ .log = &log }, .{ .size = .{ .w = 200, .h = 200 } });
    try driver.enableAccessibility();
    try testing.expect(std.meta.isError(driver.findAccessible(.{ .role = .label, .name = "nothing" })));
    _ = try driver.findAccessible(.{ .role = .label, .name = "words" });

    log.hides = true;
    driver.window.invalidate();
    try driver.settle();
    try testing.expectError(error.TargetNotFound, driver.findAccessible(.{ .role = .label, .name = "words" }));
}

test "a steady frame of a window that hides elements allocates nothing" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Bands.Log = .{};
    const driver = try harness.openWindow(Bands, .{ .log = &log }, .{ .size = .{ .w = 200, .h = 200 } });
    driver.window.invalidate();
    try driver.settle();
    driver.window.invalidate();
    try driver.settle();
    try testing.expectEqual(0, driver.lastFrame().allocations);
}

/// The bands of `Bands`, hidden and shown again by a sheet's classes.
const Sheeted = struct {
    pub const Props = struct { log: *Log };

    const Log = struct {
        hides: bool = true,
        clicks: u32 = 0,
    };

    const sheet = ".hidden { visibility: hidden } .shown { visibility: visible } .inherits { visibility: inherit }";

    pub fn render(_: *Sheeted, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const hidden: []const Tape.Class = &.{.fromName("hidden")};
        const band = ui.open(.{ .id = .named("band"), .width = .fill, .background = Bands.green, .padding = .all(2), .classes = if (props.log.hides) hidden else &.{} });
        defer ui.close(band);
        ui.close(ui.open(.{ .id = .named("shown"), .width = .{ .fixed = 50 }, .height = .{ .fixed = 10 }, .background = Bands.blue, .classes = &.{.fromName("shown")} }));
        const button = ui.open(.{ .id = .named("button"), .width = .{ .fixed = 50 }, .height = .{ .fixed = 10 }, .background = Bands.yellow, .clickable = true, .classes = &.{.fromName("inherits")} });
        if (ui.wasClicked(button)) props.log.clicks += 1;
        ui.close(button);
    }
};

test "a sheet hides an element with visibility, and a child it makes visible shows" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Sheeted.Log = .{};
    const driver = try harness.openWindow(Sheeted, .{ .log = &log }, .{ .size = .{ .w = 200, .h = 200 }, .sheet = Sheeted.sheet });
    const gpa = testing.allocator;
    {
        const records = try driver.records(gpa);
        defer gpa.free(records);
        try testing.expectEqual(0, countColor(records, Bands.green));
        try testing.expectEqual(0, countColor(records, Bands.yellow));
        try testing.expectEqual(1, countColor(records, Bands.blue));
    }
    // `inherit` takes the hidden band's visibility, so the button takes no
    // click.
    try driver.click(.{ .id = .named("button") });
    try testing.expectEqual(0, log.clicks);
    const band = (try driver.find(.{ .id = .named("band") })).rect;

    // Without the class, everything shows where it stood.
    log.hides = false;
    driver.window.invalidate();
    try driver.settle();
    const records = try driver.records(gpa);
    defer gpa.free(records);
    try testing.expectEqual(1, countColor(records, Bands.green));
    try testing.expectEqual(1, countColor(records, Bands.yellow));
    try testing.expectEqual(band, (try driver.find(.{ .id = .named("band") })).rect);
    try driver.click(.{ .id = .named("button") });
    try testing.expectEqual(1, log.clicks);
}

/// A band hidden by its body, holding a view whose elements show where they
/// declare `visible`: a pad that shows and takes clicks and the focus, one
/// that inherits the band's visibility, a label that shows and one that
/// does not, and a view mounted in the view, in an element that inherits,
/// whose own pad shows.
const Mounted = struct {
    pub const Props = struct { log: *Log };

    const Log = struct {
        hides: bool = true,
        shown_clicks: u32 = 0,
        plain_clicks: u32 = 0,
        /// How often the body of each view inside the band ran.
        panel_runs: u32 = 0,
        leaf_runs: u32 = 0,
    };

    const magenta: Color = .rgb(0xff00ff);

    pub fn render(_: *Mounted, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const band = ui.open(.{ .id = .named("band"), .width = .fill, .background = Bands.green, .padding = .all(2) });
        defer ui.close(band);
        if (props.log.hides) ui.styleVisibility(.hidden);
        _ = ui.mount(Panel, .{ .log = props.log }, .{ .id = .named("panel"), .width = .fill });
    }

    const Panel = struct {
        pub const Props = struct { log: *Log };

        pub fn render(_: *Panel, ui: *Ui, props: Panel.Props) !void {
            props.log.panel_runs += 1;
            const column = ui.open(.{ .width = .fill, .gap = 2 });
            defer ui.close(column);
            const shown = ui.open(.{ .id = .named("shown"), .width = .{ .fixed = 50 }, .height = .{ .fixed = 10 }, .background = Bands.blue, .clickable = true, .focusable = true });
            ui.styleVisibility(.visible);
            if (ui.wasClicked(shown)) props.log.shown_clicks += 1;
            ui.close(shown);
            const plain = ui.open(.{ .id = .named("plain"), .width = .{ .fixed = 50 }, .height = .{ .fixed = 10 }, .background = Bands.yellow, .clickable = true, .focusable = true });
            if (ui.wasClicked(plain)) props.log.plain_clicks += 1;
            ui.close(plain);
            {
                const label = ui.open(.{});
                defer ui.close(label);
                ui.styleVisibility(.visible);
                ui.write("seen", .{});
            }
            ui.write("unseen", .{});
            _ = ui.mount(Leaf, .{ .log = props.log }, .{ .id = .named("leaf"), .width = .{ .fixed = 50 }, .height = .{ .fixed = 10 } });
        }
    };

    const Leaf = struct {
        pub const Props = struct { log: *Log };

        pub fn render(_: *Leaf, ui: *Ui, props: Leaf.Props) !void {
            props.log.leaf_runs += 1;
            const pad = ui.open(.{ .id = .named("deep"), .width = .fill, .height = .fill, .background = magenta });
            defer ui.close(pad);
            ui.styleVisibility(.visible);
        }
    };
};

/// Shows or hides the band of `Mounted` and runs the frames that follow.
fn hideBand(driver: anytype, log: *Mounted.Log, hides: bool) !void {
    log.hides = hides;
    driver.window.invalidate();
    try driver.settle();
}

test "a view in a hidden element hides element by element, and what declares visible shows, with no body of the view run" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Mounted.Log = .{};
    const driver = try harness.openWindow(Mounted, .{ .log = &log }, .{ .size = .{ .w = 200, .h = 200 } });
    const gpa = testing.allocator;
    const hidden_glyphs = glyphs: {
        const records = try driver.records(gpa);
        defer gpa.free(records);
        try testing.expectEqual(0, countColor(records, Bands.green));
        try testing.expectEqual(0, countColor(records, Bands.yellow));
        try testing.expectEqual(1, countColor(records, Bands.blue));
        // The pad of the view inside the view shows too.
        try testing.expectEqual(1, countColor(records, Mounted.magenta));
        break :glyphs countGlyphs(records);
    };
    // `seen` shows, and `unseen` does not.
    try testing.expect(hidden_glyphs > 0);
    const shown_at = (try driver.find(.{ .id = .named("shown") })).rect;
    const runs = .{ log.panel_runs, log.leaf_runs };

    // Shown, the band paints everything, and the views inside paint again
    // with no body run.
    try hideBand(driver, &log, false);
    {
        const records = try driver.records(gpa);
        defer gpa.free(records);
        try testing.expectEqual(1, countColor(records, Bands.green));
        try testing.expectEqual(1, countColor(records, Bands.yellow));
        try testing.expectEqual(1, countColor(records, Bands.blue));
        try testing.expectEqual(1, countColor(records, Mounted.magenta));
        try testing.expect(countGlyphs(records) > hidden_glyphs);
    }
    try testing.expectEqual(runs, .{ log.panel_runs, log.leaf_runs });
    try testing.expectEqual(shown_at, (try driver.find(.{ .id = .named("shown") })).rect);

    // Hidden again, it is as it was.
    try hideBand(driver, &log, true);
    const records = try driver.records(gpa);
    defer gpa.free(records);
    try testing.expectEqual(0, countColor(records, Bands.green));
    try testing.expectEqual(0, countColor(records, Bands.yellow));
    try testing.expectEqual(1, countColor(records, Bands.blue));
    try testing.expectEqual(1, countColor(records, Mounted.magenta));
    try testing.expectEqual(hidden_glyphs, countGlyphs(records));
    try testing.expectEqual(runs, .{ log.panel_runs, log.leaf_runs });
}

test "an element of a view in a hidden element takes a click when it declares visible, and one that inherits does not" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Mounted.Log = .{};
    const driver = try harness.openWindow(Mounted, .{ .log = &log }, .{ .size = .{ .w = 200, .h = 200 } });
    try driver.click(.{ .id = .named("shown") });
    try driver.click(.{ .id = .named("plain") });
    try testing.expectEqual(1, log.shown_clicks);
    try testing.expectEqual(0, log.plain_clicks);

    try hideBand(driver, &log, false);
    try driver.click(.{ .id = .named("plain") });
    try testing.expectEqual(1, log.plain_clicks);
}

test "an element of a view in a hidden element takes the focus when it declares visible, and the focus order passes over one that inherits" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Mounted.Log = .{ .hides = false };
    const driver = try harness.openWindow(Mounted, .{ .log = &log }, .{ .size = .{ .w = 200, .h = 200 } });
    try driver.key("tab");
    try driver.key("tab");
    try testing.expect(try driver.isFocused(.{ .id = .named("plain") }));

    // Hidden, the pad that inherits loses the focus, and a tab finds the one
    // that shows, and then that one again.
    try hideBand(driver, &log, true);
    try testing.expectEqual(null, driver.window.core.focused);
    try driver.key("tab");
    try testing.expect(try driver.isFocused(.{ .id = .named("shown") }));
    try driver.key("tab");
    try testing.expect(try driver.isFocused(.{ .id = .named("shown") }));
}

test "a label of a view in a hidden element stays in the accessibility tree when it declares visible, and one that inherits drops out" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Mounted.Log = .{ .hides = false };
    const driver = try harness.openWindow(Mounted, .{ .log = &log }, .{ .size = .{ .w = 200, .h = 200 } });
    try driver.enableAccessibility();
    _ = try driver.findAccessible(.{ .role = .label, .name = "seen" });
    _ = try driver.findAccessible(.{ .role = .label, .name = "unseen" });

    try hideBand(driver, &log, true);
    _ = try driver.findAccessible(.{ .role = .label, .name = "seen" });
    try testing.expectError(error.TargetNotFound, driver.findAccessible(.{ .role = .label, .name = "unseen" }));

    try hideBand(driver, &log, false);
    _ = try driver.findAccessible(.{ .role = .label, .name = "unseen" });
}

test "a steady frame of a window with a view in a hidden element allocates nothing" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Mounted.Log = .{};
    const driver = try harness.openWindow(Mounted, .{ .log = &log }, .{ .size = .{ .w = 200, .h = 200 } });
    try hideBand(driver, &log, false);
    try hideBand(driver, &log, true);
    try hideBand(driver, &log, true);
    try testing.expectEqual(0, driver.lastFrame().allocations);
}
