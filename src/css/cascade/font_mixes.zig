//! The mixes of `font-palette` (css-fonts-4 §9.1) and of
//! `font-variation-settings` (§8.2), whose values the cascade holds by the hash
//! of what they name, for `value_motions.zig`. A mix is a name too, which
//! `Resolver.named` takes to the text stack as it does one that a `var()` gives.

const std = @import("std");
const Allocator = std.mem.Allocator;
const fonts = @import("../fonts.zig");
const text = @import("../../text.zig");
const Styles = @import("Styles.zig");
const Entry = text.FeatureList.Entry;

/// The axes of each list that a motion looked at, and of each of the sheet.
pub const Axes = struct {
    arena: std.heap.ArenaAllocator.State = .init,
    lists: std.hash_map.Auto(text.FeatureList, []const Entry) = .empty,
    /// How many of `lists` the sheet names, or null before it was read.
    sheet_len: ?u32 = null,

    /// The most others it keeps before it begins again with those of the sheet.
    const max_others = 1024;

    pub fn deinit(axes: *Axes, gpa: Allocator) void {
        axes.lists.deinit(gpa);
        axes.arena.promote(gpa).deinit();
        axes.* = undefined;
    }

    /// The axes of `list` by tag, which stay until the next call, or null for one
    /// that neither the sheet nor a computed value named.
    fn find(axes: *Axes, styles: *const Styles, gpa: Allocator, list: text.FeatureList) Allocator.Error!?[]const Entry {
        if (list == .none) return &.{};
        if (axes.lists.get(list)) |entries| return entries;
        if (axes.sheet_len == null or axes.lists.count() >= axes.sheet_len.? + max_others) {
            try axes.takeSheet(styles, gpa);
            if (axes.lists.get(list)) |entries| return entries;
        }
        const named = if (styles.resolver.named) |*named| named else return null;
        for (named.feature_lists.items) |listed| if (listed.list == list) {
            try axes.add(gpa, listed);
            return axes.lists.get(list).?;
        };
        return null;
    }

    fn takeSheet(axes: *Axes, styles: *const Styles, gpa: Allocator) Allocator.Error!void {
        axes.deinit(gpa);
        axes.* = .{};
        var found: fonts.Found = .init(gpa);
        defer found.deinit();
        try fonts.find(&styles.rules.sheet, &.{}, &found);
        for (found.feature_lists.items) |listed| {
            if (listed.entries[0] == .variation) try axes.add(gpa, listed);
        }
        axes.sheet_len = axes.lists.count();
    }

    fn add(axes: *Axes, gpa: Allocator, listed: fonts.Found.Listed) Allocator.Error!void {
        var arena = axes.arena.promote(gpa);
        defer axes.arena = arena.state;
        const entries = try arena.allocator().dupe(Entry, listed.entries);
        try axes.lists.put(gpa, listed.list, entries);
    }
};

/// Whether the numbers of the lists `a` and `b` mix, which takes the same axes in
/// both.
pub fn areAlike(styles: *Styles, gpa: Allocator, a: text.FeatureList, b: text.FeatureList) Allocator.Error!bool {
    if (a == b) return true;
    const axes = &styles.custom_motions.axes;
    // The second look may begin the lists again.
    const len = (try axes.find(styles, gpa, a) orelse return false).len;
    const to = try axes.find(styles, gpa, b) orelse return false;
    const from = try axes.find(styles, gpa, a) orelse return false;
    if (len == 0 or len != to.len) return false;
    return for (from, to) |x, y| {
        if (!std.mem.eql(u8, &x.variation.tag, &y.variation.tag)) break false;
    } else true;
}

/// The list of each number of `a` and `b`, which `areAlike` takes, times its
/// weight, together.
pub fn sumOfAxes(styles: *Styles, gpa: Allocator, a: text.FeatureList, a_weight: f64, b: text.FeatureList, b_weight: f64) Allocator.Error!text.FeatureList {
    if (a == .none) return .none;
    const named = try styles.resolver.roomForNames(gpa);
    const axes = &styles.custom_motions.axes;
    const from = (try axes.find(styles, gpa, a)).?;
    const to = (try axes.find(styles, gpa, b)).?;
    const arena = named.arena.allocator();
    const entries = try arena.alloc(Entry, from.len);
    for (entries, from, to) |*entry, x, y| entry.* = .{ .variation = .{
        .tag = x.variation.tag,
        .value = fixed(a_weight * x.variation.value + b_weight * y.variation.value),
    } };
    const list: text.FeatureList = .of(entries);
    const lists = &named.feature_lists;
    if (lists.items.len == 0 or lists.items[lists.items.len - 1].list != list) try lists.append(arena, .{ .list = list, .entries = entries });
    return list;
}

/// `value` as a font takes it, in 65,536ths (OpenType §otvaroverview).
fn fixed(value: f64) f32 {
    const one = 1 << 16;
    return @floatCast(@round(value * one) / one);
}

/// The palette `t` of the way from `a` to `b`, or that of an end outside. In
/// steps of a ten thousandth, which is finer than a color.
pub fn paletteBetween(styles: *Styles, gpa: Allocator, a: text.Palette, b: text.Palette, t: f32) Allocator.Error!text.Palette {
    const share = @round(std.math.clamp(@as(f64, t), 0, 1) * 10_000) / 100;
    if (a == b or share == 0) return a;
    if (share == 100) return b;
    const named = try styles.resolver.roomForNames(gpa);
    const mix: text.PaletteMix = .{ .method = .{ .space = .oklab }, .parts = &.{
        .{ .palette = a, .percentage = 100 - share },
        .{ .palette = b, .percentage = share },
    } };
    const mixes = &named.mixes;
    const palette = mix.palette();
    if (mixes.items.len == 0 or mixes.items[mixes.items.len - 1].palette() != palette) {
        const arena = named.arena.allocator();
        try mixes.append(arena, .{ .method = mix.method, .parts = try arena.dupe(text.PaletteMix.Part, mix.parts) });
    }
    return palette;
}

test fixed {
    try std.testing.expectEqual(13, fixed(@as(f64, 1 - 0.3) * 10 + @as(f64, @as(f32, 0.3)) * 20));
    try std.testing.expectEqual(-0.5, fixed(-0.5));
    try std.testing.expectEqual(0, fixed(0.000001));
}
