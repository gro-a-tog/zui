//! Keyframes and starting styles that set some sides or corners of a property
//! alone, or some of them twice. css-animations-1 §keyframes takes each longhand
//! by itself.

const std = @import("std");
const testing = std.testing;
const Corners = @import("../../scene/contour.zig").Corners;
const Tape = @import("../../Tape.zig");
const TestWindow = @import("../../testing.zig").Window;
const examples = @import("examples.zig");
const Element = examples.Element;
const classes = examples.classes;

/// A property with sides or corners.
const Group = enum {
    inset,
    margin,
    padding,
    border_width,
    radius,

    /// What stands for a name of the property in a `Case`, the longer first.
    const words = [_][]const u8{ "$inline-start", "$block-end", "$inline", "$block", "$all", "$top", "$right", "$bottom", "$left" };

    /// The name that each of `words` stands for. A corner stands for the side
    /// that is before it, from the top left one on.
    fn names(group: Group) [words.len][]const u8 {
        return switch (group) {
            .inset => .{ "inset-inline-start", "inset-block-end", "inset-inline", "inset-block", "inset", "top", "right", "bottom", "left" },
            .margin => .{ "margin-inline-start", "margin-block-end", "margin-inline", "margin-block", "margin", "margin-top", "margin-right", "margin-bottom", "margin-left" },
            .padding => .{ "padding-inline-start", "padding-block-end", "padding-inline", "padding-block", "padding", "padding-top", "padding-right", "padding-bottom", "padding-left" },
            .border_width => .{ "border-inline-start-width", "border-block-end-width", "border-inline-width", "border-block-width", "border-width", "border-top-width", "border-right-width", "border-bottom-width", "border-left-width" },
            .radius => .{ "border-start-start-radius", "border-end-start-radius", "", "", "border-radius", "border-top-left-radius", "border-top-right-radius", "border-bottom-right-radius", "border-bottom-left-radius" },
        };
    }

    /// Writes `text` with the names of the property in the place of `words`.
    fn write(group: Group, out: *std.Io.Writer, text: []const u8) !void {
        var rest = text;
        while (std.mem.findScalar(u8, rest, '$')) |at| {
            try out.writeAll(rest[0..at]);
            const word, const name = for (words, group.names()) |word, name| {
                if (std.mem.startsWith(u8, rest[at..], word)) break .{ word, name };
            } else unreachable;
            try out.writeAll(name);
            rest = rest[at + word.len ..];
        }
        try out.writeAll(rest);
    }
};

/// An element whose sides are 5, 6, 7 and 8 pixels from the top one on, in a box
/// of 400 by 200, at a quarter, a half and three quarters of a motion. `shows` is
/// what WebKitGTK shows, except that it rounds the width of a border in motion
/// down to a whole pixel.
const Case = struct {
    groups: []const Group = std.enums.values(Group),
    frames: []const u8 = "",
    /// The keyframes of an animation over that one.
    second: []const u8 = "",
    /// What `@starting-style` declares, in the place of an animation.
    start: []const u8 = "",
    /// What the element declares after its sides.
    own: []const u8 = "",
    /// What the element around it declares.
    around: []const u8 = "",
    shows: [3][4]f32,
};

