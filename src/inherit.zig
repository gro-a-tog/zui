//! Inheritance: how the font, font size, line height and color an element
//! declares reach the texts and icons inside it, at any depth and across
//! views. A text copies what it does not set from its parent's group as it
//! is declared. A change of what a slot hands its view runs no body, unless
//! the body called `Ui.inherited`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const flows = @import("layout/flows.zig");
const style = @import("style.zig");
const Tape = @import("Tape.zig");
const Core = @import("Window.zig");

pub const Groups = @import("inherit/Groups.zig");
pub const Group = Groups.Group;

/// What the window keeps for each view of what its slot hands it.
pub const Handed = struct {
    /// The group its slot hands it, every sheet's values in it. Its first
    /// element takes it as its parent's.
    group: Group = .defaults,
    /// The group the elements declared in Zig around its slot hand it,
    /// which `Ui.mount` compares. It is `group` in a window with no sheet.
    declared: Group = .defaults,
    /// The hash of the props its body last ran with, with no group mixed
    /// in, which tells a change of props from a change of group.
    props_hash: u64 = 0,
    /// The view's `renders` in the run of its body that last called
    /// `Ui.inherited`, or 0 for none, since a view that ran has a count of
    /// at least one. A run need store nothing for it.
    read_at: u32 = 0,

    /// Whether the body of view `row`, which `handed` is for, called
    /// `Ui.inherited` the last time it rendered.
    pub fn isReading(handed: Handed, core: *const Core, row: u32) bool {
        return handed.read_at == core.views.items(.renders)[row];
    }
};

/// What the window keeps to restyle views with no body.
pub const Restyles = struct {
    /// The views to restyle after the bodies, in the order their slots
    /// handed them a new group, which puts a view before the views it
    /// mounts.
    queue: std.ArrayList(Queued) = .empty,
    /// For each element of the view being restyled, the group it hands down
    /// and the element its texts take their color from.
    groups: std.ArrayList(Group) = .empty,
    sources: std.ArrayList(u32) = .empty,
    /// What restyling did since it was last set to zero.
    stats: Stats = .{},

    pub const Queued = struct {
        row: u32,
        /// The key of the view, which tells it from a view that took its row
        /// after it was destroyed.
        key: Tape.Key,
    };

    pub fn deinit(restyles: *Restyles, gpa: Allocator) void {
        restyles.queue.deinit(gpa);
        restyles.groups.deinit(gpa);
        restyles.sources.deinit(gpa);
        restyles.* = undefined;
    }

    /// Makes room for the elements of a view of `len` elements.
    pub fn reserve(restyles: *Restyles, gpa: Allocator, len: usize) Allocator.Error!void {
        try restyles.groups.resize(gpa, len);
        try restyles.sources.resize(gpa, len);
    }
};

/// What restyling with no body did.
pub const Stats = struct {
    /// Views restyled because their slot handed them a new group.
    views: u32 = 0,
    /// Texts and icons whose values changed.
    changed: u32 = 0,
};

/// What a restyle changed of an element, the larger the more work it
/// makes.
pub const Change = enum(u8) {
    none,
    /// Something paint reads.
    paint,
    /// Something layout reads.
    layout,

    pub fn max(a: Change, b: Change) Change {
        return @fromBackingInt(@max(@backingInt(a), @backingInt(b)));
    }
};

/// What became of a view handed a group.
pub const Hand = enum {
    /// Its group is the one it had.
    same,
    /// Its group changed and its body read it, so it is marked to run.
    marked,
    /// Its group changed, and it needs a restyle.
    changed,
};

/// Gives view `child` the group `group` from its slot. A view whose body
/// read what it inherits is marked to run.
pub fn handDown(core: *Core, child: u32, group: Group) Hand {
    const record = &core.handed.items[child];
    if (record.group == group) return .same;
    record.group = group;
    if (core.styles == null) record.declared = group;
    if (!record.isReading(core, child)) return .changed;
    core.invalidate(child);
    return .marked;
}

