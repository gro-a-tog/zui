//! Lists of shadows in motion: how two values of `box-shadow` or
//! `text-shadow` interpolate, add and accumulate (css-backgrounds-3
//! §box-shadow, css-text-decor-3 §text-shadow-property), and the lists that
//! one element shows while they do. Only an element that shows more than one
//! shadow keeps any.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const animation = @import("../animation.zig");
const color_math = @import("../color.zig");
const geometry = @import("../geometry.zig");
const motion = @import("../motion.zig");
const style = @import("../style.zig");
const Color = geometry.Color;
const css = motion.css;
const Vector = css.Vector;

/// One shadow as the motion math moves it.
pub const Item = struct {
    /// Its offset, its blur, its spread and its color with the alpha
    /// multiplied in. A text's shadow has no spread.
    numbers: Vector,
    is_inset: bool = false,
    /// Whether it takes the color of each text it falls from. Its color is
    /// then that of the first text, which it has where the shadow across
    /// from it has a color of its own (css-color-4
    /// §interpolating-with-currentcolor).
    is_current: bool = false,
    /// Whether its color mixes with that of any other in Oklab.
    is_oklab: bool = false,

    pub fn of(shadow: style.Shadow) Item {
        var numbers: Vector = .{ shadow.offset.x, shadow.offset.y, @max(shadow.blur, 0), shadow.spread, 0, 0, 0, 0 };
        animation.writeColor(&numbers, 4, shadow.color);
        return .{ .numbers = numbers, .is_inset = shadow.inset };
    }

    /// The shadow of a text whose color is `current`, which one in
    /// `currentcolor` takes.
    pub fn ofText(shadow: style.TextShadow, current: Color) Item {
        var numbers: Vector = .{ shadow.offset.x, shadow.offset.y, @max(shadow.blur, 0), 0, 0, 0, 0, 0 };
        animation.writeColor(&numbers, 4, shadow.color orelse current);
        return .{ .numbers = numbers, .is_current = shadow.color == null };
    }

    pub fn toShadow(item: Item) style.Shadow {
        const n = item.numbers;
        return .{ .offset = .{ .x = n[0], .y = n[1] }, .blur = @floatCast(@max(n[2], 0)), .spread = @floatCast(n[3]), .color = animation.colorOf(n, 4), .inset = item.is_inset };
    }

    pub fn toText(item: Item) style.TextShadow {
        const n = item.numbers;
        return .{ .offset = .{ .x = n[0], .y = n[1] }, .blur = @max(n[2], 0), .color = if (item.is_current) null else animation.colorOf(n, 4) };
    }

    fn eql(a: Item, b: Item) bool {
        if (a.is_inset != b.is_inset) return false;
        if (!a.is_current or !b.is_current) return css.eql(a.numbers, b.numbers);
        return @reduce(.And, std.simd.extract(a.numbers, 0, 4) == std.simd.extract(b.numbers, 0, 4));
    }

    /// The transparent shadow of no length that stands across from `item`
    /// where the other list is shorter.
    fn padding(item: Item) Item {
        return .{ .numbers = @splat(0), .is_inset = item.is_inset };
    }

    /// The shadow `fraction` of the way from `from` to `to`.
    fn between(from: Item, to: Item, fraction: f32) Item {
        const is_oklab = from.is_oklab or to.is_oklab;
        var numbers = css.lerp(from.numbers, to.numbers, fraction);
        if (is_oklab) animation.writeColor(&numbers, 4, color_math.extrapolate(animation.colorOf(from.numbers, 4), animation.colorOf(to.numbers, 4), fraction));
        return .{ .numbers = numbers, .is_inset = to.is_inset, .is_current = from.is_current and to.is_current, .is_oklab = is_oklab };
    }
};

pub const List = std.ArrayList(Item);

/// The items of a list, or of one that is kept as a single item or as none.
pub const Items = struct {
    one: Item = undefined,
    len: usize = 0,
    list: ?[]const Item = null,

    pub fn slice(items: *const Items) []const Item {
        return items.list orelse (&items.one)[0..1][0..items.len];
    }
};

pub fn eql(a: []const Item, b: []const Item) bool {
    if (a.len != b.len) return false;
    return for (a, b) |one, other| {
        if (!one.eql(other)) break false;
    } else true;
}