const cases = [_]Case{
    .{ .frames = "from { $left: 20px; $top: 8px } to { $left: 40px; $top: 28px }", .shows = .{ .{ 13, 6, 7, 25 }, .{ 18, 6, 7, 30 }, .{ 23, 6, 7, 35 } } },
    .{ .frames = "from { $left: 20px } to { $left: 40px }", .shows = .{ .{ 5, 6, 7, 25 }, .{ 5, 6, 7, 30 }, .{ 5, 6, 7, 35 } } },
    .{ .groups = &.{.inset}, .frames = "from { $left: min(10%, 90px); $top: max(10%, 4px) } to { $left: 80px; $top: 0px }", .shows = .{ .{ 15, 6, 7, 50 }, .{ 10, 6, 7, 60 }, .{ 5, 6, 7, 70 } } },
    .{ .groups = &.{ .margin, .padding, .radius }, .frames = "from { $left: min(10%, 90px); $top: max(10%, 4px) } to { $left: 80px; $top: 0px }", .shows = .{ .{ 30, 6, 7, 50 }, .{ 20, 6, 7, 60 }, .{ 10, 6, 7, 70 } } },
    .{ .groups = &.{ .inset, .margin, .padding, .radius }, .frames = "from { $left: min(10%, 90px) } to { $left: 80px }", .shows = .{ .{ 5, 6, 7, 50 }, .{ 5, 6, 7, 60 }, .{ 5, 6, 7, 70 } } },
    .{ .groups = &.{ .inset, .margin, .padding, .radius }, .frames = "from { $left: 10% } to { $top: 20px }", .shows = .{ .{ 8.75, 6, 7, 32 }, .{ 12.5, 6, 7, 24 }, .{ 16.25, 6, 7, 16 } } },
    .{ .frames = "from { $all: 10px; $left: 20px } to { $all: 0px; $top: 40px }", .shows = .{ .{ 17.5, 7.5, 7.5, 15 }, .{ 25, 5, 5, 10 }, .{ 32.5, 2.5, 2.5, 5 } } },
    .{ .frames = "from { $left: 20px; $all: 10px } to { $top: 40px; $all: 0px }", .shows = .{ .{ 7.5, 7.5, 7.5, 7.5 }, .{ 5, 5, 5, 5 }, .{ 2.5, 2.5, 2.5, 2.5 } } },
    .{ .frames = "from { $left: 20px } from { $top: 8px } to { $left: 40px; $top: 28px }", .shows = .{ .{ 13, 6, 7, 25 }, .{ 18, 6, 7, 30 }, .{ 23, 6, 7, 35 } } },
    .{ .frames = "from { $left: 20px } from { $all: 8px } to { $left: 40px } to { $top: 28px }", .shows = .{ .{ 13, 7.5, 7.75, 16 }, .{ 18, 7, 7.5, 24 }, .{ 23, 6.5, 7.25, 32 } } },
    .{ .frames = "from { $left: 20px } 50% { $top: 45px } to { $left: 40px }", .shows = .{ .{ 25, 6, 7, 25 }, .{ 45, 6, 7, 30 }, .{ 25, 6, 7, 35 } } },
    .{ .frames = "50% { $left: 48px }", .shows = .{ .{ 5, 6, 7, 28 }, .{ 5, 6, 7, 48 }, .{ 5, 6, 7, 28 } } },
    .{ .frames = "from { $left: 20px; animation-timing-function: step-start } 50% { $top: 45px } to { $left: 40px }", .shows = .{ .{ 25, 6, 7, 40 }, .{ 45, 6, 7, 40 }, .{ 25, 6, 7, 40 } } },
    .{ .groups = &.{ .inset, .margin, .padding, .border_width }, .frames = "from { $inline-start: 20px; $block-end: 8px } to { $inline-start: 40px; $block-end: 28px }", .shows = .{ .{ 5, 6, 13, 25 }, .{ 5, 6, 18, 30 }, .{ 5, 6, 23, 35 } } },
    .{ .groups = &.{.radius}, .frames = "from { $inline-start: 20px; $block-end: 8px } to { $inline-start: 40px; $block-end: 28px }", .shows = .{ .{ 25, 6, 7, 13 }, .{ 30, 6, 7, 18 }, .{ 35, 6, 7, 23 } } },
    .{ .frames = "from { $inline-start: 20px; $block-end: 8px } to { $inline-start: 40px; $block-end: 28px }", .own = "direction: rtl", .shows = .{ .{ 5, 25, 13, 8 }, .{ 5, 30, 18, 8 }, .{ 5, 35, 23, 8 } } },
    .{ .groups = &.{ .inset, .margin, .padding, .border_width }, .frames = "from { $inline-start: 20px; $block-end: 8px } to { $inline-start: 40px; $block-end: 28px }", .own = "writing-mode: vertical-rl", .shows = .{ .{ 25, 6, 7, 13 }, .{ 30, 6, 7, 18 }, .{ 35, 6, 7, 23 } } },
    .{ .groups = &.{.radius}, .frames = "from { $inline-start: 20px; $block-end: 8px } to { $inline-start: 40px; $block-end: 28px }", .own = "writing-mode: vertical-rl", .shows = .{ .{ 13, 25, 7, 8 }, .{ 18, 30, 7, 8 }, .{ 23, 35, 7, 8 } } },
    .{ .groups = &.{ .inset, .margin, .padding, .border_width }, .frames = "from { $left: 20px; $inline-start: 30px } to { $inline-start: 60px; $left: 40px }", .shows = .{ .{ 5, 6, 7, 32.5 }, .{ 5, 6, 7, 35 }, .{ 5, 6, 7, 37.5 } } },
    .{ .groups = &.{.radius}, .frames = "from { $left: 20px; $inline-start: 30px } to { $inline-start: 60px; $left: 40px }", .shows = .{ .{ 37.5, 6, 7, 25 }, .{ 45, 6, 7, 30 }, .{ 52.5, 6, 7, 35 } } },
    .{ .groups = &.{ .inset, .margin, .padding, .border_width }, .frames = "from { $inline: 20px 10px } to { $inline: 40px 30px; $block: 0px }", .shows = .{ .{ 3.75, 15, 5.25, 25 }, .{ 2.5, 20, 3.5, 30 }, .{ 1.25, 25, 1.75, 35 } } },
    .{ .frames = "from { $left: 2em; $top: 1em } to { $left: 4em; $top: 3em }", .own = "font-size: 10px", .shows = .{ .{ 15, 6, 7, 25 }, .{ 20, 6, 7, 30 }, .{ 25, 6, 7, 35 } } },
    .{ .frames = "from { $left: var(--a); $top: 8px } to { $left: var(--b); $top: 28px }", .own = "--a: 20px; --b: 40px", .shows = .{ .{ 13, 6, 7, 25 }, .{ 18, 6, 7, 30 }, .{ 23, 6, 7, 35 } } },
    .{ .frames = "from { $left: 20px; $top: 8px } to { $left: 40px; $top: 28px }", .own = "$left: 8px !important", .shows = .{ .{ 13, 6, 7, 8 }, .{ 18, 6, 7, 8 }, .{ 23, 6, 7, 8 } } },
    .{ .frames = "from { $left: 20px } to { $left: 40px }", .own = "animation-composition: add", .shows = .{ .{ 5, 6, 7, 33 }, .{ 5, 6, 7, 38 }, .{ 5, 6, 7, 43 } } },
    .{ .frames = "from { $left: 20px; $top: 8px } to { $left: 40px; $top: 28px }", .own = "zoom: 1.5", .shows = .{ .{ 19.5, 9, 10.5, 37.5 }, .{ 27, 9, 10.5, 45 }, .{ 34.5, 9, 10.5, 52.5 } } },
    .{ .frames = "from { $left: 20px } to { $left: 40px }", .second = "from { $top: 8px } to { $top: 28px }", .shows = .{ .{ 13, 6, 7, 25 }, .{ 18, 6, 7, 30 }, .{ 23, 6, 7, 35 } } },
    .{ .frames = "from { $all: 20px } to { $all: 40px }", .second = "from { $top: 8px } to { $top: 28px }", .shows = .{ .{ 13, 25, 25, 25 }, .{ 18, 30, 30, 30 }, .{ 23, 35, 35, 35 } } },
    .{ .frames = "from { $left: 20px } to { $left: 40px }", .second = "from { $all: 10px } to { $all: 30px }", .shows = .{ .{ 15, 15, 15, 15 }, .{ 20, 20, 20, 20 }, .{ 25, 25, 25, 25 } } },
    .{ .frames = "from { $left: 20px } to { $left: 40px }", .second = "from { $left: 4px; $top: 8px } to { $left: 8px; $top: 28px }", .own = "animation-composition: add", .shows = .{ .{ 18, 6, 7, 38 }, .{ 23, 6, 7, 44 }, .{ 28, 6, 7, 50 } } },
    .{ .frames = "from { $left: 20px } to { $top: 40px }", .own = "animation-composition: accumulate", .shows = .{ .{ 15, 6, 7, 23 }, .{ 25, 6, 7, 18 }, .{ 35, 6, 7, 13 } } },
    .{ .frames = "from { $inline-start: 20px; $block-end: 8px } to { $inline-start: 40px; $block-end: 28px }", .around = "direction: rtl", .shows = .{ .{ 5, 25, 13, 8 }, .{ 5, 30, 18, 8 }, .{ 5, 35, 23, 8 } } },
    .{ .start = "$left: 48px", .shows = .{ .{ 5, 6, 7, 38 }, .{ 5, 6, 7, 28 }, .{ 5, 6, 7, 18 } } },
    .{ .start = "$left: 48px; $top: 45px", .shows = .{ .{ 35, 6, 7, 38 }, .{ 25, 6, 7, 28 }, .{ 15, 6, 7, 18 } } },
    .{ .start = "$all: 40px; $left: 48px", .shows = .{ .{ 31.25, 31.5, 31.75, 38 }, .{ 22.5, 23, 23.5, 28 }, .{ 13.75, 14.5, 15.25, 18 } } },
    .{ .start = "$left: 48px; $all: 40px", .shows = .{ .{ 31.25, 31.5, 31.75, 32 }, .{ 22.5, 23, 23.5, 24 }, .{ 13.75, 14.5, 15.25, 16 } } },
    .{ .groups = &.{ .inset, .margin, .padding, .border_width }, .start = "$inline-start: 48px; $block-end: 47px", .shows = .{ .{ 5, 6, 37, 38 }, .{ 5, 6, 27, 28 }, .{ 5, 6, 17, 18 } } },
    .{ .groups = &.{.radius}, .start = "$inline-start: 48px; $block-end: 47px", .shows = .{ .{ 37.25, 6, 7, 37.25 }, .{ 26.5, 6, 7, 27.5 }, .{ 15.75, 6, 7, 17.75 } } },
    .{ .start = "$inline-start: 48px; $block-end: 47px", .own = "direction: rtl", .shows = .{ .{ 5, 37.5, 37, 8 }, .{ 5, 27, 27, 8 }, .{ 5, 16.5, 17, 8 } } },
    .{ .groups = &.{ .inset, .margin, .padding, .border_width }, .start = "$inline-start: 48px; $block-end: 47px", .own = "writing-mode: vertical-rl", .shows = .{ .{ 37.25, 6, 7, 37.25 }, .{ 26.5, 6, 7, 27.5 }, .{ 15.75, 6, 7, 17.75 } } },
    .{ .groups = &.{.radius}, .start = "$inline-start: 48px; $block-end: 47px", .own = "writing-mode: vertical-rl", .shows = .{ .{ 36.5, 37.5, 7, 8 }, .{ 26, 27, 7, 8 }, .{ 15.5, 16.5, 7, 8 } } },
    .{ .groups = &.{ .inset, .margin, .padding, .border_width }, .start = "$inline-start: 48px; $left: 40px", .shows = .{ .{ 5, 6, 7, 32 }, .{ 5, 6, 7, 24 }, .{ 5, 6, 7, 16 } } },
    .{ .groups = &.{.radius}, .start = "$inline-start: 48px; $left: 40px", .shows = .{ .{ 37.25, 6, 7, 32 }, .{ 26.5, 6, 7, 24 }, .{ 15.75, 6, 7, 16 } } },
    .{ .start = "$left: 48px; $top: 45px", .own = "$left: 8px !important", .shows = .{ .{ 35, 6, 7, 8 }, .{ 25, 6, 7, 8 }, .{ 15, 6, 7, 8 } } },
    .{ .groups = &.{.inset}, .start = "$left: max(10%, 4px); $top: calc(10% + 4px)", .shows = .{ .{ 19.25, 6, 7, 32 }, .{ 14.5, 6, 7, 24 }, .{ 9.75, 6, 7, 16 } } },
    .{ .groups = &.{ .margin, .padding, .radius }, .start = "$left: max(10%, 4px); $top: calc(10% + 4px)", .shows = .{ .{ 34.25, 6, 7, 32 }, .{ 24.5, 6, 7, 24 }, .{ 14.75, 6, 7, 16 } } },
    .{ .groups = &.{ .inset, .margin, .padding, .radius }, .start = "$left: max(10%, 4px)", .shows = .{ .{ 5, 6, 7, 32 }, .{ 5, 6, 7, 24 }, .{ 5, 6, 7, 16 } } },
    .{ .groups = &.{.inset}, .frames = "from { $left: 20px } to { $left: 40px }", .own = "$top: max(10%, 4px)", .shows = .{ .{ 20, 6, 7, 25 }, .{ 20, 6, 7, 30 }, .{ 20, 6, 7, 35 } } },
    .{ .groups = &.{ .margin, .padding, .radius }, .frames = "from { $left: 20px } to { $left: 40px }", .own = "$top: max(10%, 4px)", .shows = .{ .{ 40, 6, 7, 25 }, .{ 40, 6, 7, 30 }, .{ 40, 6, 7, 35 } } },
    .{ .groups = &.{.inset}, .start = "$left: 48px", .own = "$top: max(10%, 4px)", .shows = .{ .{ 20, 6, 7, 38 }, .{ 20, 6, 7, 28 }, .{ 20, 6, 7, 18 } } },
    .{ .groups = &.{ .margin, .padding, .radius }, .start = "$left: 48px", .own = "$top: max(10%, 4px)", .shows = .{ .{ 40, 6, 7, 38 }, .{ 40, 6, 7, 28 }, .{ 40, 6, 7, 18 } } },
    .{ .groups = &.{.inset}, .frames = "from { $left: min(10%, 90px) } to { $top: max(10%, 4px) }", .own = "animation-composition: add", .shows = .{ .{ 10, 6, 7, 38 }, .{ 15, 6, 7, 28 }, .{ 20, 6, 7, 18 } } },
    .{ .groups = &.{ .margin, .padding, .radius }, .frames = "from { $left: min(10%, 90px) } to { $top: max(10%, 4px) }", .own = "animation-composition: add", .shows = .{ .{ 15, 6, 7, 38 }, .{ 25, 6, 7, 28 }, .{ 35, 6, 7, 18 } } },
    .{ .groups = &.{.inset}, .frames = "from { $left: 20px } to { $left: 40px }", .own = "$top: auto", .shows = .{ .{ 193, 6, 7, 25 }, .{ 193, 6, 7, 30 }, .{ 193, 6, 7, 35 } } },
    .{ .groups = &.{.margin}, .frames = "from { $left: 20px } to { $left: 40px }", .own = "$top: auto", .shows = .{ .{ 0, 6, 7, 25 }, .{ 0, 6, 7, 30 }, .{ 0, 6, 7, 35 } } },
    .{ .groups = &.{.inset}, .frames = "from { $top: 8px } to { $left: 28px }", .own = "$top: auto; $right: auto", .shows = .{ .{ 8, 387, 7, 13 }, .{ 193, 382, 7, 18 }, .{ 193, 377, 7, 23 } } },
    .{ .groups = &.{.margin}, .frames = "from { $top: 8px } to { $left: 28px }", .own = "$top: auto; $right: auto", .shows = .{ .{ 8, 0, 7, 13 }, .{ 0, 0, 7, 18 }, .{ 0, 0, 7, 23 } } },
    .{ .groups = &.{.inset}, .frames = "from { $left: 20px; $top: auto } to { $left: 40px; $top: 40px }", .shows = .{ .{ 193, 6, 7, 25 }, .{ 40, 6, 7, 30 }, .{ 40, 6, 7, 35 } } },
    .{ .groups = &.{.margin}, .frames = "from { $left: 20px; $top: auto } to { $left: 40px; $top: 40px }", .shows = .{ .{ 0, 6, 7, 25 }, .{ 40, 6, 7, 30 }, .{ 40, 6, 7, 35 } } },
    .{ .groups = &.{.inset}, .frames = "from { $left: 20px; $top: auto } to { $left: 40px; $top: 40px }", .own = "animation-composition: add", .shows = .{ .{ 193, 6, 7, 33 }, .{ 45, 6, 7, 38 }, .{ 45, 6, 7, 43 } } },
    .{ .groups = &.{.margin}, .frames = "from { $left: 20px; $top: auto } to { $left: 40px; $top: 40px }", .own = "animation-composition: add", .shows = .{ .{ 0, 6, 7, 33 }, .{ 45, 6, 7, 38 }, .{ 45, 6, 7, 43 } } },
    .{ .groups = &.{ .inset, .margin }, .start = "$left: 48px; $top: auto", .shows = .{ .{ 5, 6, 7, 38 }, .{ 5, 6, 7, 28 }, .{ 5, 6, 7, 18 } } },
    .{ .groups = &.{.border_width}, .frames = "from { border-left: 20px solid black } to { border-left: 40px solid black }", .shows = .{ .{ 5, 6, 7, 25 }, .{ 5, 6, 7, 30 }, .{ 5, 6, 7, 35 } } },
    .{ .groups = &.{.border_width}, .frames = "from { border: 20px solid black; $top: 8px } to { border: 40px solid black }", .shows = .{ .{ 16, 25, 25, 25 }, .{ 24, 30, 30, 30 }, .{ 32, 35, 35, 35 } } },
    .{ .groups = &.{.border_width}, .frames = "from { border-inline: 20px solid black } to { border-inline: 40px solid black }", .shows = .{ .{ 5, 25, 7, 25 }, .{ 5, 30, 7, 30 }, .{ 5, 35, 7, 35 } } },
    .{ .groups = &.{.border_width}, .start = "border-left: 48px solid black", .shows = .{ .{ 5, 6, 7, 38 }, .{ 5, 6, 7, 28 }, .{ 5, 6, 7, 18 } } },
};

