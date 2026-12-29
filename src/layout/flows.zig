//! How boxes lay out in the writing modes of css-writing-modes-4. The passes
//! know one, the horizontal one: x runs along the lines and y across them. So
//! `enter` turns what the elements of a tape declare of their sides and sizes
//! on screen into the flow of one mode, the passes lay the tape out, and
//! `leave` puts each rectangle where the flow stands on screen and turns the
//! sides back. `regions.zig` lays out the boxes of another mode.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.safety.assert;
const anchor = @import("anchor.zig");
const fragments = @import("fragments.zig");
const geometry = @import("../geometry.zig");
const layout = @import("../layout.zig");
const logical = @import("../css/logical.zig");
const position = @import("position.zig");
const regions = @import("regions.zig");
const scroll_origin = @import("scroll_origin.zig");
const style = @import("../style.zig");
const LineCache = @import("../text/LineCache.zig");
const Tape = @import("../Tape.zig");
const wrap = @import("../text/wrap.zig");
const WritingMode = style.WritingMode;

/// What layout keeps for a tape with a vertical element.
pub const Scratch = struct {
    /// The mode that each element of the whole tape lays out in.
    modes: std.ArrayList(WritingMode) = .empty,
    /// Whether the text in each of them stands on its side by its
    /// `text-orientation`, as the elements declare it.
    sideways: std.ArrayList(bool) = .empty,
    /// The mode of the flow that the tape being laid out stands in, which its
    /// rectangles are in.
    frame: WritingMode = .horizontal_tb,
    /// The flow that the sides of the elements of the whole tape are in, which
    /// is not `frame` while a region is laid out on a tape of its own.
    declared: WritingMode = .horizontal_tb,
    /// Whether an element of the whole tape lays out in another mode than the
    /// one around it, or than `frame`.
    has_regions: bool = false,
    /// The size on screen of the nearest box around the tape being laid out
    /// that holds what overflows it, which bounds the lines of an orthogonal
    /// flow (css-writing-modes-4 §7.3.1).
    room: geometry.Size = .{},
    /// The size of the window, which bounds them too.
    window: geometry.Size = .{},
    /// The size on screen of the space of the whole tape, in which its
    /// rectangles turn from one flow to another.
    screen: geometry.Size = .{},
    /// The aspect ratios of the whole tape on screen, since a ratio turned
    /// twice may not come back to the bit.
    ratios: std.ArrayList(Ratio) = .empty,
    /// Where the baselines of the tape lay in its last layout, which its
    /// rectangles on screen no longer say, or null where nothing asked.
    baselines: ?layout.Baselines = null,
    /// What the scroll containers of the whole tape hold.
    scrolls: scroll_origin.Scratch = .{},
    /// What `regions.zig` lays out in, one for each region around the one
    /// being laid out, the outermost first, and those a deeper layout left.
    levels: std.ArrayList(*regions.Level) = .empty,
    /// How many of `levels` are in use.
    depth: u32 = 0,

    const Ratio = struct { record: u32, value: f32 };

    pub fn deinit(scratch: *Scratch, gpa: Allocator) void {
        assert(scratch.depth == 0);
        scratch.modes.deinit(gpa);
        scratch.sideways.deinit(gpa);
        scratch.ratios.deinit(gpa);
        scratch.scrolls.deinit(gpa);
        for (scratch.levels.items) |level| {
            level.deinit(gpa);
            gpa.destroy(level);
        }
        scratch.levels.deinit(gpa);
        scratch.* = undefined;
    }

    /// The level inside those in use, until `leaveLevel`.
    pub fn enterLevel(scratch: *Scratch, gpa: Allocator) Allocator.Error!*regions.Level {
        if (scratch.depth == scratch.levels.items.len) {
            const made = try gpa.create(regions.Level);
            errdefer gpa.destroy(made);
            made.* = .{};
            try scratch.levels.append(gpa, made);
        }
        defer scratch.depth += 1;
        return scratch.levels.items[scratch.depth];
    }

    pub fn leaveLevel(scratch: *Scratch) void {
        scratch.depth -= 1;
    }
};

