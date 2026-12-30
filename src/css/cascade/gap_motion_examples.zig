//! Motions of `row-gap` and `column-gap`, each by itself, in a flexbox, a grid
//! and columns. A length or a percentage moves by its computed value, and
//! `normal` jumps (css-align-3 §column-row-gap).

const std = @import("std");
const testing = std.testing;
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const TestWindow = @import("../../testing.zig").Window;
const Ui = @import("../../Ui.zig");
const examples = @import("examples.zig");
const font_size_examples = @import("font_size_examples.zig");
const stepTo = font_size_examples.stepTo;
const Element = examples.Element;
const classes = examples.classes;

/// A motion of 4 seconds and where the last of the four boxes inside its element
/// stands one, two and three seconds into it: how far right of and below the card
/// around it, and its size. WebKitGTK shows the same.
const Case = struct {
    /// The class of the element, which lays the boxes out.
    layout: []const u8,
    /// The keyframes of the element, and of an animation over it.
    frames: []const u8 = "",
    second: []const u8 = "",
    /// What its starting style declares.
    start: []const u8 = "",
    /// What its own rule declares.
    own: []const u8 = "",
    shows: [3][4]f32,
};

const cases = [_]Case{
    .{ .layout = "row", .frames = "from { gap: 2px 4px } to { gap: 10px 12px }", .own = "gap: 4px 6px", .shows = .{ .{ 36, 24, 30, 20 }, .{ 38, 26, 30, 20 }, .{ 40, 28, 30, 20 } } },
    .{ .layout = "row", .frames = "from { row-gap: 2px } to { row-gap: 10px }", .own = "gap: 4px 6px", .shows = .{ .{ 36, 24, 30, 20 }, .{ 36, 26, 30, 20 }, .{ 36, 28, 30, 20 } } },
    .{ .layout = "row", .frames = "from { column-gap: 2px } to { column-gap: 10px }", .own = "gap: 4px 6px", .shows = .{ .{ 0, 24, 30, 20 }, .{ 36, 24, 30, 20 }, .{ 38, 24, 30, 20 } } },
    .{ .layout = "row", .frames = "to { row-gap: 12px } 50% { column-gap: 8px }", .own = "gap: 4px 6px", .shows = .{ .{ 37, 26, 30, 20 }, .{ 38, 28, 30, 20 }, .{ 37, 30, 30, 20 } } },
    .{ .layout = "row", .frames = "from { gap: normal } to { gap: 12px 8px }", .own = "gap: 4px 6px", .shows = .{ .{ 0, 20, 30, 20 }, .{ 38, 32, 30, 20 }, .{ 38, 32, 30, 20 } } },
    .{ .layout = "row", .frames = "from { gap: 12px 8px } to { gap: normal }", .own = "gap: 4px 6px", .shows = .{ .{ 38, 32, 30, 20 }, .{ 0, 20, 30, 20 }, .{ 0, 20, 30, 20 } } },
    .{ .layout = "row", .frames = "to { gap: 12px 8px }", .shows = .{ .{ 0, 20, 30, 20 }, .{ 38, 32, 30, 20 }, .{ 38, 32, 30, 20 } } },
    .{ .layout = "row", .frames = "from { gap: 0 } to { gap: 12px 8px }", .shows = .{ .{ 0, 23, 30, 20 }, .{ 0, 26, 30, 20 }, .{ 36, 29, 30, 20 } } },
    .{ .layout = "row", .frames = "from { gap: 4% } to { gap: 12px 8px }", .shows = .{ .{ 0, 26, 30, 20 }, .{ 36, 28, 30, 20 }, .{ 37, 30, 30, 20 } } },
    .{ .layout = "row", .frames = "from { gap: min(10%, 8px) calc(5% + 1px) } to { gap: 12px max(10%, 4px) }", .shows = .{ .{ 37, 29, 30, 20 }, .{ 38, 30, 30, 20 }, .{ 39, 31, 30, 20 } } },
    .{ .layout = "row", .frames = "from { gap: 1em 0.6em } to { row-gap: var(--to) }", .own = "font-size: 10px; --to: 18px", .shows = .{ .{ 36, 32, 30, 20 }, .{ 0, 34, 30, 20 }, .{ 0, 36, 30, 20 } } },
    .{ .layout = "row", .frames = "from { gap: 2px 4px } to { gap: 10px 12px }", .own = "gap: 4px 6px; animation-composition: add", .shows = .{ .{ 42, 28, 30, 20 }, .{ 44, 30, 30, 20 }, .{ 46, 32, 30, 20 } } },
    .{ .layout = "row", .frames = "from { gap: 2px 4px } to { gap: 10px 12px }", .second = "from { column-gap: 1px } to { column-gap: 9px }", .own = "gap: 4px 6px; animation-composition: replace, add", .shows = .{ .{ 39, 24, 30, 20 }, .{ 43, 26, 30, 20 }, .{ 47, 28, 30, 20 } } },
    .{ .layout = "row", .frames = "from { gap: 4px } to { gap: 12px }", .own = "animation-timing-function: cubic-bezier(0.3, -3, 0.7, -3)", .shows = .{ .{ 0, 20, 30, 20 }, .{ 0, 20, 30, 20 }, .{ 0, 20, 30, 20 } } },
    .{ .layout = "row", .frames = "from { gap: 2px } to { gap: 10px }", .own = "gap: 4px 6px; row-gap: 5px !important", .shows = .{ .{ 0, 25, 30, 20 }, .{ 36, 25, 30, 20 }, .{ 38, 25, 30, 20 } } },
    .{ .layout = "row", .frames = "from { gap: inherit } to { column-gap: initial; row-gap: 8px }", .own = "gap: 4px 6px", .shows = .{ .{ 40, 37, 30, 20 }, .{ 0, 34, 30, 20 }, .{ 0, 31, 30, 20 } } },
    .{ .layout = "row", .start = "gap: 0px", .own = "gap: 12px 8px", .shows = .{ .{ 0, 23, 30, 20 }, .{ 0, 26, 30, 20 }, .{ 36, 29, 30, 20 } } },
    .{ .layout = "row", .start = "row-gap: 4px", .own = "gap: 12px 8px", .shows = .{ .{ 38, 26, 30, 20 }, .{ 38, 28, 30, 20 }, .{ 38, 30, 30, 20 } } },
    .{ .layout = "row", .start = "gap: 4px 0px", .own = "gap: 12px 8px; transition-property: column-gap", .shows = .{ .{ 0, 32, 30, 20 }, .{ 0, 32, 30, 20 }, .{ 36, 32, 30, 20 } } },
    .{ .layout = "row", .start = "gap: normal", .own = "gap: 12px 8px", .shows = .{ .{ 38, 32, 30, 20 }, .{ 38, 32, 30, 20 }, .{ 38, 32, 30, 20 } } },
    .{ .layout = "row", .start = "gap: 12px 8px", .shows = .{ .{ 0, 20, 30, 20 }, .{ 0, 20, 30, 20 }, .{ 0, 20, 30, 20 } } },
    .{ .layout = "row", .start = "gap: 4% 4px", .own = "gap: 12px max(5%, 12px)", .shows = .{ .{ 36, 26, 30, 20 }, .{ 38, 28, 30, 20 }, .{ 40, 30, 30, 20 } } },
    .{ .layout = "row", .start = "gap: normal", .own = "gap: 12px 8px; transition-behavior: allow-discrete", .shows = .{ .{ 0, 20, 30, 20 }, .{ 38, 32, 30, 20 }, .{ 38, 32, 30, 20 } } },
    .{ .layout = "row", .frames = "from { gap: 2px 4px } to { gap: 10px 12px }", .own = "zoom: 2", .shows = .{ .{ 72, 48, 60, 40 }, .{ 76, 52, 60, 40 }, .{ 80, 56, 60, 40 } } },
    .{ .layout = "column", .frames = "from { gap: 2px 4px } to { gap: 10px 12px }", .own = "gap: 4px 6px", .shows = .{ .{ 36, 24, 30, 20 }, .{ 38, 26, 30, 20 }, .{ 40, 28, 30, 20 } } },
    .{ .layout = "column", .frames = "from { row-gap: 2px } to { row-gap: 10px }", .own = "gap: 4px 6px", .shows = .{ .{ 36, 24, 30, 20 }, .{ 36, 26, 30, 20 }, .{ 36, 28, 30, 20 } } },
    .{ .layout = "column", .frames = "from { column-gap: 2px } to { column-gap: 10px }", .own = "gap: 4px 6px", .shows = .{ .{ 34, 24, 30, 20 }, .{ 36, 24, 30, 20 }, .{ 38, 24, 30, 20 } } },
    .{ .layout = "column", .frames = "to { row-gap: 12px } 50% { column-gap: 8px }", .own = "gap: 4px 6px", .shows = .{ .{ 37, 26, 30, 20 }, .{ 38, 28, 30, 20 }, .{ 37, 30, 30, 20 } } },
    .{ .layout = "column", .frames = "from { gap: normal } to { gap: 12px 8px }", .own = "gap: 4px 6px", .shows = .{ .{ 30, 0, 30, 20 }, .{ 38, 32, 30, 20 }, .{ 38, 32, 30, 20 } } },
    .{ .layout = "column", .frames = "from { gap: 12px 8px } to { gap: normal }", .own = "gap: 4px 6px", .shows = .{ .{ 38, 32, 30, 20 }, .{ 30, 0, 30, 20 }, .{ 30, 0, 30, 20 } } },
    .{ .layout = "column", .frames = "to { gap: 12px 8px }", .shows = .{ .{ 30, 0, 30, 20 }, .{ 38, 32, 30, 20 }, .{ 38, 32, 30, 20 } } },
    .{ .layout = "column", .frames = "from { gap: 0 } to { gap: 12px 8px }", .shows = .{ .{ 32, 23, 30, 20 }, .{ 34, 26, 30, 20 }, .{ 36, 29, 30, 20 } } },
    .{ .layout = "column", .frames = "from { gap: 20% 8% } to { gap: 4px 8px }", .shows = .{ .{ 41, 30, 30, 20 }, .{ 40, 28, 30, 20 }, .{ 39, 26, 30, 20 } } },
    .{ .layout = "column", .frames = "from { gap: min(20%, 8px) calc(4% + 1px) } to { gap: 12px max(10%, 4px) }", .shows = .{ .{ 39, 29, 30, 20 }, .{ 41, 30, 30, 20 }, .{ 43, 31, 30, 20 } } },
    .{ .layout = "column", .frames = "from { gap: 1em 0.6em } to { row-gap: var(--to) }", .own = "font-size: 10px; --to: 18px", .shows = .{ .{ 36, 32, 30, 20 }, .{ 30, 34, 30, 20 }, .{ 30, 36, 30, 20 } } },
    .{ .layout = "column", .frames = "from { gap: 2px 4px } to { gap: 10px 12px }", .own = "gap: 4px 6px; animation-composition: add", .shows = .{ .{ 42, 28, 30, 20 }, .{ 44, 30, 30, 20 }, .{ 46, 32, 30, 20 } } },
    .{ .layout = "column", .frames = "from { gap: 2px 4px } to { gap: 10px 12px }", .second = "from { column-gap: 1px } to { column-gap: 9px }", .own = "gap: 4px 6px; animation-composition: replace, add", .shows = .{ .{ 39, 24, 30, 20 }, .{ 43, 26, 30, 20 }, .{ 47, 28, 30, 20 } } },
    .{ .layout = "column", .frames = "from { gap: 4px } to { gap: 12px }", .own = "animation-timing-function: cubic-bezier(0.3, -3, 0.7, -3)", .shows = .{ .{ 30, 0, 30, 20 }, .{ 30, 0, 30, 20 }, .{ 30, 0, 30, 20 } } },
    .{ .layout = "column", .frames = "from { gap: 2px } to { gap: 10px }", .own = "gap: 4px 6px; row-gap: 5px !important", .shows = .{ .{ 34, 25, 30, 20 }, .{ 36, 25, 30, 20 }, .{ 38, 25, 30, 20 } } },
    .{ .layout = "column", .frames = "from { gap: inherit } to { column-gap: initial; row-gap: 8px }", .own = "gap: 4px 6px", .shows = .{ .{ 40, 37, 30, 20 }, .{ 30, 34, 30, 20 }, .{ 30, 31, 30, 20 } } },
    .{ .layout = "column", .start = "gap: 0px", .own = "gap: 12px 8px", .shows = .{ .{ 32, 23, 30, 20 }, .{ 34, 26, 30, 20 }, .{ 36, 29, 30, 20 } } },
    .{ .layout = "column", .start = "row-gap: 4px", .own = "gap: 12px 8px", .shows = .{ .{ 38, 26, 30, 20 }, .{ 38, 28, 30, 20 }, .{ 38, 30, 30, 20 } } },
    .{ .layout = "column", .start = "gap: 4px 0px", .own = "gap: 12px 8px; transition-property: column-gap", .shows = .{ .{ 32, 32, 30, 20 }, .{ 34, 32, 30, 20 }, .{ 36, 32, 30, 20 } } },
    .{ .layout = "column", .start = "gap: normal", .own = "gap: 12px 8px", .shows = .{ .{ 38, 32, 30, 20 }, .{ 38, 32, 30, 20 }, .{ 38, 32, 30, 20 } } },
    .{ .layout = "column", .start = "gap: 12px 8px", .shows = .{ .{ 30, 0, 30, 20 }, .{ 30, 0, 30, 20 }, .{ 30, 0, 30, 20 } } },
    .{ .layout = "column", .start = "gap: 20% 4px", .own = "gap: 4px max(5%, 12px)", .shows = .{ .{ 36, 30, 30, 20 }, .{ 38, 28, 30, 20 }, .{ 40, 26, 30, 20 } } },
    .{ .layout = "column", .start = "gap: normal", .own = "gap: 12px 8px; transition-behavior: allow-discrete", .shows = .{ .{ 30, 0, 30, 20 }, .{ 38, 32, 30, 20 }, .{ 38, 32, 30, 20 } } },
    .{ .layout = "column", .frames = "from { gap: 2px 4px } to { gap: 10px 12px }", .own = "zoom: 2", .shows = .{ .{ 72, 48, 60, 40 }, .{ 76, 52, 60, 40 }, .{ 80, 56, 60, 40 } } },
    .{ .layout = "grid", .frames = "from { gap: 2px 4px } to { gap: 10px 12px }", .own = "gap: 4px 6px", .shows = .{ .{ 36, 24, 30, 20 }, .{ 38, 26, 30, 20 }, .{ 40, 28, 30, 20 } } },
    .{ .layout = "grid", .frames = "from { row-gap: 2px } to { row-gap: 10px }", .own = "gap: 4px 6px", .shows = .{ .{ 36, 24, 30, 20 }, .{ 36, 26, 30, 20 }, .{ 36, 28, 30, 20 } } },
    .{ .layout = "grid", .frames = "from { column-gap: 2px } to { column-gap: 10px }", .own = "gap: 4px 6px", .shows = .{ .{ 34, 24, 30, 20 }, .{ 36, 24, 30, 20 }, .{ 38, 24, 30, 20 } } },
    .{ .layout = "grid", .frames = "to { row-gap: 12px } 50% { column-gap: 8px }", .own = "gap: 4px 6px", .shows = .{ .{ 37, 26, 30, 20 }, .{ 38, 28, 30, 20 }, .{ 37, 30, 30, 20 } } },
    .{ .layout = "grid", .frames = "from { gap: normal } to { gap: 12px 8px }", .own = "gap: 4px 6px", .shows = .{ .{ 30, 20, 30, 20 }, .{ 38, 32, 30, 20 }, .{ 38, 32, 30, 20 } } },
    .{ .layout = "grid", .frames = "from { gap: 12px 8px } to { gap: normal }", .own = "gap: 4px 6px", .shows = .{ .{ 38, 32, 30, 20 }, .{ 30, 20, 30, 20 }, .{ 30, 20, 30, 20 } } },
    .{ .layout = "grid", .frames = "to { gap: 12px 8px }", .shows = .{ .{ 30, 20, 30, 20 }, .{ 38, 32, 30, 20 }, .{ 38, 32, 30, 20 } } },
    .{ .layout = "grid", .frames = "from { gap: 0 } to { gap: 12px 8px }", .shows = .{ .{ 32, 23, 30, 20 }, .{ 34, 26, 30, 20 }, .{ 36, 29, 30, 20 } } },
    .{ .layout = "grid", .frames = "from { gap: 4% } to { gap: 12px 8px }", .shows = .{ .{ 35, 26, 30, 20 }, .{ 36, 28, 30, 20 }, .{ 37, 30, 30, 20 } } },
    .{ .layout = "grid", .frames = "from { gap: min(10%, 8px) calc(5% + 1px) } to { gap: 12px max(10%, 4px) }", .shows = .{ .{ 37, 29, 30, 20 }, .{ 38, 30, 30, 20 }, .{ 39, 31, 30, 20 } } },
    .{ .layout = "grid", .frames = "from { gap: 1em 0.6em } to { row-gap: var(--to) }", .own = "font-size: 10px; --to: 18px", .shows = .{ .{ 36, 32, 30, 20 }, .{ 30, 34, 30, 20 }, .{ 30, 36, 30, 20 } } },
    .{ .layout = "grid", .frames = "from { gap: 2px 4px } to { gap: 10px 12px }", .own = "gap: 4px 6px; animation-composition: add", .shows = .{ .{ 42, 28, 30, 20 }, .{ 44, 30, 30, 20 }, .{ 46, 32, 30, 20 } } },
    .{ .layout = "grid", .frames = "from { gap: 2px 4px } to { gap: 10px 12px }", .second = "from { column-gap: 1px } to { column-gap: 9px }", .own = "gap: 4px 6px; animation-composition: replace, add", .shows = .{ .{ 39, 24, 30, 20 }, .{ 43, 26, 30, 20 }, .{ 47, 28, 30, 20 } } },
    .{ .layout = "grid", .frames = "from { gap: 4px } to { gap: 12px }", .own = "animation-timing-function: cubic-bezier(0.3, -3, 0.7, -3)", .shows = .{ .{ 30, 20, 30, 20 }, .{ 30, 20, 30, 20 }, .{ 30, 20, 30, 20 } } },
    .{ .layout = "grid", .frames = "from { gap: 2px } to { gap: 10px }", .own = "gap: 4px 6px; row-gap: 5px !important", .shows = .{ .{ 34, 25, 30, 20 }, .{ 36, 25, 30, 20 }, .{ 38, 25, 30, 20 } } },
    .{ .layout = "grid", .frames = "from { gap: inherit } to { column-gap: initial; row-gap: 8px }", .own = "gap: 4px 6px", .shows = .{ .{ 40, 37, 30, 20 }, .{ 30, 34, 30, 20 }, .{ 30, 31, 30, 20 } } },
    .{ .layout = "grid", .start = "gap: 0px", .own = "gap: 12px 8px", .shows = .{ .{ 32, 23, 30, 20 }, .{ 34, 26, 30, 20 }, .{ 36, 29, 30, 20 } } },
    .{ .layout = "grid", .start = "row-gap: 4px", .own = "gap: 12px 8px", .shows = .{ .{ 38, 26, 30, 20 }, .{ 38, 28, 30, 20 }, .{ 38, 30, 30, 20 } } },
    .{ .layout = "grid", .start = "gap: 4px 0px", .own = "gap: 12px 8px; transition-property: column-gap", .shows = .{ .{ 32, 32, 30, 20 }, .{ 34, 32, 30, 20 }, .{ 36, 32, 30, 20 } } },
    .{ .layout = "grid", .start = "gap: normal", .own = "gap: 12px 8px", .shows = .{ .{ 38, 32, 30, 20 }, .{ 38, 32, 30, 20 }, .{ 38, 32, 30, 20 } } },
    .{ .layout = "grid", .start = "gap: 12px 8px", .shows = .{ .{ 30, 20, 30, 20 }, .{ 30, 20, 30, 20 }, .{ 30, 20, 30, 20 } } },
    .{ .layout = "grid", .start = "gap: 4% 4px", .own = "gap: 12px max(5%, 12px)", .shows = .{ .{ 36, 26, 30, 20 }, .{ 38, 28, 30, 20 }, .{ 40, 30, 30, 20 } } },
    .{ .layout = "grid", .start = "gap: normal", .own = "gap: 12px 8px; transition-behavior: allow-discrete", .shows = .{ .{ 30, 20, 30, 20 }, .{ 38, 32, 30, 20 }, .{ 38, 32, 30, 20 } } },
    .{ .layout = "grid", .frames = "from { gap: 2px 4px } to { gap: 10px 12px }", .own = "zoom: 2", .shows = .{ .{ 72, 48, 60, 40 }, .{ 76, 52, 60, 40 }, .{ 80, 56, 60, 40 } } },
    .{ .layout = "columns", .frames = "from { gap: 2px 4px } to { gap: 10px 12px }", .own = "gap: 4px 6px", .shows = .{ .{ 53, 20, 30, 20 }, .{ 54, 20, 30, 20 }, .{ 55, 20, 30, 20 } } },
    .{ .layout = "columns", .frames = "from { row-gap: 2px } to { row-gap: 10px }", .own = "gap: 4px 6px", .shows = .{ .{ 53, 20, 30, 20 }, .{ 53, 20, 30, 20 }, .{ 53, 20, 30, 20 } } },
    .{ .layout = "columns", .frames = "from { column-gap: 2px } to { column-gap: 10px }", .own = "gap: 4px 6px", .shows = .{ .{ 52, 20, 30, 20 }, .{ 53, 20, 30, 20 }, .{ 54, 20, 30, 20 } } },
    .{ .layout = "columns", .frames = "to { row-gap: 12px } 50% { column-gap: 10px }", .own = "gap: 4px 6px", .shows = .{ .{ 54, 20, 30, 20 }, .{ 55, 20, 30, 20 }, .{ 54, 20, 30, 20 } } },
    .{ .layout = "columns", .frames = "from { gap: normal } to { gap: 12px 8px }", .own = "gap: 4px 6px", .shows = .{ .{ 55, 20, 30, 20 }, .{ 54, 20, 30, 20 }, .{ 54, 20, 30, 20 } } },
    .{ .layout = "columns", .frames = "from { gap: 12px 8px } to { gap: normal }", .own = "gap: 4px 6px", .shows = .{ .{ 54, 20, 30, 20 }, .{ 55, 20, 30, 20 }, .{ 55, 20, 30, 20 } } },
    .{ .layout = "columns", .frames = "to { gap: 12px 8px }", .shows = .{ .{ 55, 20, 30, 20 }, .{ 54, 20, 30, 20 }, .{ 54, 20, 30, 20 } } },
    .{ .layout = "columns", .frames = "from { gap: 0 } to { gap: 12px 8px }", .shows = .{ .{ 51, 20, 30, 20 }, .{ 52, 20, 30, 20 }, .{ 53, 20, 30, 20 } } },
    .{ .layout = "columns", .frames = "from { gap: 16% } to { gap: 12px 8px }", .shows = .{ .{ 57, 20, 30, 20 }, .{ 56, 20, 30, 20 }, .{ 55, 20, 30, 20 } } },
    .{ .layout = "columns", .frames = "from { gap: min(10%, 8px) calc(5% + 1px) } to { gap: 12px max(14%, 4px) }", .shows = .{ .{ 54, 20, 30, 20 }, .{ 55, 20, 30, 20 }, .{ 56, 20, 30, 20 } } },
    .{ .layout = "columns", .frames = "from { gap: 1em 0.6em } to { row-gap: var(--to) }", .own = "font-size: 10px; --to: 18px", .shows = .{ .{ 53, 20, 30, 20 }, .{ 55, 20, 30, 20 }, .{ 55, 20, 30, 20 } } },
    .{ .layout = "columns", .frames = "from { gap: 2px 4px } to { gap: 10px 12px }", .own = "gap: 4px 6px; animation-composition: add", .shows = .{ .{ 56, 20, 30, 20 }, .{ 57, 20, 30, 20 }, .{ 58, 20, 30, 20 } } },
    .{ .layout = "columns", .frames = "from { gap: 2px 4px } to { gap: 10px 12px }", .second = "from { column-gap: 2px } to { column-gap: 10px }", .own = "gap: 4px 6px; animation-composition: replace, add", .shows = .{ .{ 55, 20, 30, 20 }, .{ 57, 20, 30, 20 }, .{ 59, 20, 30, 20 } } },
    .{ .layout = "columns", .frames = "from { gap: 4px } to { gap: 12px }", .own = "animation-timing-function: cubic-bezier(0.3, -3, 0.7, -3)", .shows = .{ .{ 50, 20, 30, 20 }, .{ 50, 20, 30, 20 }, .{ 50, 20, 30, 20 } } },
    .{ .layout = "columns", .frames = "from { gap: 2px } to { gap: 10px }", .own = "gap: 4px 6px; row-gap: 5px !important", .shows = .{ .{ 52, 20, 30, 20 }, .{ 53, 20, 30, 20 }, .{ 54, 20, 30, 20 } } },
    .{ .layout = "columns", .frames = "from { gap: inherit } to { column-gap: initial; row-gap: 8px }", .own = "gap: 4px 6px", .shows = .{ .{ 55, 20, 30, 20 }, .{ 55, 20, 30, 20 }, .{ 55, 20, 30, 20 } } },
    .{ .layout = "columns", .start = "gap: 0px", .own = "gap: 12px 8px", .shows = .{ .{ 51, 20, 30, 20 }, .{ 52, 20, 30, 20 }, .{ 53, 20, 30, 20 } } },
    .{ .layout = "columns", .start = "row-gap: 4px", .own = "gap: 12px 8px", .shows = .{ .{ 54, 20, 30, 20 }, .{ 54, 20, 30, 20 }, .{ 54, 20, 30, 20 } } },
    .{ .layout = "columns", .start = "gap: 4px 0px", .own = "gap: 12px 8px; transition-property: column-gap", .shows = .{ .{ 51, 20, 30, 20 }, .{ 52, 20, 30, 20 }, .{ 53, 20, 30, 20 } } },
    .{ .layout = "columns", .start = "gap: normal", .own = "gap: 12px 8px", .shows = .{ .{ 54, 20, 30, 20 }, .{ 54, 20, 30, 20 }, .{ 54, 20, 30, 20 } } },
    .{ .layout = "columns", .start = "gap: 12px 8px", .shows = .{ .{ 55, 20, 30, 20 }, .{ 55, 20, 30, 20 }, .{ 55, 20, 30, 20 } } },
    .{ .layout = "columns", .start = "gap: 4% 4px", .own = "gap: 12px max(5%, 12px)", .shows = .{ .{ 53, 20, 30, 20 }, .{ 54, 20, 30, 20 }, .{ 55, 20, 30, 20 } } },
    .{ .layout = "columns", .start = "gap: normal", .own = "gap: 12px 8px; transition-behavior: allow-discrete", .shows = .{ .{ 55, 20, 30, 20 }, .{ 54, 20, 30, 20 }, .{ 54, 20, 30, 20 } } },
    .{ .layout = "columns", .frames = "from { gap: 2px 4px } to { gap: 10px 12px }", .own = "zoom: 2", .shows = .{ .{ 106, 40, 60, 40 }, .{ 108, 40, 60, 40 }, .{ 110, 40, 60, 40 } } },
};