const page_sheet =
    \\.page { display: block; position: relative; width: 400px }
    \\.card { position: relative; width: 400px; height: 200px }
    \\.shown { position: absolute; box-sizing: border-box; border: 0px solid black; inset: 0px; animation: 4s linear paused }
    \\.inside { width: 100%; height: 100% }
    \\.started { transition: all 4000s linear }
    \\.mark { position: absolute; top: 11px; width: 1px; height: 1px; anchor-name: --mark }
    \\
;

test "a keyframe and a starting style set each side and each corner by itself (css-animations-1 §keyframes, css-transitions-2 §defining-before-change-style)" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var sheet: std.Io.Writer.Allocating = .init(arena);
    const out = &sheet.writer;
    try out.writeAll(page_sheet);
    var cards: std.ArrayList(Element) = .empty;
    var i: usize = 0;
    for (&cases) |*case| for (case.groups) |group| {
        try out.print("@keyframes first{d} {{ ", .{i});
        try group.write(out, case.frames);
        try out.print(" }} @keyframes second{d} {{ ", .{i});
        try group.write(out, case.second);
        try out.print(" }} .around{d} {{ {s} }} .shown{d} {{ ", .{ i, case.around, i });
        try group.write(out, "$all: 5px 6px 7px 8px; ");
        if (case.frames.len != 0) try out.print("animation-name: first{d}", .{i});
        if (case.second.len != 0) try out.print(", second{d}", .{i});
        try out.writeAll("; ");
        try group.write(out, case.own);
        try out.print(" }} @starting-style {{ .shown{d} {{ ", .{i});
        try group.write(out, case.start);
        try out.writeAll(" } }\n");
        for (1..4) |second| {
            const list = try arena.dupe(Tape.Class, &.{ .fromName("shown"), .fromName(try arena.print("shown{d}", .{i})), .fromName(try arena.print("at{d}", .{second})), .fromName(if (case.start.len != 0) "started" else "animated") });
            const shown = try arena.create(Element);
            shown.* = .{ .box = .{ .classes = list }, .children = &.{.{ .box = .{ .classes = classes(&.{"inside"}) } }} };
            const around = try arena.dupe(Tape.Class, &.{ .fromName("card"), .fromName(try arena.print("around{d}", .{i})) });
            try cards.append(arena, .{ .box = .{ .id = .index(cards.items.len), .classes = around }, .children = shown[0..1] });
        }
        i += 1;
    };
    // The specificity of `.shownN` is that of these, which go after it.
    for (1..4) |second| try out.print(".at{d} {{ animation-delay: -{d}s; transition-delay: -{d}000s }}\n", .{ second, second, second });

    var window = try examples.open(&.{ .box = .{ .id = .named("page"), .classes = classes(&.{"page"}) }, .children = cards.items }, sheet.written());
    defer window.deinit();
    // Paint rounds a border to device pixels.
    try window.resize(.{ .w = 600, .h = 300 }, 8);
    try window.frame();
    var node = examples.find(&window, .named("page")) + 1;
    for (&cases) |*case| for (case.groups) |group| for (case.shows) |wanted| {
        const shown = if (group == .radius) radiiOf(&window, node + 1) else insetOf(&window, node, node + 2);
        errdefer std.debug.print("{t}: {s} | {s} | {s} | {s}: {any} is not {any}\n", .{ group, case.frames, case.second, case.start, case.own, shown, wanted });
        for (wanted, shown) |a, b| try testing.expectApproxEqAbs(a, b, 0.13);
        node += 3;
    };
}

