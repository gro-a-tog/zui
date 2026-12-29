//! Paints the emphasis marks of css-text-decor-4 §3, each centered over the
//! character it is for. `text/emphasis.zig` says which characters take one and
//! makes room for them on the lines.

const std = @import("std");
const Allocator = std.mem.Allocator;
const grapheme = @import("../edit/grapheme.zig");
const geometry = @import("../geometry.zig");
const Point = geometry.Point;
const Rect = geometry.Rect;
const Color = geometry.Color;
const decoration_inset = @import("decoration_inset.zig");
const inline_layout = @import("../layout/inline.zig");
const ruby = @import("../layout/ruby.zig");
const scene = @import("../scene.zig");
const Tape = @import("../Tape.zig");
const text = @import("../text.zig");
const caret = @import("../text/caret.zig");
const emphasis = @import("../text/emphasis.zig");
const Emphasis = emphasis.Emphasis;
const text_element = @import("../text/element.zig");
const typographic = @import("../text/typographic.zig");
const vertical = @import("../text/vertical.zig");
const Writing = @import("../style/writing_mode.zig").Writing;
const text_shadow = @import("text_shadow.zig");
const visibility = @import("../visibility.zig");

/// Appends to `segment` the marks of text element `n` of `tape`, after the
/// glyphs that paint just appended for it, and returns a rectangle that holds
/// them, or null for none. `p` is the paragraph whose lines the text is on, or
/// null for a text on rows of its own. Marks in the color of the text join its
/// records, so that a look that colors one colors the other.
pub noinline fn paint(
    target: *scene.Scene,
    gpa: Allocator,
    system: anytype,
    tape: *Tape,
    segment: *scene.Segment,
    p: ?u32,
    n: u32,
) @TypeOf(system.*).Error!?Rect {
    const run = &tape.texts.items[tape.nodes.items(.payload)[n]];
    // A hidden text paints in no color, and `unmute` clears its own records.
    if (run.color.a == 0) {
        const inherited: visibility.Visibility = if (text_shadow.segmentIndex(target, segment)) |index| target.hiding.inheritedOf(index) else .visible;
        if (visibility.isHiddenUnder(tape, n, inherited)) return null;
    }
    var painter: Painter = .{ .target = target, .gpa = gpa, .records = &segment.records };
    if (p) |paragraph| {
        try painter.paintParagraph(system, tape, paragraph, n);
    } else if (emphasis.of(tape, run.*)) |marks| {
        try painter.paintRows(system, tape, marks, n);
    }
    if (painter.drawn != null) try segment.records.ensureTotalCapacity(gpa, segment.records.items.len + tape.nodes.len + tape.decors.items.len);
    return painter.drawn;
}

