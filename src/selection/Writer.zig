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

/// What comes next is of source `index`.
pub fn next(writer: *Writer, index: usize) Allocator.Error!void {
    writer.is_joined = false;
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
/// `source` shows, with the name of each picture among them and nothing of what
/// is hidden.
pub fn writePart(writer: *Writer, source: Source, bytes: []const u8, part: [2]u32) Allocator.Error!void {
    if (source.is_picture) return if (part[0] < part[1]) writer.writePicture(source);
    writer.picture = null;
    var at = part[0];
    const tape = &writer.core.columns.items(.tape)[source.view];
    if (tape.paragraphScratch()) |scratch| if (scratch.paragraphOfNode(source.node)) |p| {
        var last: ?u32 = null;
        for (scratch.kept.items[p].shaped.units.items) |unit| {
            if (unit.text_start >= part[1]) break;
            const is_shown = source.shows(writer.core, source.node + unit.element);
            if (is_shown and (!unit.is_atomic or unit.text_start < at)) continue;
            if (unit.text_start > at) try writer.write(bytes[at..unit.text_start]);
            at = @max(at, @min(unit.text_end, part[1]));
            if (!is_shown) continue;
            const picture = pictureAround(tape, source.node, source.node + unit.element) orelse continue;
            // One element may show its picture with several boxes.
            if (picture.node == last) continue;
            last = picture.node;
            try writer.write(tape.accessibleName(picture) orelse "");
        }
    };
    try writer.write(bytes[at..@max(at, part[1])]);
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
