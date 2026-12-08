//! The groups of inherited values a window has met, each kept once, and the
//! memo that finds the group an element hands down.
//!
//! A group is one value of every inherited property zui maps: the font,
//! the font size, the line height, the color and the spacing, which a text
//! takes from the elements around it when it sets none of its own. Equal
//! values are one group, so a group is named by an index, `Group`, and two
//! elements hand down the same values when they hand down the same index.
//! Index 0 is zui's defaults, which the window's root takes, and is kept by
//! no entry.
//!
//! An element that declares none of the inherited properties hands down
//! its parent's group. One that declares some hands down the group that
//! `step` finds from its parent's group and its declarations: the memo
//! keys the pair, so a body that declares again what it declared before
//! finds each group with one lookup, and never computes or interns it
//! again. One that declares a spacing interns its group each time, past
//! the memo, whose key would otherwise grow for every element.
//!
//! Modelled on std/array_hash_map.zig, whose entries keep the order they
//! were put in, so that an entry's index names it, which is how a group's
//! index names it here. The memo is a `std.AutoHashMapUnmanaged`. Both keep
//! their capacity, so a frame that finds every group it needs from the
//! frame before allocates nothing. A lookup that may find what it looks
//! for asks before it puts, since std's `getOrPut` grows a full table even
//! for a key it holds.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Color = @import("../geometry.zig").Color;
const style = @import("../style.zig");
const text = @import("../text.zig");
const text_spacing = style.text_spacing;
const Groups = @This();

/// Every group past the defaults, whose index is one more than its
/// entry's.
values: std.array_hash_map.Auto(Key, void) = .empty,
memo: std.AutoHashMapUnmanaged(Step, Group) = .empty,
/// The spacings of the groups, made on the first that is not
/// `TextSpacing.none`. The tapes whose texts name one point at it, so it
/// stays where it is, and it keeps its spacings when the groups go, since
/// a text keeps its spacing's id across frames.
spacings: ?*text_spacing.Table = null,
/// How many groups it keeps before the window forgets them all, which
/// `Window.render` checks as a frame starts. Values that change in every
/// frame, such as an animated color, would otherwise grow it for as long
/// as they change.
limit: usize = 4096,

pub const empty: Groups = .{};

/// The values of one group: what a text that sets nothing of its own
/// shows with.
pub const Value = style.Inherited.Resolved;

/// A group of a window's `Groups`, by its index.
pub const Group = enum(u32) {
    /// zui's defaults, `Value{}`.
    defaults = 0,
    _,
};

/// A group's values as the interner keys them: integers with no padding,
/// so that equal values hash alike and a size compares by its bits.
const Key = extern struct {
    family: u32,
    size: u32,
    line_height: u32,
    color: [4]u8,
    weight: u8,
    is_italic: u8,
    spacing: u16,

    fn of(resolved: Value) Key {
        return .{
            .family = @backingInt(resolved.font.family),
            .size = @bitCast(resolved.size),
            .line_height = @bitCast(resolved.line_height),
            .color = channels(resolved.color),
            .weight = @backingInt(resolved.font.weight),
            .is_italic = @intFromBool(resolved.font.italic),
            .spacing = @backingInt(resolved.spacing),
        };
    }

    fn value(key: Key) Value {
        return .{
            .font = .{
                .family = @fromBackingInt(key.family),
                .weight = @fromBackingInt(key.weight),
                .italic = key.is_italic != 0,
            },
            .size = @bitCast(key.size),
            .line_height = @bitCast(key.line_height),
            .color = .{ .r = key.color[0], .g = key.color[1], .b = key.color[2], .a = key.color[3] },
            .spacing = @fromBackingInt(key.spacing),
        };
    }
};

fn channels(color: Color) [4]u8 {
    return .{ color.r, color.g, color.b, color.a };
}

