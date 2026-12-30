//! Block-level boxes among a paragraph's runs (CSS 2.2 §9.2.1.1): each breaks
//! the lines around it, and the inline boxes it is in, and stands between them
//! as wide as the paragraph's content box. Layout lays one out as a part of its
//! own, as it does an atomic inline, and the paragraph's lines hold it on a
//! line of its own.

const std = @import("std");
const Allocator = std.mem.Allocator;
const alignment = @import("alignment.zig");
const block = @import("block.zig");
const float = @import("float.zig");
const geometry = @import("../geometry.zig");
const inline_layout = @import("inline.zig");
const phantom = @import("phantom.zig");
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
    place: Place = .{},
    /// How many of the paragraph's floats stood before its line was cut.
    float_count: u32 = 0,
    /// How many fragments of inline boxes stand on the lines before it.
    fragment_count: u32 = 0,

    fn of(unit: u32, kept: *const Kept, offset: u32, scale: f32) Item {
        if (offset - 1 >= kept.block_places.items.len) return .{ .unit = unit };
        return .{ .unit = unit, .place = kept.block_places.items[offset - 1].scaled(scale) };
    }

    fn startsBefore(glyph: u32, units: []const Unit, item: Item) bool {
        return units[item.unit].first < glyph;
    }
};

/// Where a block-level box stands in the part that laid it out.
pub const Place = struct {
    /// Its margins, with those of its children that collapse with them.
    margins: block.Margins = .{},
    /// Its top border edge, from the top of the part.
    top: f32 = 0,
    height: f32 = 0,
    /// Whether it clears floats, so that where it stands lower than its margin
    /// puts it, the margin collapses with none before it (CSS 2.2 §9.5.2).
    is_clearing: bool = false,

    fn scaled(place: Place, scale: f32) Place {
        var result = place;
        result.top *= scale;
        result.height *= scale;
        for ([_]*block.Strut{ &result.margins.top, &result.margins.bottom }) |strut| {
            strut.positive *= scale;
            strut.negative *= scale;
        }
        return result;
    }
};

/// Keeps in `kept` where the box at `offset` from the paragraph's element
/// stands in `part`, whose root `open` made `width` wide and which `scratch`
/// laid out last. The paragraph is built again where that is another place.
pub noinline fn keepPlace(kept: *Kept, gpa: Allocator, offset: u32, part: *const Tape, scratch: *const Tape.LayoutScratch, width: f32, scale: f32) Allocator.Error!void {
    const places = &kept.block_places;
    if (places.items.len < kept.float_rects.items.len) try places.appendNTimes(gpa, .{}, kept.float_rects.items.len - places.items.len);
    const rect = kept.exactOf(offset, scale);
    var place: Place = .{ .top = rect.y, .height = rect.h };
    // Every copy of the part that layout makes keeps the box right after the
    // root.
    if (scratch.has_block_entries and scratch.block.entries.items.len > 1) place.margins = scratch.block.entries.items[1].margins;
    for (part.rare_layouts.items) |*record| {
        if (record.node != 1) continue;
        place.is_clearing = record.clear != .none;
        const lengths: ?*const style.Lengths = if (record.lengths == Tape.RareLayout.none) null else &scratch.lengths.items[record.lengths];
        place.margins.top.add(lengthOf(record.margin.top, width, if (lengths) |found| found.margin.top else 0));
        place.margins.bottom.add(lengthOf(record.margin.bottom, width, if (lengths) |found| found.margin.bottom else 0));
        break;
    }
    if (std.meta.eql(places.items[offset - 1], place)) return;
    places.items[offset - 1] = place;
    kept.is_shaped = false;
}

/// A margin in logical pixels, where a percent is of `width` and has `added`.
fn lengthOf(margin: anytype, width: f32, added: f32) f32 {
    return switch (margin) {
        .fixed => |length| length,
        .percent => |fraction| (if (std.math.isFinite(width)) fraction * width else 0) + added,
        .auto, .min_content, .max_content, .fit_content => 0,
    };
}

