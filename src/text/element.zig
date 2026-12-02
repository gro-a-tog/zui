//! A text element between a tape and a text system: its size for layout and
//! its records for paint.
//!
//! A tape and layout speak logical pixels and a text system speaks device
//! pixels, so the scale is applied here and nowhere else.
//!
//! Both functions take `system`, a pointer to a `text.System`, as
//! `Atlas.get` takes its stack: the type is known at compile time and the
//! calls are direct. Both take the number of the frame they run in. A text
//! is asked for three times in a frame that lays it out and paints it, and
//! only the first of them looks its line up and marks it as used.
//!
//! A paragraph is sized here too, through its anchor, and its runs are
//! painted by `paintRun`. Its content is built from the elements inside it,
//! shaped one item at a time through the line cache, and cut into line
//! boxes by `layout/inline.zig`. An item is a stretch of runs in one font
//! and at one size, shaped as one text so that kerning and ligatures reach
//! across the runs, as css-text-3 §2.1 asks of a change of style that
//! leaves the font as it was. Items part where the font or the size
//! changes, at an atomic inline, at an inline box's edge that takes room,
//! and between runs where a line may break, so that a run that changes
//! shapes again only the items it is in.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const inline_layout = @import("../layout/inline.zig");
const scene = @import("../scene.zig");
const text = @import("../text.zig");
const Tape = @import("../Tape.zig");
const caret = @import("caret.zig");
const line_break = @import("line_break.zig");
const wrap = @import("wrap.zig");

/// The size of text `index` of `tape` in logical pixels, as the leaf
/// callback of `layout.run` asks for it: on one row for each hard line break
/// when `width` is null, else in a box `width` wide. Only a text that wraps
/// gets more rows in a narrower box, and a text with a largest number of
/// lines never gets more than that.
pub fn measure(
    system: anytype,
    gpa: Allocator,
    tape: *Tape,
    index: u32,
    scale: f32,
    frame: u32,
    width: ?f32,
) @TypeOf(system.*).Error!geometry.Size {
    const run = &tape.texts.items[index];
    try find(system, gpa, tape, run, scale, frame);
    if (isWhole(run.*, width)) return content(system, run, scale);
    return cutMeasure(system, gpa, tape, index, scale, width);
}

/// `measure` for a text whose rows are cut, or for the anchor of a
/// paragraph, which asks for every row that could be and so comes here.
noinline fn cutMeasure(
    system: anytype,
    gpa: Allocator,
    tape: *Tape,
    index: u32,
    scale: f32,
    width: ?f32,
) @TypeOf(system.*).Error!geometry.Size {
    const run = tape.texts.items[index];
    if (run.max_lines == Tape.paragraph_lines) return measureParagraph(system, gpa, tape, index, scale, width);
    return cutSize(system, run, width, scale);
}

/// Whether a text in a box `width` wide, or of no width when it is null,
/// keeps every row whole.
fn isWhole(run: Tape.Text, width: ?f32) bool {
    return run.max_lines == null and (width == null or (run.wrap == .none and run.overflow == .visible));
}

/// The size of a text whose rows are cut, in logical pixels. A function of
/// its own keeps `measure` small enough for layout to take it inline, which
/// the benchmark's `text` scene showed in a profile.
noinline fn cutSize(system: anytype, run: Tape.Text, width: ?f32, scale: f32) geometry.Size {
    const cut = cutOf(run);
    const size = system.measure(run.line, cutWidth(cut, width, scale), cut);
    return .{ .w = size.w / scale, .h = size.h / scale };
}