/// Which flow the sides and the sizes that the elements of a tape declare are
/// in.
pub const Frames = union(enum) {
    /// That of one mode, or for the horizontal one the screen.
    uniform: WritingMode,
    /// Its own for what is inside an element, and for its margins that of the
    /// element around it.
    local,

    /// The flow of the sizes, the padding and the borders of an element of
    /// `mode`.
    pub fn inside(frames: Frames, mode: WritingMode) WritingMode {
        return switch (frames) {
            .uniform => |frame| frame,
            .local => mode,
        };
    }

    /// The flow of the margins of an element in one of mode `around`.
    pub fn outside(frames: Frames, around: WritingMode) WritingMode {
        return frames.inside(around);
    }
};

/// Writes into `modes` the mode that each element of `tape`, whose first
/// stands in `around`, lays out in: its own, or that of the element around it
/// for a text, an icon and what makes no block container, flex container,
/// grid or table of its own (css-writing-modes-4 §3.2).
pub fn readModes(gpa: Allocator, modes: *std.ArrayList(WritingMode), tape: *const Tape, around: WritingMode) Allocator.Error!void {
    const nodes = tape.nodes.slice();
    try modes.resize(gpa, nodes.len);
    const records = tape.rare_layouts.items;
    var next: usize = 0;
    for (modes.items, nodes.items(.kind), nodes.items(.parent), 0..) |*mode, kind, parent, n| {
        const outer = if (n == 0) around else modes.items[parent];
        const record: ?*const Tape.RareLayout = if (next < records.len and records[next].node == n) &records[next] else null;
        next += @intFromBool(record != null);
        mode.* = if (kind == .text or kind == .icon)
            outer
        else if (record) |held|
            (if (takesMode(held)) outer else held.writingMode())
        else
            .horizontal_tb;
    }
}

/// Whether the element of `record` lays out in the mode of the one around it,
/// whatever its own is. A replaced element does, as what it shows does not turn.
fn takesMode(record: *const Tape.RareLayout) bool {
    return switch (record.display) {
        .contents, .table_row_group, .table_header_group, .table_footer_group, .table_row, .table_column_group, .table_column => true,
        .@"inline", .ruby, .ruby_base, .ruby_base_container, .ruby_text_container => record.float == .none,
        else => record.isReplaced(),
    };
}

/// Turns the sides and the sizes that the elements of `tape` declare from the
/// screen into the flow of `frame`, for a layout whose space is along the
/// lines and across them as `frame` has them. `leave` or `restore` ends it.
/// `is_root` says that the tape is that of a window's root view, whose first
/// element has the mode `frame`, its principal one. `window` is the size of
/// the window.
pub fn enter(tape: *Tape, gpa: Allocator, frame: WritingMode, is_root: bool, window: geometry.Size) Allocator.Error!void {
    const flows = try tape.ensureFlows(gpa);
    if (is_root and tape.nodes.len != 0) try spreadPrincipal(tape, gpa, frame);
    try readModes(gpa, &flows.modes, tape, frame);
    flows.has_regions = for (flows.modes.items, tape.nodes.items(.parent), 0..) |mode, parent, n| {
        if (mode != if (n == 0) frame else flows.modes.items[parent]) break true;
    } else frame.isVertical() and takesAnchors(tape);
    flows.room = window;
    flows.window = window;
    flows.ratios.clearRetainingCapacity();
    try flows.ratios.ensureUnusedCapacity(gpa, tape.rare_layouts.items.len);
    for (tape.rare_layouts.items, 0..) |*record, i| {
        if (record.aspect_ratio > 0) flows.ratios.appendAssumeCapacity(.{ .record = @intCast(i), .value = record.aspect_ratio });
    }
    flows.frame = .horizontal_tb;
    turn(tape, frame);
}

/// Gives the first element of `tape`, that of a window's root view, the
/// principal writing mode `frame`, by which each element in it has or has not
/// a formatting context of its own.
fn spreadPrincipal(tape: *Tape, gpa: Allocator, frame: WritingMode) Allocator.Error!void {
    if (tape.modeOf(0) != frame) (try ensureRecord(tape, gpa, 0, frame)).marks.lines = .of(frame, false);
    if (tape.declaredBy(0).tag != (comptime Tape.Tag.named("html"))) return;
    const nodes = tape.nodes.slice();
    const ends = nodes.items(.end);
    var child: u32 = 1;
    while (child < ends[0]) : (child = ends[child]) {
        const mode = tape.modeOf(child);
        if (nodes.items(.kind)[child] == .box) (try ensureRecord(tape, gpa, child, frame)).setMode(mode, frame);
    }
}

