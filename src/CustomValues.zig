//! The custom properties that the body of one view gives its elements at
//! run time, as an inline `style` attribute gives them on the web
//! (css-variables-1 §defining-variables, css-style-attr-1): for each
//! element, names and values, a value being CSS text that a sheet read at
//! run time reads with `var()`. `Ui.setCustom` and `Ui.printCustom` keep
//! them here, and the cascade of `css.cascade.Styles` reads them back as
//! the element's own declarations of custom properties.
//!
//! A tape keeps them behind a pointer, made the first time one of its
//! bodies declares one, so a tape whose elements declare none pays a null
//! pointer for them. The text is copied, since a body may free what it
//! declared a value from as soon as it returns.
//!
//! Modelled on `scene.text_decoration.Declared`, whose entries a tape
//! keeps behind a pointer in the same way, and on std/array_list.zig: the
//! allocator on each call that grows it, and capacity kept by
//! `clearRetainingCapacity`, so that a body that declares no more than the
//! last time allocates nothing.

const std = @import("std");
const Allocator = std.mem.Allocator;
const CustomValues = @This();

/// One for each custom property an element declared, by element in
/// declaration order, and in the order the element declared them.
entries: std.ArrayList(Entry) = .empty,
/// The names and the values of the entries, end to end.
bytes: std.ArrayList(u8) = .empty,

/// One custom property of one element.
pub const Entry = struct {
    /// The element, as an index into its tape's nodes.
    node: u32,
    /// Where its name starts in `bytes`, its value right after it.
    start: u32,
    name_len: u32,
    value_len: u32,
};

pub fn deinit(values: *CustomValues, gpa: Allocator) void {
    values.entries.deinit(gpa);
    values.bytes.deinit(gpa);
    values.* = undefined;
}

pub fn clearRetainingCapacity(values: *CustomValues) void {
    values.entries.clearRetainingCapacity();
    values.bytes.clearRetainingCapacity();
}

/// The values that `held`, a tape's field, points at, made the first time.
pub fn of(gpa: Allocator, held: *?*CustomValues) Allocator.Error!*CustomValues {
    if (held.*) |values| return values;
    const made = try gpa.create(CustomValues);
    made.* = .{};
    held.* = made;
    return made;
}

/// Whether `name` names a custom property: two dashes and more, as
/// `<custom-property-name>` is (css-variables-1 §defining-variables).
pub fn isCustomName(name: []const u8) bool {
    return name.len > 2 and name[0] == '-' and name[1] == '-';
}

/// Keeps `value` as the custom property `name` of element `node`, over the
/// value the element gave it before in this render.
pub fn put(values: *CustomValues, gpa: Allocator, node: u32, name: []const u8, value: []const u8) Allocator.Error!void {
    try values.bytes.ensureUnusedCapacity(gpa, name.len + value.len);
    const start: u32 = @intCast(values.bytes.items.len);
    values.bytes.appendSliceAssumeCapacity(name);
    values.bytes.appendSliceAssumeCapacity(value);
    try values.keep(gpa, .{ .node = node, .start = start, .name_len = @intCast(name.len), .value_len = @intCast(value.len) });
}

/// `put` for the value `args` formatted by `fmt`, as `std.Io.Writer.print`
/// formats them, written straight into `bytes`.
pub fn print(values: *CustomValues, gpa: Allocator, node: u32, name: []const u8, comptime fmt: []const u8, args: anytype) Allocator.Error!void {
    const start: u32 = @intCast(values.bytes.items.len);
    try values.bytes.appendSlice(gpa, name);
    errdefer values.bytes.shrinkRetainingCapacity(start);
    try values.bytes.print(gpa, fmt, args);
    const value_len: u32 = @intCast(values.bytes.items.len - start - name.len);
    try values.keep(gpa, .{ .node = node, .start = start, .name_len = @intCast(name.len), .value_len = value_len });
}

/// Puts `entry` among the entries of its element, in place of one of the
/// same name. A body mostly declares an element's custom properties as
/// soon as it opens the element, after every element it declared some for
/// before.
fn keep(values: *CustomValues, gpa: Allocator, entry: Entry) Allocator.Error!void {
    const entries = &values.entries;
    const name = values.nameOf(entry);
    var at = entries.items.len;
    while (at > 0 and entries.items[at - 1].node > entry.node) at -= 1;
    var first = at;
    while (first > 0 and entries.items[first - 1].node == entry.node) first -= 1;
    for (entries.items[first..at]) |*kept| {
        if (std.mem.eql(u8, values.nameOf(kept.*), name)) {
            kept.* = entry;
            return;
        }
    }
    try entries.insert(gpa, at, entry);
}