/// Whether `a` and `b` interpolate: no outer shadow of one stands across from
/// an inset shadow of the other.
pub fn isInterpolable(a: []const Item, b: []const Item) bool {
    const len = @min(a.len, b.len);
    return for (a[0..len], b[0..len]) |one, other| {
        if (one.is_inset != other.is_inset) break false;
    } else true;
}

/// Item `i` of `a`, or what stands across from that of `b` where `a` is
/// shorter.
fn padded(a: []const Item, b: []const Item, i: usize) Item {
    return if (i < a.len) a[i] else b[i].padding();
}

/// Sets `out` to the list `fraction` of the way from `a` to `b`, which
/// interpolate. `out` holds neither, and has room for the longer.
pub fn interpolate(out: *List, a: []const Item, b: []const Item, fraction: f32) void {
    out.clearRetainingCapacity();
    for (0..@max(a.len, b.len)) |i| {
        out.appendAssumeCapacity(padded(a, b, i).between(padded(b, a, i), fraction));
    }
}

/// Adds each item of `under` to the item of `out` across from it. Lists that
/// do not interpolate do not accumulate either, and leave `out` as it is.
pub fn accumulate(out: *List, under: []const Item) void {
    if (!isInterpolable(out.items, under)) return;
    for (under, 0..) |item, i| {
        if (i == out.items.len) out.appendAssumeCapacity(item.padding());
        out.items[i].numbers += item.numbers;
        out.items[i].is_current = out.items[i].is_current and item.is_current;
    }
}

/// The lists that one element shows of one property while a transition or an
/// animation moves it. `reserve` makes room, so that a step allocates
/// nothing.
pub const Lists = struct {
    slots: std.EnumArray(Slot, List) = .initFill(.empty),
    /// The later shadows of a box as its decor points at them.
    more: std.ArrayList(style.Shadow) = .empty,
    /// The shadows of a text as its entry points at them.
    texts: std.ArrayList(style.TextShadow) = .empty,

    pub const Slot = enum {
        /// What the body and the sheet give the element.
        declared,
        /// What it showed before the change, or its starting style.
        before,
        /// What it declares, with a look over it.
        looked,
        /// The two ends of the transition under way, and the end that a
        /// change back to reverses it.
        from,
        target,
        reversing_from,
        /// The two keyframes on either side of an animation's progress.
        first,
        second,
        /// What it shows now.
        shown,
    };

    pub fn deinit(lists: *Lists, gpa: Allocator) void {
        for (&lists.slots.values) |*list| list.deinit(gpa);
        lists.more.deinit(gpa);
        lists.texts.deinit(gpa);
        lists.* = undefined;
    }

    /// Makes room for `len` shadows in every list. What points at `more` or
    /// `texts` must be written again.
    pub fn reserve(lists: *Lists, gpa: Allocator, len: usize) Allocator.Error!void {
        for (&lists.slots.values) |*list| try list.ensureTotalCapacity(gpa, len);
        try lists.more.ensureTotalCapacity(gpa, len);
        try lists.texts.ensureTotalCapacity(gpa, len);
    }

    /// Sets `slot` to a copy of `items`, which may be the slot itself.
    pub fn keep(lists: *Lists, slot: Slot, items: []const Item) *const List {
        const list = lists.slots.getPtr(slot);
        if (list.items.ptr != items.ptr) {
            list.clearRetainingCapacity();
            list.appendSliceAssumeCapacity(items);
        }
        return list;
    }

    /// The list `fraction` of the way from `from` to `target`.
    pub fn at(lists: *Lists, fraction: f32) *const List {
        const shown = lists.slots.getPtr(.shown);
        interpolate(shown, lists.slots.get(.from).items, lists.slots.get(.target).items, fraction);
        return shown;
    }

    /// Sends the list on toward `next` at `now`, as `css.Transition.change`
    /// sends numbers: from `target` at rest, or from where `running` shows
    /// it. Returns the run that takes it there, or null when it is there at
    /// once.
    pub fn change(lists: *Lists, running: ?css.Run, next: []const Item, now: Io.Timestamp, timing: motion.Timing, delay: Io.Duration) ?css.Run {
        defer _ = lists.keep(.target, next);
        const current = if (running) |run| lists.at(run.output(now)).items else lists.slots.get(.target).items;
        if (eql(current, next) or !isInterpolable(current, next)) return null;
        if (running) |run| if (eql(lists.slots.get(.reversing_from).items, next)) {
            _ = lists.keep(.from, current);
            _ = lists.keep(.reversing_from, lists.slots.get(.target).items);
            return run.reversed(now, timing, delay);
        };
        _ = lists.keep(.from, current);
        _ = lists.keep(.reversing_from, current);
        return css.Run.init(now, timing, delay);
    }

    /// The later shadows of `items` as a decor holds them.
    pub fn moreOf(lists: *Lists, items: []const Item) []const style.Shadow {
        lists.more.clearRetainingCapacity();
        for (items[1..]) |item| lists.more.appendAssumeCapacity(item.toShadow());
        return lists.more.items;
    }

    /// `items` as an entry of the text shadows holds them.
    pub fn textsOf(lists: *Lists, items: []const Item) []const style.TextShadow {
        lists.texts.clearRetainingCapacity();
        for (items) |item| lists.texts.appendAssumeCapacity(item.toText());
        return lists.texts.items;
    }
};