/// The rare layout record of element `n`, whose sizes are on the screen of
/// the lines of `around`, a bare one where it had none.
pub fn ensureRecord(tape: *Tape, gpa: Allocator, n: u32, around: WritingMode) Allocator.Error!*Tape.RareLayout {
    const records = &tape.rare_layouts;
    const at = std.sort.lowerBound(Tape.RareLayout, records.items, n, orderRecord);
    if (at == records.items.len or records.items[at].node != n) try records.insert(gpa, at, .bare(tape.nodes.slice(), n, tape.nodes.items(.layout)[n].along(around)));
    return &records.items[at];
}

fn orderRecord(n: u32, record: Tape.RareLayout) std.math.Order {
    return std.math.order(n, record.node);
}

/// Whether an element of `tape` stands against another, for which the tape
/// turns to the screen.
fn takesAnchors(tape: *const Tape) bool {
    const scratch = tape.positionScratch() orelse return false;
    return anchor.Declared.taking(scratch) != null;
}

/// Puts the rectangles of `tape`, laid out in a space `box` large in the flow,
/// where they stand on screen, and turns back what `enter` turned. `scale` is
/// how many device pixels make one pixel of layout.
pub fn leave(tape: *Tape, box: geometry.Size, scale: f32) Allocator.Error!void {
    const flows = tape.layout_scratch.?.flows.?;
    const frame = flows.frame;
    flows.screen = frame.sizeOf(box);
    const has_origins = tape.layout_scratch.?.apart.has_origins;
    if (has_origins) scroll_origin.measure(tape, scale);
    if (frame.isVertical()) for (tape.nodes.items(.rect)) |*rect| {
        rect.* = frame.rectOf(rect.*, box);
    };
    fragments.show(tape, frame, box);
    restore(tape);
    if (has_origins) scroll_origin.settle(tape, scale);
    try renewStickies(tape);
}

/// Notes the sticky elements of `tape` again, since what its layout placed has
/// moved.
pub fn renewStickies(tape: *const Tape) Allocator.Error!void {
    const positions = tape.positionScratch() orelse return;
    if (positions.stickies.items.len == 0) return;
    if (positions.anchors) |anchors| return anchors.refreshStickies(positions, tape);
    try position.keepStickies(positions, tape);
}

/// Turns back what `enter` turned, for a layout that failed.
pub fn restore(tape: *Tape) void {
    turn(tape, .horizontal_tb);
}

/// The flow that `tape` is in, which is the screen for a tape with no vertical
/// element.
pub fn frameOf(tape: *const Tape) WritingMode {
    return frameIn(tape.layout_scratch orelse return .horizontal_tb);
}

/// `frameOf` for the tape that `scratch` is of.
pub fn frameIn(scratch: *const Tape.LayoutScratch) WritingMode {
    return if (scratch.apart.has_modes) scratch.flows.?.frame else .horizontal_tb;
}

/// Whether a box of the tape that keeps `scratch` lays out in another writing
/// mode than the one around it.
pub fn hasRegions(scratch: *const Tape.LayoutScratch) bool {
    const flows = scratch.flows orelse return false;
    return scratch.apart.has_modes and flows.has_regions;
}

/// Turns `tape` and its rectangles, whose space is `screen` large there, into
/// the flow of `frame`.
pub fn turnTo(tape: *Tape, frame: WritingMode, screen: geometry.Size) void {
    const from = tape.layout_scratch.?.flows.?.frame;
    if (from == frame) return;
    for (tape.nodes.items(.rect)) |*rect| {
        rect.* = rectBetween(rect.*, from, frame, screen);
    }
    turn(tape, frame);
}

/// `rect` of a box `screen` large there, from the flow of `from` to that of
/// `to`.
pub fn rectBetween(rect: geometry.Rect, from: WritingMode, to: WritingMode, screen: geometry.Size) geometry.Rect {
    return to.flowRect(from.rectOf(rect, from.sizeOf(screen)), to.sizeOf(screen));
}

/// `vector` from the flow of `from` to that of `to`.
pub fn vectorBetween(vector: geometry.Point, from: WritingMode, to: WritingMode) geometry.Point {
    const rect = rectBetween(.{ .x = vector.x, .y = vector.y, .w = 0, .h = 0 }, from, to, .{});
    return .{ .x = rect.x, .y = rect.y };
}