/// Puts view `row` on the queue of views to restyle with no body.
pub fn queue(core: *Core, row: u32) Allocator.Error!void {
    try core.restyles.queue.append(core.gpa, .{ .row = row, .key = core.views.items(.key)[row] });
}

/// Whether `queued` is still the view it was when it was queued.
pub fn isLive(core: *const Core, queued: Restyles.Queued) bool {
    return core.by_key.get(queued.key) == queued.row;
}

/// Restyles each view on the queue, and those they hand a new group in
/// turn, in a window with no sheet, and empties the queue.
pub fn restyleQueued(core: *Core) Allocator.Error!void {
    var i: usize = 0;
    while (i < core.restyles.queue.items.len) : (i += 1) {
        const queued = core.restyles.queue.items[i];
        if (isLive(core, queued)) try restyleView(core, queued.row);
    }
    core.restyles.queue.clearRetainingCapacity();
}

/// A group that no window hands out, which every comparison with one tells
/// apart. Only `Handed.declared` holds it, which is compared and never
/// read for its values.
const forgotten: Group = @fromBackingInt(std.math.maxInt(u32));

/// Forgets every group of the window, which met more than its limit, and
/// what each view's slot handed it, so that every mount looks at its view
/// again. A view's group is the defaults until `restyleAll` restyles every
/// view after the frame's bodies, and the groups the frame needs come back,
/// in the capacity the forgotten ones left.
pub fn forget(core: *Core) void {
    core.groups.clearRetainingCapacity();
    for (core.handed.items) |*record| {
        record.group = .defaults;
        record.declared = forgotten;
    }
    if (core.styles) |styles| styles.forgetGroups();
}

/// Ends what `forget` began, once every view was restyled and has its groups
/// again. Raises the limit to twice as many as are in use, so that a window with
/// many forgets them no more often than one with few. Lets each spacing that
/// nothing in the window has any more give its id to a new one, which only a new
/// group brings.
pub fn endForgetting(core: *Core) Allocator.Error!void {
    core.groups.limit = @max(core.groups.limit, 2 * core.groups.count());
    const table = core.groups.spacings orelse return;
    try table.beginSweep(core.gpa);
    core.groups.markSpacings();
    if (core.styles) |styles| table.mark(styles.root_font.spacing);
    for (core.views.items(.tape)) |*tape| markSpacings(table, tape);
    for (core.spares.items) |spare| {
        if (spare.tape) |tape| markSpacings(table, tape);
    }
    table.forgetUnmarked();
}

fn markSpacings(table: *style.text_spacing.Table, tape: *const Tape) void {
    for ([_][]const Tape.Text{ tape.texts.items, tape.last_texts.items }) |texts| {
        for (texts) |*run| table.mark(run.spacing);
    }
    const paragraphs = tape.paragraphScratch() orelse return;
    // Layout compares the spacing that the lines were cut for with the text's.
    for (paragraphs.kept.items) |*kept| table.mark(kept.spacing);
}

/// Restyles every view from the root, with no body, in a window with no
/// sheet: after a sheet goes, and after the groups were forgotten.
pub fn restyleAll(core: *Core) Allocator.Error!void {
    core.handed.items[Core.root].group = .defaults;
    core.handed.items[Core.root].declared = .defaults;
    try restyleTree(core, Core.root);
    core.restyles.queue.clearRetainingCapacity();
}

fn restyleTree(core: *Core, row: u32) Allocator.Error!void {
    try restyleView(core, row);
    for (core.views.items(.children)[row].items) |child| try restyleTree(core, child);
}