/// How far each side of the element `inner` lies inside that side of `outer`.
fn insetOf(window: *const TestWindow, outer: u32, inner: u32) [4]f32 {
    const rects = window.core.views.items(.tape)[0].nodes.items(.rect);
    const a = rects[outer];
    const b = rects[inner];
    return .{ b.y - a.y, a.x + a.w - b.x - b.w, a.y + a.h - b.y - b.h, b.x - a.x };
}

/// The horizontal radii of element `node`, from the top left one on.
fn radiiOf(window: *const TestWindow, node: u32) [4]f32 {
    const tape = &window.core.views.items(.tape)[0];
    const corners: Corners = .init(tape.nodes.items(.rect)[node], tape.contourOf(node) orelse .{}, tape.nodes.items(.paint)[node].radius);
    var radii: [4]f32 = undefined;
    for (&radii, corners.radii) |*radius, both| radius.* = @as([2]f32, @bitCast(both))[0];
    return radii;
}

/// One such element beside a mark 11 pixels down.
const alone: Element = .{ .box = .{ .id = .named("page"), .classes = classes(&.{"page"}) }, .children = &.{
    .{ .box = .{ .classes = classes(&.{"card"}) }, .children = &.{
        .{ .box = .{ .classes = classes(&.{"mark"}) } },
        .{ .box = .{ .classes = classes(&.{ "shown", "it" }) }, .children = &.{.{ .box = .{ .classes = classes(&.{"inside"}) } }} },
    } },
} };