/// How the lines of a paragraph lie in the flow that its tape is in, which is
/// the screen once the tape is laid out.
pub const Lines = struct {
    mode: WritingMode = .horizontal_tb,
    frame: WritingMode = .horizontal_tb,

    /// The lines of element `paragraph` of `tape`.
    pub fn of(tape: *const Tape, paragraph: u32) Lines {
        const scratch = tape.layout_scratch orelse return .{};
        if (!scratch.apart.has_modes) return .{};
        const flows = scratch.flows.?;
        return .{ .mode = flows.modes.items[paragraph], .frame = flows.frame };
    }

    /// The lines of element `paragraph` of `tape` in the flow of those of
    /// `around`, an element around it.
    pub fn between(tape: *const Tape, paragraph: u32, around: u32) Lines {
        const scratch = tape.layout_scratch orelse return .{};
        if (!scratch.apart.has_modes) return .{};
        const modes = scratch.flows.?.modes.items;
        return .{ .mode = modes[paragraph], .frame = modes[around] };
    }

    /// Whether the lines lie along the flow of the tape.
    pub fn isPlain(lines: Lines) bool {
        return lines.mode == lines.frame;
    }

    /// `rect` of the lines in the flow of the tape, both from the corner where
    /// the lines start.
    pub fn toTape(lines: Lines, rect: geometry.Rect) geometry.Rect {
        return rectBetween(rect, lines.mode, lines.frame, .{});
    }

    /// The inverse of `toTape`.
    pub fn fromTape(lines: Lines, rect: geometry.Rect) geometry.Rect {
        return rectBetween(rect, lines.frame, lines.mode, .{});
    }

    /// `toTape` for how far something moves.
    pub fn vectorToTape(lines: Lines, vector: geometry.Point) geometry.Point {
        return vectorBetween(vector, lines.mode, lines.frame);
    }

    /// The inverse of `toTape` for how far a corner stands from its device
    /// pixel.
    pub noinline fn cornerFromTape(lines: Lines, corner: LineCache.Corner) LineCache.Corner {
        const own = vectorBetween(corner.offset(), lines.frame, lines.mode);
        return .fromParts(.{ @floatCast(own.x), @floatCast(own.y) });
    }

    /// `corner` of a box that the lines run through along the flow of the tape,
    /// but from another end, as it stands where the lines start.
    pub fn mirroredCorner(lines: Lines, corner: LineCache.Corner) LineCache.Corner {
        if (lines.isPlain() or lines.mode.isOrthogonal(lines.frame)) return corner;
        const own = lines.cornerFromTape(corner).offset();
        return .fromParts(.{ @floatCast(offPixel(own.x)), @floatCast(offPixel(own.y)) });
    }

    /// The corner of `rect`, a box of the tape, where lines in it start.
    pub fn cornerOf(lines: Lines, rect: geometry.Rect) geometry.Point {
        const corner = rectBetween(.{ .x = 0, .y = 0, .w = 0, .h = 0 }, lines.mode, lines.frame, lines.frame.sizeOf(.{ .w = rect.w, .h = rect.h }));
        return .{ .x = rect.x + corner.x, .y = rect.y + corner.y };
    }
};

/// `off`, how far an edge stands from its device pixel, without what is no more
/// than a rounding of floats, and short of the next pixel.
pub fn offPixel(off: f32) f32 {
    return if (@abs(off) <= wrap.tolerance) 0 else std.math.clamp(off, -0.5, 0.499);
}

/// `shift`, how far a box stands from its device pixel in the flow of `frame`,
/// along the line of `text`, a text of `tape` inside the box.
pub noinline fn shiftOfText(tape: *const Tape, text: u32, frame: WritingMode, shift: LineCache.Corner) LineCache.Corner {
    const lines: Lines = .{ .mode = tape.modeOf(tape.nodes.items(.parent)[text]), .frame = frame };
    return if (lines.isPlain()) shift else lines.cornerFromTape(shift);
}