/// Appends the glyph records of text `index` of `tape` to `out`, with the
/// top-left corner of the first row at the corner of `rect`, wrapped as
/// `measure` cut it for the width of `rect`. New glyph bitmaps go to
/// `target` as uploads. Returns the size of the rows in logical pixels,
/// which is larger than `rect` where the text runs past it.
pub fn paint(
    system: anytype,
    gpa: Allocator,
    tape: *Tape,
    index: u32,
    rect: geometry.Rect,
    frame: u32,
    target: *scene.Scene,
    out: *std.ArrayList(scene.Record),
) @TypeOf(system.*).Error!geometry.Size {
    const scale = target.scale;
    const run = &tape.texts.items[index];
    try find(system, gpa, tape, run, scale, frame);
    const cut = cutOf(run.*);
    const limit = cutWidth(cut, rect.w, scale);
    try system.emit(gpa, run.line, .{
        .origin = .{ .x = rect.x, .y = rect.y },
        .color = run.color,
        .scale = scale,
        .width = limit,
        .cut = cut,
    }, target, out);
    if (isWhole(run.*, limit)) return content(system, run, scale);
    return cutSize(system, run.*, rect.w, scale);
}

/// Fills `out` with where a caret can stand in text `index` of `tape`, as
/// `caret.edges` finds it, in logical pixels from the text's origin. The
/// text is on one row: a caret follows the shaped line, which a hard line
/// break does not cut. `clusters` is room for `caret.edges` to work in.
pub fn caretEdges(
    system: anytype,
    gpa: Allocator,
    tape: *Tape,
    index: u32,
    scale: f32,
    frame: u32,
    clusters: *std.ArrayList(caret.Cluster),
    out: *std.ArrayList(caret.Edge),
) @TypeOf(system.*).Error!void {
    const run = &tape.texts.items[index];
    try find(system, gpa, tape, run, scale, frame);
    const line = system.lines.at(run.line);
    try caret.edges(gpa, line.glyphs, line.text, clusters, out);
    for (out.items) |*edge| edge.x /= scale;
}

/// Leaves in `run.line` the shaped line of a text, good until the next call
/// for another text. The first call in a frame marks the line as used, and
/// a later one in that frame only checks that the line is still cached.
fn find(
    system: anytype,
    gpa: Allocator,
    tape: *const Tape,
    run: *Tape.Text,
    scale: f32,
    frame: u32,
) @TypeOf(system.*).Error!void {
    if (run.used == frame and system.lines.isLive(run.line)) return;
    const line_height: ?f32 = if (run.line_height > 0) run.line_height * scale else null;
    // In line: a paragraph shapes its items through `line` too, and with a
    // second caller LLVM kept it out of line here, on the path of every
    // text.
    run.line = try @call(.always_inline, @TypeOf(system.*).line, .{ system, gpa, run.line, tape.textBytes(run.*), run.font, run.size * scale, line_height });
    if (run.overflow == .ellipsis) try system.shapeEllipsis(gpa, run.line);
    run.used = frame;
}

/// The size of a text with only its hard line breaks, in logical pixels. It
/// is the same for as long as the text stands, so the tape keeps it.
fn content(system: anytype, run: *Tape.Text, scale: f32) geometry.Size {
    if (!run.has_content) {
        const size = system.measure(run.line, null, .{});
        run.content = .{ .w = size.w / scale, .h = size.h / scale };
        run.has_content = true;
    }
    return run.content;
}

/// How the rows of a text are cut.
fn cutOf(run: Tape.Text) wrap.Cut {
    return .{
        .wrap = run.wrap == .words,
        .max_rows = run.max_lines orelse wrap.Cut.unlimited,
        .ellipsis = run.overflow == .ellipsis,
    };
}

/// The width in device pixels that the rows of a text in a box `width`
/// logical pixels wide are cut for, or null when the box's width changes
/// nothing.
fn cutWidth(cut: wrap.Cut, width: ?f32, scale: f32) ?f32 {
    if (!cut.isWidthBound()) return null;
    return if (width) |logical| logical * scale else null;
}

/// The size of the content box of the paragraph whose anchor is text
/// `index` of `tape`, in logical pixels, laid out `width` logical pixels
/// wide, or with no width when it is null. The paragraph is shaped again
/// only when what shaping reads changed, and cut into lines again only when
/// that, its width or its alignment did. Where each element inside it goes
/// is left in what the tape keeps for the paragraph, which layout reads once
/// the paragraph is placed.
fn measureParagraph(
    system: anytype,
    gpa: Allocator,
    tape: *Tape,
    index: u32,
    scale: f32,
    width: ?f32,
) @TypeOf(system.*).Error!geometry.Size {
    const paragraphs = tape.paragraphScratch() orelse return .{};
    const p = paragraphs.paragraphOfAnchor(index) orelse return .{};
    try shapeParagraph(system, gpa, tape, paragraphs, p, scale);
    const limit = if (width) |logical| logical * scale else std.math.inf(f32);
    try layOutParagraph(tape, paragraphs, p, limit, scale);
    const size = paragraphs.kept.items[p].lines.size;
    return .{ .w = size.w / scale, .h = size.h / scale };
}