const page_sheet =
    \\.page { display: block; position: relative; width: 400px }
    \\.card { position: relative; width: 400px; height: 200px; gap: 20px 10px }
    \\.shown { position: absolute; left: 0; top: 0; animation: 4s linear paused }
    \\.row { display: flex; flex-direction: row; flex-wrap: wrap; align-content: start; width: 100px; height: 100px }
    \\.column { display: flex; flex-direction: column; flex-wrap: wrap; align-content: start; width: 150px; height: 60px }
    \\.grid { display: grid; grid-template-columns: 30px 30px; grid-auto-rows: 20px; width: 100px; height: 100px }
    \\.columns { display: block; columns: 2; column-fill: auto; width: 100px; height: 40px; font-size: 10px }
    \\.inside { display: block; width: 30px; height: 20px; flex: none }
    \\.started { transition: all 4000s linear }
    \\
;

test "row-gap and column-gap each move by their computed values, and jump to and from normal, in keyframes and from a starting style (css-align-3 §column-row-gap)" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var sheet: std.Io.Writer.Allocating = .init(arena);
    const out = &sheet.writer;
    try out.writeAll(page_sheet);
    var cards: std.ArrayList(Element) = .empty;
    for (&cases, 0..) |*case, i| {
        try out.print("@keyframes first{d} {{ {s} }} @keyframes second{d} {{ {s} }} ", .{ i, case.frames, i, case.second });
        try out.print(".shown{d} {{ ", .{i});
        if (case.frames.len != 0) try out.print("animation-name: first{d}", .{i});
        if (case.second.len != 0) try out.print(", second{d}", .{i});
        try out.print("; {s} }} @starting-style {{ .shown{d} {{ {s} }} }}\n", .{ case.own, i, case.start });
        for (1..4) |second| {
            const list = try arena.dupe(Tape.Class, &.{ .fromName("shown"), .fromName(case.layout), .fromName(try arena.print("shown{d}", .{i})), .fromName(try arena.print("at{d}", .{second})), .fromName(if (case.start.len != 0) "started" else "animated") });
            const shown = try arena.create(Element);
            shown.* = .{ .box = .{ .classes = list }, .children = &@as([4]Element, @splat(.{ .box = .{ .classes = classes(&.{"inside"}) } })) };
            try cards.append(arena, .{ .box = .{ .id = .index(cards.items.len), .classes = classes(&.{"card"}) }, .children = shown[0..1] });
        }
    }
    for (1..4) |second| try out.print(".at{d} {{ animation-delay: -{d}s; transition-delay: -{d}000s }}\n", .{ second, second, second });

    var window = try examples.open(&.{ .box = .{ .id = .named("page"), .classes = classes(&.{"page"}) }, .children = cards.items }, sheet.written());
    defer window.deinit();
    var node = examples.find(&window, .named("page")) + 1;
    for (&cases) |*case| for (case.shows) |wanted| {
        const rects = window.core.views.items(.tape)[0].nodes.items(.rect);
        const around = rects[node];
        const last = rects[node + 5];
        const shown = [4]f32{ last.x - around.x, last.y - around.y, last.w, last.h };
        errdefer std.debug.print("{s}: {s} | {s} | {s} | {s}: {any} is not {any}\n", .{ case.layout, case.frames, case.second, case.start, case.own, shown, wanted });
        for (wanted, shown) |a, b| try testing.expectApproxEqAbs(a, b, 0.06);
        node += 6;
    };
}