const testing = std.testing;

/// The color of `level` in every channel.
fn gray(level: u8) Color {
    return .{ .r = level, .g = level, .b = level, .a = 255 };
}

fn cast(x: f32, y: f32, blur: f16, spread: f16, color: Color) style.Shadow {
    return .{ .offset = .{ .x = x, .y = y }, .blur = blur, .spread = spread, .color = color };
}

fn inset(x: f32, y: f32, blur: f16, spread: f16, color: Color) style.Shadow {
    var shadow = cast(x, y, blur, spread, color);
    shadow.inset = true;
    return shadow;
}

const black = gray(0);
const green: Color = .rgb(0x008000);
const orange: Color = .rgb(0xffa500);
const nothing = cast(0, 0, 0, 0, .transparent);

/// What a list shows at one progress of an interpolation.
const Expected = struct { f32, []const style.Shadow };

/// How one keyframe goes with `under`, as `animation-composition` says.
const End = struct {
    list: []const style.Shadow,
    composition: style.Animation.Composition = .replace,

    fn over(end: End, out: *List, under: []const Item) void {
        out.clearRetainingCapacity();
        if (end.composition == .add) out.appendSliceAssumeCapacity(under);
        for (end.list) |shadow| out.appendAssumeCapacity(.of(shadow));
        if (end.composition == .accumulate) accumulate(out, under);
    }
};

/// Checks what the list shows between `from` and `to` over `underlying`, as
/// `test_interpolation` and `test_composition` of web-platform-tests do.
fn expectBetween(underlying: []const style.Shadow, from: End, to: End, expected: []const Expected) !void {
    var buffers: [4][8]Item = undefined;
    var under: List = .initBuffer(&buffers[0]);
    var first: List = .initBuffer(&buffers[1]);
    var second: List = .initBuffer(&buffers[2]);
    var shown: List = .initBuffer(&buffers[3]);
    for (underlying) |shadow| under.appendAssumeCapacity(.of(shadow));
    from.over(&first, under.items);
    to.over(&second, under.items);
    try testing.expect(isInterpolable(first.items, second.items));
    for (expected) |at| {
        interpolate(&shown, first.items, second.items, at[0]);
        errdefer std.debug.print("at {d}\n", .{at[0]});
        try testing.expectEqual(at[1].len, shown.items.len);
        for (at[1], shown.items) |wanted, item| {
            const actual = item.toShadow();
            errdefer std.debug.print("expected {any}, found {any}\n", .{ wanted, actual });
            try testing.expectApproxEqAbs(wanted.offset.x, actual.offset.x, 0.01);
            try testing.expectApproxEqAbs(wanted.offset.y, actual.offset.y, 0.01);
            try testing.expectApproxEqAbs(wanted.blur, actual.blur, 0.05);
            try testing.expectApproxEqAbs(wanted.spread, actual.spread, 0.05);
            try testing.expectEqual(wanted.inset, actual.inset);
            inline for (.{ "r", "g", "b", "a" }) |channel| {
                try testing.expectApproxEqAbs(@as(f32, @floatFromInt(@field(wanted.color, channel))), @as(f32, @floatFromInt(@field(actual.color, channel))), 1);
            }
        }
    }
}

