//! Sheets that go past any limit, none of which keeps a window from drawing.
//! One nests a construct as deep as `Brackets.max_depth` lets it and deeper.
//! No specification sets a limit but css-values-4 §calc-syntax, which asks for
//! 32 levels, so past it a declaration or a rule is invalid, and what stands
//! around it counts (css-syntax-3 §2.2).

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const examples = @import("examples.zig");
const Brackets = @import("../Brackets.zig");
const Diagnostics = @import("../Diagnostics.zig");
const Sheet = @import("../Sheet.zig");
const TestWindow = @import("../../testing.zig").Window;

/// A construct that nests: `open` and `close` once for each level, around
/// `inside`, all of it between `before` and `after`.
const Nest = struct {
    before: []const u8 = "",
    open: []const u8,
    inside: []const u8 = "",
    close: []const u8,
    after: []const u8 = "",
    /// How many levels stand around the outermost `open`.
    around: usize = 0,
    /// Whether CSS drops it at any depth, so that none is too deep for it.
    is_dropped: bool = false,
    /// How deep the test nests it.
    levels: []const usize = &.{ Brackets.max_depth, Brackets.max_depth + 1, 40 * Brackets.max_depth },

    /// What starts a declaration of the `div`, for `write` to put it in a
    /// keyframe.
    const rule_start = "div { ";

    /// The construct `levels` deep, with a rule for `.after` past it. With
    /// `is_moving` a keyframe holds what would be a declaration of the `div`.
    fn write(nest: *const Nest, gpa: std.mem.Allocator, levels: usize, is_moving: bool) ![:0]const u8 {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(gpa);
        if (is_moving) try out.appendSlice(gpa, "div { animation: k 1s linear -300ms } @keyframes k { from { ");
        try out.appendSlice(gpa, if (is_moving) nest.before[rule_start.len..] else nest.before);
        for (nest.around..levels) |_| try out.appendSlice(gpa, nest.open);
        try out.appendSlice(gpa, nest.inside);
        for (nest.around..levels) |_| try out.appendSlice(gpa, nest.close);
        try out.appendSlice(gpa, nest.after);
        if (is_moving) try out.appendSlice(gpa, " }");
        try out.appendSlice(gpa, "\n.after { padding: 3px }");
        return out.toOwnedSliceSentinel(gpa, 0);
    }
};