/// A box of class `card` with four of class `inside`, which the props turn on.
const Boxes = struct {
    pub const Props = struct { is_on: *const bool };

    pub fn render(_: *Boxes, ui: *Ui, props: Props) !void {
        const card = ui.open(.{ .id = .named("card"), .classes = if (props.is_on.*) classes(&.{ "card", "on" }) else classes(&.{"card"}) });
        defer ui.close(card);
        for (0..4) |i| ui.close(ui.open(.{ .id = .index(i), .classes = classes(&.{"inside"}) }));
    }

    /// Where the last box of `window` stands in the card.
    fn lastOf(window: *const TestWindow) [2]f32 {
        const rects = window.core.views.items(.tape)[0].nodes.items(.rect);
        const card = examples.find(window, .named("card"));
        return .{ rects[card + 4].x - rects[card].x, rects[card + 4].y - rects[card].y };
    }
};

/// The sheets of a card that lays its boxes out in each way, whose gaps move in
/// a second, and where the last box stands before that and after it.
const layouts = [_]struct { []const u8, [2]f32, [2]f32 }{
    .{ "display: flex; flex-direction: row; flex-wrap: wrap; align-content: start; width: 100px; height: 100px", .{ 38, 24 }, .{ 46, 32 } },
    .{ "display: flex; flex-direction: column; flex-wrap: wrap; align-content: start; width: 150px; height: 60px", .{ 38, 24 }, .{ 46, 32 } },
    .{ "display: grid; grid-template-columns: 30px 30px; grid-auto-rows: 20px; width: 100px; height: 100px", .{ 38, 24 }, .{ 46, 32 } },
    .{ "display: block; columns: 2; column-fill: auto; width: 100px; height: 40px", .{ 54, 20 }, .{ 58, 20 } },
};