/// Restyles view `row` in a window with no sheet, from the group its slot
/// hands it and what its elements, texts and icons declared. Marks it for
/// layout or paint as what changed asks, and queues each view it mounts
/// whose group changed.
pub fn restyleView(core: *Core, row: u32) Allocator.Error!void {
    const gpa = core.gpa;
    const tape = &core.views.items(.tape)[row];
    const nodes = tape.nodes.slice();
    const restyles = &core.restyles;
    try restyles.reserve(gpa, nodes.len);
    restyles.stats.views += 1;
    const groups = restyles.groups.items;
    const sources = restyles.sources.items;
    const base = core.handed.items[row].group;
    const records = tape.inherited.items;
    var next: usize = 0;
    var change: Change = .none;
    for (nodes.items(.kind), nodes.items(.parent), nodes.items(.payload), 0..) |kind, parent, payload, n| {
        const outer = if (parent == n) base else groups[parent];
        const outer_source = if (parent == n) 0 else sources[parent];
        switch (kind) {
            .text => change = change.max(try restyleText(core, &tape.texts.items[payload], outer, outer_source)),
            .icon => change = change.max(try restyleIcon(core, tape, @intCast(n), &tape.icons.items[payload], outer, outer_source)),
            .box, .slot => {
                groups[n] = outer;
                sources[n] = outer_source;
                if (next < records.len and records[next].node == n) {
                    const declared = records[next].declared;
                    next += 1;
                    groups[n] = try core.groups.step(gpa, outer, declared);
                    if (declared.color != null) sources[n] = @intCast(n);
                }
                if (kind == .slot and handDown(core, payload, groups[n]) == .changed) try queue(core, payload);
            },
        }
    }
    tape.spacings = core.groups.spacings;
    if (tape.spacings) |table| if (table.has_modes) {
        const was = if (tape.layout_scratch) |scratch| scratch.mode else .horizontal_tb;
        const writing = core.groups.spacingOf(core.groups.get(base).spacing).writing;
        try flows.noteModes(tape, gpa, writing);
        if (writing.mode != was) change = .layout;
    };
    try mark(core, row, change);
}

/// Gives text `run` the values of `group` for what it does not set itself,
/// with its color from element `source`, and says what changed.
pub fn restyleText(core: *Core, run: *Tape.Text, group: Group, source: u32) Allocator.Error!Change {
    const value = core.groups.get(group);
    const own = run.own;
    var font = run.font;
    if (!own.font) {
        font = value.font;
        if (own.weight) font.weight = run.font.weight;
    }
    const size = if (own.size) run.size else value.size;
    const line_height = if (own.line_height) run.line_height else value.line_height;
    var change: Change = .none;
    const has_font_changed = !std.meta.eql(font, run.font) or size != run.size;
    if (has_font_changed or line_height != run.line_height or value.spacing != run.spacing) {
        run.is_respaced = !has_font_changed and value.spacing != run.spacing and core.groups.spacings.?.hasSameVariant(run.spacing, value.spacing);
        run.font = font;
        run.size = size;
        run.line_height = line_height;
        run.spacing = value.spacing;
        // A text takes the wrapping of its spacing when it is next found.
        run.unwrap();
        // The shaped line and the size were for the old values.
        run.line = .none;
        run.used = 0;
        run.has_content = false;
        change = .layout;
    }
    if (!own.color and (!std.meta.eql(value.color, run.color) or run.color_source != source)) {
        run.color = value.color;
        run.color_source = source;
        change = change.max(.paint);
    }
    if (change != .none) core.restyles.stats.changed += 1;
    return change;
}

/// Gives the icon `drawn` at `node` of `tape` the values of `group` for
/// what it does not set itself, with its color from element `source`, and
/// says what changed. An icon that takes its size from around it is as
/// tall as the font size, and its element as wide as its proportions make
/// it.
pub fn restyleIcon(core: *Core, tape: *Tape, node: u32, drawn: *Tape.Icon, group: Group, source: u32) Allocator.Error!Change {
    const value = core.groups.get(group);
    var change: Change = .none;
    if (!drawn.own.size) {
        const layout = &tape.nodes.items(.layout)[node];
        const height = value.size;
        const width = height * @as(f32, @floatFromInt(drawn.drawn.width)) / @as(f32, @floatFromInt(drawn.drawn.height));
        if (!std.meta.eql(layout.height, style.Sizing{ .fixed = height })) {
            layout.width = .{ .fixed = width };
            layout.height = .{ .fixed = height };
            change = .layout;
        }
    }
    if (!drawn.own.color and (!std.meta.eql(value.color, drawn.color) or drawn.color_source != source)) {
        drawn.color = value.color;
        drawn.color_source = source;
        change = change.max(.paint);
    }
    if (change != .none) core.restyles.stats.changed += 1;
    return change;
}