/// Turns what the elements of `tape` declare from the flow it is in to that of
/// `to`.
fn turn(tape: *Tape, to: WritingMode) void {
    const flows = tape.layout_scratch.?.flows.?;
    const from = flows.frame;
    flows.frame = to;
    flows.declared = to;
    if (from == to) return;
    const nodes = tape.nodes.slice();
    for (nodes.items(.layout), nodes.items(.paint)) |*held, *paint| turnElement(held, paint, from, to);
    for (tape.rare_layouts.items) |*record| {
        const lengths: ?*style.Lengths = if (record.lengths == Tape.RareLayout.none) null else &tape.layout_scratch.?.lengths.items[record.lengths];
        turnInside(record, lengths, from, to);
        turnOutside(record, lengths, from, to);
        if (lengths) |held| {
            notePicture(tape.layout_scratch.?, &nodes.items(.layout)[record.node], record, held);
            held.inset = turned(geometry.Edges, held.inset, from, to);
            held.calculations.inset = turned(style.CalculatedSides, held.calculations.inset, from, to);
        }
    }
    for (flows.ratios.items) |ratio| {
        tape.rare_layouts.items[ratio.record].aspect_ratio = if (to.isVertical()) 1 / ratio.value else ratio.value;
    }
    if (tape.positionScratch()) |declared| for (declared.records.items) |*record| {
        record.inset = turned(style.Inset, record.inset, from, to);
    };
}

/// Turns the sizes, the padding and the borders of an element from the flow of
/// `from` to that of `to`.
pub fn turnElement(held: *Tape.Layout, paint: *Tape.Paint, from: WritingMode, to: WritingMode) void {
    if (from == to) return;
    held.padding = turned(geometry.Edges, held.padding, from, to);
    paint.border_widths = turned(geometry.Edges, paint.border_widths, from, to);
    if (!from.isOrthogonal(to)) return;
    std.mem.swap(style.Sizing, &held.width, &held.height);
    held.scroll = switch (held.scroll) {
        .horizontal => .vertical,
        .vertical => .horizontal,
        .none, .both => held.scroll,
    };
}

/// `turnElement` for the limits, the ratio and the shares in the record of the
/// element.
pub fn turnInside(record: *Tape.RareLayout, lengths: ?*style.Lengths, from: WritingMode, to: WritingMode) void {
    if (from == to) return;
    turnPadding(record, lengths, from, to);
    if (!from.isOrthogonal(to)) return;
    swapAxes(record);
    if (record.aspect_ratio > 0) record.aspect_ratio = 1 / record.aspect_ratio;
    if (lengths) |held| {
        swapAxes(held);
        swapAxes(&held.calculations);
        std.mem.swap(?f32, &held.contained.w, &held.contained.h);
        std.mem.swap(bool, &held.is_width_calc_size, &held.is_height_calc_size);
    }
}

fn turnPadding(record: *Tape.RareLayout, lengths: ?*style.Lengths, from: WritingMode, to: WritingMode) void {
    record.padding_added = turned(geometry.Edges, record.padding_added, from, to);
    const held = lengths orelse return;
    held.padding = turned(geometry.Edges, held.padding, from, to);
    held.calculations.padding = turned(style.CalculatedSides, held.calculations.padding, from, to);
}

/// Turns the edges of the elements inside `paragraph` of the whole tape, and
/// the sizes of its icons, to the flow of its lines, or back where `is_back`.
/// Out of line, as few windows hold a vertical line.
pub noinline fn turnContent(tape: *Tape, paragraph: u32, is_back: bool) void {
    const scratch = tape.layout_scratch.?;
    const flows = scratch.flows.?;
    const lines = flows.modes.items[paragraph];
    const from, const to = if (is_back) .{ lines, flows.declared } else .{ flows.declared, lines };
    if (from == to) return;
    const nodes = tape.nodes.slice();
    const end = nodes.items(.end)[paragraph];
    for (nodes.items(.layout)[paragraph + 1 .. end], nodes.items(.kind)[paragraph + 1 .. end]) |*held, kind| {
        held.padding = turned(geometry.Edges, held.padding, from, to);
        if (kind == .icon and from.isOrthogonal(to)) std.mem.swap(style.Sizing, &held.width, &held.height);
    }
    const first = std.sort.lowerBound(Tape.RareLayout, tape.rare_layouts.items, paragraph + 1, orderRecord);
    for (tape.rare_layouts.items[first..]) |*record| {
        if (record.node >= end) break;
        const lengths: ?*style.Lengths = if (record.lengths == Tape.RareLayout.none) null else &scratch.lengths.items[record.lengths];
        turnPadding(record, lengths, from, to);
        turnOutside(record, lengths, from, to);
    }
}