/// What `shown` of the page `alone` shows of its sides.
fn shownOf(window: *const TestWindow) [4]f32 {
    const card = examples.find(window, .named("page")) + 1;
    return insetOf(window, card, card + 2);
}

/// Whether the one element of a page that `sheet` styles shows its sides at
/// `wanted`, half way through a motion of 4 seconds.
fn expectSides(sheet: []const u8, wanted: [4]f32) !void {
    const whole = try std.mem.concat(testing.allocator, u8, &.{ page_sheet, ".shown { animation: move 4s linear -2s paused }\n", sheet });
    defer testing.allocator.free(whole);
    var window = try examples.open(&alone, whole);
    defer window.deinit();
    try window.frame();
    errdefer std.debug.print("{s}\n", .{sheet});
    try testing.expectEqual(wanted, shownOf(&window));
}

// WebKitGTK moves the side all the same.
test "an important flow-relative side holds against an animation of the side that it names (css-cascade-5 §cascade-sort)" {
    const frames = "@keyframes move { from { left: 20px; right: 8px } to { left: 40px; right: 28px } }";
    try expectSides(frames ++ ".it { inset: 5px 6px 7px 8px; inset-inline-start: 9px !important }", .{ 5, 18, 7, 9 });
    try expectSides(frames ++ ".it { inset: 5px 6px 7px 8px; direction: rtl; inset-inline-start: 9px !important }", .{ 5, 9, 7, 30 });
}

