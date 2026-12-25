//! What the elements of one view declared for selectors at its last run, kept
//! by key, so that the next run finds what changed: a class, an attribute, a
//! tag or a state an element gained or lost, and the elements whose place
//! among their siblings changed. Each change is a feature of `Sets`. The
//! lists keep their capacity, so that a steady frame allocates nothing.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Sets = @import("Sets.zig");
const tree = @import("../tree.zig");
const Tape = @import("../../Tape.zig");
const Core = @import("../../Window.zig");
const Declared = @This();

/// One record for each element, texts aside, in declaration order.
elements: std.ArrayList(Element) = .empty,
classes: std.ArrayList(Tape.Class) = .empty,
attributes: std.ArrayList(Attribute) = .empty,
/// For each element of the tape, a hash of the keys of its children, which
/// `take` and `keep` work out once.
hashes: std.ArrayList(u64) = .empty,
/// Whether the lists hold a run of the view's body.
is_kept: bool = false,
/// The view's `renders` and key when its run was kept, which tell whether a
/// tape is still the one kept. Valid while `is_kept` holds.
stamp: Stamp = undefined,

pub const Stamp = struct { renders: u32, key: Tape.Key };

/// What one element declared.
pub const Element = struct {
    key: Tape.Key,
    id: Tape.Id,
    tag: Tape.Tag,
    states: Tape.Selectable.States,
    classes: Tape.Selectable.Run,
    attributes: Tape.Selectable.Run,
    /// A hash of the keys of its children, in their order, and of those of
    /// its parent's.
    children: u64,
    siblings: u64,
};

/// An attribute's name and a hash of its value.
pub const Attribute = struct {
    name: Tape.Attribute.Name,
    value: u64,
};

/// A feature that changed on an element.
pub const Change = struct {
    element: tree.Element,
    feature: Sets.Feature,
};

pub fn deinit(declared: *Declared, gpa: Allocator) void {
    declared.elements.deinit(gpa);
    declared.classes.deinit(gpa);
    declared.attributes.deinit(gpa);
    declared.hashes.deinit(gpa);
    declared.* = undefined;
}

/// Forgets what was kept, as for a view destroyed.
pub fn forget(declared: *Declared) void {
    declared.elements.clearRetainingCapacity();
    declared.classes.clearRetainingCapacity();
    declared.attributes.clearRetainingCapacity();
    declared.is_kept = false;
}

/// Appends to `out` each feature that an element of view `row` changed
/// since the run `declared` kept, that `sets` reads, and keeps the run the
/// tape holds now. `keys` is room for a map from a key to its record.
pub fn take(
    declared: *Declared,
    gpa: Allocator,
    core: *const Core,
    row: u32,
    sets: *const Sets,
    keys: *std.hash_map.Auto(Tape.Key, u32),
    out: *std.ArrayList(Change),
) Allocator.Error!void {
    // A view whose body did not run since, which a new sheet matches again
    // with every other, changed nothing, and its run is kept already.
    if (declared.is_kept and std.meta.eql(declared.stamp, stampOf(core, row))) return;
    const tape = &core.views.items(.tape)[row];
    try hashChildren(gpa, tape, sets, &declared.hashes);
    if (declared.is_kept) {
        keys.clearRetainingCapacity();
        try keys.ensureTotalCapacity(gpa, @intCast(declared.elements.items.len));
        for (declared.elements.items, 0..) |element, i| keys.putAssumeCapacity(element.key, @intCast(i));
        const nodes = tape.nodes.slice();
        for (0..nodes.len) |n| {
            const node: u32 = @intCast(n);
            if (nodes.items(.kind)[node] == .text) continue;
            const element: tree.Element = .{ .view = row, .node = node };
            const now = record(core, element, declared.hashes.items);
            const was_at = keys.get(now.key) orelse {
                try addEvery(gpa, core, sets, element, out);
                continue;
            };
            const was = declared.elements.items[was_at];
            if (was.siblings != now.siblings or was.children != now.children) {
                try addEvery(gpa, core, sets, element, out);
                continue;
            }
            try declared.addChanged(gpa, tape, sets, element, was, out);
        }
    }
    try declared.keep(gpa, core, row);
}