/// A parent's group and an element's declarations, as the memo keys them.
/// A property the element leaves to its parent is zero.
const Step = extern struct {
    parent: u32,
    family: u32,
    size: u32,
    line_height: u32,
    color: [4]u8,
    /// Which properties the element declares, one bit each, in the order
    /// of the fields of `style.Inherited`.
    set: u8,
    font_weight: u8,
    is_italic: u8,
    weight: u8,

    fn of(parent: Group, declared: style.Inherited) Step {
        var key = std.mem.zeroes(Step);
        key.parent = @backingInt(parent);
        if (declared.font) |font| {
            key.set |= 1;
            key.family = @backingInt(font.family);
            key.font_weight = @backingInt(font.weight);
            key.is_italic = @intFromBool(font.italic);
        }
        if (declared.weight) |weight| {
            key.set |= 2;
            key.weight = @backingInt(weight);
        }
        if (declared.size) |size| {
            key.set |= 4;
            key.size = @bitCast(size);
        }
        if (declared.line_height) |line_height| {
            key.set |= 8;
            key.line_height = @bitCast(line_height);
        }
        if (declared.color) |color| {
            key.set |= 16;
            key.color = channels(color);
        }
        return key;
    }
};

pub fn deinit(groups: *Groups, gpa: Allocator) void {
    groups.values.deinit(gpa);
    groups.memo.deinit(gpa);
    if (groups.spacings) |table| {
        table.deinit(gpa);
        gpa.destroy(table);
    }
    groups.* = undefined;
}

/// How many groups past the defaults it keeps.
pub fn count(groups: *const Groups) usize {
    return groups.values.count();
}

/// Forgets every group past the defaults and every step of the memo, and
/// keeps their capacity. Every index it handed out names nothing after,
/// but the ids of spacings keep their values.
pub fn clearRetainingCapacity(groups: *Groups) void {
    groups.values.clearRetainingCapacity();
    groups.memo.clearRetainingCapacity();
}

/// The values of `group`.
pub fn get(groups: *const Groups, group: Group) Value {
    if (group == .defaults) return .{};
    return groups.values.keys()[@backingInt(group) - 1].value();
}

/// The group of `value`, which it keeps when it is new.
pub fn intern(groups: *Groups, gpa: Allocator, value: Value) Allocator.Error!Group {
    const key: Key = .of(value);
    if (std.meta.eql(key, Key.of(.{}))) return .defaults;
    const index = groups.values.getIndex(key) orelse made: {
        try groups.values.put(gpa, key, {});
        break :made groups.values.count() - 1;
    };
    return @fromBackingInt(@as(u32, @intCast(index + 1)));
}

/// The group an element hands down when its parent hands down `parent`
/// and it declares `declared`.
pub fn step(groups: *Groups, gpa: Allocator, parent: Group, declared: style.Inherited) Allocator.Error!Group {
    if (declared.spacing) |spacing| return groups.stepSpaced(gpa, parent, declared, spacing.*);
    const key: Step = .of(parent, declared);
    if (groups.memo.get(key)) |found| return found;
    const group = try groups.intern(gpa, groups.get(parent).with(declared));
    try groups.memo.put(gpa, key, group);
    return group;
}

/// The group an element that declares the spacing `spacing` hands down, as
/// `step` finds it, with the spacing's id in the table in place of the one
/// the parent hands down. It interns the group without the memo: the id in
/// every key of the memo cost the benchmark's paragraph a lookup of four
/// bytes more for each element that declares a style. Out of line, as few
/// elements declare a spacing.
noinline fn stepSpaced(groups: *Groups, gpa: Allocator, parent: Group, declared: style.Inherited, spacing: style.TextSpacing) Allocator.Error!Group {
    var value = groups.get(parent).with(declared);
    value.spacing = try groups.internSpacing(gpa, spacing);
    return groups.intern(gpa, value);
}

/// The id of `value` in the table of spacings, which it makes for the first
/// value that is not `TextSpacing.none`. Out of line, as few elements
/// declare a spacing.
pub noinline fn internSpacing(groups: *Groups, gpa: Allocator, value: style.TextSpacing) Allocator.Error!text_spacing.Id {
    if (std.meta.eql(value, style.TextSpacing.none)) return .none;
    const table = groups.spacings orelse made: {
        const made = try gpa.create(text_spacing.Table);
        made.* = .empty;
        groups.spacings = made;
        break :made made;
    };
    return table.intern(gpa, value);
}