/// Builds the content of paragraph `p` of `tape` again, unless what it was
/// built from is as it was.
fn shapeParagraph(
    system: anytype,
    gpa: Allocator,
    tape: *Tape,
    paragraphs: *inline_layout.Scratch,
    p: u32,
    scale: f32,
) @TypeOf(system.*).Error!void {
    const kept = &paragraphs.kept.items[p];
    const hash = hashParagraph(tape, paragraphs, p, scale);
    if (kept.is_shaped and kept.content_hash == hash) return;
    kept.is_shaped = false;
    kept.limit = std.math.nan(f32);
    try buildParagraph(system, gpa, tape, paragraphs, p, scale);
    kept.content_hash = hash;
    kept.is_shaped = true;
}

/// A hash of everything that building the content of paragraph `p` reads:
/// the scale, and for each element inside it, its kind, its place in the
/// tree, and the bytes, the font, the size and the line height of a run,
/// the edges of an inline box, the size of an atomic inline, and the
/// vertical alignment it declared. Colors are left out, since they change
/// no glyph and no line.
fn hashParagraph(tape: *const Tape, paragraphs: *const inline_layout.Scratch, p: u32, scale: f32) u64 {
    const declared = paragraphs.declared.items[p];
    const kept = &paragraphs.kept.items[p];
    const nodes = tape.nodes.slice();
    const kinds = nodes.items(.kind);
    const ends = nodes.items(.end);
    const payloads = nodes.items(.payload);
    const layouts = nodes.items(.layout);
    var hasher: std.hash.Wyhash = .init(0);
    hashValue(&hasher, scale);
    hashValue(&hasher, @backingInt(declared.text_align));
    for (declared.node + 1..ends[declared.node]) |n| {
        hashValue(&hasher, @as(u8, @backingInt(kinds[n])));
        hashValue(&hasher, ends[n] - @as(u32, @intCast(n)));
        hashValue(&hasher, @backingInt(paragraphs.alignmentOf(@intCast(n))));
        switch (kinds[n]) {
            .text => {
                const run = tape.texts.items[payloads[n]];
                hashValue(&hasher, @backingInt(run.font.family));
                hashValue(&hasher, @as(u8, @backingInt(run.font.weight)));
                hashValue(&hasher, @intFromBool(run.font.italic));
                hashValue(&hasher, run.size);
                hashValue(&hasher, run.line_height);
                hashValue(&hasher, run.len);
                hasher.update(tape.textBytes(run));
            },
            .box => {
                hashValue(&hasher, layouts[n].padding);
                const margin = horizontalMargins(tape, @intCast(n));
                hashValue(&hasher, margin[0]);
                hashValue(&hasher, margin[1]);
            },
            .icon => hashValue(&hasher, iconSize(layouts[n])),
            .slot => {
                const offset = n - declared.node - 1;
                const size: geometry.Size = if (offset < kept.sizes.items.len) kept.sizes.items[offset] else .{};
                hashValue(&hasher, size);
            },
        }
    }
    return hasher.final();
}

fn hashValue(hasher: *std.hash.Wyhash, value: anytype) void {
    hasher.update(std.mem.asBytes(&value));
}

/// The size an icon declared, as `Ui.icon` declares one: a fixed width and
/// height.
fn iconSize(layout: Tape.Layout) geometry.Size {
    const width: f32 = switch (layout.width) {
        .fixed => |length| length,
        else => 0,
    };
    const height: f32 = switch (layout.height) {
        .fixed => |length| length,
        else => 0,
    };
    return .{ .w = width, .h = height };
}

