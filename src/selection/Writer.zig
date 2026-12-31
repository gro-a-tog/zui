//! Writes the text of a selection as a browser copies it: what is in two
//! blocks on lines of their own, with a tab between two cells of a row of a
//! table, and the name of a picture in place of the picture.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Core = @import("../Window.zig");
const hit = @import("../hit.zig");
const Source = @import("../selection.zig").Source;
const Tape = @import("../Tape.zig");
const Writer = @This();

/// Where a table parts the texts of a window.
pub const Break = struct {
    /// The text that comes after it, as an index into the sources.
    source: u32,
    kind: Kind,

    pub const Kind = enum {
        /// A cell starts that is not the first of its row.
        cell,
        /// A row, or what holds rows, starts or ends.
        row,
    };
};

core: *const Core,
out: *std.ArrayList(u8),
/// Those after the text written last.
breaks: []const Break,
/// The cells that started since the text before.
tabs: u32 = 0,
/// Whether the line that `out` ends in holds a text.
is_line_open: bool = false,
/// Whether the next bytes go on in the block of the last ones.
is_joined: bool = false,
/// The element that gave the last name of a picture that stands in no line,
/// until a text follows it.
picture: ?hit.Element = null,
/// The length of `out` up to the end of the last text.
end: usize,

/// Appends to `out`, from the source at `first` on.
pub fn init(core: *const Core, out: *std.ArrayList(u8), first: usize) Writer {
    var writer: Writer = .{ .core = core, .out = out, .breaks = core.selection.breaks.items, .end = out.items.len };
    writer.skip(first);
    return writer;
}

/// Takes back what stands behind the last text.
pub fn finish(writer: *Writer) void {
    writer.out.shrinkRetainingCapacity(writer.end);
    writer.* = undefined;
}

/// What comes next is of source `index`, on a line of its own.
pub fn next(writer: *Writer, index: usize) Allocator.Error!void {
    writer.startLine();
    try writer.enter(index);
}

/// What comes next stands on a line of its own.
pub fn startLine(writer: *Writer) void {
    writer.is_joined = false;
}

/// What comes next is of source `index`, on the line under way but where a table
/// parts it from the source before.
pub fn enter(writer: *Writer, index: usize) Allocator.Error!void {
    while (writer.breaks.len != 0 and writer.breaks[0].source <= index) : (writer.breaks = writer.breaks[1..]) switch (writer.breaks[0].kind) {
        .cell => writer.tabs += 1,
        .row => {
            if (!writer.is_line_open and writer.tabs == 0) continue;
            try writer.out.ensureUnusedCapacity(writer.core.gpa, writer.tabs + 1);
            writer.appendTabs();
            writer.out.appendAssumeCapacity('\n');
            writer.is_line_open = false;
        },
    };
}

/// `next`, with nothing for the tables since the source before.
pub fn skip(writer: *Writer, index: usize) void {
    writer.is_joined = false;
    while (writer.breaks.len != 0 and writer.breaks[0].source <= index) writer.breaks = writer.breaks[1..];
}

/// Writes `bytes` in a block of their own, outside the tables of the window.
pub fn block(writer: *Writer, bytes: []const u8) Allocator.Error!void {
    writer.tabs = 0;
    writer.is_joined = false;
    try writer.write(bytes);
}