/// Which margins of a paragraph's block-level boxes collapse with its own (CSS
/// 2.2 §8.3.1), and which `margin-trim` cuts (css-box-4 §margin-trim).
pub const Joins = bitpack struct(u8) {
    top: bool = false,
    bottom: bool = false,
    through: bool = false,
    trims_start: bool = false,
    trims_end: bool = false,
    _: u3 = 0,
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

/// Gives the root of `part` the `justify-items` of the box that holds
/// block-level box `n` of `tape`, which is the paragraph or an inline box. An
/// inline box has none, since the property does not apply to it (css-align-3
/// §6.1).
pub noinline fn takeJustifyItems(gpa: Allocator, part: *Tape, tape: *const Tape, n: u32) Allocator.Error!void {
    const around = tape.nodes.items(.parent)[n];
    const found = std.sort.binarySearch(Tape.Grid, tape.grids.items, around, orderGrid) orelse return;
    const justify = tape.grids.items[found].justify_items;
    if (!alignment.isFilling(justify)) try part.grids.append(gpa, .{ .node = 0, .justify_items = justify });
}

fn orderGrid(node: u32, record: Tape.Grid) std.math.Order {
    return std.math.order(node, record.node);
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
    const edges = paragraphs.edges.items;
    const holder = if (startsWithRoom(shaped, edges, box)) box else if (isLineEmpty(shaped)) boxWithRoom(shaped, edges) else null;
    if (holder) |held| {
        // The start edge of a box stays on the line before (css-break-3 §5.4),
        // as an empty box with an edge does (CSS 2.2 §9.4.2), where the break
        // takes a glyph to hold it.
        try shaped.units.append(own_gpa, .{
            .element = shaped.boxes.items[held].element,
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
        .ascent = if (try inline_layout.atomicBaseline(system, gpa, tape, paragraphs, kept, first, n, scale)) |stand| stand.y else height,
        .is_atomic = true,
        .text_start = start,
        .text_end = start + @as(u32, object_replacement.len),
    });
    try shaped.text.appendSlice(own_gpa, object_replacement ++ "\n");
    try kept.atomics.append(own_gpa, offset);
}

/// Gives inline box `box`, which ends where the text of `kept` ends now, a
/// glyph for an end edge that takes room where a block-level box comes right
/// before it: the edge stands on a line below that box (CSS 2.2 §9.2.1.1).
/// `last` is the offset of the last element in the inline box, whose unit this
/// is too, since the units stand in the order of their elements.
pub noinline fn holdEnd(gpa: Allocator, kept: *Kept, box: u32, last: u32) Allocator.Error!void {
    const shaped = &kept.shaped;
    if (!shaped.boxes.items[box].hasEndRoom() or !endsInBlock(kept)) return;
    const start: u32 = @intCast(shaped.text.items.len);
    try shaped.units.append(gpa, .{
        .element = last,
        .box = box,
        .first = 0,
        .end = 0,
        .is_atomic = true,
        .text_start = start,
        .text_end = start + @as(u32, word_joiner.len),
    });
    try shaped.text.appendSlice(gpa, word_joiner);
}

/// Whether `unit` of `shaped` is one that `holdEnd` made, after which a space
/// is the first of its line.
pub fn isEnd(shaped: *const Shaped, unit: Unit) bool {
    return unit.is_atomic and std.mem.eql(u8, shaped.text.items[unit.text_start..unit.text_end], word_joiner);
}

const object_replacement = "\u{fffc}";

/// A character with no soft wrap opportunity on either side of it.
const word_joiner = "\u{2060}";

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

/// The inline box with an edge that takes room where the text of `shaped` ends
/// now, or null for none.
fn boxWithRoom(shaped: *const Shaped, edges: []const Edge) ?u32 {
    var e = edges.len;
    while (e != 0 and edges[e - 1].offset == shaped.text.items.len) {
        e -= 1;
        const box = shaped.boxes.items[edges[e].box];
        if (if (edges[e].is_start) box.hasStartRoom() else box.hasEndRoom()) return edges[e].box;
    }
    return null;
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

/// The line of `kept` that holds `item`.
pub fn lineOf(kept: *const Kept, item: Item) u32 {
    const glyph = kept.shaped.units.items[item.unit].first;
    return @intCast(std.sort.partitionPoint(inline_layout.Line, kept.lines.lines.items, glyph, endsBefore));
}

fn endsBefore(glyph: u32, line: inline_layout.Line) bool {
    return line.end <= glyph;
}

/// How many of `Kept.floats` stood before the line of `item` was cut.
pub fn floatsBefore(kept: *const Kept, item: Item) usize {
    const lines = &kept.lines;
    if (lines.float_sizes.items.len == 0) return 0;
    const count = item.float_count - @min(item.float_count, lines.around.items.len);
    const letter = &kept.typographic;
    return count - @intFromBool(letter.isLetterFloating() and count > letter.letter_float);
}

/// Whether the text of `kept` ends in the break after a block-level box.
pub noinline fn endsInBlock(kept: *const Kept) bool {
    const last = kept.lines.blocks.getLastOrNull() orelse return false;
    const shaped = &kept.shaped;
    return shaped.units.items[last.unit].text_end + 1 == shaped.text.items.len;
}

/// Whether each block-level box of the paragraph at `kept` stands in its part
/// where it stood when the paragraph's content was built.
pub noinline fn keepsPlaces(kept: *const Kept, scale: f32) bool {
    for (kept.lines.blocks.items) |item| {
        const now: Item = .of(item.unit, kept, kept.shaped.units.items[item.unit].element, scale);
        if (!std.meta.eql(now.place, item.place)) return false;
    }
    return true;
}

/// The smallest rectangle around the block-level boxes of the paragraph at
/// `paragraph` of `tape` that inline box `n` holds, each as wide as the
/// anonymous box around it, which fills the paragraph (CSS 2.2 §9.2.1.1), or
/// null where it holds none.
pub noinline fn rectInside(kept: *const Kept, tape: *const Tape, paragraph: u32, n: u32, scale: f32) ?geometry.Rect {
    const rects = tape.nodes.items(.rect);
    const end = tape.nodes.items(.end)[n];
    const padding = tape.nodes.items(.layout)[paragraph].padding;
    var top = std.math.inf(f32);
    var bottom = -std.math.inf(f32);
    for (kept.lines.blocks.items) |item| {
        const at = paragraph + kept.shaped.units.items[item.unit].element;
        if (at < n or at >= end) continue;
        top = @min(top, rects[at].y);
        bottom = @max(bottom, rects[at].y + rects[at].h);
    }
    if (top > bottom) return null;
    const around = rects[paragraph];
    return .{ .x = around.x + padding.left * scale, .y = top, .w = @max(around.w - (padding.left + padding.right) * scale, 0), .h = bottom - top };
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

/// Gives `line` the block-level box on it, which the margins that collapse
/// before it put in its place after the lines `above`, and leaves every inline
/// box off it. The line ends where those after the box do. Returns false for a
/// line that holds none. `on` holds every unit on the line.
pub noinline fn stack(lines: *Lines, content: Content, line: *Line, above: []const Line, on: OnLine) bool {
    const items = lines.blocks.items;
    const flow = &lines.block_flow;
    if (above.len == 0) {
        flow.stack = .init(flow.joins.top or flow.joins.trims_start, .empty);
        flow.count = 0;
        flow.is_after_clearance = false;
    }
    const index = find(items, content.units, line.first, line.end) orelse return false;
    const item = &items[index];
    const unit = content.units[item.unit];
    item.float_count = @intCast(if (lines.float_sizes.items.len != 0) lines.areas.items.len else lines.around.items.len);
    item.fragment_count = @intCast(lines.fragments.items.len);
    if (flow.count != above.len) flow.passLines(line.top);
    const place = item.place;
    // How far floats of the part put the box below its margin.
    const drop = place.top - place.margins.top.collapsed();
    const is_cleared = place.is_clearing and drop > 0;
    if (is_cleared) flow.stack.is_leading = false;
    const top = flow.stack.place(place.margins, place.height) + drop;
    if (!place.margins.is_through) {
        flow.stack.cursor += drop;
        flow.is_after_clearance = false;
    } else if (is_cleared) {
        // What follows starts from where the box's own margins do.
        flow.stack.pending = place.margins.top;
        flow.stack.pending.join(place.margins.bottom);
        flow.stack.cursor = top - flow.stack.pending.collapsed();
        flow.is_after_clearance = true;
    }
    flow.count = @intCast(above.len + 1);
    line.height = flow.stack.cursor + flow.stack.pending.collapsed() - line.top;
    line.baseline = top - place.top + unit.ascent - line.top;
    @memset(lines.is_present.items, false);
    lines.is_present.items[0] = true;
    const places = content.boxes.len + on.end;
    @memset(lines.roots.items[0..places], 0);
    @memset(lines.shifts.items[0..places], 0);
    return true;
}

/// The margins of the block-level boxes on the lines that are cut so far.
pub const Flow = struct {
    stack: block.Stack = .init(false, .empty),
    /// How many lines there were after the last such box.
    count: u32 = 0,
    /// Whether the margins of the last such box passed through one with
    /// clearance, and so collapse with no bottom margin of the paragraph.
    is_after_clearance: bool = false,
    /// Which margins collapse with the paragraph's own, as `noteJoins` found.
    joins: Joins = .{},
    /// Those that `finish` left out of the paragraph's height.
    margins: block.Margins = .{},

    /// Has the next box come after a line that ends at `bottom`, which holds
    /// the margins on both sides of it apart.
    fn passLines(flow: *Flow, bottom: f32) void {
        flow.stack.is_leading = false;
        flow.stack.pending = .empty;
        flow.stack.cursor = bottom;
        flow.is_after_clearance = false;
    }
};

/// Leaves the margins that collapse with the paragraph's own out of the height
/// of `lines`, which are all cut, and keeps them in `Flow.margins`.
pub noinline fn finish(lines: *Lines) void {
    const flow = &lines.block_flow;
    const joins = flow.joins;
    flow.margins = .{};
    if (lines.lines.items.len == 0) return;
    // Floats alone make no line, and hold no margins apart.
    if (flow.count != lines.lineBoxes().len) flow.passLines(0);
    const has_bottom = (joins.bottom or joins.trims_end) and !flow.is_after_clearance;
    const less = if (has_bottom) flow.stack.pending.collapsed() else 0;
    flow.margins = flow.stack.finish(has_bottom, .empty, joins.through).margins;
    if (joins.trims_start or (joins.trims_end and flow.margins.is_through)) flow.margins.top = .empty;
    if (joins.trims_end or (joins.trims_start and flow.margins.is_through)) flow.margins.bottom = .empty;
    if (less == 0) return;
    lines.flow_height -= less;
    if (lines.float_sizes.items.len != 0) lines.settleHeight() else lines.size.h -= less;
}

/// Finds which margins of its block-level boxes collapse with those of the
/// paragraph at `node` of `copy`, whose entries `scratch` holds, and has its
/// lines cut again where that changed.
pub noinline fn noteJoins(kept: *Kept, copy: *const Tape, scratch: *const Tape.LayoutScratch, node: u32) void {
    const joins = joinsOf(copy, scratch, node);
    if (joins == kept.lines.block_flow.joins) return;
    kept.lines.block_flow.joins = joins;
    kept.limit = std.math.nan(f32);
}

fn joinsOf(copy: *const Tape, scratch: *const Tape.LayoutScratch, node: u32) Joins {
    const at = phantom.entryOf(copy, &scratch.block, node) orelse return .{};
    const layout = copy.nodes.items(.layout)[node];
    const record = recordOf(copy, node) orelse return .{};
    const is_open = scratch.block.entries.items[at].is_in_flow and record.isInContext(layout.scroll);
    var joins: Joins = .{
        .top = is_open and layout.padding.top == 0,
        .bottom = is_open and layout.padding.bottom == 0 and layout.height != .fixed and record.aspect_ratio <= 0 and record.contain.size != .size,
        .through = is_open and phantom.isOpen(layout, record),
    };
    if (scratch.trims_margins and record.display.isBlockOrPart()) {
        // The marks are on the tape of boxes that `margin_trim.apply` cut.
        const marks = if (recordOf(&scratch.block.boxes, at)) |trimmed| trimmed.marks else Tape.RareLayout.Marks{};
        joins.trims_start = record.contain.trims_start or (joins.top and marks.trims_lines_start);
        joins.trims_end = record.contain.trims_end or (joins.bottom and marks.trims_lines_end);
    }
    return joins;
}

fn recordOf(tape: *const Tape, node: u32) ?*const Tape.RareLayout {
    for (tape.rare_layouts.items) |*record| {
        if (record.node == node) return record;
    }
    return null;
}

/// Hands the margins that `finish` kept for the paragraph at `node` of `copy`
/// to its entry in `scratch`, where its lines are `height` high.
pub noinline fn shareMargins(kept: *const Kept, copy: *const Tape, scratch: *block.Scratch, node: u32, height: f32) void {
    const at = phantom.entryOf(copy, scratch, node) orelse return;
    const scale = kept.shaped.scale;
    var margins = kept.lines.block_flow.margins;
    for ([_]*block.Strut{ &margins.top, &margins.bottom }) |strut| {
        strut.positive /= scale;
        strut.negative /= scale;
    }
    // Browsers keep the margins at the bottom inside a box that a limit makes
    // taller or shorter than its content.
    const layout = copy.nodes.items(.layout)[node];
    const extent = height + layout.padding.top + layout.padding.bottom;
    if (!margins.is_through and layout.height == .fit and @max(@min(extent, layout.height.fit.max), layout.height.fit.min) != extent) margins.bottom = .empty;
    scratch.entries.items[at].margins = margins;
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