/// Notes again, once `held` and `record` are turned, how a picture that a
/// sheet sizes takes its width from its height.
pub fn notePicture(scratch: *Tape.LayoutScratch, held: *const Tape.Layout, record: *const Tape.RareLayout, lengths: *style.Lengths) void {
    if (!lengths.is_replaced) return;
    lengths.is_height_share = held.height == .percent or record.min_height == .percent or record.max_height == .percent;
    lengths.is_width_natural = lengths.is_height_share and (held.width == .fit or held.width.isIntrinsic());
    if (lengths.is_height_share) scratch.has_natural_width = true;
}

/// Turns the margins of an element from the flow of `from` to that of `to`.
pub fn turnOutside(record: *Tape.RareLayout, lengths: ?*style.Lengths, from: WritingMode, to: WritingMode) void {
    if (from == to) return;
    record.margin = turned(style.Margin, record.margin, from, to);
    if (lengths) |held| {
        held.margin = turned(geometry.Edges, held.margin, from, to);
        held.calculations.margin = turned(style.CalculatedSides, held.calculations.margin, from, to);
    }
}

/// Swaps the horizontal and the vertical of each field of `held` that has
/// both.
fn swapAxes(held: anytype) void {
    const T = @typeInfo(@TypeOf(held)).pointer.child;
    inline for (.{ .{ "width", "height" }, .{ "min_width", "min_height" }, .{ "max_width", "max_height" } }) |axes| {
        if (@hasField(T, axes[0])) std.mem.swap(@FieldType(T, axes[0]), &@field(held, axes[0]), &@field(held, axes[1]));
    }
}

/// `sides`, a struct with a field for each side, from the flow of `from` to
/// that of `to`, whose left is line-left and whose top is the block's start.
pub fn turned(comptime Sides: type, sides: Sides, from: WritingMode, to: WritingMode) Sides {
    const source: logical.Flow = .{ .mode = from };
    const target: logical.Flow = .{ .mode = to };
    var shown: Sides = undefined;
    inline for (@typeInfo(logical.Side).@"enum".field_names) |side| {
        switch (source.sideOf(@field(logical.Side, side))) {
            inline else => |held| @field(shown, @tagName(held)) = @field(sides, side),
        }
    }
    var result: Sides = undefined;
    inline for (@typeInfo(logical.Side).@"enum".field_names) |side| {
        switch (target.sideOf(@field(logical.Side, side))) {
            inline else => |held| @field(result, side) = @field(shown, @tagName(held)),
        }
    }
    return result;
}

/// Whether the flow of an element of `mode` that reads right to left where
/// `is_rtl` runs from the right and from the bottom of the flow of `frame`.
pub fn isReversed(mode: WritingMode, is_rtl: bool, frame: WritingMode) [2]bool {
    const flow: logical.Flow = .{ .mode = mode, .is_rtl = is_rtl };
    const starts = [2]logical.Side{ flow.sideOf(.left), flow.sideOf(.top) };
    const own: logical.Flow = .{ .mode = frame };
    return .{
        std.mem.findScalar(logical.Side, &starts, own.sideOf(.right)) != null,
        std.mem.findScalar(logical.Side, &starts, own.sideOf(.bottom)) != null,
    };
}

/// The writing mode of the canvas and of a window whose root view is `tape`:
/// that of its first element, or for an HTML page that of the first `body`
/// in it (css-writing-modes-4 §8), where neither has containment
/// (css-contain-2 §2). The first element takes it too.
pub fn principalMode(tape: *Tape) WritingMode {
    const nodes = tape.nodes.slice();
    if (nodes.len == 0) return .horizontal_tb;
    const mode = tape.modeOf(0);
    if (tape.declaredBy(0).tag != (comptime Tape.Tag.named("html")) or isContained(tape, 0)) return mode;
    const ends = nodes.items(.end);
    var child: u32 = 1;
    while (child < ends[0]) : (child = ends[child]) {
        if (nodes.items(.kind)[child] == .box and tape.declaredBy(child).tag == comptime Tape.Tag.named("body")) return if (isContained(tape, child)) mode else tape.modeOf(child);
    }
    return mode;
}

/// Whether element `n` has a `contain` other than `none`.
fn isContained(tape: *const Tape, n: u32) bool {
    if (tape.rare_layouts.items.len == 0) return false;
    const contain = position.rareLayoutOf(tape, n).contain;
    return contain.size != .none or contain.layout or contain.paint or contain.style;
}