const Painter = struct {
    target: *scene.Scene,
    gpa: Allocator,
    records: *std.ArrayList(scene.Record),
    drawn: ?Rect = null,
    /// What `begin` set for the text whose marks follow.
    marks: Emphasis = .{},
    shaped: emphasis.Shaped = .{},
    color: Color = .transparent,
    /// How far below the text's baseline that of its marks stands, in device
    /// pixels.
    rise: f32 = 0,
    /// The letter spacing after each character, in device pixels.
    letter: f32 = 0,
    /// The frame in which the marks of a vertical text stand, or null for a
    /// horizontal text.
    flow: ?vertical.Frame = null,
    writing: Writing = .{},

    /// Shapes the mark of `marks` for the texts that show as `run` does, and
    /// returns whether it shows anything.
    fn begin(painter: *Painter, system: anytype, tape: *const Tape, run: Tape.Text, marks: Emphasis) @TypeOf(system.*).Error!bool {
        const px = run.size * painter.target.scale;
        const spacing = tape.spacings.?.get(run.spacing);
        painter.marks = marks;
        painter.color = marks.color orelse run.color;
        painter.writing = spacing.writing;
        painter.letter = spacing.letterSpacing().resolve(run.size) * painter.target.scale;
        painter.shaped = try system.shapeEmphasis(painter.gpa, &marks.mark, run.font, px, spacing.writing);
        const own = system.fontMetrics(try system.matchFont(painter.gpa, run.font), px);
        const is_central = vertical.isCentral(spacing.writing);
        const metrics = if (is_central) vertical.centered(own) else own;
        painter.rise = switch (marks.position.side) {
            .over => -vertical.rounded(metrics.ascent, is_central) - painter.shaped.descent,
            .under => vertical.rounded(metrics.descent, is_central) + painter.shaped.ascent,
            .auto => unreachable,
        };
        return painter.shaped.glyphs.len != 0;
    }

    /// Has the records of `run` reach to the last mark, where the marks take
    /// the color of the text.
    fn end(painter: *const Painter, run: *Tape.Text) void {
        if (painter.marks.color != null or run.first_record == run.end_record) return;
        run.end_record = @intCast(painter.records.items.len);
    }

    fn paintParagraph(painter: *Painter, system: anytype, tape: *Tape, p: u32, n: u32) @TypeOf(system.*).Error!void {
        const scratch = tape.paragraphScratch().?;
        const declared = scratch.declared.items[p];
        const kept = &scratch.kept.items[p];
        const element = n - declared.node;
        // The anchor of a paragraph draws nothing.
        if (element == 1 or !kept.is_shaped or std.math.isNan(kept.limit)) return;
        const nodes = tape.nodes.slice();
        const run = &tape.texts.items[nodes.items(.payload)[n]];
        const scale = painter.target.scale;
        const box = nodes.items(.rect)[declared.node];
        const at = kept.corner.offset();
        const mode = text_element.writingOf(tape, tape.texts.items[declared.anchor]).mode;
        painter.flow = if (mode.isVertical()) .of(mode, box, scale) else null;
        const left = (if (painter.flow != null) 0 else box.x) * scale + kept.inset.x * scale + at.x;
        const top = if (painter.flow) |flow| flow.underOf(kept.inset.y * scale) else (box.y + kept.inset.y) * scale;
        const bytes = kept.shaped.text.items;
        const glyphs = kept.shaped.glyphs.items;
        const positions = kept.lines.positions.items;
        const levels = kept.shaped.levels.items;
        const units = kept.shaped.units.items;
        const rows = &system.mark_rows;
        const counts = &kept.typographic.emphasis_records;
        if (scratch.firsts.items.len != 0) try counts.resize(scratch.gpa, units.len);
        var u = std.sort.lowerBound(inline_layout.Unit, units, element, orderUnit);
        while (u < units.len and units[u].element == element) : (u += 1) {
            const unit = units[u];
            const before = painter.records.items.len;
            defer if (scratch.firsts.items.len != 0) {
                counts.items[u] = @intCast(painter.records.items.len - before);
            };
            if (unit.is_atomic) continue;
            const shown = if (unit.pseudo != .none) typographic.runOf(tape, declared, scratch.firstsOf(declared.node).?, unit) else run.*;
            const marks = emphasis.of(tape, shown) orelse continue;
            if (!try painter.begin(system, tape, shown, marks)) continue;
            for (kept.lines.lines.items) |line| {
                const first, const last = decoration_inset.spanOn(kept, unit, line) orelse continue;
                rows.glyphs.clearRetainingCapacity();
                rows.levels.clearRetainingCapacity();
                try rows.glyphs.ensureTotalCapacity(painter.gpa, last - first);
                try rows.levels.ensureTotalCapacity(painter.gpa, last - first);
                for (first..last) |g| {
                    if (kept.lines.isHidden(@intCast(g))) continue;
                    var placed = glyphs[g];
                    placed.x = positions[g].x;
                    rows.glyphs.appendAssumeCapacity(placed);
                    if (levels.len != 0) rows.levels.appendAssumeCapacity(levels[g]);
                }
                var baseline = top + painter.baselineOf(positions[first].y + at.y);
                if (kept.lines.rubies.items.len != 0) {
                    // Past the annotations at the same side (§3.4), and not past
                    // the text alone.
                    const side = painter.marks.position.side;
                    if (ruby.edgeOf(kept, element, side.ofRuby())) |edge| baseline = top + painter.baselineOf(edge + at.y) - painter.rise + switch (side) {
                        .over => -painter.shaped.descent,
                        .under => painter.shaped.ascent,
                        .auto => unreachable,
                    };
                }
                try painter.paintRow(system, bytes, glyphs[unit.first..unit.end], .{ unit.text_start, unit.text_end }, unit.cut, rows.levels.items, .{ .x = left, .y = baseline });
            }
        }
        painter.end(run);
    }

    fn paintRows(painter: *Painter, system: anytype, tape: *Tape, marks: Emphasis, n: u32) @TypeOf(system.*).Error!void {
        const nodes = tape.nodes.slice();
        const run = &tape.texts.items[nodes.items(.payload)[n]];
        if (run.line.index == text.LineRef.none.index or !try painter.begin(system, tape, run.*, marks)) return;
        const scale = painter.target.scale;
        const rect = nodes.items(.rect)[n];
        const at = tape.cornerOf(n).offset();
        const mode = text_element.writingOf(tape, run.*).mode;
        painter.flow = if (mode.isVertical()) .of(mode, rect, scale) else null;
        const origin: Point = if (painter.flow != null) .{} else .{ .x = rect.x * scale, .y = rect.y * scale };
        const rows = &system.mark_rows;
        for (0..system.lines.at(run.line).rowSlice().len) |i| {
            const line = system.lines.at(run.line);
            const row = line.rowSlice()[i];
            var levels = try rows.place(system, painter.gpa, line, row);
            // The ellipsis among the glyphs is no character of the text.
            if (row.keepsEnd() and row.tailStart() > row.headEnd()) {
                const mark = row.headEnd() - row.first;
                _ = rows.glyphs.orderedRemove(mark);
                if (levels.len != 0) {
                    _ = rows.levels.orderedRemove(mark);
                    levels = rows.levels.items[0..rows.glyphs.items.len];
                }
            }
            const row_baseline = if (mode.hasFlippedLines()) line.flippedBaseline(i) else line.rowBaseline(i);
            const baseline = origin.y + painter.baselineOf(row_baseline + at.y);
            try painter.paintRow(system, line.text, line.glyphs, .{ 0, @intCast(line.text.len) }, .{}, levels, .{ .x = origin.x + at.x, .y = baseline });
        }
        painter.end(run);
    }

    /// Draws the marks of the characters of `bytes` whose glyphs
    /// `mark_rows.glyphs` holds where they stand right of `origin`, which is on
    /// their baseline, in device pixels. `all` holds every glyph of the text,
    /// which is from the first byte of `span` to the second, and whose digits
    /// go on past the ends that `cut` names.
    fn paintRow(
        painter: *Painter,
        system: anytype,
        bytes: []const u8,
        all: []const text.ShapedGlyph,
        span: [2]u32,
        cut: vertical.Cut,
        levels: []const text.bidi.Level,
        origin: Point,
    ) @TypeOf(system.*).Error!void {
        const rows = &system.mark_rows;
        if (rows.glyphs.items.len == 0) return;
        try caret.rowClusters(painter.gpa, rows.glyphs.items, levels, &rows.work);
        for (rows.work.items) |cluster| {
            // A mark goes with the whole character, which a font may lack a
            // part of and another shape as a cluster of its own.
            if (!grapheme.isBoundary(bytes, cluster.start)) continue;
            const shown = bytes[cluster.start..clusterEnd(all, cluster.start, span[1])];
            var count: f32 = 0;
            var counted = grapheme.iterator(shown);
            while (counted.next()) |character| count += @floatFromInt(@intFromBool(emphasis.takesRoom(character)));
            if (count == 0) continue;
            // Characters that share the room of one take one mark, and no letter
            // spacing (css-writing-modes-4 §9.1.2).
            const is_combined = vertical.isCombinedAt(painter.writing, bytes[span[0]..span[1]], cut, cluster.start - span[0]);
            if (is_combined) count = 1;
            // The characters of a ligature share its width, and none of them is
            // in the middle of the letter spacing right of it.
            const share = (cluster.right - cluster.left) / count;
            const start = if (cluster.level & 1 == 1) cluster.right - share else cluster.left;
            var center = start + (share - if (is_combined) 0 else painter.letter) / 2;
            var characters = grapheme.iterator(shown);
            while (characters.next()) |character| {
                if (!emphasis.takesRoom(character)) continue;
                if (!painter.marks.skip.takes(character)) {
                    try painter.paintMark(system, .{ .x = origin.x + center - painter.shaped.width / 2, .y = origin.y + painter.rise });
                    if (is_combined) break;
                }
                if (!is_combined) center += if (cluster.level & 1 == 1) -share else share;
            }
        }
    }

    /// Where the glyphs on a baseline at `y` of the lines stand: on a whole device
    /// pixel, which in a vertical line `System.verticalRecord` finds, since an
    /// upright glyph stands on a quarter of one.
    fn baselineOf(painter: *const Painter, y: f32) f32 {
        return if (painter.flow) |flow| flow.underOf(y) else @floor(y + 0.5);
    }

    /// The record of `glyph` of the mark whose left end and baseline are at `pen`.
    fn recordOf(painter: *Painter, system: anytype, glyph: text.ShapedGlyph, pen: Point) @TypeOf(system.*).Error!?scene.Record {
        const scale = painter.target.scale;
        const x = pen.x + glyph.x;
        const flow = painter.flow orelse return system.glyphRecord(painter.gpa, painter.shaped.size, glyph, x, pen.y, scale, painter.target);
        var record = try system.verticalRecord(flow.axes(), painter.gpa, painter.shaped.size, glyph, x, pen.y, scale, painter.target) orelse return null;
        record.rect.x += flow.corner.x / scale;
        record.rect.y += flow.corner.y / scale;
        return record;
    }

    /// Draws one mark whose left end and baseline are at `pen`.
    fn paintMark(painter: *Painter, system: anytype, pen: Point) @TypeOf(system.*).Error!void {
        try painter.records.ensureUnusedCapacity(painter.gpa, painter.shaped.glyphs.len);
        for (painter.shaped.glyphs) |glyph| {
            var record = try painter.recordOf(system, glyph, pen) orelse continue;
            record.color = switch (record.kind) {
                // A glyph in color takes only the alpha.
                .image => .{ .r = 255, .g = 255, .b = 255, .a = painter.color.a },
                else => painter.color,
            };
            painter.records.appendAssumeCapacity(record);
            painter.drawn = if (painter.drawn) |inside| hull(inside, record.rect) else record.rect;
        }
    }
};