test "one shadow interpolates as box-shadow-interpolation.html of web-platform-tests has it" {
    try expectBetween(&.{}, .{ .list = &.{} }, .{ .list = &.{cast(20, 20, 20, 20, black)} }, &.{
        .{ -0.3, &.{cast(-6, -6, 0, -6, .transparent)} },
        .{ 0, &.{nothing} },
        .{ 0.3, &.{cast(6, 6, 6, 6, .rgba(0x0000004d))} },
        .{ 0.6, &.{cast(12, 12, 12, 12, .rgba(0x00000099))} },
        .{ 1, &.{cast(20, 20, 20, 20, black)} },
        .{ 1.5, &.{cast(30, 30, 30, 30, black)} },
    });
    // A blur is clamped at 0 past the ends, and an outer shadow stays outer.
    try expectBetween(&.{}, .{ .list = &.{cast(15, 10, 5, 6, black)} }, .{ .list = &.{cast(-15, -10, 25, -4, orange)} }, &.{
        .{ -0.3, &.{cast(24, 16, 0, 9, black)} },
        .{ 0, &.{cast(15, 10, 5, 6, black)} },
        .{ 0.3, &.{cast(6, 4, 11, 3, .rgb(0x4d3200))} },
        .{ 0.6, &.{cast(-3, -2, 17, 0, .rgb(0x996300))} },
        .{ 1, &.{cast(-15, -10, 25, -4, orange)} },
        .{ 1.5, &.{cast(-30, -20, 35, -9, .rgb(0xfff800))} },
    });
    try expectBetween(&.{}, .{ .list = &.{inset(15, 10, 5, 6, black)} }, .{ .list = &.{inset(-15, -10, 25, -4, orange)} }, &.{
        .{ -0.3, &.{inset(24, 16, 0, 9, black)} },
        .{ 0.3, &.{inset(6, 4, 11, 3, .rgb(0x4d3200))} },
        .{ 1.5, &.{inset(-30, -20, 35, -9, .rgb(0xfff800))} },
    });
}

test "transparent shadows pad the shorter list, inset as the shadow across" {
    const from = [_]style.Shadow{ cast(10, 20, 0, 0, .rgba(0xffff0080)), inset(5, 30, 0, 0, green) };
    try expectBetween(&.{}, .{ .list = &from }, .{ .list = &.{} }, &.{
        .{ -0.3, &.{ cast(13, 26, 0, 0, .rgba(0xffff00a6)), inset(6.5, 39, 0, 0, .rgb(0x00a600)) } },
        .{ 0, &from },
        .{ 0.3, &.{ cast(7, 14, 0, 0, .rgba(0xffff005a)), inset(3.5, 21, 0, 0, .rgba(0x008000b3)) } },
        .{ 0.6, &.{ cast(4, 8, 0, 0, .rgba(0xffff0033)), inset(2, 12, 0, 0, .rgba(0x00800066)) } },
        .{ 1, &.{ nothing, inset(0, 0, 0, 0, .transparent) } },
        .{ 1.5, &.{ cast(-5, -10, 0, 0, .transparent), inset(-2.5, -15, 0, 0, .transparent) } },
    });
}

test "an outer shadow across from an inset one keeps two lists from interpolating" {
    const from = [_]Item{ .of(cast(10, 20, 0, 0, .rgb(0xffff00))), .of(cast(5, 10, 0, 0, green)) };
    const to = [_]Item{ .of(inset(5, 10, 0, 0, green)), .of(cast(15, 20, 0, 0, .rgb(0x0000ff))) };
    try testing.expect(!isInterpolable(&from, &to));
    try testing.expect(!isInterpolable(&to, &from));
    try testing.expect(isInterpolable(from[0..1], to[1..]));
    try testing.expect(isInterpolable(&.{}, &to));
}