/// The spacing that `id` names.
pub fn spacingOf(groups: *const Groups, id: text_spacing.Id) style.TextSpacing {
    const table = groups.spacings orelse return .none;
    return table.get(id);
}

const testing = std.testing;

test step {
    var groups: Groups = .empty;
    defer groups.deinit(testing.allocator);
    const red = try groups.step(testing.allocator, .defaults, .{ .color = .rgb(0xff0000) });
    try testing.expect(red != .defaults);
    try testing.expectEqual(red, try groups.step(testing.allocator, .defaults, .{ .color = .rgb(0xff0000) }));
    const large = try groups.step(testing.allocator, red, .{ .size = 20 });
    const value = groups.get(large);
    try testing.expectEqual(20, value.size);
    try testing.expectEqual(Color.rgb(0xff0000), value.color);
    // The same values reached another way are the same group.
    const sized = try groups.step(testing.allocator, .defaults, .{ .size = 20 });
    try testing.expectEqual(large, try groups.step(testing.allocator, sized, .{ .color = .rgb(0xff0000) }));
    // Declaring what the parent hands down hands down the parent's group,
    // and declaring zui's defaults hands down the defaults.
    try testing.expectEqual(red, try groups.step(testing.allocator, red, .{ .color = .rgb(0xff0000) }));
    try testing.expectEqual(Group.defaults, try groups.step(testing.allocator, red, .{ .color = .rgb(0x000000) }));
    try testing.expectEqual(3, groups.count());
}

test "a weight goes over the font the parent hands down, and a font replaces the parent's" {
    var groups: Groups = .empty;
    defer groups.deinit(testing.allocator);
    const serif = try groups.step(testing.allocator, .defaults, .{ .font = .{ .family = .serif, .italic = true } });
    const bold = groups.get(try groups.step(testing.allocator, serif, .{ .weight = .bold }));
    try testing.expectEqual(text.Font{ .family = .serif, .weight = .bold, .italic = true }, bold.font);
    const mono = groups.get(try groups.step(testing.allocator, serif, .{ .font = .{ .family = .mono } }));
    try testing.expectEqual(text.Font{ .family = .mono }, mono.font);
}

test "a spacing goes over the one the parent hands down, whole, and keeps its id when the groups go" {
    var groups: Groups = .empty;
    defer groups.deinit(testing.allocator);
    const spaced = try groups.step(testing.allocator, .defaults, .{ .spacing = &.{ .letter_spacing = 2 } });
    const id = groups.get(spaced).spacing;
    try testing.expect(id != .none);
    try testing.expectEqual(2, groups.spacingOf(id).letter_spacing);
    // A color over it keeps the spacing, and a spacing over it replaces it.
    const red = groups.get(try groups.step(testing.allocator, spaced, .{ .color = .rgb(0xff0000) }));
    try testing.expectEqual(id, red.spacing);
    const upper = groups.get(try groups.step(testing.allocator, spaced, .{ .spacing = &.{ .text_transform = .{ .case = .uppercase } } }));
    try testing.expectEqual(0, groups.spacingOf(upper.spacing).letter_spacing);
    groups.clearRetainingCapacity();
    try testing.expectEqual(2, groups.spacingOf(id).letter_spacing);
}

test "a frame that finds every group from the frame before allocates nothing" {
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    var groups: Groups = .empty;
    defer groups.deinit(failing.allocator());
    var parent: Group = .defaults;
    for (0..100) |i| parent = try groups.step(failing.allocator(), parent, .{ .color = .rgb(@intCast(i)) });
    const allocations = failing.allocations;
    parent = .defaults;
    for (0..100) |i| parent = try groups.step(failing.allocator(), parent, .{ .color = .rgb(@intCast(i)) });
    try testing.expectEqual(allocations, failing.allocations);
}