/// Marks view `row` for what `change` asks: layout of it and of every
/// view around it, whose size may follow, or a paint of it alone.
pub fn mark(core: *Core, row: u32, change: Change) Allocator.Error!void {
    switch (change) {
        .none => {},
        .paint => try markPaint(core, row),
        .layout => markLayout(core, row),
    }
}

/// Marks view `row` and every view around it to lay out again, with no
/// size kept, as a body that ran marks its view.
pub fn markLayout(core: *Core, row: u32) void {
    const views = core.views.slice();
    const dirty = views.items(.dirty);
    const parents = views.items(.parent);
    const nodes = &views.items(.tape)[row].nodes;
    if (nodes.len > 0) {
        const first = nodes.items(.layout)[0];
        dirty[row].takes_width = first.width == .grow or first.width == .percent;
        dirty[row].takes_height = first.height == .grow or first.height == .percent;
    }
    var at = row;
    while (true) {
        dirty[at].layout = true;
        dirty[at].has_content = false;
        dirty[at].has_measured = false;
        if (parents[at] == at) break;
        at = parents[at];
    }
}

/// Marks view `row` to paint again where it is, with no layout.
pub fn markPaint(core: *Core, row: u32) Allocator.Error!void {
    const marks = &core.views.items(.dirty)[row];
    if (marks.paint) return;
    try core.repaint.append(core.gpa, row);
    marks.paint = true;
}

/// What a table reads of its captions and cells that CSS inherits:
/// `caption-side` (CSS 2.2 §17.4.1) and `empty-cells` (§17.6.1.1). Each
/// field's default is CSS's initial value.
pub const TableValues = struct {
    border_collapse: style.BorderCollapse = .separate,
    border_spacing: style.BorderSpacing = .{},
    caption_side: style.CaptionSide = .top,
    empty_cells: style.EmptyCells = .show,
};

/// Writes into `out` the `TableValues` each element of a tape takes: what it
/// declares, or else what its parent takes, or the initial values at the
/// view's first element. `ends` holds each element's end, and `index` its
/// record in `rare_layouts`, or `Tape.RareLayout.none`. A table and its parts
/// are always in one tape, since a slot is no part of a table, so one pass
/// with a stack needs no group.
pub fn handDownTable(ends: []const u32, index: []const u32, rare_layouts: []const Tape.RareLayout, out: []TableValues) void {
    const Open = struct { end: u32, values: TableValues };
    var open: [64]Open = undefined;
    var depth: usize = 0;
    for (out, 0..) |*taken, i| {
        while (depth > 0 and open[depth - 1].end <= i) depth -= 1;
        var values: TableValues = if (depth > 0) open[depth - 1].values else .{};
        if (index[i] != Tape.RareLayout.none) {
            const record = &rare_layouts[index[i]];
            const own = record.table;
            if (own.has_border_collapse or own.has_border_spacing or own.has_caption_side or own.has_empty_cells) {
                if (own.has_border_collapse) values.border_collapse = own.border_collapse;
                if (own.has_border_spacing) values.border_spacing = record.border_spacing;
                if (own.has_caption_side) values.caption_side = own.caption_side;
                if (own.has_empty_cells) values.empty_cells = own.empty_cells;
                // Past the room, the deepest stays as it was declared.
                if (depth == open.len) depth -= 1;
                open[depth] = .{ .end = ends[i], .values = values };
                depth += 1;
            }
        }
        taken.* = values;
    }
}