const boxes_sheet =
    \\.card { gap: 4px 8px; transition: gap 1s linear }
    \\.card:hover { background: red }
    \\.on { gap: 12px 16px }
    \\.inside { display: block; width: 30px; height: 20px; flex: none }
    \\
;

test "a transition of a gap runs no body, goes on across a restyle, and leaves the element its own" {
    for (layouts) |layout| {
        const own, const before, const after = layout;
        errdefer std.debug.print("{s}\n", .{own});
        const sheet = try testing.allocator.print("{s}.card {{ {s} }}", .{ boxes_sheet, own });
        defer testing.allocator.free(sheet);
        var is_on = false;
        var window: TestWindow = try .init(testing.allocator, testing.io, Boxes, .{ .is_on = &is_on }, .{ .sheet = sheet });
        defer window.deinit();
        try window.frame();
        try testing.expectEqual(before, Boxes.lastOf(&window));
        const table = &window.core.scene.animations;
        for ([_]bool{ true, false, true }, 0..) |to, turn| {
            is_on = to;
            window.invalidate();
            try window.frame();
            const from, const end = if (to) .{ before, after } else .{ after, before };
            for (0..5) |quarter| {
                try stepTo(&window, @as(i96, @intCast(turn)) * 2000 + @as(i96, @intCast(quarter)) * 250);
                try testing.expectEqual(0, window.core.stats.views_rendered);
                const share = @as(f32, @floatFromInt(quarter)) / 4;
                const shown = Boxes.lastOf(&window);
                for (from, end, shown) |a, b, now| try testing.expectApproxEqAbs(a + (b - a) * share, now, 0.51);
                // A restyle half way sweeps the templates that no element has.
                window.core.styles.?.rules.templates.limit = 0;
                try window.dispatch(.{ .pointer_move = .{ .x = if (quarter % 2 == 0) 5 else 500, .y = 5 } });
                try window.frame();
                try testing.expectEqual(shown, Boxes.lastOf(&window));
            }
            const tape = &window.core.views.items(.tape)[0];
            for (tape.grids.items) |record| for (table.stored.values()) |stored| try testing.expect(record.template != stored.template);
            try stepTo(&window, @as(i96, @intCast(turn + 1)) * 2000);
        }
    }
}

