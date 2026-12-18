//! The glyphs of the controls' buttons: play, pause, a speaker, a muted
//! speaker, and four corners that point out or in for fullscreen, each a
//! TinyVG document that `Ui.icon` draws in the text color of the button
//! around it, so a sheet's `color` colors it.
//!
//! The shapes are zui's own, drawn on a grid of 24 by 24 as the icons of
//! `zui.icon.set` are, from polygons, rectangles and lines. The compiler
//! writes each document with the builder of the forge's svg2tvg, into a
//! `std.Io.Writer` over a buffer, as std/Io/Writer.zig's `fixed` gives one,
//! so a program carries the bytes and makes nothing at run time.

const std = @import("std");
const tvg = @import("svg2tvg").tvg;
const Icon = @import("../../icon.zig").Icon;

/// The side of the grid every glyph is drawn on.
pub const grid = 24;

/// A triangle that points right.
pub const play: Icon = make(struct {
    fn draw(builder: anytype) !void {
        try builder.writeFillPolygon(ink, &.{ at(8, 5), at(19, 12), at(8, 19) });
    }
}.draw);

/// Two upright bars.
pub const pause: Icon = make(struct {
    fn draw(builder: anytype) !void {
        try builder.writeFillRectangles(ink, &.{ tvg.rectangle(7, 5, 4, 14), tvg.rectangle(13, 5, 4, 14) });
    }
}.draw);

/// A speaker and two bars of sound.
pub const sound: Icon = make(struct {
    fn draw(builder: anytype) !void {
        try builder.writeFillPolygon(ink, &speaker);
        try builder.writeFillRectangles(ink, &.{ tvg.rectangle(15, 9.5, 2, 5), tvg.rectangle(19, 7, 2, 10) });
    }
}.draw);

/// A speaker and a cross.
pub const muted: Icon = make(struct {
    fn draw(builder: anytype) !void {
        try builder.writeFillPolygon(ink, &speaker);
        try builder.writeDrawLines(ink, 2, &.{
            tvg.line(at(15.5, 9), at(21, 15)),
            tvg.line(at(21, 9), at(15.5, 15)),
        });
    }
}.draw);

/// Four corners at the edges of the grid, which point out: the window
/// grows to the screen.
pub const enter_fullscreen: Icon = make(struct {
    fn draw(builder: anytype) !void {
        try builder.writeFillRectangles(ink, &.{
            tvg.rectangle(3, 3, 7, 2),   tvg.rectangle(3, 3, 2, 7),
            tvg.rectangle(14, 3, 7, 2),  tvg.rectangle(19, 3, 2, 7),
            tvg.rectangle(19, 14, 2, 7), tvg.rectangle(14, 19, 7, 2),
            tvg.rectangle(3, 19, 7, 2),  tvg.rectangle(3, 14, 2, 7),
        });
    }
}.draw);

/// Four corners that point in, toward the middle: the screen goes back to
/// the window.
pub const leave_fullscreen: Icon = make(struct {
    fn draw(builder: anytype) !void {
        try builder.writeFillRectangles(ink, &.{
            tvg.rectangle(8, 3, 2, 7),   tvg.rectangle(3, 8, 7, 2),
            tvg.rectangle(14, 3, 2, 7),  tvg.rectangle(14, 8, 7, 2),
            tvg.rectangle(14, 14, 2, 7), tvg.rectangle(14, 14, 7, 2),
            tvg.rectangle(8, 14, 2, 7),  tvg.rectangle(3, 14, 7, 2),
        });
    }
}.draw);

const speaker = [_]tvg.Point{ at(3, 9), at(7, 9), at(12, 5), at(12, 19), at(7, 15), at(3, 15) };

/// The one color of a glyph's table, which the record's color replaces.
const ink: tvg.Style = .{ .flat = 0 };

fn at(x: f32, y: f32) tvg.Point {
    return .{ .x = x, .y = y };
}

/// The icon whose document `draw` writes after the header and the color
/// table.
fn make(comptime draw: anytype) Icon {
    const bytes = comptime bytes: {
        @setEvalBranchQuota(20_000);
        var buffer: [256]u8 = undefined;
        var writer: std.Io.Writer = .fixed(&buffer);
        var builder = tvg.builder.create(&writer);
        builder.writeHeader(grid, grid, .@"1/4", .u8888, .reduced) catch unreachable;
        builder.writeColorTable(&.{.{ .r = 0, .g = 0, .b = 0, .a = 1 }}) catch unreachable;
        draw(&builder) catch unreachable;
        builder.writeEndOfFile() catch unreachable;
        const written = writer.buffered();
        const final: [written.len]u8 = written[0..written.len].*;
        break :bytes final;
    };
    return .{ .tvg = &bytes, .width = grid, .height = grid, .id = std.hash.Wyhash.hash(0, &bytes) };
}

test "each glyph is a TinyVG document that an icon reads, on the grid" {
    const gpa = std.testing.allocator;
    for ([_]Icon{ play, pause, sound, muted, enter_fullscreen, leave_fullscreen }) |glyph| {
        const read: Icon = try .init(gpa, glyph.tvg);
        try std.testing.expectEqual(grid, read.width);
        try std.testing.expectEqual(grid, read.height);
        try std.testing.expectEqual(glyph.id, read.id);
    }
    try std.testing.expect(play.id != pause.id);
    try std.testing.expect(sound.id != muted.id);
    try std.testing.expect(enter_fullscreen.id != leave_fullscreen.id);
}
