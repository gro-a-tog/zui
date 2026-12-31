//! Tests of the values that take a custom property a motion moves: each frame
//! computes them anew, a warm one without allocating, and what an element
//! holds of them outlasts those that others leave behind.

const std = @import("std");
const testing = std.testing;
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const TestWindow = @import("../../testing.zig").Window;
const examples = @import("examples.zig");
const stepTo = @import("font_size_examples.zig").stepTo;

/// Declarations whose values hold a list, a function of the size of a box, or
/// more parts than one, each built from a property that `move` moves.
const values = [_][]const u8{
    "background-color: rgb(calc(var(--n) * 1) 0 0)",
    "background-image: linear-gradient(rgb(calc(var(--n) * 1) 0 0), blue)",
    "background-image: linear-gradient(color-mix(in srgb, var(--c), white), blue)",
    "background-image: linear-gradient(red calc(var(--l) + 1px), blue)",
    "background-image: conic-gradient(from calc(var(--n) * 1deg), red, blue)",
    "background: linear-gradient(var(--c), blue)",
    "background-image: linear-gradient(red, blue); background-position: calc(var(--l) * 2) 0",
    "background-image: linear-gradient(red, blue); background-size: calc(var(--l) * 2) 10px",
    "mask-image: linear-gradient(rgb(0 0 0 / calc(var(--n) / 100)), blue)",
    "border-image: linear-gradient(rgb(calc(var(--n) * 1) 0 0), blue) 1",
    "box-shadow: 0 0 var(--l) var(--c), 1px 1px red",
    "text-shadow: 0 0 var(--l) var(--c), 1px 1px red",
    "filter: blur(calc(var(--l) * 2))",
    "backdrop-filter: brightness(calc(var(--n) / 100)) contrast(2)",
    "clip-path: inset(calc(var(--l) * 2))",
    "clip-path: polygon(0 0, var(--l) 0, 0 var(--l))",
    "border-shape: inset(calc(var(--l) * 2))",
    "grid-template-columns: calc(var(--l) * 2) 1fr; display: grid",
    "shape-outside: inset(calc(var(--l) * 2)); float: left",
    "column-rule: 1px solid rgb(calc(var(--n) * 1) 0 0); columns: 2",
    "text-emphasis: dot rgb(calc(var(--n) * 1) 0 0)",
    "width: min(calc(var(--l) * 2), 50%)",
    "margin-left: max(var(--l), 1%)",
    "transform: translateX(min(var(--l), 50%)) rotate(10deg)",
    "object-position: min(var(--l), 50%) 0",
};

const move = "@keyframes move { from { --n: 0; --l: 0px; --c: red } to { --n: 200; --l: 40px; --c: blue } } ";

/// The registrations of the properties that `move` moves.
fn registered(comptime inherits: []const u8) []const u8 {
    return "@property --n { syntax: '<number>'; inherits: " ++ inherits ++ "; initial-value: 0 } " ++
        "@property --l { syntax: '<length>'; inherits: " ++ inherits ++ "; initial-value: 0px } " ++
        "@property --c { syntax: '<color>'; inherits: " ++ inherits ++ "; initial-value: red } ";
}

/// A page whose elements each take one of `values`.
const page: examples.Element = page: {
    @setEvalBranchQuota(100_000);
    var elements: [values.len]examples.Element = undefined;
    for (&elements, 0..) |*element, i| element.* = .{ .box = .{ .classes = examples.classes(&.{ "a", std.fmt.comptimePrint("v{d}", .{i}) }) }, .text = "x" };
    const final = elements;
    break :page .{ .box = .{ .classes = examples.classes(&.{"page"}) }, .children = &final };
};

test "a warm frame of values that take what an animation moves allocates nothing, whether an element moves it itself or inherits it" {
    const runs = "{ animation: move 100s linear infinite } ";
    for ([_][]const u8{
        comptime registered("false") ++ ".a " ++ runs ++ ".a:nth-child(odd) { transition: all 1s } ",
        comptime registered("true") ++ ".page " ++ runs ++ ".a:nth-child(even) { transition: all 1s } ",
    }) |motion| {
        var sheet: std.Io.Writer.Allocating = .init(testing.allocator);
        defer sheet.deinit();
        try sheet.writer.print("{s}{s}.a {{ width: 40px; height: 40px }} ", .{ move, motion });
        for (values, 0..) |value, i| try sheet.writer.print(".v{d} {{ {s} }} ", .{ i, value });
        var failing: testing.FailingAllocator = .init(testing.allocator, .{});
        var window: TestWindow = try .init(failing.allocator(), testing.io, examples.Page, .{ .root = &page }, .{ .sheet = sheet.written() });
        defer window.deinit();
        // Two sweeps, after which each list takes the room of one before it.
        for (0..warm) |step| try stepTo(&window, @intCast(step * 16));
        const before = failing;
        for (warm..warm + 60) |step| try stepTo(&window, @intCast(step * 16));
        try testing.expectEqual(0, window.core.styles.?.resolver.kept.items.len);
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    }
}

/// So many frames that every kind of list was swept twice.
const warm = 600;