test "a gap that a hover changes moves from what the element has, and a gap of normal jumps unless it may flip" {
    for ([_]struct { []const u8, []const u8, [3]f32 }{
        .{ "gap: 0", "", .{ 32, 34, 36 } },
        .{ "", "", .{ 38, 38, 38 } },
        .{ "gap: normal", "transition-behavior: allow-discrete", .{ 30, 38, 38 } },
    }) |case| {
        for ([_][]const u8{ layouts[0][0], layouts[2][0] }) |own| {
            const sheet = try testing.allocator.print(
                \\.card {{ {s}; {s}; transition: gap 1s linear; {s} }} .card:hover {{ gap: 8px }}
                \\.inside {{ display: block; width: 30px; height: 20px; flex: none }}
            , .{ own, case[0], case[1] });
            defer testing.allocator.free(sheet);
            errdefer std.debug.print("{s}\n", .{sheet});
            const is_on = false;
            var window: TestWindow = try .init(testing.allocator, testing.io, Boxes, .{ .is_on = &is_on }, .{ .sheet = sheet });
            defer window.deinit();
            try window.frame();
            try window.dispatch(.{ .pointer_move = .{ .x = 5, .y = 5 } });
            try window.frame();
            for (case[2], 1..) |wanted, quarter| {
                try stepTo(&window, @as(i96, @intCast(quarter)) * 250);
                try testing.expectEqual(0, window.core.stats.views_rendered);
                try testing.expectApproxEqAbs(wanted, examples.rect(&window, .index(1)).x, 0.01);
                // The gap between the lines, which are 20 pixels high, is the same.
                try testing.expectApproxEqAbs(wanted - 10, Boxes.lastOf(&window)[1], 0.01);
            }
        }
    }
}

