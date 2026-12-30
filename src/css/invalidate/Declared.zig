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
/// since the run `declared` kept, that `sets` reads, in the order of the
/// elements, and keeps the run the tape holds now. `keys` is room for a map from a key to its record.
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
    try hashChildren(gpa, &core.views.items(.tape)[row], sets, &declared.hashes);
    if (declared.is_kept) try declared.compare(gpa, core, row, sets, keys, out);
    try declared.keep(gpa, core, row);
}

/// Appends to `out` what `take` finds changed. Out of line, as `keep` is, so
/// that neither loop takes a register from the other or from the restyle.
noinline fn compare(
    declared: *const Declared,
    gpa: Allocator,
    core: *const Core,
    row: u32,
    sets: *const Sets,
    keys: *std.hash_map.Auto(Tape.Key, u32),
    out: *std.ArrayList(Change),
) Allocator.Error!void {
    keys.clearRetainingCapacity();
    const kept = declared.elements.items;
    const tape = &core.views.items(.tape)[row];
    const nodes = tape.nodes.slice();
    const hashes = declared.hashes.items;
    var reader: Reader = .{ .tape = tape };
    // Where the record of the next element is while the elements keep their
    // order, as those of most bodies do. Only one that is not there is looked
    // up by its key.
    var expected: u32 = 0;
    for (nodes.items(.kind), nodes.items(.key), nodes.items(.parent), 0..) |kind, key, up, n| {
        if (kind == .text) continue;
        const element: tree.Element = .{ .view = row, .node = @intCast(n) };
        const now = reader.declaredBy(element.node);
        if (expected >= kept.len or kept[expected].key != key) {
            if (keys.count() == 0) {
                try keys.ensureTotalCapacity(gpa, @intCast(kept.len));
                for (kept, 0..) |record, i| keys.putAssumeCapacity(record.key, @intCast(i));
            }
            expected = keys.get(key) orelse {
                try addEvery(gpa, core, sets, element, now, out);
                // It took the place of another, which no parent here lost.
                if (n == 0) try add(gpa, sets, element, .inside, out);
                continue;
            };
        }
        const was = kept[expected];
        expected += 1;
        // `addMoved` reads both records itself, so that no element that stays
        // puts them in memory for the call.
        if (was.siblings != siblingsOf(hashes, element.node, up) or was.children != hashes[element.node]) {
            try declared.addMoved(gpa, core, sets, element, expected - 1, out);
            if (was.children != hashes[element.node]) try add(gpa, sets, element, .inside, out);
            continue;
        }
        try declared.addChanged(gpa, sets, element, was, now, out);
    }
}

/// Reads what the elements of a tape declare from its first to its last. The
/// tape keeps their records in that order, so each is found with no search.
const Reader = struct {
    tape: *const Tape,
    at: u32 = 0,

    /// What the element at `node` declares, as `Tape.declaredBy` says it.
    /// `node` stands after those of the calls before.
    fn declaredBy(reader: *Reader, node: u32) Tape.Declared {
        const tape = reader.tape;
        const selectables = tape.selectables.items;
        while (reader.at < selectables.len and selectables[reader.at].node < node) reader.at += 1;
        if (reader.at == selectables.len or selectables[reader.at].node != node) return .{};
        const selectable = &selectables[reader.at];
        return .{
            .tag = selectable.tag,
            .classes = tape.classes.items[selectable.classes.start..selectable.classes.end],
            .attributes = tape.attributes.items[selectable.attributes.start..selectable.attributes.end],
            .states = selectable.states,
            .values = tape.values.items,
        };
    }
};

/// Appends every feature that `element`, which stands elsewhere among its
/// siblings or holds other children, has and those it lost since the record at
/// `index`.
noinline fn addMoved(declared: *const Declared, gpa: Allocator, core: *const Core, sets: *const Sets, element: tree.Element, index: u32, out: *std.ArrayList(Change)) Allocator.Error!void {
    const was = declared.elements.items[index];
    const now = tree.declaredBy(core, element);
    try addEvery(gpa, core, sets, element, now, out);
    if (was.tag != now.tag) try add(gpa, sets, element, .{ .kind = .tag, .atom = @backingInt(was.tag) }, out);
    var states = was.states.differenceWith(now.states).iterator();
    while (states.next()) |state| try add(gpa, sets, element, .declaredState(state), out);
    for (declared.classes.items[was.classes.start..was.classes.end]) |class| {
        if (std.mem.findScalar(Tape.Class, now.classes, class) == null) try add(gpa, sets, element, .{ .kind = .class, .atom = @backingInt(class) }, out);
    }
    // One that it has still is among those of `now`.
    for (declared.attributes.items[was.attributes.start..was.attributes.end]) |attribute| {
        for (now.attributes) |kept| {
            if (kept.name == attribute.name) break;
        } else try add(gpa, sets, element, .{ .kind = .attribute, .atom = @backingInt(attribute.name) }, out);
    }
}

/// Appends the features that `element`, which was `was` and declares `now`,
/// gained or lost.
fn addChanged(declared: *const Declared, gpa: Allocator, sets: *const Sets, element: tree.Element, was: Element, now: Tape.Declared, out: *std.ArrayList(Change)) Allocator.Error!void {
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

/// Appends every feature that `element`, which declares `now`, has.
fn addEvery(gpa: Allocator, core: *const Core, sets: *const Sets, element: tree.Element, now: Tape.Declared, out: *std.ArrayList(Change)) Allocator.Error!void {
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
noinline fn keep(declared: *Declared, gpa: Allocator, core: *const Core, row: u32) Allocator.Error!void {
    declared.forget();
    declared.stamp = stampOf(core, row);
    const tape = &core.views.items(.tape)[row];
    const nodes = tape.nodes.slice();
    const hashes = declared.hashes.items;
    // Room for them all at once, since a new sheet keeps every element.
    try declared.elements.ensureTotalCapacityPrecise(gpa, nodes.len);
    try declared.classes.ensureTotalCapacityPrecise(gpa, nodes.len);
    var reader: Reader = .{ .tape = tape };
    for (nodes.items(.kind), nodes.items(.key), nodes.items(.parent), 0..) |kind, key, up, n| {
        if (kind == .text) continue;
        const node: u32 = @intCast(n);
        const now = reader.declaredBy(node);
        const classes_start: u32 = @intCast(declared.classes.items.len);
        try declared.classes.appendSlice(gpa, now.classes);
        const attributes_start: u32 = @intCast(declared.attributes.items.len);
        for (now.attributes) |attribute| try declared.attributes.append(gpa, .{
            .name = attribute.name,
            .value = std.hash.Wyhash.hash(0, now.values[attribute.start..][0..attribute.len]),
        });
        declared.elements.appendAssumeCapacity(.{
            .key = key,
            .tag = now.tag,
            .states = now.states,
            .classes = .{ .start = classes_start, .end = @intCast(declared.classes.items.len) },
            .attributes = .{ .start = attributes_start, .end = @intCast(declared.attributes.items.len) },
            .children = hashes[node],
            .siblings = siblingsOf(hashes, node, up),
        });
    }
    declared.is_kept = true;
}

/// The hash of the children of `up`, the parent of element `node`, or 0 for
/// the first element of a view, which is its slot's only child.
fn siblingsOf(hashes: []const u64, node: u32, up: u32) u64 {
    return if (up == node) 0 else hashes[up];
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