/// Appends the features that `element`, which was `was`, gained or lost.
fn addChanged(declared: *const Declared, gpa: Allocator, tape: *const Tape, sets: *const Sets, element: tree.Element, was: Element, out: *std.ArrayList(Change)) Allocator.Error!void {
    const now = tape.declaredBy(element.node);
    if (now.tag != was.tag) {
        try add(gpa, sets, element, .{ .kind = .tag, .atom = @backingInt(was.tag) }, out);
        try add(gpa, sets, element, .{ .kind = .tag, .atom = @backingInt(now.tag) }, out);
    }
    var states = now.states.xorWith(was.states).iterator();
    while (states.next()) |state| try add(gpa, sets, element, .declaredState(state), out);
    const old_classes = declared.classes.items[was.classes.start..was.classes.end];
    for (now.classes) |class| {
        if (std.mem.findScalar(Tape.Class, old_classes, class) == null) try add(gpa, sets, element, .{ .kind = .class, .atom = @backingInt(class) }, out);
    }
    for (old_classes) |class| {
        if (std.mem.findScalar(Tape.Class, now.classes, class) == null) try add(gpa, sets, element, .{ .kind = .class, .atom = @backingInt(class) }, out);
    }
    const old_attributes = declared.attributes.items[was.attributes.start..was.attributes.end];
    for (now.attributes) |attribute| {
        const value = std.hash.Wyhash.hash(0, now.values[attribute.start..][0..attribute.len]);
        if (!hasAttribute(old_attributes, .{ .name = attribute.name, .value = value })) try add(gpa, sets, element, .{ .kind = .attribute, .atom = @backingInt(attribute.name) }, out);
    }
    for (old_attributes) |attribute| {
        const is_kept = for (now.attributes) |kept| {
            if (kept.name == attribute.name and std.hash.Wyhash.hash(0, now.values[kept.start..][0..kept.len]) == attribute.value) break true;
        } else false;
        if (!is_kept) try add(gpa, sets, element, .{ .kind = .attribute, .atom = @backingInt(attribute.name) }, out);
    }
}

fn hasAttribute(attributes: []const Attribute, attribute: Attribute) bool {
    for (attributes) |each| {
        if (std.meta.eql(each, attribute)) return true;
    }
    return false;
}

/// Appends every feature `element` has.
fn addEvery(gpa: Allocator, core: *const Core, sets: *const Sets, element: tree.Element, out: *std.ArrayList(Change)) Allocator.Error!void {
    const now = tree.declaredBy(core, element);
    try add(gpa, sets, element, .universal, out);
    const id = Sets.idOf(core, element);
    if (id != .none) try add(gpa, sets, element, .{ .kind = .id, .atom = @backingInt(id) }, out);
    if (now.tag != .none) try add(gpa, sets, element, .{ .kind = .tag, .atom = @backingInt(now.tag) }, out);
    var states = now.states.iterator();
    while (states.next()) |state| try add(gpa, sets, element, .declaredState(state), out);
    for (now.classes) |class| try add(gpa, sets, element, .{ .kind = .class, .atom = @backingInt(class) }, out);
    for (now.attributes) |attribute| try add(gpa, sets, element, .{ .kind = .attribute, .atom = @backingInt(attribute.name) }, out);
}

fn add(gpa: Allocator, sets: *const Sets, element: tree.Element, feature: Sets.Feature, out: *std.ArrayList(Change)) Allocator.Error!void {
    if (sets.get(feature) == null) return;
    try out.append(gpa, .{ .element = element, .feature = feature });
}

fn stampOf(core: *const Core, row: u32) Stamp {
    return .{ .renders = core.views.items(.renders)[row], .key = core.views.items(.key)[row] };
}