const testing = std.testing;
const geometry = @import("geometry.zig");
const Ui = @import("Ui.zig");
const TestWindow = @import("testing.zig").Window;
const Color = geometry.Color;

/// The color and the font size of each glyph `window` painted, in order.
/// The testing text stack makes a glyph half as wide as its size.
fn glyphs(window: *const TestWindow, out: []Glyph) ![]const Glyph {
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var len: usize = 0;
    for (records) |record| {
        if (record.kind != .glyph) continue;
        out[len] = .{ .color = record.color, .size = record.rect.w * 2 };
        len += 1;
    }
    return out[0..len];
}

const Glyph = struct { color: Color, size: f32 };

/// Elements nested `depth` deep, each of which sets its own color and
/// holds a text, its depth as the blue of the color.
const Nested = struct {
    pub const Props = struct { depth: usize };

    pub fn render(_: *Nested, ui: *Ui, props: Props) !void {
        var nodes: [128]Ui.Node = undefined;
        for (nodes[0..props.depth], 0..) |*node, i| {
            node.* = ui.open(.{});
            ui.styleText(.{ .color = .rgb(@intCast(i)) });
            ui.write("x", .{});
        }
        var at = props.depth;
        while (at > 0) {
            at -= 1;
            ui.close(nodes[at]);
        }
    }
};

test "100 nested elements that each set a color draw each text in its own color" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Nested, .{ .depth = 100 }, .{});
    defer window.deinit();
    try window.frame();
    var buffer: [100]Glyph = undefined;
    const painted = try glyphs(&window, &buffer);
    try testing.expectEqual(100, painted.len);
    for (painted, 0..) |glyph, i| try testing.expectEqual(Color.rgb(@intCast(i)), glyph.color);
}

/// The style a page hands down, which the tests change between frames.
const Ink = struct {
    color: Color = .rgb(0x102030),
    size: f32 = 14,
    /// Times each view's body ran.
    runs: [3]u32 = @splat(0),
};

/// A page that sets `ink` on the element around a view, which mounts a
/// view of the type `Inner`.
fn Page(comptime Inner: type) type {
    return struct {
        pub const Props = struct { ink: *Ink };

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            props.ink.runs[0] += 1;
            const page = ui.open(.{});
            defer ui.close(page);
            ui.styleText(.{ .color = props.ink.color, .size = props.ink.size });
            _ = ui.mount(Inner, .{ .ink = props.ink }, .{});
        }
    };
}

/// A view that declares a text and sets nothing.
const Leaf = struct {
    pub const Props = struct { ink: *Ink };

    pub fn render(_: *Leaf, ui: *Ui, props: Props) !void {
        props.ink.runs[2] += 1;
        const box = ui.open(.{});
        defer ui.close(box);
        ui.write("ab", .{});
    }
};

/// A view that mounts a `Leaf` and declares nothing else.
const Middle = struct {
    pub const Props = struct { ink: *Ink };

    pub fn render(_: *Middle, ui: *Ui, props: Props) !void {
        props.ink.runs[1] += 1;
        const box = ui.open(.{});
        defer ui.close(box);
        _ = ui.mount(Leaf, .{ .ink = props.ink }, .{});
    }
};

/// A view that reads what it inherits and draws a text in that color as
/// its own, as a body that computes from the computed style would.
const Reader = struct {
    pub const Props = struct { ink: *Ink };

    pub fn render(_: *Reader, ui: *Ui, props: Props) !void {
        props.ink.runs[2] += 1;
        const box = ui.open(.{});
        defer ui.close(box);
        const around = ui.inherited();
        ui.write("ab", .{ .color = around.color, .size = around.size });
    }
};