test "a side that an anchor gives stays while an animation moves another, alone and under one more" {
    const anchored = ".it { inset: 5px 6px 7px 8px; top: anchor(--mark top) } ";
    try expectSides(anchored ++ "@keyframes move { from { left: 20px } to { left: 40px } }", .{ 11, 6, 7, 30 });
    try expectSides(anchored ++ ".it { animation-composition: add } @keyframes move { from { left: 20px } to { left: 40px } }", .{ 11, 6, 7, 38 });
    const two = anchored ++ "@keyframes move { from { left: 20px } to { left: 40px } } .it { animation: move 4s linear -2s paused, more 4s linear -2s paused }";
    try expectSides(two ++ "@keyframes more { from { right: 20px } to { right: 40px } }", .{ 11, 30, 7, 30 });
    try expectSides(two ++ "@keyframes more { from { inset: 20px } to { inset: 40px } }", .{ 30, 30, 30, 30 });
}

test "a flow-relative size moves the size it names, and transition-property takes the name of a side" {
    const sized = "@keyframes move { from { inline-size: 100px } to { inline-size: 60px } } .it { inset: 0 auto auto 0; width: 10px; height: 10px }";
    try expectSides(sized, .{ 0, 320, 190, 0 });
    try expectSides(sized ++ ".it { writing-mode: vertical-lr }", .{ 0, 390, 120, 0 });
    for ([_][]const u8{ "inset-inline-start", "inset-inline", "left", "INSET" }) |name| {
        const sheet = try testing.allocator.print(".it {{ animation: none; inset: 5px 6px 7px 8px; transition: {s} 4s linear -2s }} @starting-style {{ .it {{ left: 48px }} }}", .{name});
        defer testing.allocator.free(sheet);
        try expectSides(sheet, .{ 5, 6, 7, 28 });
    }
}

