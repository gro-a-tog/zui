//! Block-level boxes among a paragraph's runs (CSS 2.2 §9.2.1.1): each breaks
//! the lines around it, and the inline boxes it is in, and stands between them
//! as wide as the paragraph's content box. Layout lays one out as a part of its
//! own, as it does an atomic inline, and the paragraph's lines hold it on a
//! line of its own.

const std = @import("std");
const Allocator = std.mem.Allocator;
const block = @import("block.zig");
const float = @import("float.zig");
const inline_layout = @import("inline.zig");
const ruby = @import("ruby.zig");
const style = @import("../style.zig");
const table = @import("table.zig");
const Tape = @import("../Tape.zig");
const wrap = @import("../text/wrap.zig");
const Content = inline_layout.Content;
const Edge = inline_layout.Edge;
const Fragment = inline_layout.Fragment;
const Kept = inline_layout.Kept;
const Line = inline_layout.Line;
const Lines = inline_layout.Lines;
const OnLine = inline_layout.OnLine;
const Shaped = inline_layout.Shaped;
const Unit = inline_layout.Unit;

/// A block-level box on a line of its own.
pub const Item = struct {
    /// Its unit, as an index into the paragraph's units.
    unit: u32,
    /// Its margins above and below in device pixels, with those of its children
    /// that collapse with them.
    margins: [2]f32,
    /// How many of the paragraph's floats stood before its line was cut.
    float_count: u32 = 0,

    fn of(unit: u32, kept: *const Kept, offset: u32, scale: f32) Item {
        if (offset - 1 >= kept.float_rects.items.len) return .{ .unit = unit, .margins = @splat(0) };
        const rect = kept.float_rects.items[offset - 1];
        const extent = kept.float_extents.items[offset - 1];
        return .{ .unit = unit, .margins = .{ rect.y * scale, (extent.h - rect.y - rect.h) * scale } };
    }

    fn startsBefore(glyph: u32, units: []const Unit, item: Item) bool {
        return units[item.unit].first < glyph;
    }
};

/// The floats beside the block-level boxes of a paragraph, which each is laid
/// out around, from the corner of its margin box in logical pixels.
pub const Beside = struct {
    now: Floats = .empty,
    /// What `now` held before the last `gatherBeside`.
    before: Floats = .empty,

    /// A float beside the box at `offset` from the paragraph's element. The
    /// boxes come in order.
    const Floats = std.MultiArrayList(struct { offset: u32, area: float.Area });

    pub fn deinit(beside: *Beside, gpa: Allocator) void {
        beside.now.deinit(gpa);
        beside.before.deinit(gpa);
        beside.* = undefined;
    }

    /// The floats beside the box at `offset`.
    pub fn of(beside: *const Beside, offset: u32) []const float.Area {
        return areasOf(&beside.now, offset);
    }

    /// Whether the last `gatherBeside` found others beside the box at `offset`
    /// than the one before it.
    pub fn isChanged(beside: *const Beside, offset: u32) bool {
        return !isSame(beside.of(offset), areasOf(&beside.before, offset));
    }

    fn areasOf(floats: *const Floats, offset: u32) []const float.Area {
        const slice = floats.slice();
        const first, const end = std.sort.equalRange(u32, slice.items(.offset), offset, orderOffset);
        return slice.items(.area)[first..end];
    }

    fn orderOffset(offset: u32, item: u32) std.math.Order {
        return std.math.order(offset, item);
    }

    fn isSame(a: []const float.Area, b: []const float.Area) bool {
        if (a.len != b.len) return false;
        for (a, b) |one, other| if (!std.meta.eql(one, other)) return false;
        return true;
    }
};

/// Finds the floats beside each block-level box of the paragraph at `kept`,
/// where its lines are now, and returns whether any changed.
pub noinline fn gatherBeside(kept: *Kept, gpa: Allocator, scale: f32) Allocator.Error!bool {
    const lines = &kept.lines;
    const beside = &kept.beside;
    std.mem.swap(Beside.Floats, &beside.now, &beside.before);
    beside.now.clearRetainingCapacity();
    const areas = if (lines.float_sizes.items.len != 0) lines.areas.items else lines.around.items;
    for (lines.blocks.items) |item| {
        const rect = lines.unit_rects.items[item.unit];
        if (rect.w < 0) continue;
        for (areas[0..@min(item.float_count, areas.len)]) |area| {
            if (!area.isBeside(rect.y, std.math.inf(f32))) continue;
            try beside.now.append(gpa, .{ .offset = kept.shaped.units.items[item.unit].element, .area = area.seenFrom(0, rect.y, 1 / scale) });
        }
    }
    const now = beside.now.slice();
    const before = beside.before.slice();
    return !std.mem.eql(u32, now.items(.offset), before.items(.offset)) or !Beside.isSame(now.items(.area), before.items(.area));
}