test "a view whose inherited color changes repaints and runs no body" {
    var ink: Ink = .{};
    var window: TestWindow = try .init(testing.allocator, testing.io, Page(Leaf), .{ .ink = &ink }, .{});
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(1, ink.runs[2]);

    ink.color = .rgb(0x405060);
    window.invalidate();
    try window.frame();
    const stats = window.core.stats;
    try testing.expectEqual(1, stats.views_rendered);
    try testing.expectEqual(1, ink.runs[2]);
    // The page ran and was laid out. The leaf only painted again.
    try testing.expectEqual(1, stats.layouts);
    try testing.expectEqual(2, stats.segments_painted);
    var buffer: [2]Glyph = undefined;
    for (try glyphs(&window, &buffer)) |glyph| try testing.expectEqual(Glyph{ .color = .rgb(0x405060), .size = 14 }, glyph);
}

test "a view whose inherited font size changes is laid out again and runs no body" {
    var ink: Ink = .{};
    var window: TestWindow = try .init(testing.allocator, testing.io, Page(Leaf), .{ .ink = &ink }, .{});
    defer window.deinit();
    try window.frame();
    const width = window.core.views.items(.size)[1].w;

    ink.size = 28;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(1, window.core.stats.views_rendered);
    try testing.expectEqual(1, ink.runs[2]);
    try testing.expectEqual(2, window.core.stats.layouts);
    try testing.expectEqual(2 * width, window.core.views.items(.size)[1].w);
    var buffer: [2]Glyph = undefined;
    for (try glyphs(&window, &buffer)) |glyph| try testing.expectEqual(28, glyph.size);
}

test "a view whose body read what it inherits runs again when it changes" {
    var ink: Ink = .{};
    var window: TestWindow = try .init(testing.allocator, testing.io, Page(Reader), .{ .ink = &ink }, .{});
    defer window.deinit();
    try window.frame();
    window.invalidate();
    try window.frame();
    // The same group runs nothing.
    try testing.expectEqual(1, ink.runs[2]);

    ink.color = .rgb(0x405060);
    window.invalidate();
    try window.frame();
    try testing.expectEqual(2, ink.runs[2]);
    var buffer: [2]Glyph = undefined;
    for (try glyphs(&window, &buffer)) |glyph| try testing.expectEqual(Color.rgb(0x405060), glyph.color);
}

test "a restyle reaches the views below a view whose body does not run" {
    var ink: Ink = .{};
    var window: TestWindow = try .init(testing.allocator, testing.io, Page(Middle), .{ .ink = &ink }, .{});
    defer window.deinit();
    try window.frame();

    ink.color = .rgb(0x405060);
    window.invalidate();
    try window.frame();
    try testing.expectEqual([3]u32{ 2, 1, 1 }, ink.runs);
    try testing.expectEqual(1, window.core.stats.views_rendered);
    var buffer: [2]Glyph = undefined;
    for (try glyphs(&window, &buffer)) |glyph| try testing.expectEqual(Color.rgb(0x405060), glyph.color);
}

/// A view that mounts a `Reader` and declares nothing else.
const ReaderInside = struct {
    pub const Props = struct { ink: *Ink };

    pub fn render(_: *ReaderInside, ui: *Ui, props: Props) !void {
        props.ink.runs[1] += 1;
        const box = ui.open(.{});
        defer ui.close(box);
        _ = ui.mount(Reader, .{ .ink = props.ink }, .{});
    }
};

test "a view that read what it inherits runs in the same frame below a view whose body does not" {
    var ink: Ink = .{};
    var window: TestWindow = try .init(testing.allocator, testing.io, Page(ReaderInside), .{ .ink = &ink }, .{});
    defer window.deinit();
    try window.frame();

    ink.color = .rgb(0x405060);
    window.invalidate();
    try window.frame();
    // The page ran, the restyle marked the reader, and the bodies on the
    // way to it ran again.
    try testing.expectEqual([3]u32{ 3, 2, 2 }, ink.runs);
    var buffer: [2]Glyph = undefined;
    for (try glyphs(&window, &buffer)) |glyph| try testing.expectEqual(Color.rgb(0x405060), glyph.color);
}