/// The left and the right margins element `n` declared in logical pixels.
/// An inline box takes no room from a margin that is `auto` or a fraction.
fn horizontalMargins(tape: *const Tape, n: u32) [2]f32 {
    const flexboxes = tape.flexboxes.items;
    const found = std.sort.binarySearch(Tape.Flexbox, flexboxes, n, orderFlexbox) orelse return .{ 0, 0 };
    const margin = flexboxes[found].margin;
    return .{ fixedLength(margin.left), fixedLength(margin.right) };
}

fn orderFlexbox(n: u32, flexbox: Tape.Flexbox) std.math.Order {
    return std.math.order(n, flexbox.node);
}

fn fixedLength(length: anytype) f32 {
    return switch (length) {
        .fixed => |value| value,
        else => 0,
    };
}

/// The metrics of the font of `run` at `scale`, as a box of
/// `layout/inline.zig` holds them: rounded to whole pixels as a line rounds
/// them, with the line height the run states or the font's own.
fn boxMetrics(system: anytype, gpa: Allocator, run: Tape.Text, scale: f32) @TypeOf(system.*).Error!inline_layout.Box {
    const px = run.size * scale;
    const metrics = try system.fontMetrics(gpa, run.font, px);
    const ascent = @round(metrics.ascent);
    const descent = @round(metrics.descent);
    return .{
        .element = 0,
        .parent = 0,
        .ascent = ascent,
        .descent = descent,
        .line_height = if (run.line_height > 0) @round(run.line_height * scale) else ascent + descent + @round(metrics.line_gap),
        .x_height = try system.xHeight(gpa, run.font, px),
        .first = 0,
        .end = 0,
        .start_x = 0,
        .end_x = 0,
    };
}

/// The run whose font an inline box at element `n` takes its metrics from:
/// the first text inside it that sets none of the font, the weight, the
/// size and the line height itself, and so shows what the box hands down.
fn boxRun(tape: *const Tape, n: u32) ?Tape.Text {
    const nodes = tape.nodes.slice();
    const kinds = nodes.items(.kind);
    const payloads = nodes.items(.payload);
    for (n + 1..nodes.items(.end)[n]) |c| {
        if (kinds[c] != .text) continue;
        const run = tape.texts.items[payloads[c]];
        if (!run.own.font and !run.own.weight and !run.own.size and !run.own.line_height) return run;
    }
    return null;
}