const nests = [_]Nest{
    // Values.
    .{ .before = "div { width: ", .open = "(", .inside = "1px", .close = ")", .after = "}", .around = 1 },
    .{ .before = "div { width: calc", .open = "(", .inside = "1px", .close = ")", .after = "}", .around = 1 },
    .{ .before = "div { width: ", .open = "calc(", .inside = "1px", .close = ")", .after = "}", .around = 1 },
    .{ .before = "div { width: ", .open = "min(1px, ", .inside = "1px", .close = ")", .after = "}", .around = 1 },
    .{ .before = "div { color: ", .open = "var(--a, ", .inside = "red", .close = ")", .after = "}", .around = 1 },
    .{ .before = "div { color: ", .open = "env(a, ", .inside = "red", .close = ")", .after = "}", .around = 1 },
    .{ .before = "div { color: ", .open = "attr(a, ", .inside = "red", .close = ")", .after = "}", .around = 1 },
    .{ .before = "div { color: ", .open = "if(else: ", .inside = "red", .close = ")", .after = "}", .around = 1 },
    .{ .before = "div { --a: ", .open = "[", .inside = "1", .close = "]", .after = "; color: var(--a) }", .around = 1 },
    .{ .before = "div { color: ", .open = "{", .close = "}", .after = "}", .around = 1 },
    .{ .before = "div { color: ", .open = "color-mix(in srgb, red, ", .inside = "red", .close = ")", .after = "}", .around = 1 },
    .{ .before = "div { color: ", .open = "rgb(from ", .inside = "red", .close = " r g b)", .after = "}", .around = 1 },
    .{ .before = "div { color: ", .open = "light-dark(red, ", .inside = "red", .close = ")", .after = "}", .around = 1 },
    .{ .before = "div { background: ", .open = "image-set(", .inside = "linear-gradient(red, red)", .close = " 1x)", .after = "}", .around = 2 },
    .{ .before = "div { background: ", .open = "cross-fade(", .inside = "red", .close = ")", .after = "}", .around = 1 },
    .{ .before = "div { transform: ", .open = "translate(", .inside = "1px", .close = ")", .after = "}", .around = 1 },
    .{ .before = "div { display: grid; grid-template-columns: ", .open = "repeat(2, ", .inside = "1px", .close = ")", .after = "}", .around = 1 },
    // Selectors.
    .{ .open = ":is(", .inside = "div", .close = ")", .after = " { color: red }" },
    .{ .open = ":where(p, ", .inside = "div", .close = ")", .after = " { color: red }" },
    .{ .open = ":not(", .inside = "div", .close = ")", .after = " { color: red }" },
    .{ .open = ":has(", .inside = "div", .close = ")", .after = " { color: red }" },
    .{ .open = ":nth-child(1 of ", .inside = "div", .close = ")", .after = " { color: red }" },
    // Rules.
    .{ .open = "div { ", .inside = "color: red", .close = "}" },
    .{ .open = "a:hover { ", .inside = "color: red", .close = "}" },
    .{ .open = "&, p { ", .inside = "color: red", .close = "}" },
    .{ .open = "&& { ", .inside = "color: red", .close = "}" },
    .{ .open = "&:hover, & + & { ", .inside = "color: red", .close = "}", .levels = &.{Brackets.max_depth + 1} },
    .{ .open = "@media all { ", .inside = "div { color: red }", .close = "}", .around = 1 },
    .{ .before = "div { ", .open = "@media all { ", .inside = "color: red", .close = "}", .after = "}", .around = 1 },
    .{ .open = "@supports (color: red) { ", .inside = "div { color: red }", .close = "}", .around = 1 },
    .{ .open = "@container (width > 1px) { ", .inside = "div { color: red }", .close = "}", .around = 1 },
    .{ .open = "@layer a { ", .inside = "div { color: red }", .close = "}", .around = 1 },
    .{ .open = "@scope (div) { ", .inside = "div { color: red }", .close = "}", .around = 1 },
    .{ .open = "@starting-style { ", .inside = "div { color: red }", .close = "}", .around = 1 },
    .{ .open = "@unknown { ", .inside = "div { color: red }", .close = "}", .around = 1, .is_dropped = true },
    .{ .open = "{", .close = "}", .is_dropped = true },
    // The preludes of at-rules.
    .{ .before = "@supports ", .open = "(", .inside = "color: red", .close = ")", .after = "{ div { color: red } }" },
    .{ .before = "@supports ", .open = "(not ", .inside = "(color: red)", .close = ")", .after = "{ div { color: red } }", .around = 1 },
    .{ .before = "@supports selector(", .open = ":is(", .inside = "a", .close = ")", .after = ") { div { color: red } }", .around = 1 },
    .{ .before = "@media ", .open = "(", .inside = "width > 1px", .close = ")", .after = "{ div { color: red } }" },
    .{ .before = "@media ", .open = "(not ", .inside = "(width > 1px)", .close = ")", .after = "{ div { color: red } }", .around = 1 },
    .{ .before = "@container ", .open = "(", .inside = "width > 1px", .close = ")", .after = "{ div { color: red } }" },
    .{ .before = "@container ", .open = "(", .inside = "style(--a: 1)", .close = ")", .after = "{ div { color: red } }", .around = 1 },
    .{ .before = "@unknown ", .open = "(", .close = ")", .after = ";", .is_dropped = true },
};

const page: examples.Element = .{ .children = &.{
    .{ .box = .{ .tag = .named("div") }, .children = &.{
        .{ .box = .{ .tag = .named("div") }, .text = "x" },
        .{ .box = .{ .tag = .named("p") } },
    } },
    .{ .box = .{ .id = .named("after"), .classes = examples.classes(&.{"after"}) } },
} };