/// The entries of element `node`, in the order it declared them.
pub fn ofNode(values: *const CustomValues, node: u32) []const Entry {
    const items = values.entries.items;
    const start = std.sort.lowerBound(Entry, items, node, orderEntry);
    var end = start;
    while (end < items.len and items[end].node == node) end += 1;
    return items[start..end];
}

fn orderEntry(node: u32, entry: Entry) std.math.Order {
    return std.math.order(node, entry.node);
}

pub fn nameOf(values: *const CustomValues, entry: Entry) []const u8 {
    return values.bytes.items[entry.start..][0..entry.name_len];
}

pub fn valueOf(values: *const CustomValues, entry: Entry) []const u8 {
    return values.bytes.items[entry.start + entry.name_len ..][0..entry.value_len];
}

/// The entries of `held`, a tape's field, or none.
pub fn entriesOf(held: ?*const CustomValues) []const Entry {
    const values = held orelse return &.{};
    return values.entries.items;
}

/// Whether two tapes' values hold the same custom properties for the same
/// elements, in the same order. A tape that never declared one holds none.
pub fn eql(a: ?*const CustomValues, b: ?*const CustomValues) bool {
    const a_entries = entriesOf(a);
    const b_entries = entriesOf(b);
    if (a_entries.len != b_entries.len) return false;
    for (a_entries, b_entries) |x, y| {
        if (x.node != y.node or x.name_len != y.name_len or x.value_len != y.value_len) return false;
        if (!std.mem.eql(u8, a.?.nameOf(x), b.?.nameOf(y))) return false;
        if (!std.mem.eql(u8, a.?.valueOf(x), b.?.valueOf(y))) return false;
    }
    return true;
}

/// Gives `spare` room for what `values` holds, as `Tape.reserveSpare` gives
/// a spare tape room for its lists.
pub fn reserve(values: *const CustomValues, gpa: Allocator, spare: *?*CustomValues) Allocator.Error!void {
    const room = try of(gpa, spare);
    try room.entries.ensureTotalCapacityPrecise(gpa, values.entries.capacity);
    try room.bytes.ensureTotalCapacityPrecise(gpa, values.bytes.capacity);
}

const testing = std.testing;

test "an element's second value of a name replaces its first, and each element keeps its own in declaration order" {
    var held: ?*CustomValues = null;
    defer if (held) |values| {
        values.deinit(testing.allocator);
        testing.allocator.destroy(values);
    };
    const values = try of(testing.allocator, &held);
    try values.put(testing.allocator, 3, "--x", "10px");
    try values.put(testing.allocator, 3, "--y", "20px");
    try values.print(testing.allocator, 3, "--x", "{d}px", .{12.5});
    // An element declared before the last one goes before it.
    try values.put(testing.allocator, 1, "--x", "blue");
    try testing.expectEqual(3, values.entries.items.len);
    const first = values.ofNode(1);
    try testing.expectEqual(1, first.len);
    try testing.expectEqualStrings("blue", values.valueOf(first[0]));
    const third = values.ofNode(3);
    try testing.expectEqual(2, third.len);
    try testing.expectEqualStrings("--x", values.nameOf(third[0]));
    try testing.expectEqualStrings("12.5px", values.valueOf(third[0]));
    try testing.expectEqualStrings("20px", values.valueOf(third[1]));
    try testing.expectEqual(0, values.ofNode(2).len);
}

test "two tapes' values compare by their elements, names and values" {
    var a: CustomValues = .{};
    defer a.deinit(testing.allocator);
    var b: CustomValues = .{};
    defer b.deinit(testing.allocator);
    try testing.expect(eql(null, &a));
    try a.put(testing.allocator, 0, "--x", "1px");
    try testing.expect(!eql(null, &a));
    // A value replaced on the way to the same one compares the same.
    try b.put(testing.allocator, 0, "--x", "2px");
    try b.put(testing.allocator, 0, "--x", "1px");
    try testing.expect(eql(&a, &b));
    try b.put(testing.allocator, 1, "--x", "1px");
    try testing.expect(!eql(&a, &b));
    try testing.expect(isCustomName("--x"));
    try testing.expect(!isCustomName("--"));
    try testing.expect(!isCustomName("x"));
}