/// Two siblings of different sizes, each around an element that sets the
/// same color, around a text.
const Siblings = struct {
    pub const Props = struct {};

    pub fn render(_: *Siblings, ui: *Ui, _: Props) !void {
        const page = ui.open(.{});
        defer ui.close(page);
        for ([_]f32{ 20, 10 }) |size| {
            const outer = ui.open(.{});
            defer ui.close(outer);
            ui.styleText(.{ .size = size });
            const inner = ui.open(.{});
            defer ui.close(inner);
            ui.styleText(.{ .color = .rgb(0xff0000) });
            ui.write("a", .{});
        }
    }
};

test "the memo finds a group by the parent's group and the element's declarations" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Siblings, .{}, .{});
    defer window.deinit();
    try window.frame();
    var buffer: [2]Glyph = undefined;
    try testing.expectEqualSlices(Glyph, &.{
        .{ .color = .rgb(0xff0000), .size = 20 },
        .{ .color = .rgb(0xff0000), .size = 10 },
    }, try glyphs(&window, &buffer));
}

/// Elements nested deep around a view that mounts a view, styled by a
/// sheet, in a color that changes.
const Deep = struct {
    pub const Props = struct { ink: *Ink };

    pub fn render(_: *Deep, ui: *Ui, props: Props) !void {
        props.ink.runs[0] += 1;
        var nodes: [100]Ui.Node = undefined;
        for (&nodes, 0..) |*node, i| {
            node.* = ui.open(.{ .classes = if (i % 10 == 0) &.{.named("ten")} else &.{} });
            ui.styleText(.{ .size = @floatFromInt(10 + (i % 7)) });
            ui.write("x", .{});
        }
        ui.styleText(.{ .color = props.ink.color });
        _ = ui.mount(Middle, .{ .ink = props.ink }, .{});
        var at: usize = nodes.len;
        while (at > 0) {
            at -= 1;
            ui.close(nodes[at]);
        }
    }
};

test "a window that met more groups than its limit forgets them, and draws as before with no body" {
    for ([_]?[]const u8{ null, ".x { gap: 1px }" }) |sheet| {
        var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
        var ink: Ink = .{};
        var window: TestWindow = try .init(failing.allocator(), testing.io, Page(Middle), .{ .ink = &ink }, .{ .sheet = sheet });
        defer window.deinit();
        window.core.groups.limit = 4;
        try window.frame();
        var allocated_bytes: usize = 0;
        for (0..20) |i| {
            // The first rounds grow what the forgetting reuses.
            if (i == 10) allocated_bytes = failing.allocated_bytes;
            ink.color = .rgb(@intCast(0x010000 * (i + 1)));
            window.invalidate();
            try window.frame();
            try testing.expect(window.core.groups.count() <= window.core.groups.limit + 1);
            var buffer: [2]Glyph = undefined;
            for (try glyphs(&window, &buffer)) |glyph| try testing.expectEqual(ink.color, glyph.color);
        }
        try testing.expectEqual([3]u32{ 21, 1, 1 }, ink.runs);
        try testing.expectEqual(allocated_bytes, failing.allocated_bytes);
    }
}

test "a warm frame allocates nothing with deep nesting, a sheet, and a restyle with no body" {
    for ([_]?[]const u8{ null, ".ten { color: #00ff00; line-height: 20px }" }) |sheet| {
        var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
        var ink: Ink = .{};
        var window: TestWindow = try .init(failing.allocator(), testing.io, Deep, .{ .ink = &ink }, .{ .sheet = sheet });
        defer window.deinit();
        try window.frame();
        for (0..6) |round| {
            const before = failing;
            ink.color = if (round % 2 == 0) .rgb(0x405060) else .rgb(0x102030);
            window.invalidate();
            try window.frame();
            // The views below the deep elements run no body.
            try testing.expectEqual(1, window.core.stats.views_rendered);
            if (round < 3) continue;
            try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
            try testing.expectEqual(before.deallocations, failing.deallocations);
        }
        try testing.expectEqual([3]u32{ 7, 1, 1 }, ink.runs);
    }
}

test {
    _ = Groups;
}