/// One past the last byte of the shaped cluster that starts at `start`: the
/// start of the next one in the text among `glyphs`, or `text_end`.
fn clusterEnd(glyphs: []const text.ShapedGlyph, start: u32, text_end: u32) u32 {
    var end = text_end;
    for (glyphs) |glyph| {
        if (glyph.cluster > start and glyph.cluster < end) end = glyph.cluster;
    }
    return end;
}

/// The smallest rectangle that holds both.
fn hull(a: Rect, b: Rect) Rect {
    const x = @min(a.x, b.x);
    const y = @min(a.y, b.y);
    return .{ .x = x, .y = y, .w = @max(a.x + a.w, b.x + b.w) - x, .h = @max(a.y + a.h, b.y + b.h) - y };
}

fn orderUnit(element: u32, unit: inline_layout.Unit) std.math.Order {
    return std.math.order(element, unit.element);
}

const testing = std.testing;
const Harness = @import("../testing/Harness.zig");
const Record = scene.Record;
const Ui = @import("../Ui.zig");

/// A column 10 from the corner of a text of its own, "a <=", in a box of class
/// `link`, and a paragraph below it of class `words`, both in 16 pixels, where
/// the testing font is 12 high over the baseline and 4 under it, a character and
/// the one glyph of "<=" are 8 wide, and a mark is half of all that.
const Page = struct {
    pub const Props = struct {
        renders: *u32,
        hides: bool = false,
    };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        props.renders.* += 1;
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10) });
        defer ui.close(page);
        ui.styleText(.{ .size = 16 });
        {
            const link = ui.open(.{ .id = .named("link"), .classes = &.{.named("link")} });
            defer ui.close(link);
            if (props.hides) ui.styleVisibility(.hidden);
            ui.write("a <=", .{});
        }
        const words = ui.openParagraph(.{ .id = .named("words"), .classes = &.{.named("words")} }, .{});
        defer ui.closeParagraph(words);
        ui.write("bc", .{});
    }
};

