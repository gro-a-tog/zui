//! Tests of the inline boxes with no text at the end of a line that wraps.

const std = @import("std");
const testing = std.testing;
const Core = @import("../Window.zig");
const Rect = @import("../geometry.zig").Rect;
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const TestWindow = @import("../testing.zig").Window;
const Ui = @import("../Ui.zig");

/// `raise` lifts the box declared last by as many logical pixels.
const Piece = union(enum) { text: []const u8, open: style.Box, close, raise: f32 };

const empty: style.Box = .{ .display = .@"inline" };

fn padded(left: f32) style.Box {
    return .{ .display = .@"inline", .padding = .{ .left = left } };
}

/// Draws `pieces` in a paragraph 40 logical pixels wide, which holds five of
/// the glyphs 8 wide that the testing stack makes on lines 16 high.
const Page = struct {
    pub const Props = struct { pieces: *const []const Piece };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .display = .block, .width = .{ .fixed = 40 } });
        defer ui.close(page);
        ui.styleText(.{ .size = 16 });
        const p = ui.openParagraph(.{ .display = .block, .classes = &.{.fromName("text")} }, .{});
        defer ui.closeParagraph(p);
        var opened: [4]Tape.Node = undefined;
        var depth: usize = 0;
        for (props.pieces.*) |piece| switch (piece) {
            .text => |text| ui.write(text, .{}),
            .open => |box| {
                opened[depth] = ui.open(box);
                depth += 1;
            },
            .close => {
                depth -= 1;
                ui.close(opened[depth]);
            },
            .raise => |length| ui.alignInline(.length(length)),
        };
    }
};

const Fragment = struct { u32, Rect };

const Options = struct { is_right_to_left: bool = false };

fn expectFragments(options: Options, pieces: []const Piece, expected: []const Fragment) !void {
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{ .pieces = &pieces }, .{ .sheet = if (options.is_right_to_left) ".text { direction: rtl }" else "" });
    defer window.deinit();
    try window.frame();
    const kept = &window.core.tapeOf(Core.root).paragraphScratch().?.kept.items[0];
    const fragments = kept.lines.fragments.items;
    errdefer for (fragments) |fragment| std.debug.print("{d}: {d} {d} {d} {d}\n", .{ fragment.box, fragment.rect.x, fragment.rect.y, fragment.rect.w, fragment.rect.h });
    try testing.expectEqual(expected.len, fragments.len);
    for (expected, fragments) |wanted, fragment| try testing.expectEqual(wanted, Fragment{ fragment.box, fragment.rect });
}

test "a box with no text before a soft wrap stays on the line it ends, and takes no box around it to the next" {
    // The room of the space before it goes at the end of the line.
    const end: Rect = .{ .x = 32, .w = 0, .h = 16 };
    const link: Fragment = .{ 1, .{ .w = 32, .h = 16 } };
    try expectFragments(.{}, &.{ .{ .open = empty }, .{ .text = "aaaa " }, .{ .open = empty }, .close, .close, .{ .text = "bbbb" } }, &.{ link, .{ 2, end } });
    try expectFragments(.{}, &.{ .{ .text = "aaaa " }, .{ .open = empty }, .close, .{ .text = "bbbb" } }, &.{.{ 1, end }});
    try expectFragments(.{}, &.{ .{ .open = empty }, .{ .text = "aaaa " }, .{ .open = empty }, .{ .open = empty }, .close, .close, .close, .{ .text = "bbbb" } }, &.{ link, .{ 2, end }, .{ 3, end } });
    try expectFragments(.{}, &.{ .{ .open = empty }, .{ .text = "aaaa " }, .{ .open = empty }, .close, .{ .text = "bbbb" }, .close }, &.{
        link, .{ 2, end }, .{ 1, .{ .y = 16, .w = 32, .h = 16 } },
    });
    // A break with no space at it.
    try expectFragments(.{}, &.{ .{ .open = empty }, .{ .text = "aaaa-" }, .{ .open = empty }, .close, .close, .{ .text = "bbbb" } }, &.{
        .{ 1, .{ .w = 40, .h = 16 } }, .{ 2, .{ .x = 40, .w = 0, .h = 16 } },
    });
}

test "a box with no text goes to the next line with a box around it that starts there" {
    const next: Fragment = .{ 1, .{ .y = 16, .w = 32, .h = 16 } };
    try expectFragments(.{}, &.{ .{ .text = "aaaa " }, .{ .open = empty }, .{ .open = empty }, .close, .{ .text = "bbbb" }, .close }, &.{ next, .{ 2, .{ .y = 16, .w = 0, .h = 16 } } });
    // One before that box stays, and one after a forced break is on the next.
    try expectFragments(.{}, &.{ .{ .text = "aaaa " }, .{ .open = empty }, .close, .{ .open = empty }, .{ .text = "bbbb" }, .close }, &.{
        .{ 1, .{ .x = 32, .w = 0, .h = 16 } }, .{ 2, .{ .y = 16, .w = 32, .h = 16 } },
    });
    try expectFragments(.{}, &.{ .{ .text = "aaaa\n" }, .{ .open = empty }, .close, .{ .text = "bbbb" } }, &.{.{ 1, .{ .y = 16, .w = 0, .h = 16 } }});
}