/// Writes the bytes from `part[0]` up to `part[1]` of `bytes`, the text that
/// source `index` shows, with the name of each picture among them, nothing of
/// what is hidden, and what stands around a block among them on other lines.
pub fn writePart(writer: *Writer, index: usize, bytes: []const u8, part: [2]u32) Allocator.Error!void {
    if (part[0] >= part[1]) return;
    const source = writer.core.selection.sources.items[index];
    if (source.is_picture) return writer.writePicture(source);
    writer.picture = null;
    var at = part[0];
    const tape = &writer.core.columns.items(.tape)[source.view];
    var end = part[1];
    if (tape.paragraphScratch()) |scratch| if (scratch.paragraphOfNode(source.node)) |p| {
        const kept = &scratch.kept.items[p];
        var blocks = kept.lines.blocks.items;
        var last: ?u32 = null;
        for (kept.shaped.units.items, 0..) |unit, u| {
            const is_block = blocks.len != 0 and blocks[0].unit == u;
            if (is_block) blocks = blocks[1..];
            if (unit.text_start >= end) {
                if (is_block and unit.text_start == end and at < end) end -= @intFromBool(bytes[end - 1] == '\n');
                break;
            }
            const is_shown = source.shows(writer.core, source.node + unit.element);
            const is_past = unit.text_start < at;
            if (is_shown and (!unit.is_atomic or (is_past and !(is_block and unit.text_end == at)))) continue;
            // The breaks around a block stand for the lines it starts and ends.
            const to = unit.text_start - @intFromBool(is_block and unit.text_start > at and bytes[unit.text_start - 1] == '\n');
            if (to > at) try writer.write(bytes[at..to]);
            at = @max(at, @min(unit.text_end, end));
            if (is_block) {
                writer.startLine();
                if (at < end and bytes[at] == '\n') at += 1;
            }
            if (!is_shown or is_past) continue;
            const picture = pictureAround(tape, source.node, source.node + unit.element) orelse continue;
            // One element may show its picture with several boxes.
            if (picture.node == last) continue;
            last = picture.node;
            if (writer.holdsText(index, unit.text_start)) continue;
            try writer.write(tape.accessibleName(picture) orelse "");
            if (is_block) writer.startLine();
        }
    };
    if (at < end) try writer.write(bytes[at..end]);
}

/// Whether a source that a person can select stands at `offset` of source
/// `index`, whose text goes before the name of the box it is in.
fn holdsText(writer: *const Writer, index: usize, offset: u32) bool {
    const sources = writer.core.selection.sources.items;
    for (sources[index + 1 ..][0..sources[index].held]) |source| {
        const inside = source.inside orelse continue;
        if (inside.source == index and inside.offset == offset and source.used != .none) return true;
    }
    return false;
}

/// Writes the name of the picture `source`, which stands in no line. The names
/// of two beside each other in one element stand on one line, as in Chrome.
fn writePicture(writer: *Writer, source: Source) Allocator.Error!void {
    const tape = &writer.core.columns.items(.tape)[source.view];
    const picture = pictureAround(tape, null, source.node) orelse return;
    const name = tape.accessibleName(picture) orelse return;
    if (writer.picture) |last| if (last.view == source.view) {
        // One element may show its picture with several boxes.
        if (last.node == picture.node) return;
        const parents = tape.nodes.items(.parent);
        writer.is_joined = writer.is_line_open and parents[last.node] == parents[picture.node];
    };
    writer.picture = .{ .view = source.view, .node = picture.node };
    try writer.write(name);
}

/// The innermost element from the one at `node` out to the paragraph at
/// `paragraph`, or to the first of the view for null, that describes itself as
/// a picture, or null for none.
fn pictureAround(tape: *const Tape, paragraph: ?u32, node: u32) ?Tape.Accessible {
    if (tape.accessibles.items.len == 0) return null;
    const parents = tape.nodes.items(.parent);
    var at = node;
    while (at != paragraph) : (at = parents[at]) {
        if (tape.accessibleOf(at)) |found| {
            const record = tape.accessibles.items[found];
            if (record.role == .image) return record;
        }
        if (parents[at] == at) break;
    }
    return null;
}

fn write(writer: *Writer, bytes: []const u8) Allocator.Error!void {
    if (bytes.len == 0) return;
    try writer.out.ensureUnusedCapacity(writer.core.gpa, writer.tabs + 1 + bytes.len);
    if (writer.tabs != 0) {
        writer.appendTabs();
    } else if (writer.is_line_open and !writer.is_joined) {
        writer.out.appendAssumeCapacity('\n');
    }
    writer.out.appendSliceAssumeCapacity(bytes);
    writer.is_line_open = true;
    writer.is_joined = true;
    writer.end = writer.out.items.len;
}

fn appendTabs(writer: *Writer) void {
    writer.out.appendNTimesAssumeCapacity('\t', writer.tabs);
    writer.tabs = 0;
}
