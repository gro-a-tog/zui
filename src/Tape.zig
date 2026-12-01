//! One view's elements in declaration order, as struct-of-arrays columns.
//!
//! An element stores the index one past its last descendant in `end`. The
//! children of element `n` start at `n + 1`, the next sibling of child `c` is
//! `end[c]`, and the walk stops at `end[n]`. Layout writes each element's
//! rectangle into the same rows.
//!
//! Modelled on std/zig/Ast.zig: `nodes` is a `MultiArrayList`, and a node
//! refers to anything of variable size by index. What few elements have
//! lives in a list beside `nodes`, as `extra_data` does there, so that an
//! element which lacks it pays nothing for it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("geometry.zig");
const style = @import("style.zig");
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
    /// By kind: for a slot, the index of the mounted view.
    payload: u32,
    /// Written by layout: the element's box in the view's coordinates, in
    /// logical pixels, with its edges on device pixels.
    rect: geometry.Rect,
};

/// An element that input can reach: what it declared past layout and paint.
/// Most elements declare none of it and have no target.
pub const Target = struct {
    /// The element, as an index into `nodes`.
    node: u32,
    flags: Flags,
    hover: style.Look,
    active: style.Look,
    focus: style.Look,
    key_context: Id,
    /// Written by paint: the element's record in its view's segment. An
    /// element with a look always has one, so that the look has a record to
    /// rewrite and never has to move another.
    record: u32 = no_record,

    /// The `record` of an element that paint has not reached or that has no
    /// look. It is past the end of every segment.
    pub const no_record = std.math.maxInt(u32);

    pub const Flags = bitpack struct(u8) {
        clickable: bool = false,
        /// The element has a hover look.
        hover: bool = false,
        /// The element has an active look.
        active: bool = false,
        /// The element has a focus look.
        focus: bool = false,
        focusable: bool = false,
        scrollable: bool = false,
        _: u2 = 0,

        /// What makes an element take the pointer.
        pub const pointer: Flags = .{ .clickable = true, .hover = true, .focusable = true };

        /// The looks an element may have.
        pub const looks: Flags = .{ .hover = true, .active = true, .focus = true };

        /// Whether any flag of `wanted` is set.
        pub fn hasAny(flags: Flags, wanted: Flags) bool {
            return (@backingInt(flags) & @backingInt(wanted)) != 0;
        }
    };

    /// What `box` declares for the element at `node`.
    pub inline fn init(node: u32, box: style.Box) Target {
        return .{
            .node = node,
            .flags = .{
                .clickable = box.clickable,
                .hover = box.hover.isSet(),
                .active = box.active.isSet(),
                .focus = box.focus.isSet(),
                .focusable = box.focusable,
                .scrollable = box.scrollable,
            },
            .hover = box.hover,
            .active = box.active,
            .focus = box.focus,
            .key_context = box.key_context,
        };
    }
};

nodes: std.MultiArrayList(Element) = .empty,
/// The elements that input can reach, in declaration order.
targets: std.ArrayList(Target) = .empty,

pub const empty: Tape = .{};

pub fn deinit(tape: *Tape, gpa: Allocator) void {
    tape.nodes.deinit(gpa);
    tape.targets.deinit(gpa);
    tape.* = undefined;
}

/// Forgets every element and keeps the memory, for the next run of the
/// view's body.
pub fn clear(tape: *Tape) void {
    tape.nodes.clearRetainingCapacity();
    tape.targets.clearRetainingCapacity();
}

/// The target of the element at `node`, as an index into `targets`, or null
/// when the element has none.
pub fn targetOf(tape: *const Tape, node: u32) ?u32 {
    const index = std.sort.binarySearch(Target, tape.targets.items, node, orderNode) orelse return null;
    return @intCast(index);
}

fn orderNode(node: u32, target: Target) std.math.Order {
    return std.math.order(node, target.node);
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