/// What an element shows of its lists.
const Lists = struct {
    filters: []const style.Filter,
    backdrop_filters: []const style.Filter,
    shadows: []const style.Shadow,
    text_shadows: []const style.TextShadow,
    clip: ?style.ClipPath,
    width: f32,

    fn of(window: *const TestWindow, id: Tape.Id) Lists {
        const node = examples.find(window, id);
        const tape = &window.core.views.items(.tape)[0];
        const effect = &tape.decors.items[tape.decorOf(node).?].effect;
        return .{
            .filters = effect.filter,
            .backdrop_filters = effect.backdrop_filter,
            .shadows = effect.moreShadows(),
            .text_shadows = tape.text_shadows.?.around(tape, node + 1).list(),
            .clip = if (effect.clip_path) |clip| clip.* else null,
            .width = examples.rect(window, id).w,
        };
    }
};

test "a length that a math function gives moves on in each frame to where a moving property has it, as a plain one does" {
    const sheet = comptime registered("true") ++ "@keyframes long { to { --l: 4000px } } .page { animation: long 10s linear infinite alternate } " ++
        ".a { height: 10px; transition: width 1s linear } .plain { width: var(--l) } .calculated { width: max(var(--l), 1%) }";
    const root: examples.Element = .{ .box = .{ .classes = examples.classes(&.{"page"}) }, .children = &.{
        .{ .box = .{ .id = .named("plain"), .classes = examples.classes(&.{ "a", "plain" }) } },
        .{ .box = .{ .id = .named("calculated"), .classes = examples.classes(&.{ "a", "calculated" }) } },
    } };
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var window: TestWindow = try .init(failing.allocator(), testing.io, examples.Page, .{ .root = &root }, .{ .sheet = sheet });
    defer window.deinit();
    var allocations: usize = 0;
    for (0..warm) |step| {
        if (step == warm / 2) allocations = failing.allocations;
        try stepTo(&window, @intCast(step * 16));
        // No further off than the property moves in three frames.
        try testing.expectApproxEqAbs(examples.rect(&window, .named("plain")).w, examples.rect(&window, .named("calculated")).w, 19.2);
    }
    try testing.expectEqual(allocations, failing.allocations);
}

/// A rule for `class` that says of each of `Lists` what the length `length` makes
/// of it.
fn resting(comptime class: []const u8, comptime length: []const u8) []const u8 {
    return "." ++ class ++ " { width: min(" ++ length ++ ", 50%); height: 40px; filter: blur(" ++ length ++ "); " ++
        "backdrop-filter: blur(" ++ length ++ ") sepia(1); clip-path: inset(" ++ length ++ "); " ++
        "box-shadow: 0 0 " ++ length ++ " red, 1px 1px red, 2px 2px red; text-shadow: 0 0 " ++ length ++ " red, 1px 1px red } ";
}

test "an element keeps the lists of values that rest while those of others are swept" {
    const lists = "filter: blur(var(--l)); backdrop-filter: blur(var(--l)) sepia(1); clip-path: inset(var(--l)); width: min(var(--l), 50%); " ++
        "box-shadow: 0 0 var(--l) red, 1px 1px red, 2px 2px red; text-shadow: 0 0 var(--l) red, 1px 1px red";
    const sheet = comptime registered("false") ++ move ++ ".a { width: 40px; height: 40px; animation: move 100s linear; " ++ lists ++ " } " ++
        ".still { animation: move 100s linear -50s paused } " ++
        // What it takes back once `cover` ends, which no other element has.
        "@keyframes cover { from { filter: url(#a); clip-path: circle(1px) } to { filter: url(#b); clip-path: circle(2px) } } " ++
        ".covered { animation: move 100s linear -25s paused, cover 9s linear } " ++
        resting("still_as", "20px") ++ resting("covered_as", "10px");
    const root: examples.Element = .{ .children = &.{
        .{ .box = .{ .id = .named("still"), .classes = examples.classes(&.{ "a", "still" }) }, .text = "x" },
        .{ .box = .{ .id = .named("covered"), .classes = examples.classes(&.{ "a", "covered" }) }, .text = "x" },
        .{ .box = .{ .id = .named("still_as"), .classes = examples.classes(&.{"still_as"}) }, .text = "x" },
        .{ .box = .{ .id = .named("covered_as"), .classes = examples.classes(&.{"covered_as"}) }, .text = "x" },
        .{ .box = .{ .classes = examples.classes(&.{"a"}) }, .text = "x" },
    } };
    var window: TestWindow = try .init(testing.allocator, testing.io, examples.Page, .{ .root = &root }, .{ .sheet = sheet });
    defer window.deinit();
    for (0..warm) |step| {
        try stepTo(&window, @intCast(step * 16));
        if (step % 50 == 0) try testing.expectEqualDeep(Lists.of(&window, .named("still_as")), Lists.of(&window, .named("still")));
    }
    try testing.expectEqualDeep(Lists.of(&window, .named("covered_as")), Lists.of(&window, .named("covered")));
}

test "a registered property computed from one that moves reads its value where the tokens move to" {
    const sheet = comptime registered("false") ++ move ++
        "@property --r { syntax: '<length>'; inherits: false; initial-value: 0px } " ++
        ".a { height: 40px; animation: move 1s linear infinite; --r: calc(var(--l) * 2); width: var(--r) }";
    const root: examples.Element = .{ .children = &.{.{ .box = .{ .id = .named("a"), .classes = examples.classes(&.{"a"}) } }} };
    var window: TestWindow = try .init(testing.allocator, testing.io, examples.Page, .{ .root = &root }, .{ .sheet = sheet });
    defer window.deinit();
    for (0..100) |hundredth| {
        try stepTo(&window, @intCast(hundredth * 10));
        try testing.expectApproxEqAbs(@as(f32, @floatFromInt(hundredth)) * 0.8, examples.rect(&window, .named("a")).w, 0.51);
    }
}