test "added lists compose as box-shadow-composition.html of web-platform-tests has it" {
    const one = cast(1, 2, 3, 4, .rgb(0x0a141e));
    const two = cast(2, 4, 6, 8, .rgb(0x14283c));
    const small = cast(10, 20, 30, 40, gray(100));
    const large = cast(20, 40, 60, 80, gray(200));
    try expectBetween(&.{one}, .{ .list = &.{small}, .composition = .add }, .{ .list = &.{large}, .composition = .add }, &.{
        .{ -0.3, &.{ one, cast(7, 14, 21, 28, gray(70)) } },
        .{ 0.5, &.{ one, cast(15, 30, 45, 60, gray(150)) } },
        .{ 1.5, &.{ one, cast(25, 50, 75, 100, gray(250)) } },
    });
    try expectBetween(&.{ one, two }, .{ .list = &.{small}, .composition = .add }, .{ .list = &.{large} }, &.{
        .{ -0.3, &.{ cast(-4.7, -9.4, 0, -18.8, black), cast(2.6, 5.2, 7.8, 10.4, .rgb(0x1a344e)), cast(13, 26, 39, 52, gray(130)) } },
        .{ 0.5, &.{ cast(10.5, 21, 31.5, 42, .rgb(0x696e73)), cast(1, 2, 3, 4, .rgba(0x14283c80)), cast(5, 10, 15, 20, .rgba(0x64646480)) } },
        .{ 1, &.{ large, nothing, nothing } },
        .{ 1.5, &.{ cast(29.5, 59, 88.5, 118, gray(255)), cast(-1, -2, 0, -4, .transparent), cast(-5, -10, 0, -20, .transparent) } },
    });
    try expectBetween(&.{ one, two }, .{ .list = &.{small} }, .{ .list = &.{large}, .composition = .add }, &.{
        .{ -0.3, &.{ cast(12.7, 25.4, 38.1, 50.8, .rgb(0x7f7c79)), cast(-0.6, -1.2, 0, -2.4, .transparent), cast(-6, -12, 0, -24, .transparent) } },
        .{ 1.5, &.{ cast(-3.5, -7, 0, -14, black), cast(3, 6, 9, 12, .rgb(0x1e3c5a)), cast(30, 60, 90, 120, gray(255)) } },
    });
}

test "accumulated lists sum shadow by shadow, and replace where they do not interpolate" {
    const under = [_]style.Shadow{ cast(1, 2, 3, 4, .rgb(0x0a141e)), inset(2, 4, 6, 8, .rgb(0x14283c)) };
    const sum = [_]style.Shadow{ cast(11, 22, 33, 44, .rgb(0x6e7882)), under[1] };
    try expectBetween(&under, .{ .list = &.{cast(10, 20, 30, 40, gray(100))}, .composition = .accumulate }, .{ .list = &sum }, &.{.{ 0, &sum }});
    const other = [_]style.Shadow{inset(10, 20, 30, 40, gray(100))};
    try expectBetween(&under, .{ .list = &other, .composition = .accumulate }, .{ .list = &other }, &.{.{ 0, &other }});
}

test "a change of a list on its way goes on from where it shows, and one back reverses it" {
    var lists: Lists = .{};
    defer lists.deinit(testing.allocator);
    try lists.reserve(testing.allocator, 2);
    const timing: motion.Timing = .{ .eased = .{ .duration = .fromMilliseconds(1000), .easing = .linear } };
    const rest = [_]Item{.of(cast(0, 0, 0, 0, black))};
    const raised = [_]Item{ .of(cast(0, 10, 0, 0, black)), .of(cast(0, 20, 0, 0, black)) };
    _ = lists.keep(.target, &rest);
    const start: Io.Timestamp = .zero;
    try testing.expectEqual(null, lists.change(null, &rest, start, timing, .zero));

    const there = lists.change(null, &raised, start, timing, .zero).?;
    const later = start.addDuration(.fromMilliseconds(400));
    const shown = lists.at(there.output(later)).items;
    try testing.expectEqual(@as(usize, 2), shown.len);
    try testing.expectApproxEqAbs(@as(f32, 4), shown[0].numbers[1], 0.001);
    try testing.expectApproxEqAbs(@as(f32, 8), shown[1].numbers[1], 0.001);

    // Back after two fifths of the way takes two fifths of the time.
    const back = lists.change(there, &rest, later, timing, .zero).?;
    try testing.expectApproxEqAbs(@as(f32, 0.4), motion.time.toSeconds(back.duration), 0.001);
    try testing.expectApproxEqAbs(@as(f32, 8), lists.at(back.output(later)).items[1].numbers[1], 0.001);
    try testing.expectApproxEqAbs(@as(f32, 4), lists.at(back.output(later.addDuration(.fromMilliseconds(200)))).items[1].numbers[1], 0.001);

    // Elsewhere it takes the whole time from where it shows.
    const other = [_]Item{.of(cast(0, 30, 0, 0, black))};
    const on = lists.change(back, &other, later, timing, .zero).?;
    try testing.expectApproxEqAbs(@as(f32, 1), motion.time.toSeconds(on.duration), 0.001);
    try testing.expectApproxEqAbs(@as(f32, 8), lists.at(0).items[1].numbers[1], 0.001);

    // An outer list does not move to an inset one.
    try testing.expectEqual(null, lists.change(on, &.{.of(inset(0, 1, 0, 0, black))}, later, timing, .zero));
    try testing.expect(lists.slots.get(.target).items[0].is_inset);
}