const Fixture = struct {
    renders: u32 = 0,
    harness: Harness,

    fn init(fixture: *Fixture, sheet: []const u8, hides: bool) !*Harness.Driver {
        fixture.* = .{ .harness = .init(testing.allocator, testing.io, .{}) };
        errdefer fixture.harness.deinit();
        return fixture.harness.openWindow(Page, .{ .renders = &fixture.renders, .hides = hides }, .{ .size = .{ .w = 100, .h = 100 }, .sheet = sheet });
    }
};

/// Checks that the glyphs `width` wide that `driver` draws have
/// their middle and their bottom at `places`, and are in `color`.
fn expectGlyphs(driver: *const Harness.Driver, width: f32, places: []const Point, color: Color) !void {
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    var count: usize = 0;
    for (records) |record| {
        if (record.kind != .glyph or record.rect.w != width) continue;
        errdefer std.debug.print("glyph {d} is {}\n", .{ count, record.rect });
        try testing.expect(count < places.len);
        try testing.expectEqual(places[count], Point{ .x = record.rect.x + record.rect.w / 2, .y = record.rect.y + record.rect.h });
        try testing.expectEqual(color, record.color);
        count += 1;
    }
    try testing.expectEqual(places.len, count);
}

test "a mark stands over the middle of each character but a space, and the line grows for it" {
    var fixture: Fixture = undefined;
    const driver = try fixture.init(".link, .words { text-emphasis: '*' }", false);
    defer fixture.harness.deinit();
    try testing.expectEqual(Rect{ .x = 10, .y = 10, .w = 24, .h = 24 }, (try driver.find(.{ .id = .named("link") })).rect);
    try testing.expectEqual(Rect{ .x = 10, .y = 34, .w = 16, .h = 24 }, (try driver.find(.{ .id = .named("words") })).rect);
    try expectGlyphs(driver, 4, &.{
        .{ .x = 14, .y = 16 },
        // The two characters of a ligature share its width.
        .{ .x = 28, .y = 16 },
        .{ .x = 32, .y = 16 },
        .{ .x = 14, .y = 40 },
        .{ .x = 22, .y = 40 },
    }, .rgb(0));
}