/// Whether `display` makes a block-level box of an element inside a paragraph.
/// zui's own `flex` is the default of every element, and so an inline box.
pub inline fn isBlockLevel(display: style.Display) bool {
    return display == .block or display == .flow_root or display == .table;
}

/// Whether element `n` of `part`, a tape or the part of one that layout
/// gathered, is a block-level box where a paragraph's lines hold it, outside a
/// ruby.
pub noinline fn isInPart(part: *const Tape, n: u32) bool {
    for (part.rare_layouts.items) |*record| {
        if (record.node == n) return record.float == .none and isBlockLevel(record.display) and !ruby.isInlinized(part, n);
    }
    return false;
}

/// Empties `part` and gives it a root for a block-level box to stand in, a
/// block formatting context as wide as `width`, or as the box where that is
/// null, with room for `count` elements after it.
pub noinline fn open(gpa: Allocator, part: *Tape, width: ?f32, count: u32) Allocator.Error!void {
    var root = table.missing_element;
    root.end = count + 1;
    if (width) |length| root.layout.width = .{ .fixed = length };
    try part.nodes.ensureTotalCapacity(gpa, count + 1);
    part.nodes.appendAssumeCapacity(root);
    try part.rare_layouts.append(gpa, .{ .node = 0, .display = .flow_root });
}

/// Appends the unit of block-level box `n`, inside the innermost inline box
/// `box` of the paragraph at element `first`, with a forced break on each side
/// that no line is empty at.
pub noinline fn append(
    system: anytype,
    gpa: Allocator,
    tape: *const Tape,
    paragraphs: *const inline_layout.Scratch,
    kept: *Kept,
    first: u32,
    n: u32,
    box: u32,
    scale: f32,
) @TypeOf(system.*).Error!void {
    const own_gpa = paragraphs.gpa;
    const shaped = &kept.shaped;
    const offset = n - first;
    const before: u32 = @intCast(shaped.text.items.len);
    if (startsWithRoom(shaped, paragraphs.edges.items, box)) {
        // The start edge of a box stays on the line before (css-break-3 §5.4),
        // where the break takes a glyph to hold it.
        try shaped.units.append(own_gpa, .{
            .element = shaped.boxes.items[box].element,
            .box = box,
            .first = 0,
            .end = 0,
            .is_atomic = true,
            .text_start = before,
            .text_end = before + 1,
        });
        try shaped.text.append(own_gpa, '\n');
    } else if (!isLineEmpty(shaped)) {
        try shaped.text.append(own_gpa, '\n');
    }
    const start: u32 = @intCast(shaped.text.items.len);
    const height = if (offset - 1 < kept.sizes.items.len) kept.sizes.items[offset - 1].h * scale else 0;
    try kept.lines.blocks.append(own_gpa, .of(@intCast(shaped.units.items.len), kept, offset, scale));
    try shaped.units.append(own_gpa, .{
        .element = offset,
        .box = box,
        .first = 0,
        .end = 0,
        .height = height,
        .ascent = try inline_layout.atomicBaseline(system, gpa, tape, paragraphs, kept, first, n, scale) orelse height,
        .is_atomic = true,
        .text_start = start,
        .text_end = start + @as(u32, object_replacement.len),
    });
    try shaped.text.appendSlice(own_gpa, object_replacement ++ "\n");
    try kept.atomics.append(own_gpa, offset);
}

const object_replacement = "\u{fffc}";

/// Whether `box` or a box around it starts where the text of `shaped` ends
/// now, with an edge that takes room.
fn startsWithRoom(shaped: *const Shaped, edges: []const Edge, box: u32) bool {
    var b = box;
    var e = edges.len;
    while (e != 0 and edges[e - 1].offset == shaped.text.items.len) {
        e -= 1;
        if (!edges[e].is_start or edges[e].box != b) continue;
        if (shaped.boxes.items[b].hasStartRoom()) return true;
        b = shaped.boxes.items[b].parent;
    }
    return false;
}

/// Whether nothing but floats, outside markers and runs whose spaces all went
/// stands on the line that the text of `shaped` ends in.
fn isLineEmpty(shaped: *const Shaped) bool {
    var end = shaped.text.items.len;
    var units = std.mem.reverseIterator(shaped.units.items);
    while (units.next()) |unit| {
        if (unit.float == .none and unit.hang == 0 and unit.text_start != unit.text_end) break;
        end = unit.text_start;
    }
    return end == 0 or shaped.text.items[end - 1] == '\n';
}

/// Whether the text of `kept` ends in the break after a block-level box.
pub noinline fn endsInBlock(kept: *const Kept) bool {
    const last = kept.lines.blocks.getLastOrNull() orelse return false;
    const shaped = &kept.shaped;
    return shaped.units.items[last.unit].text_end + 1 == shaped.text.items.len;
}