test "a frame that moves gaps allocates nothing" {
    for (layouts) |layout| {
        const sheet = try testing.allocator.print(
            \\{s}
            \\@keyframes sway {{ from {{ gap: min(10%, 9px) 4px }} to {{ row-gap: 10%; column-gap: calc(1em + 2%) }} }}
            \\.card {{ {s}; animation: sway 300ms linear infinite alternate, sway 170ms linear infinite; animation-composition: replace, add }}
        , .{ boxes_sheet, layout[0] });
        defer testing.allocator.free(sheet);
        errdefer std.debug.print("{s}\n", .{layout[0]});
        var failing: testing.FailingAllocator = .init(testing.allocator, .{});
        var is_on = false;
        var window: TestWindow = try .init(failing.allocator(), testing.io, Boxes, .{ .is_on = &is_on }, .{ .sheet = sheet });
        defer window.deinit();
        try window.frame();
        is_on = true;
        window.invalidate();
        try window.frame();
        for (1..9) |tenth| {
            const before = failing;
            try stepTo(&window, @as(i96, tenth) * 100);
            if (tenth < 3) continue;
            try testing.expectEqual(before.allocations, failing.allocations);
            try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
        }
    }
}

/// Two boxes in a row that its body moves apart from a gap of zero, and two that
/// keyframes of its own do.
const Plain = struct {
    pub const Props = struct { is_on: *const bool };

    const apart: style.Transition = .{ .properties = .initOne(.column_gap), .timing = .{ .eased = .{ .duration = .fromSeconds(1), .easing = .linear } } };
    const sway: style.Animation = .{
        .keyframes = &.{ .frames = &.{ .{ .offset = 0, .column_gap = @as(?style.paint.AnyDistance, .pixels(0)) }, .{ .offset = 1, .column_gap = @as(?style.paint.AnyDistance, .pixels(8)) } } },
        .duration = .fromSeconds(1),
        .easing = .linear,
    };

    pub fn render(_: *Plain, ui: *Ui, props: Props) !void {
        const page = ui.open(.{});
        defer ui.close(page);
        for (0..2) |i| {
            const row = ui.open(.{
                .id = .index(i),
                .direction = .row,
                .gap = if (i == 0 and props.is_on.*) 8 else 0,
                .transition = if (i == 0) &apart else null,
                .animation = if (i == 1) &sway else null,
            });
            defer ui.close(row);
            for (0..2) |_| ui.close(ui.open(.{ .width = .{ .fixed = 30 }, .height = .{ .fixed = 20 } }));
        }
    }
};