/// Keeps what the elements of view `row` declare now, with the hashes of
/// their children that `hashes` holds.
fn keep(declared: *Declared, gpa: Allocator, core: *const Core, row: u32) Allocator.Error!void {
    declared.forget();
    declared.stamp = stampOf(core, row);
    const tape = &core.views.items(.tape)[row];
    const nodes = tape.nodes.slice();
    for (0..nodes.len) |n| {
        const node: u32 = @intCast(n);
        if (nodes.items(.kind)[node] == .text) continue;
        const now = tape.declaredBy(node);
        const classes_start: u32 = @intCast(declared.classes.items.len);
        try declared.classes.appendSlice(gpa, now.classes);
        const attributes_start: u32 = @intCast(declared.attributes.items.len);
        for (now.attributes) |attribute| try declared.attributes.append(gpa, .{
            .name = attribute.name,
            .value = std.hash.Wyhash.hash(0, now.values[attribute.start..][0..attribute.len]),
        });
        var element = record(core, .{ .view = row, .node = node }, declared.hashes.items);
        element.classes = .{ .start = classes_start, .end = @intCast(declared.classes.items.len) };
        element.attributes = .{ .start = attributes_start, .end = @intCast(declared.attributes.items.len) };
        try declared.elements.append(gpa, element);
    }
    declared.is_kept = true;
}

/// The record of `element`, with no classes or attributes, from the hashes
/// of children `hashes` holds for its view.
fn record(core: *const Core, element: tree.Element, hashes: []const u64) Element {
    const tape = &core.views.items(.tape)[element.view];
    const nodes = tape.nodes.slice();
    const now = tape.declaredBy(element.node);
    const up = nodes.items(.parent)[element.node];
    return .{
        .key = nodes.items(.key)[element.node],
        .id = Sets.idOf(core, element),
        .tag = now.tag,
        .states = now.states,
        .classes = .{ .start = 0, .end = 0 },
        .attributes = .{ .start = 0, .end = 0 },
        .children = hashes[element.node],
        // The first element of a view is its slot's only child.
        .siblings = if (up == element.node) 0 else hashes[up],
    };
}

/// The hash of an element with no child.
const no_children = std.hash.Wyhash.hash(0, "");

/// Puts in `hashes`, for each element of `tape`, a hash of the keys of its
/// children in their order, texts aside but for whether one has bytes, where
/// `sets` reads it. Each element is a child of one parent, so this reads
/// each once. Out of line, so that the loops over the elements around it keep
/// their registers.
noinline fn hashChildren(gpa: Allocator, tape: *const Tape, sets: *const Sets, hashes: *std.ArrayList(u64)) Allocator.Error!void {
    const nodes = tape.nodes.slice();
    try hashes.resize(gpa, nodes.len);
    const ends = nodes.items(.end);
    const kinds = nodes.items(.kind);
    const keys = nodes.items(.key);
    for (hashes.items, 0..) |*hash, p| {
        // Most elements have no child.
        if (ends[p] == p + 1) {
            hash.* = no_children;
            continue;
        }
        var hasher: std.hash.Wyhash = .init(0);
        var at: u32 = @intCast(p + 1);
        while (at < ends[p]) : (at = ends[at]) {
            if (kinds[at] != .text) hasher.update(std.mem.asBytes(&keys[at]));
        }
        hash.* = hasher.final();
    }
    if (sets.reads_empty) markTexts(tape, hashes.items);
}

/// Sets the lowest bit of the hash of each element that has a text of one
/// byte or more, and clears that of every other. Out of line, as few sheets
/// name `:empty`.
noinline fn markTexts(tape: *const Tape, hashes: []u64) void {
    for (hashes) |*hash| hash.* &= ~@as(u64, 1);
    const nodes = tape.nodes.slice();
    for (nodes.items(.kind), nodes.items(.parent), nodes.items(.payload)) |kind, up, payload| {
        if (kind == .text and tape.texts.items[payload].len != 0) hashes[up] |= 1;
    }
}
