//! A text element between a tape and a text system: its size for layout and
//! its records for paint.
//!
//! A tape and layout speak logical pixels and a text system speaks device
//! pixels, so the scale is applied here and nowhere else.
//!
//! Both functions take `system`, a pointer to a `text.System`, as
//! `Atlas.get` takes its stack: the type is known at compile time and the
//! calls are direct. Both take the number of the frame they run in. A text
//! is asked for three times in a frame that lays it out and paints it, and
//! only the first of them looks its line up and marks it as used.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const scene = @import("../scene.zig");
const Tape = @import("../Tape.zig");
const caret = @import("caret.zig");
const wrap = @import("wrap.zig");

/// The size of text `index` of `tape` in logical pixels, as the leaf
/// callback of `layout.run` asks for it: on one row for each hard line break
/// when `width` is null, else in a box `width` wide. Only a text that wraps
/// gets more rows in a narrower box, and a text with a largest number of
/// lines never gets more than that.
pub fn measure(
    system: anytype,
    gpa: Allocator,
    tape: *Tape,
    index: u32,
    scale: f32,
    frame: u32,
    width: ?f32,
) @TypeOf(system.*).Error!geometry.Size {
    const run = &tape.texts.items[index];
    try find(system, gpa, tape, run, scale, frame);
    if (isWhole(run.*, width)) return content(system, run, scale);
    return cutSize(system, run.*, width, scale);
}

/// Whether a text in a box `width` wide, or of no width when it is null,
/// keeps every row whole.
fn isWhole(run: Tape.Text, width: ?f32) bool {
    return run.max_lines == null and (width == null or (run.wrap == .none and run.overflow == .visible));
}

/// The size of a text whose rows are cut, in logical pixels. A function of
/// its own keeps `measure` small enough for layout to take it inline, which
/// the benchmark's `text` scene showed in a profile.
noinline fn cutSize(system: anytype, run: Tape.Text, width: ?f32, scale: f32) geometry.Size {
    const cut = cutOf(run);
    const size = system.measure(run.line, cutWidth(cut, width, scale), cut);
    return .{ .w = size.w / scale, .h = size.h / scale };
}

/// Appends the glyph records of text `index` of `tape` to `out`, with the
/// top-left corner of the first row at the corner of `rect`, wrapped as
/// `measure` cut it for the width of `rect`. New glyph bitmaps go to
/// `target` as uploads. Returns the size of the rows in logical pixels,
/// which is larger than `rect` where the text runs past it.
pub fn paint(
    system: anytype,
    gpa: Allocator,
    tape: *Tape,
    index: u32,
    rect: geometry.Rect,
    frame: u32,
    target: *scene.Scene,
    out: *std.ArrayList(scene.Record),
) @TypeOf(system.*).Error!geometry.Size {
    const scale = target.scale;
    const run = &tape.texts.items[index];
    try find(system, gpa, tape, run, scale, frame);
    const cut = cutOf(run.*);
    const limit = cutWidth(cut, rect.w, scale);
    try system.emit(gpa, run.line, .{
        .origin = .{ .x = rect.x, .y = rect.y },
        .color = run.color,
        .scale = scale,
        .width = limit,
        .cut = cut,
    }, target, out);
    if (isWhole(run.*, limit)) return content(system, run, scale);
    return cutSize(system, run.*, rect.w, scale);
}

/// Fills `out` with where a caret can stand in text `index` of `tape`, as
/// `caret.edges` finds it, in logical pixels from the text's origin. The
/// text is on one row: a caret follows the shaped line, which a hard line
/// break does not cut. `clusters` is room for `caret.edges` to work in.
pub fn caretEdges(
    system: anytype,
    gpa: Allocator,
    tape: *Tape,
    index: u32,
    scale: f32,
    frame: u32,
    clusters: *std.ArrayList(caret.Cluster),
    out: *std.ArrayList(caret.Edge),
) @TypeOf(system.*).Error!void {
    const run = &tape.texts.items[index];
    try find(system, gpa, tape, run, scale, frame);
    const line = system.lines.at(run.line);
    try caret.edges(gpa, line.glyphs, line.text, clusters, out);
    for (out.items) |*edge| edge.x /= scale;
}

/// Leaves in `run.line` the shaped line of a text, good until the next call
/// for another text. The first call in a frame marks the line as used, and
/// a later one in that frame only checks that the line is still cached.
fn find(
    system: anytype,
    gpa: Allocator,
    tape: *const Tape,
    run: *Tape.Text,
    scale: f32,
    frame: u32,
) @TypeOf(system.*).Error!void {
    if (run.used == frame and system.lines.isLive(run.line)) return;
    const line_height: ?f32 = if (run.line_height > 0) run.line_height * scale else null;
    run.line = try system.line(gpa, run.line, tape.textBytes(run.*), run.font, run.size * scale, line_height);
    if (run.overflow == .ellipsis) try system.shapeEllipsis(gpa, run.line);
    run.used = frame;
}

/// The size of a text with only its hard line breaks, in logical pixels. It
/// is the same for as long as the text stands, so the tape keeps it.
fn content(system: anytype, run: *Tape.Text, scale: f32) geometry.Size {
    if (!run.has_content) {
        const size = system.measure(run.line, null, .{});
        run.content = .{ .w = size.w / scale, .h = size.h / scale };
        run.has_content = true;
    }
    return run.content;
}

/// How the rows of a text are cut.
fn cutOf(run: Tape.Text) wrap.Cut {
    return .{
        .wrap = run.wrap == .words,
        .max_rows = run.max_lines orelse wrap.Cut.unlimited,
        .ellipsis = run.overflow == .ellipsis,
    };
}

/// The width in device pixels that the rows of a text in a box `width`
/// logical pixels wide are cut for, or null when the box's width changes
/// nothing.
fn cutWidth(cut: wrap.Cut, width: ?f32, scale: f32) ?f32 {
    if (!cut.isWidthBound()) return null;
    return if (width) |logical| logical * scale else null;
}

test {
    _ = caret;
}