test "a gap of zero that a body declares moves as a length" {
    for ([_][]const u8{ "", ".other { gap: 4px }" }) |sheet| {
        var is_on = false;
        var window: TestWindow = try .init(testing.allocator, testing.io, Plain, .{ .is_on = &is_on }, .{ .sheet = sheet });
        defer window.deinit();
        try window.frame();
        is_on = true;
        window.invalidate();
        try window.frame();
        for (1..4) |quarter| {
            try stepTo(&window, @as(i96, @intCast(quarter)) * 250);
            const rects = window.core.views.items(.tape)[0].nodes.items(.rect);
            for (0..2) |i| try testing.expectEqual(30 + 2 * @as(f32, @floatFromInt(quarter)), rects[examples.find(&window, .index(i)) + 2].x);
        }
    }
}

test "a transition moves a gap of zero that the element had, in each direction and layout, whether or not it had the transition before" {
    for (layouts) |layout| for ([_][]const u8{ ".card { transition: gap 1s linear } .on { gap: 16px 8px }", ".on { gap: 16px 8px; transition: gap 1s linear }" }) |moves| {
        const parts = .{ layout[0], ".inside { display: block; width: 30px; height: 20px; flex: none }" };
        const sheet = try testing.allocator.print(".card {{ {s}; gap: 0 }} {s} {s}", parts ++ .{moves});
        defer testing.allocator.free(sheet);
        errdefer std.debug.print("{s}\n", .{sheet});
        var is_on = false;
        var window: TestWindow = try .init(testing.allocator, testing.io, Boxes, .{ .is_on = &is_on }, .{ .sheet = sheet });
        defer window.deinit();
        try window.frame();
        window.core.allowKeep(0);
        is_on = true;
        window.invalidate();
        try window.frame();
        for ([_]struct { i96, []const u8 }{ .{ 0, "0" }, .{ 500, "8px 4px" }, .{ 1000, "16px 8px" } }) |at| {
            try stepTo(&window, at[0]);
            const still_sheet = try testing.allocator.print(".card {{ {s}; gap: {s} }} {s}", .{ parts[0], at[1], parts[1] });
            defer testing.allocator.free(still_sheet);
            var still: TestWindow = try .init(testing.allocator, testing.io, Boxes, .{ .is_on = &is_on }, .{ .sheet = still_sheet });
            defer still.deinit();
            try still.frame();
            try testing.expectEqual(Boxes.lastOf(&still), Boxes.lastOf(&window));
        }
    };
}