test "the sides of a keyframe follow the direction of the element as it changes" {
    var window = try examples.open(&alone, page_sheet ++
        \\@keyframes move { from { margin-inline-start: 20px } to { margin-inline-start: 40px } }
        \\.it { margin: 5px 6px 7px 8px; animation: move 4s linear -2s paused }
        \\.page:hover { direction: rtl }
    );
    defer window.deinit();
    for ([_]f32{ 50, 500, 50 }, [_][4]f32{ .{ 5, 30, 7, 8 }, .{ 5, 6, 7, 30 }, .{ 5, 30, 7, 8 } }) |x, wanted| {
        try window.dispatch(.{ .pointer_move = .{ .x = x, .y = 50 } });
        try window.frame();
        try testing.expectEqual(wanted, shownOf(&window));
    }
}

test "a frame of animations that move sides by themselves allocates nothing" {
    const sheet = page_sheet ++
        \\@keyframes move {
        \\  from { left: min(10%, 90px); margin-top: 4px; border-top-left-radius: 10% }
        \\  50% { top: max(10%, 4px); padding-inline-end: 9px; border-left-width: 3px }
        \\  to { left: 80px; margin-top: auto; border-bottom-left-radius: min(10%, 9px) }
        \\}
        \\@keyframes more { from { left: 3px } to { bottom: calc(10% + 2px) } }
        \\.it { inset: 5px 6px 7px 8px; top: max(4%, 3px); animation: move 1s linear infinite, more 1s linear infinite; animation-composition: replace, add }
    ;
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var window: TestWindow = try .init(failing.allocator(), testing.io, examples.Page, .{ .root = &alone }, .{ .sheet = sheet });
    defer window.deinit();
    try window.frame();
    var last = shownOf(&window);
    for (1..12) |step| {
        const before = failing;
        try window.runTimers(.fromNanoseconds(@as(i96, step) * 110 * std.time.ns_per_ms));
        try window.runFrameTimers();
        try window.frame();
        const shown = shownOf(&window);
        try testing.expect(!std.meta.eql(last, shown));
        last = shown;
        if (step < 3) continue;
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    }
}