/// Builds the content of paragraph `p` of `tape`: its text, its units and
/// boxes from the elements inside it, and its glyphs and breaks from
/// shaping each item.
fn buildParagraph(
    system: anytype,
    gpa: Allocator,
    tape: *Tape,
    paragraphs: *inline_layout.Scratch,
    p: u32,
    scale: f32,
) @TypeOf(system.*).Error!void {
    const own_gpa = paragraphs.gpa;
    const declared = paragraphs.declared.items[p];
    const kept = &paragraphs.kept.items[p];
    const shaped = &kept.shaped;
    shaped.clearRetainingCapacity();
    const edges = &paragraphs.edges;
    const open = &paragraphs.open_boxes;
    edges.clearRetainingCapacity();
    open.clearRetainingCapacity();
    const nodes = tape.nodes.slice();
    const kinds = nodes.items(.kind);
    const ends = nodes.items(.end);
    const payloads = nodes.items(.payload);
    const layouts = nodes.items(.layout);
    const first = declared.node;

    var root = try boxMetrics(system, gpa, tape.texts.items[declared.anchor], scale);
    root.element = 0;
    try shaped.boxes.append(own_gpa, root);
    try open.append(own_gpa, 0);
    // The anchor is the first element inside, and is no run.
    for (first + 2..ends[first]) |c| {
        const n: u32 = @intCast(c);
        try closeBoxes(own_gpa, shaped, edges, open, ends, first, n);
        const box = open.items[open.items.len - 1];
        const offset: u32 = @intCast(shaped.text.items.len);
        switch (kinds[n]) {
            .text => {
                const run = tape.texts.items[payloads[n]];
                const metrics = try boxMetrics(system, gpa, run, scale);
                try shaped.units.append(own_gpa, .{
                    .element = n - first,
                    .box = box,
                    .first = 0,
                    .end = 0,
                    .size = text.GlyphKey.sizeFromPixels(run.size * scale),
                    .ascent = metrics.ascent,
                    .descent = metrics.descent,
                    .line_height = metrics.line_height,
                    .text_start = offset,
                    .text_end = offset + run.len,
                });
                try shaped.text.appendSlice(own_gpa, tape.textBytes(run));
            },
            .box => {
                var made: inline_layout.Box = if (boxRun(tape, n)) |run| try boxMetrics(system, gpa, run, scale) else shaped.boxes.items[box];
                const margin = horizontalMargins(tape, n);
                made.element = n - first;
                made.parent = box;
                made.vertical_align = paragraphs.alignmentOf(n);
                made.padding = scaled(layouts[n].padding, scale);
                made.margin_left = margin[0] * scale;
                made.margin_right = margin[1] * scale;
                const index: u32 = @intCast(shaped.boxes.items.len);
                try shaped.boxes.append(own_gpa, made);
                try edges.append(own_gpa, .{ .offset = offset, .box = index, .is_start = true });
                try open.append(own_gpa, index);
            },
            .icon, .slot => {
                const size = if (kinds[n] == .icon)
                    iconSize(layouts[n])
                else if (c - first - 1 < kept.sizes.items.len) kept.sizes.items[c - first - 1] else geometry.Size{};
                try shaped.units.append(own_gpa, .{
                    .element = n - first,
                    .box = box,
                    .first = 0,
                    .end = 0,
                    .height = size.h * scale,
                    .is_atomic = true,
                    .vertical_align = paragraphs.alignmentOf(n),
                    .text_start = offset,
                    .text_end = offset + @as(u32, object_replacement.len),
                });
                try shaped.text.appendSlice(own_gpa, object_replacement);
            },
        }
    }
    try closeBoxes(own_gpa, shaped, edges, open, ends, first, ends[first]);

    const opportunities = &paragraphs.opportunities;
    opportunities.clearRetainingCapacity();
    try line_break.opportunities(own_gpa, shaped.text.items, opportunities);
    var builder: inline_layout.Builder = .{ .shaped = shaped, .edges = edges.items, .opportunities = opportunities.items };
    var u: usize = 0;
    while (u < shaped.units.items.len) {
        const unit = shaped.units.items[u];
        if (unit.is_atomic) {
            const node = first + unit.element;
            const size = if (kinds[node] == .icon) iconSize(layouts[node]) else kept.sizes.items[unit.element - 1];
            const placeholder: text.ShapedGlyph = .{ .glyph = 0, .font = @fromBackingInt(0), .x = 0, .y = 0, .advance = size.w * scale, .cluster = 0 };
            try builder.addItem(own_gpa, unit.text_start, &.{placeholder});
            u += 1;
            continue;
        }
        const run = tape.texts.items[payloads[first + unit.element]];
        var end = u + 1;
        var item_end = unit.text_end;
        while (end < shaped.units.items.len and canJoin(tape, shaped, edges.items, opportunities.items, first, end)) : (end += 1) {
            item_end = shaped.units.items[end].text_end;
        }
        if (item_end > unit.text_start) {
            const ref = try system.line(gpa, .none, shaped.text.items[unit.text_start..item_end], run.font, run.size * scale, null);
            try builder.addItem(own_gpa, unit.text_start, system.lines.at(ref).glyphs);
        }
        u = end;
    }
    try builder.finish(own_gpa);
    shaped.boxes.items[0].end = @intCast(shaped.glyphs.items.len);
    shaped.boxes.items[0].end_x = builder.pen;
}

/// U+FFFC, which stands for an atomic inline in a paragraph's text, as
/// css-text-3 §5.1 has line breaking treat one.
const object_replacement = "\u{fffc}";

/// Ends each open inline box whose last element comes before element `n`,
/// innermost first, with an end edge where the text stands.
fn closeBoxes(
    gpa: Allocator,
    shaped: *inline_layout.Shaped,
    edges: *std.ArrayList(inline_layout.Edge),
    open: *std.ArrayList(u32),
    ends: []const u32,
    first: u32,
    n: u32,
) Allocator.Error!void {
    while (open.items.len > 1) {
        const box = open.items[open.items.len - 1];
        if (n < ends[first + shaped.boxes.items[box].element]) return;
        try edges.append(gpa, .{ .offset = @intCast(shaped.text.items.len), .box = box, .is_start = false });
        open.items.len -= 1;
    }
}