test "a gap of zero between columns stays zero where a hover turns the flow of the box and moves what it changes" {
    for ([_][2][]const u8{ .{ "row", "column" }, .{ "column", "row" } }) |flow| {
        var buffer: [512]u8 = undefined;
        const sheet = try std.mem.print(&buffer,
            \\.card {{ display: block; columns: 2; column-gap: 0; column-fill: auto; width: 100px; height: 40px; flex-direction: {s} }}
            \\.card:hover {{ flex-direction: {s}; transition: all 1s linear }}
            \\.inside {{ display: block; width: 30px; height: 20px }}
        , .{ flow[0], flow[1] });
        errdefer std.debug.print("{s}\n", .{sheet});
        const is_on = false;
        var window: TestWindow = try .init(testing.allocator, testing.io, Boxes, .{ .is_on = &is_on }, .{ .sheet = sheet });
        defer window.deinit();
        try window.frame();
        try testing.expectEqual([2]f32{ 50, 20 }, Boxes.lastOf(&window));
        try window.dispatch(.{ .pointer_move = .{ .x = 5, .y = 5 } });
        try window.frame();
        for (0..3) |quarter| {
            try testing.expectEqual([2]f32{ 50, 20 }, Boxes.lastOf(&window));
            try stepTo(&window, @as(i96, @intCast(quarter + 1)) * 250);
        }
    }
}