/// Expects a window that `sheet` styles to draw and `.after` to have what the
/// last rule of `sheet` gives it.
fn expectAfter(sheet: [:0]const u8) !void {
    var window = try examples.open(&page, sheet);
    defer window.deinit();
    try testing.expectEqual(geometry.Edges.all(3), examples.computed(&window, .named("after")).padding);
}

fn hasTooDeep(errors: []const Diagnostics.Error) bool {
    for (errors) |err| if (err.tag == .nested_too_deep) return true;
    return false;
}

test "a construct nested to the limit or past it styles a window, and the rules after it count" {
    for (&nests) |*nest| {
        errdefer std.debug.print("{s}\n", .{nest.open});
        for (nest.levels) |levels| {
            errdefer std.debug.print("{d} levels of ", .{levels});
            const source = try nest.write(testing.allocator, levels, false);
            defer testing.allocator.free(source);
            var sheet = try Sheet.parseRecovering(testing.allocator, source);
            defer sheet.deinit(testing.allocator);
            try testing.expectEqual(!nest.is_dropped and levels > Brackets.max_depth, hasTooDeep(sheet.errors));
            try expectAfter(source);
            if (!std.mem.startsWith(u8, nest.before, Nest.rule_start)) continue;
            const moving = try nest.write(testing.allocator, levels, true);
            defer testing.allocator.free(moving);
            try expectAfter(moving);
        }
    }
}

test "custom properties that nest in each other past the limit, or that double, style a window, and the rules after them count" {
    // What each property holds, the next one's value at the `@`.
    const values = [_][]const u8{ "@", "(@)", "@ @", "[(@) @]", "var(--none, @)", "env(none, @)", "if(else: @)", "calc(@ + 1px)", ":is(@)" };
    const count = 2 * Brackets.max_depth;
    var plain: usize = 0;
    for (values) |value| {
        errdefer std.debug.print("{s}\n", .{value});
        var out: std.Io.Writer.Allocating = .init(testing.allocator);
        defer out.deinit();
        const w = &out.writer;
        try w.writeAll("div { width: var(--a0); ");
        for (1..count + 1) |next| {
            try w.print("--a{d}: ", .{next - 1});
            for (value) |byte| if (byte == '@') try w.print("var(--a{d})", .{next}) else try w.writeByte(byte);
            try w.writeAll("; ");
        }
        try w.print("--a{d}: 1px }} .after {{ padding: 3px }}", .{count});
        var counting: testing.FailingAllocator = .init(testing.allocator, .{});
        var window: TestWindow = try .init(counting.allocator(), testing.io, examples.Page, .{ .root = &page }, .{ .sheet = out.written() });
        defer window.deinit();
        try window.frame();
        try testing.expectEqual(geometry.Edges.all(3), examples.computed(&window, .named("after")).padding);
        // They take no more room than the first, whose properties hold one
        // token each.
        if (plain == 0) plain = counting.allocated_bytes;
        try testing.expect(counting.allocated_bytes < 2 * plain);
    }
}

test "a size of any length draws a window, and the rules after it count" {
    const declarations = [_][]const u8{
        "font-size: 40000px",              "font-size: 1e30px",       "font-size: calc(infinity * 1px)",
        "font-size: 1e7px; zoom: 1e9",     "zoom: 1e30",              "line-height: 1e30",
        "line-height: 1e30px",             "font: 1e9px/1e9 serif",   "font-size: 1e9px; font-size-adjust: 1e9",
        "letter-spacing: 1e30px",          "text-indent: 1e30px",     "width: 1e9px; text-fit: grow",
        "font-size: 1e9px; scale: 1e30",   "transform: scale(1e30)",  "font-size: 1e9px; writing-mode: vertical-rl",
        "font-size: 1e9px; tab-size: 1e9", "text-shadow: 0 0 1e30px", "font-size: 1e9px; text-decoration: underline",
    };
    for (declarations) |declaration| {
        errdefer std.debug.print("{s}\n", .{declaration});
        const source = try std.mem.concatWithSentinel(testing.allocator, u8, &.{ "div { ", declaration, " } .after { padding: 3px }" }, 0);
        defer testing.allocator.free(source);
        try expectAfter(source);
    }
}
