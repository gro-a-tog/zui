//! One view's elements in declaration order, as struct-of-arrays columns.
//!
//! An element stores the index one past its last descendant in `end`. The
//! children of element `n` start at `n + 1`, the next sibling of child `c` is
//! `end[c]`, and the walk stops at `end[n]`. Layout writes each element's
//! rectangle into the same rows.
//!
//! Modelled on std/zig/Ast.zig: `nodes` is a `MultiArrayList`, and a node
//! refers to anything of variable size by index. A text element names its
//! text as a node of std/zig/Zir.zig names a string: by where it starts in
//! one list of bytes.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("geometry.zig");
const style = @import("style.zig");
const text = @import("text.zig");
const Tape = @This();

/// A name the app gives an element or a mounted view. It is stable across
/// renders, and `none` means the element has no name.
pub const Id = enum(u64) {
    none = 0,
    _,

    /// An id from a name known at compile time.
    pub fn named(comptime name: []const u8) Id {
        return comptime @fromBackingInt(std.hash.Wyhash.hash(0, name) | 1);
    }

    /// An id from a number, for elements declared in a loop.
    pub fn index(i: u64) Id {
        return @fromBackingInt(std.hash.Wyhash.hash(1, std.mem.asBytes(&i)) | 1);
    }
};

/// An element's identity in its window: a hash of the owning view's key, the
/// parent element's key, and the element's `Id`, or its place among its
/// siblings when it has none.
pub const Key = enum(u64) { _ };

/// The key of an element whose parent has the key `parent`: named by `id`,
/// or by `ordinal`, its place among its siblings, when `id` is `none`. A
/// view's first element takes the key of the slot that mounts the view as
/// its parent's.
pub fn hashKey(parent: Key, id: Id, ordinal: u32) Key {
    // An id has its lowest bit set, so a place shifted left never equals one.
    const salt = if (id != .none) @backingInt(id) else @as(u64, ordinal) << 1;
    // The constant keeps 0 from hashing to itself, which would give a first
    // child its parent's key.
    return @fromBackingInt(std.hash.int((@backingInt(parent) +% 0x9e3779b97f4a7c15) ^ salt));
}

/// An element of one tape. It is valid until the view renders again.
pub const Node = enum(u32) { root = 0, _ };

pub const Kind = enum(u8) {
    /// A container that arranges its children.
    box,
    /// A mounted child view. It is a leaf here, and `payload` is the index
    /// of the view.
    slot,
    /// A text. It is a leaf, and `payload` is its index in `texts`.
    text,
};

/// The columns layout reads, kept together so that its passes touch nothing
/// else.
pub const Layout = struct {
    direction: style.Direction,
    align_main: style.AlignMain,
    align_cross: style.AlignCross,
    width: style.Sizing,
    height: style.Sizing,
    padding: geometry.Edges,
    gap: f32,
};

/// The columns paint reads.
pub const Paint = struct {
    background: geometry.Color,
    border_color: geometry.Color,
    border_widths: geometry.Edges,
    radius: geometry.Corners,
};

pub const Element = struct {
    kind: Kind,
    /// The parent's index. The root is its own parent.
    parent: u32,
    /// One past the last descendant.
    end: u32,
    key: Key,
    layout: Layout,
    paint: Paint,
    /// By kind: for a slot, the index of the mounted view. For a text, its
    /// index in `texts`.
    payload: u32,
    /// Written by layout: the element's box in the view's coordinates, in
    /// logical pixels, with its edges on device pixels.
    rect: geometry.Rect,
};

/// What an element of kind `text` shows, and how.
pub const Text = struct {
    /// Where the text starts in `bytes`, and how many bytes it has.
    start: u32,
    len: u32,
    font: text.Font,
    /// The font size in logical pixels.
    size: f32,
    /// The distance from one baseline to the next in logical pixels, or 0
    /// for what the font's metrics give.
    line_height: f32,
    color: geometry.Color,
    wrap: style.Wrap,
    /// The shaped line of this text, as the last layout or paint found it.
    /// The next one hands it back and so finds the line without reading the
    /// bytes. It is for one scale, and `forgetLines` drops it.
    line: text.LineRef = .none,
};

nodes: std.MultiArrayList(Element) = .empty,
/// One for each element of kind `text`, in declaration order.
texts: std.ArrayList(Text) = .empty,
/// The text of every text element, end to end. The view's body may free or
/// change what it declared a text from as soon as it returns.
bytes: std.ArrayList(u8) = .empty,

pub const empty: Tape = .{};

pub fn deinit(tape: *Tape, gpa: Allocator) void {
    tape.nodes.deinit(gpa);
    tape.texts.deinit(gpa);
    tape.bytes.deinit(gpa);
    tape.* = undefined;
}

/// Empties the tape for the next run of its view's body.
pub fn clearRetainingCapacity(tape: *Tape) void {
    tape.nodes.clearRetainingCapacity();
    tape.texts.clearRetainingCapacity();
    tape.bytes.clearRetainingCapacity();
}

/// The bytes of a text of this tape.
pub fn textBytes(tape: *const Tape, run: Text) []const u8 {
    return tape.bytes.items[run.start..][0..run.len];
}

/// Drops the shaped line every text holds on to. A line is shaped for one
/// size in device pixels, so a new scale needs this.
pub fn forgetLines(tape: *Tape) void {
    for (tape.texts.items) |*run| run.line = .none;
}

test hashKey {
    const root: Key = @fromBackingInt(0);
    const first = hashKey(root, .none, 0);
    try std.testing.expect(first != root);
    try std.testing.expect(first != hashKey(root, .none, 1));
    try std.testing.expect(hashKey(first, .none, 0) != first);
    try std.testing.expect(hashKey(root, .named("save"), 0) != first);
    // A named element keeps its key wherever it stands among its siblings.
    try std.testing.expectEqual(hashKey(root, .named("save"), 0), hashKey(root, .named("save"), 7));
    try std.testing.expectEqual(hashKey(root, .index(3), 0), hashKey(root, .index(3), 1));
}

test Id {
    try std.testing.expect(Id.named("save") != Id.named("load"));
    try std.testing.expectEqual(Id.named("save"), Id.named("save"));
    try std.testing.expect(Id.index(1) != Id.index(2));
    try std.testing.expect(Id.index(0) != .none);
}