/// Whether each block-level box of the paragraph at `kept` has the margins that
/// its content was built with.
pub noinline fn keepsMargins(kept: *const Kept, scale: f32) bool {
    for (kept.lines.blocks.items) |item| {
        const now: Item = .of(item.unit, kept, kept.shaped.units.items[item.unit].element, scale);
        if (!std.mem.eql(f32, &now.margins, &item.margins)) return false;
    }
    return true;
}

/// The index of the item on the line with the glyphs from `first` up to `end`,
/// or null.
fn find(items: []const Item, units: []const Unit, first: u32, end: u32) ?usize {
    var at: usize = 0;
    while (at < items.len and Item.startsBefore(first, units, items[at])) at += 1;
    return if (at < items.len and units[items[at].unit].first < end) at else null;
}

/// Whether the line that starts at glyph `first` holds a block-level box.
pub noinline fn startsAt(lines: *const Lines, content: Content, first: u32) bool {
    const at = std.sort.partitionPoint(wrap.Break, content.breaks, first, endsBy);
    const end = if (at < content.breaks.len) content.breaks[at].glyph else return false;
    return find(lines.blocks.items, content.units, first, end) != null;
}

fn endsBy(first: u32, item: wrap.Break) bool {
    return item.glyph <= first;
}

/// Gives `line` the height of the block-level box on it, less how far its top
/// margin collapses with the bottom one of a box right before it in the lines
/// `above`, and leaves every inline box off it. Returns false for a line that
/// holds none. `on` holds every unit on the line.
pub noinline fn stack(lines: *Lines, content: Content, line: *Line, above: []const Line, on: OnLine) bool {
    const items = lines.blocks.items;
    const index = find(items, content.units, line.first, line.end) orelse return false;
    const unit = content.units[items[index].unit];
    items[index].float_count = @intCast(if (lines.float_sizes.items.len != 0) lines.areas.items.len else lines.around.items.len);
    var overlap: f32 = 0;
    if (above.len != 0 and find(items, content.units, above[above.len - 1].first, above[above.len - 1].end) != null) {
        const last = above[above.len - 1];
        const upper = items[index - 1].margins[1];
        const lower = items[index].margins[0];
        var strut: block.Strut = .of(upper);
        strut.join(.of(lower));
        if (last.top + last.height == line.top) overlap = upper + lower - strut.collapsed();
    }
    line.height = unit.height - overlap;
    line.baseline = unit.ascent - overlap;
    @memset(lines.is_present.items, false);
    lines.is_present.items[0] = true;
    const places = content.boxes.len + on.end;
    @memset(lines.roots.items[0..places], 0);
    @memset(lines.shifts.items[0..places], 0);
    return true;
}

/// Gives each inline box that stands on no line of its own the rectangle of the
/// block-level boxes inside it.
pub noinline fn coverBoxes(lines: *Lines, content: Content) void {
    const has_fragment = lines.is_present.items;
    @memset(has_fragment, false);
    for (lines.fragments.items) |fragment| has_fragment[fragment.box] = true;
    for (lines.blocks.items) |item| {
        const rect = lines.unit_rects.items[item.unit];
        if (rect.w < 0) continue;
        var b = content.units[item.unit].box;
        while (b != 0) : (b = content.boxes[b].parent) {
            if (!has_fragment[b]) inline_layout.cover(&lines.box_rects.items[b], rect);
        }
    }
}

/// The fragment of no width that inline box `b` starts with at the end of the
/// line that the block-level box first in it ends, or null for a box that
/// starts anywhere else.
pub noinline fn startBefore(kept: *const Kept, b: u32, is_reversed: bool) ?Fragment {
    const content = kept.shaped.content();
    const items = kept.lines.blocks.items;
    const box = content.boxes[b];
    const index = find(items, content.units, box.first, box.first + 1) orelse return null;
    const unit = items[index].unit;
    // Only the break that `append` writes ends that line. It stands in no unit.
    if (unit == 0 or (index != 0 and items[index - 1].unit == unit - 1)) return null;
    if (content.units[unit - 1].text_end == content.units[unit].text_start) return null;
    const lines = kept.lines.lines.items;
    const next = std.sort.partitionPoint(Line, lines, box.first, inline_layout.startsBefore);
    if (next == 0 or next == lines.len) return null;
    const line = lines[next - 1];
    return .{ .box = b, .rect = .{
        .x = kept.penAtEnd(next - 1, is_reversed),
        .y = line.top + line.baseline - box.ascent - box.padding.top,
        .w = 0,
        .h = box.ascent + box.descent + box.padding.top + box.padding.bottom,
    } };
}