/// Whether unit `u` of a paragraph's content shapes in one item with the
/// unit before it: both are runs of one font at one size that meet, no
/// edge that takes room stands between them, and no line may break there.
fn canJoin(
    tape: *const Tape,
    shaped: *const inline_layout.Shaped,
    edges: []const inline_layout.Edge,
    opportunities: []const line_break.Break,
    first: u32,
    u: usize,
) bool {
    const units = shaped.units.items;
    const before = units[u - 1];
    const unit = units[u];
    if (unit.is_atomic or before.text_end != unit.text_start or before.size != unit.size) return false;
    const payloads = tape.nodes.items(.payload);
    const a = tape.texts.items[payloads[first + before.element]].font;
    const b = tape.texts.items[payloads[first + unit.element]].font;
    if (!std.meta.eql(a, b)) return false;
    if (std.sort.binarySearch(line_break.Break, opportunities, unit.text_start, orderOpportunity) != null) return false;
    for (edges) |edge| {
        if (edge.offset != unit.text_start) continue;
        const box = shaped.boxes.items[edge.box];
        const room = if (edge.is_start) box.margin_left + box.padding.left else box.padding.right + box.margin_right;
        if (room != 0) return false;
    }
    return true;
}

fn orderOpportunity(offset: u32, opportunity: line_break.Break) std.math.Order {
    return std.math.order(offset, opportunity.offset);
}

fn scaled(edges: geometry.Edges, scale: f32) geometry.Edges {
    return .{ .top = edges.top * scale, .right = edges.right * scale, .bottom = edges.bottom * scale, .left = edges.left * scale };
}

/// Cuts paragraph `p` of `tape` into lines `limit` device pixels wide,
/// unless it is cut so already, and keeps where each element inside it
/// goes, in logical pixels on device pixels, from the corner of its content
/// box.
fn layOutParagraph(tape: *const Tape, paragraphs: *inline_layout.Scratch, p: u32, limit: f32, scale: f32) Allocator.Error!void {
    const own_gpa = paragraphs.gpa;
    const declared = paragraphs.declared.items[p];
    const kept = &paragraphs.kept.items[p];
    if (kept.laid_hash == kept.content_hash and kept.limit == limit and kept.text_align == declared.text_align) return;
    const content_view = kept.shaped.content();
    try kept.lines.layOut(own_gpa, content_view, limit, declared.text_align);
    kept.laid_hash = kept.content_hash;
    kept.limit = limit;
    kept.text_align = declared.text_align;
    kept.layouts +%= 1;

    const count = tape.nodes.items(.end)[declared.node] - declared.node - 1;
    try kept.placed.resize(own_gpa, count);
    @memset(kept.placed.items, .{});
    const size = kept.lines.size;
    const width = if (std.math.isInf(limit)) size.w else limit;
    kept.placed.items[0] = snapped(.{ .x = 0, .y = 0, .w = width, .h = size.h }, scale);
    for (content_view.units, kept.lines.unit_rects.items) |unit, rect| {
        if (rect.w >= 0) kept.placed.items[unit.element - 1] = snapped(rect, scale);
    }
    for (content_view.boxes[1..], kept.lines.box_rects.items[1..]) |box, rect| {
        if (rect.w >= 0) kept.placed.items[box.element - 1] = snapped(rect, scale);
    }
}

/// A rectangle in device pixels with each edge moved to the nearest one,
/// in logical pixels.
fn snapped(rect: geometry.Rect, scale: f32) geometry.Rect {
    const left = @round(rect.x);
    const top = @round(rect.y);
    const right = @round(rect.x + rect.w);
    const bottom = @round(rect.y + rect.h);
    return .{ .x = left / scale, .y = top / scale, .w = (right - left) / scale, .h = (bottom - top) / scale };
}

