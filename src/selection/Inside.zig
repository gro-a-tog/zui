//! The place in the text of a paragraph of what is in a box among its words,
//! such as an inline-block or a mounted view, or of an annotation of ruby. A
//! browser copies it there, between the words around the box.

const std = @import("std");
const inline_layout = @import("../layout/inline.zig");
const ruby = @import("../layout/ruby.zig");
const selection = @import("../selection.zig");
const Core = @import("../Window.zig");
const Tape = @import("../Tape.zig");
const Place = selection.Place;
const Source = selection.Source;
const Inside = @This();

/// The paragraph, among the sources.
source: usize,
/// The byte of the paragraph's text it comes before in document order, and
/// whether that is its end.
offset: u32,
is_last: bool,
/// The box, as an element of the paragraph's view.
part: u32,
kind: Kind,
/// Whether it stands on lines of its own there.
is_block: bool = false,

pub const Kind = enum {
    /// In a box on a line, or in a block between two lines.
    in_flow,
    /// In a float or a box out of flow.
    out_of_flow,
    annotation,
};

/// A box among the words of a paragraph.
pub const Part = struct {
    paragraph: u32,
    node: u32,
    kind: Kind,

    /// The one that element `n` of `tape` is, or is inside, in the innermost
    /// paragraph around it, or null where `n` is on the lines itself.
    pub fn around(tape: *const Tape, n: u32) ?Part {
        const scratch = tape.paragraphScratch() orelse return null;
        const parents = tape.nodes.items(.parent);
        const ends = tape.nodes.items(.end);
        var paragraph = n;
        const p = while (paragraph != 0) {
            paragraph = parents[paragraph];
            if (scratch.paragraphOfNode(paragraph)) |found| break found;
        } else return null;
        const kept = &scratch.kept.items[p];
        for ([_][]const u32{ kept.atomics.items, kept.floats.items, kept.outs.items }, 0..) |offsets, i| {
            const next = std.sort.partitionPoint(u32, offsets, n - paragraph, startsBy);
            if (next == 0) continue;
            const node = paragraph + offsets[next - 1];
            if (n < ends[node]) return .{ .paragraph = paragraph, .node = node, .kind = if (i == 0) .in_flow else .out_of_flow };
        }
        // A view on the lines is a box there that the paragraph lists nowhere.
        return if (tape.nodes.items(.kind)[n] == .slot) .{ .paragraph = paragraph, .node = n, .kind = .in_flow } else null;
    }
};

/// The place of element `n` of view `view`, which `part` holds, or null where
/// the paragraph is not among the sources. `outermost` is the element around
/// what it shows.
pub fn of(core: *const Core, view: u32, n: u32, outermost: u32, part: Part) ?Inside {
    const source = sourceOf(core.selection.sources.items, view, part.paragraph) orelse return null;
    const scratch = core.columns.items(.tape)[view].paragraphScratch().?;
    const kept = &scratch.kept.items[scratch.paragraphOfNode(part.paragraph).?];
    const units = kept.shaped.units.items;
    const u = std.sort.partitionPoint(inline_layout.Unit, units, part.node - part.paragraph, startsBefore);
    const len: u32 = @intCast(kept.shaped.text.items.len);
    const offset = if (u < units.len) units[u].text_start else len;
    const is_item = for (kept.lines.blocks.items) |item| {
        if (item.unit == u) break true;
    } else false;
    return .{
        .source = source,
        .offset = offset,
        .is_last = offset == len,
        .part = part.node,
        .kind = part.kind,
        .is_block = is_item or (n != part.node and outermost != part.node),
    };
}

/// The place of the annotation at element `n` of view `view`, which `place`
/// gives in its paragraph.
pub fn ofAnnotation(core: *const Core, view: u32, n: u32, place: ruby.Place) ?Inside {
    const source = sourceOf(core.selection.sources.items, view, place.paragraph) orelse return null;
    return .{ .source = source, .offset = place.offset, .is_last = place.is_last, .part = n, .kind = .annotation };
}

/// The last of `sources` at element `node` of view `view`, or null.
fn sourceOf(sources: []const Source, view: u32, node: u32) ?usize {
    var at = sources.len;
    while (at != 0) {
        at -= 1;
        if (sources[at].node == node and sources[at].view == view) return at;
    }
    return null;
}

fn startsBy(offset: u32, start: u32) bool {
    return start <= offset;
}

fn startsBefore(offset: u32, unit: inline_layout.Unit) bool {
    return unit.element < offset;
}

/// How `a` and `b` come in the document. A place inside a paragraph comes after
/// one right before it in the paragraph's own text.
pub fn order(sources: []const Source, a: Place, b: Place) std.math.Order {
    var places: [2]Place = .{ a, b };
    // What each came out of last.
    var within: [2]usize = .{ 0, 0 };
    while (places[0].index != places[1].index) {
        // The later source is inside the other's paragraphs, or after it.
        const later = @intFromBool(places[1].index > places[0].index);
        const found = around(sources, places[later]) orelse return if (later == 0) .gt else .lt;
        within[later] = places[later].index;
        places[later] = found;
    }
    const by_offset = std.math.order(places[0].offset, places[1].offset);
    return if (by_offset == .eq) std.math.order(within[0], within[1]) else by_offset;
}

/// The byte of source `index` where `place` is or where what holds it stands,
/// or null for a place outside the source.
pub fn offsetIn(sources: []const Source, place: Place, index: usize) ?u32 {
    var at = place;
    while (at.index > index) at = around(sources, at) orelse return null;
    return if (at.index == index) at.offset else null;
}

/// The outermost source that holds source `index`, which is itself where none
/// does.
pub fn outermostOf(sources: []const Source, index: usize) usize {
    var at: Place = .{ .index = index, .offset = 0 };
    while (around(sources, at)) |found| at = found;
    return at.index;
}

/// The source whose lines hold source `index`: that of the paragraph around the
/// boxes on its lines, as far as they make no block and what is around them can
/// be selected with them.
pub fn lineOf(sources: []const Source, index: usize) usize {
    var at = index;
    while (sources[at].inside) |inside| {
        const paragraph = sources[inside.source];
        if (inside.kind != .in_flow or inside.is_block or paragraph.used == .none or paragraph.contain != sources[at].contain) break;
        at = inside.source;
    }
    return at;
}

/// Where what holds `place` stands in the paragraph around it.
fn around(sources: []const Source, place: Place) ?Place {
    if (place.index >= sources.len) return null;
    const inside = sources[place.index].inside orelse return null;
    return .{ .index = inside.source, .offset = inside.offset };
}