test "the edges of a box with no text before a soft wrap take their room on the line it ends" {
    try expectFragments(.{}, &.{ .{ .open = empty }, .{ .text = "aaa " }, .{ .open = padded(2) }, .close, .close, .{ .text = "bbbb" } }, &.{
        .{ 1, .{ .w = 26, .h = 16 } }, .{ 2, .{ .x = 24, .w = 2, .h = 16 } },
    });
    // The text after it starts at the edge of the next line.
    try expectFragments(.{}, &.{ .{ .open = empty }, .{ .text = "aaa " }, .{ .open = padded(2) }, .close, .{ .text = "bbbb" }, .close }, &.{
        .{ 1, .{ .w = 26, .h = 16 } }, .{ 2, .{ .x = 24, .w = 2, .h = 16 } }, .{ 1, .{ .y = 16, .w = 32, .h = 16 } },
    });
}

test "a box with no text before a soft wrap counts in the height of the line it ends" {
    try expectFragments(.{}, &.{ .{ .text = "aaa " }, .{ .open = empty }, .close, .{ .raise = 8 }, .{ .open = empty }, .{ .text = "bbbb" }, .close }, &.{
        .{ 1, .{ .x = 24, .w = 0, .h = 16 } }, .{ 2, .{ .y = 24, .w = 32, .h = 16 } },
    });
}

test "the edge of a box with no text before a soft wrap widens the box around it on a line that is reordered" {
    const pieces: []const Piece = &.{ .{ .open = empty }, .{ .text = "\u{5d0}\u{5d0}\u{5d0} " }, .{ .open = padded(2) }, .close, .close, .{ .text = "\u{5d1}\u{5d1}\u{5d1}\u{5d1}" } };
    try expectFragments(.{ .is_right_to_left = true }, pieces, &.{
        .{ 1, .{ .x = 14, .w = 26, .h = 16 } }, .{ 2, .{ .x = 14, .w = 2, .h = 16 } },
    });
    try expectFragments(.{}, pieces, &.{
        .{ 1, .{ .w = 26, .h = 16 } }, .{ 2, .{ .x = 24, .w = 2, .h = 16 } },
    });
}

const out: style.Box = .{ .display = .@"inline", .position = .absolute, .width = .{ .fixed = 6 }, .height = .{ .fixed = 6 } };

/// Expects the box out of flow that `pieces` declare at `x` and `y`.
fn expectOut(options: Options, pieces: []const Piece, x: f32, y: f32) !void {
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{ .pieces = &pieces }, .{ .sheet = if (options.is_right_to_left) ".text { direction: rtl }" else "" });
    defer window.deinit();
    try window.frame();
    const tape = window.core.tapeOf(Core.root);
    const rect = tape.nodes.items(.rect)[tape.positionScratch().?.records.items[0].node];
    try testing.expectEqual([2]f32{ x, y }, [2]f32{ rect.x, rect.y });
}

test "a box out of flow between the space a line wraps at and the next word starts the next line, as its content in flow would (CSS 2.2 §10.3.7, css-text-3 §5.1)" {
    try expectOut(.{}, &.{ .{ .text = "aaaa " }, .{ .open = out }, .close, .{ .text = "bbbb" } }, 0, 16);
    try expectOut(.{}, &.{ .{ .open = empty }, .{ .text = "aaaa " }, .{ .open = out }, .close, .close, .{ .open = padded(2) }, .{ .text = "bbbb" }, .close }, 0, 16);
    try expectOut(.{ .is_right_to_left = true }, &.{ .{ .text = "\u{5d0}\u{5d0}\u{5d0} " }, .{ .open = out }, .close, .{ .text = "\u{5d1}\u{5d1}\u{5d1}" } }, 34, 16);
    // One with a space after it as well would fit at the end of the line.
    try expectOut(.{}, &.{ .{ .text = "aaaa " }, .{ .open = out }, .close, .{ .text = " bbbb" } }, 32, 0);
    try expectOut(.{}, &.{ .{ .text = "aaaa" }, .{ .open = out }, .close, .{ .text = " bbbb" } }, 32, 0);
    // The letters around a break with no space say nothing of its content.
    try expectOut(.{}, &.{ .{ .text = "aaaa-" }, .{ .open = out }, .close, .{ .text = "bbbb" } }, 40, 0);
}