/// Appends the glyph records of text element `n` of `tape`, a run of
/// paragraph `p`, to `out`, with the corner of the paragraph's content box
/// at `origin`, as the paragraph's last layout cut its lines. The run
/// learns where its records are, which a look that colors it rewrites. New
/// glyph bitmaps go to `target` as uploads.
///
/// The records of the whole paragraph are made once for each layout, scale
/// and atlas, and each run copies its part and adds the origin, as `emit`
/// copies a line's.
pub fn paintRun(
    system: anytype,
    gpa: Allocator,
    tape: *Tape,
    p: u32,
    n: u32,
    origin: geometry.Point,
    target: *scene.Scene,
    out: *std.ArrayList(scene.Record),
) @TypeOf(system.*).Error!void {
    const paragraphs = tape.paragraphScratch().?;
    const kept = &paragraphs.kept.items[p];
    const run = &tape.texts.items[tape.nodes.items(.payload)[n]];
    const first = out.items.len;
    run.first_record = @intCast(first);
    run.end_record = @intCast(first);
    if (!kept.is_shaped or std.math.isNan(kept.limit)) return;
    if (kept.records_layouts != kept.layouts or kept.records_scale != target.scale or kept.records_generation != system.atlas.generation) {
        try makeParagraphRecords(system, gpa, paragraphs.gpa, kept, target);
    }
    const element = n - paragraphs.declared.items[p].node;
    const units = kept.shaped.units.items;
    const u = std.sort.binarySearch(inline_layout.Unit, units, element, orderUnit) orelse return;
    const range = kept.unit_records.items[u];
    const records = kept.records.items[range[0]..range[1]];
    // Neither `addManyAsSlice` nor `ensureUnusedCapacity`, which paint
    // calls on the path of every text: a second caller kept LLVM from
    // inlining them there.
    try out.ensureTotalCapacity(gpa, out.items.len + records.len);
    const placed = out.addManyAsSliceAssumeCapacity(records.len);
    @memcpy(placed, records);
    const image_tint: geometry.Color = .{ .r = 255, .g = 255, .b = 255, .a = run.color.a };
    for (placed, records) |*to, from| {
        to.rect.x = from.rect.x + origin.x;
        to.rect.y = from.rect.y + origin.y;
        to.color = if (from.kind == .glyph) run.color else image_tint;
    }
    run.end_record = @intCast(out.items.len);
}

fn orderUnit(element: u32, unit: inline_layout.Unit) std.math.Order {
    return std.math.order(element, unit.element);
}

/// Makes the glyph records of a paragraph's lines, from the corner of its
/// content box, and notes each unit's part of them. When the atlas starts
/// over under the paragraph, the records made so far point at cleared
/// pages, so it starts over too, as `System.makeRecords` does.
fn makeParagraphRecords(
    system: anytype,
    gpa: Allocator,
    own_gpa: Allocator,
    kept: *inline_layout.Kept,
    target: *scene.Scene,
) @TypeOf(system.*).Error!void {
    const content_view = kept.shaped.content();
    const scale = target.scale;
    try kept.records.ensureTotalCapacity(own_gpa, content_view.glyphs.len);
    try kept.unit_records.resize(own_gpa, content_view.units.len);
    const positions = kept.lines.positions.items;
    var attempts: u2 = 0;
    attempt: while (attempts < 2) : (attempts += 1) {
        const generation = system.atlas.generation;
        kept.records.clearRetainingCapacity();
        for (content_view.units, kept.unit_records.items) |unit, *range| {
            const start = kept.records.items.len;
            if (!unit.is_atomic) for (unit.first..unit.end) |g| {
                const record = try system.glyphRecord(gpa, unit.size, content_view.glyphs[g], positions[g].x, positions[g].y, scale, target);
                if (system.atlas.generation != generation) continue :attempt;
                kept.records.appendAssumeCapacity(record orelse continue);
            };
            range.* = .{ @intCast(start), @intCast(kept.records.items.len) };
        }
        kept.records_layouts = kept.layouts;
        kept.records_scale = scale;
        kept.records_generation = generation;
        return;
    }
    return error.AtlasFull;
}

test {
    _ = caret;
}
