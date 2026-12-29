//! The name that web-platform-tests gives each check, by which its results on
//! browsers are found. Modelled on std/json/Stringify.zig, which writes one
//! value to a writer by its kind.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Checks = @import("Checks.zig");

/// The name of `check` as `css/support/*-testcommon.js` makes it.
pub fn nameOf(arena: Allocator, check: *const Checks.Check) Allocator.Error![]const u8 {
    var out: Io.Writer.Allocating = .init(arena);
    writeName(&out.writer, check) catch return error.OutOfMemory;
    return out.written();
}

fn writeName(w: *Io.Writer, check: *const Checks.Check) Io.Writer.Error!void {
    const property = check.property;
    const value = check.value;
    if (check.title.len != 0) {
        try w.writeAll(check.title);
        if (check.title_added.len != 0) try w.print("; {s}", .{check.title_added});
        return;
    }
    switch (check.kind) {
        .valid, .invalid, .longhand, .unrelated => {
            try w.print("e.style['{s}'] = ", .{property});
            try std.json.Stringify.encodeJsonString(value, .{}, w);
            switch (check.kind) {
                .valid => try w.writeAll(" should set the property value"),
                .invalid => try w.writeAll(" should not set the property value"),
                .longhand => try w.print(" should set {s}", .{check.longhand}),
                else => try w.writeAll(" should not set unrelated longhands"),
            }
        },
        .computed, .used => {
            try w.print("Property {s} value '{s}'", .{ property, value });
            if (check.title_added.len != 0) try w.print(" {s}", .{check.title_added});
        },
        .initial => {
            try w.print("Property {s} has initial value ", .{property});
            if (check.expected.len == 1) return w.writeAll(check.expected[0]);
            for (check.expected, 0..) |text, i| try w.print("{s}'{s}'", .{ if (i == 0) "[" else " or ", text });
            try w.writeAll("]");
        },
        .inherits => try w.print("Property {s} inherits", .{property}),
        .not_inherits => try w.print("Property {s} does not inherit", .{property}),
        .alias => try w.print("{s} is a legacy name alias for {s}", .{ property, check.longhand }),
        .valid_selector, .invalid_selector => {
            try std.json.Stringify.encodeJsonString(value, .{}, w);
            try w.writeAll(if (check.kind == .valid_selector) " should be a valid selector" else " should be an invalid selector");
        },
        .valid_rule => try w.print("{s} should be a valid rule", .{value}),
        .invalid_rule => try w.print("{s} should be an invalid rule", .{value}),
        .interpolation, .composition => {
            const motion = check.motion.?;
            if (check.kind == .composition) try w.writeAll("Compositing ");
            try w.print("{s}: property <{s}> ", .{ motion.method.nameOf(), property });
            if (check.kind == .composition) try w.print("underlying [{s}] ", .{motion.underlying orelse "undefined"});
            try w.writeAll("from ");
            if (check.kind == .composition) try w.print("{t} ", .{motion.from_composition});
            try writeKeyframe(w, motion.from, check.kind);
            try w.writeAll(" to ");
            if (check.kind == .composition) try w.print("{t} ", .{motion.to_composition});
            try writeKeyframe(w, motion.to, check.kind);
            try w.print(" at ({d}) should be [{s}]", .{ motion.at, check.expected[0] });
            if (check.kind == .interpolation and !std.mem.eql(u8, check.longhand, property)) try w.print(" for <{s}>", .{check.longhand});
        },
    }
}

/// `text` as the page's script prints it: a composition prints an object for a
/// keyframe that it leaves out.
fn writeKeyframe(w: *Io.Writer, text: ?[]const u8, kind: Checks.Check.Kind) Io.Writer.Error!void {
    if (text) |own| return w.print("[{s}]", .{own});
    try w.writeAll(if (kind == .composition) "[[object Object]]" else "neutral");
}

test nameOf {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const cases = [_]struct { []const u8, Checks.Check }{
        .{ "e.style['content'] = \"\\\"a\\\"\" should set the property value", .{ .kind = .valid, .property = "content", .value = "\"a\"" } },
        .{ "Property top value '1px' (again)", .{ .kind = .computed, .property = "top", .value = "1px", .title_added = "(again)" } },
        .{ "Property offset-rotate has initial value ['auto 0deg' or 'auto']", .{ .kind = .initial, .property = "offset-rotate", .expected = &.{ "auto 0deg", "auto" } } },
        .{ "Compositing CSS Animations: property <top> underlying [undefined] from add [1px] to replace [[object Object]] at (-0.25) should be [2px]", .{
            .kind = .composition,
            .property = "top",
            .longhand = "top",
            .expected = &.{"2px"},
            .motion = &.{ .method = .animations, .from = "1px", .to = null, .at = -0.25, .from_composition = .add },
        } },
    };
    for (cases) |case| try std.testing.expectEqualStrings(case[0], try nameOf(arena.allocator(), &case[1]));
}