test "marks under the text stand below its descent and take no line of their own where the line has room" {
    var fixture: Fixture = undefined;
    const driver = try fixture.init(
        \\.link, .words { text-emphasis: '*' #ff0000; text-emphasis-position: under left }
        \\.words { line-height: 40px }
    , false);
    defer fixture.harness.deinit();
    // The line of 40 has 12 under the text's 16, which hold the marks' 8.
    try testing.expectEqual(24, (try driver.find(.{ .id = .named("link") })).rect.h);
    try testing.expectEqual(40, (try driver.find(.{ .id = .named("words") })).rect.h);
    try expectGlyphs(driver, 4, &.{
        .{ .x = 14, .y = 32 },
        .{ .x = 28, .y = 32 },
        .{ .x = 32, .y = 32 },
        .{ .x = 14, .y = 68 },
        .{ .x = 22, .y = 68 },
    }, .rgb(0xff0000));
}

test "a mark stands over the middle of its character and not of the letter spacing after it" {
    var fixture: Fixture = undefined;
    const driver = try fixture.init(".words { letter-spacing: 6px; text-emphasis: '*' }", false);
    defer fixture.harness.deinit();
    try expectGlyphs(driver, 4, &.{ .{ .x = 14, .y = 32 }, .{ .x = 28, .y = 32 } }, .rgb(0));
}

test "a background clipped to the text shows in its marks too" {
    var fixture: Fixture = undefined;
    const driver = try fixture.init(".words { background: #ff0000; background-clip: text; text-emphasis: '*' #00ff00 }", false);
    defer fixture.harness.deinit();
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    var masks: usize = 0;
    for (records) |record| masks += @intFromBool(record.kind == .glyph and record.rect.w == 4 and std.meta.eql(record.color, .rgb(0xff0000)));
    try testing.expectEqual(2, masks);
}

test "a hover look recolors the marks in the color of the text, and leaves those in a color of their own" {
    var fixture: Fixture = undefined;
    const driver = try fixture.init(
        \\.link { color: #ff0000; text-emphasis: '*' }
        \\.link:hover { color: #0000ff }
    , false);
    defer fixture.harness.deinit();
    const places = [_]Point{ .{ .x = 14, .y = 16 }, .{ .x = 28, .y = 16 }, .{ .x = 32, .y = 16 } };
    try expectGlyphs(driver, 4, &places, .rgb(0xff0000));
    try driver.hover(.{ .id = .named("link") });
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    try expectGlyphs(driver, 4, &places, .rgb(0x0000ff));

    var own: Fixture = undefined;
    const beside = try own.init(
        \\.link { color: #ff0000; text-emphasis: '*' #00ff00 }
        \\.link:hover { color: #0000ff }
    , false);
    defer own.harness.deinit();
    try beside.hover(.{ .id = .named("link") });
    try expectGlyphs(beside, 4, &places, .rgb(0x00ff00));
}

test "a hidden text shows no mark, though the mark has a color of its own" {
    var fixture: Fixture = undefined;
    const driver = try fixture.init(".link { text-emphasis: '*' #00ff00 }", true);
    defer fixture.harness.deinit();
    try testing.expectEqual(24, (try driver.find(.{ .id = .named("link") })).rect.h);
    try expectGlyphs(driver, 4, &.{}, .rgb(0));
}

test "a line through a text crosses over its marks, whose shadow lies under both" {
    var fixture: Fixture = undefined;
    const driver = try fixture.init(".words { text-emphasis: '*'; text-decoration: line-through; text-shadow: 0 1px #00ff00 }", false);
    defer fixture.harness.deinit();
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    // The shadows of two glyphs, two marks and the line, then those.
    const drawn = records[records.len - 10 ..];
    for (drawn, 0..) |record, i| {
        try testing.expectEqual(if (i % 5 == 4) Record.Kind.quad else Record.Kind.glyph, record.kind);
        try testing.expectEqual(([_]f32{ 8, 8, 4, 4, 16 })[i % 5], record.rect.w);
        try testing.expectEqual(if (i < 5) Color.rgb(0x00ff00) else Color.rgb(0), record.color);
    }
}