test turned {
    const edges: geometry.Edges = .{ .top = 1, .right = 2, .bottom = 3, .left = 4 };
    for (std.enums.values(WritingMode)) |mode| {
        const flow = turned(geometry.Edges, edges, .horizontal_tb, mode);
        try std.testing.expectEqual(mode.flowEdges(edges), flow);
        for (std.enums.values(WritingMode)) |other| {
            try std.testing.expectEqual(other.flowEdges(edges), turned(geometry.Edges, flow, mode, other));
        }
    }
}

test isReversed {
    try std.testing.expectEqual([2]bool{ false, false }, isReversed(.vertical_rl, false, .vertical_rl));
    try std.testing.expectEqual([2]bool{ true, false }, isReversed(.sideways_lr, true, .sideways_lr));
    // On screen its blocks start at the right, and its lines at the top.
    try std.testing.expectEqual([2]bool{ true, false }, isReversed(.vertical_rl, false, .horizontal_tb));
    try std.testing.expectEqual([2]bool{ false, true }, isReversed(.sideways_lr, false, .horizontal_tb));
    // The lines of a horizontal box start at the end of the blocks of it.
    try std.testing.expectEqual([2]bool{ false, true }, isReversed(.horizontal_tb, false, .vertical_rl));
    try std.testing.expectEqual([2]bool{ false, true }, isReversed(.vertical_lr, false, .vertical_rl));
}

/// Gives each element of `tape` the writing mode that it declares for what is
/// inside it or that it inherits: that of `base` where no element around it
/// declares one. Out of line, as few windows have a vertical text.
pub noinline fn noteModes(tape: *Tape, gpa: Allocator, base: style.Writing) Allocator.Error!void {
    const records = tape.inherited.items;
    const has_modes = base.mode.isVertical() or for (records) |record| {
        if (declaredMode(record)) |mode| {
            if (mode.isVertical()) break true;
        }
    } else false;
    if (tape.layout_scratch) |scratch| {
        scratch.mode = base.mode;
        scratch.apart.has_modes = has_modes;
    }
    if (!has_modes) {
        for (tape.rare_layouts.items) |*record| record.setMode(.horizontal_tb, .horizontal_tb);
        return;
    }
    const flows = try tape.ensureFlows(gpa);
    tape.layout_scratch.?.mode = base.mode;
    tape.layout_scratch.?.apart.has_modes = true;
    const nodes = tape.nodes.slice();
    const kinds = nodes.items(.kind);
    const parents = nodes.items(.parent);
    try flows.modes.resize(gpa, nodes.len);
    try flows.sideways.resize(gpa, nodes.len);
    const modes = flows.modes.items;
    const recorded = tape.rare_layouts.items.len;
    var next: usize = 0;
    var next_record: usize = 0;
    for (modes, flows.sideways.items, kinds, parents, 0..) |*mode, *is_sideways, kind, parent, i| {
        const n: u32 = @intCast(i);
        const around = if (parent == n) base.mode else modes[parent];
        mode.* = around;
        is_sideways.* = if (parent == n) base.orientation == .sideways else flows.sideways.items[parent];
        if (next < records.len and records[next].node == n) {
            if (records[next].declared.spacing) |spacing| {
                mode.* = spacing.writing.mode;
                is_sideways.* = spacing.writing.orientation == .sideways;
            }
            next += 1;
        }
        if (next_record < recorded and tape.rare_layouts.items[next_record].node == n) {
            const record = &tape.rare_layouts.items[next_record];
            record.setMode(mode.*, around);
            record.marks.lines = .of(mode.*, is_sideways.*);
            next_record += 1;
        } else if (mode.isVertical() and (kind == .box or kind == .slot)) {
            var record: Tape.RareLayout = .bare(nodes, n, nodes.items(.layout)[n].along(around));
            record.marks.lines = .of(mode.*, is_sideways.*);
            try tape.appendRareLayout(gpa, record, null);
        }
    }
    if (tape.rare_layouts.items.len != recorded) std.sort.pdq(Tape.RareLayout, tape.rare_layouts.items, {}, isBefore);
}

/// The writing mode that `record` declares for what is inside its element.
fn declaredMode(record: Tape.Inherited) ?WritingMode {
    const spacing = record.declared.spacing orelse return null;
    return spacing.writing.mode;
}

fn isBefore(_: void, a: Tape.RareLayout, b: Tape.RareLayout) bool {
    return a.node < b.node;
}
