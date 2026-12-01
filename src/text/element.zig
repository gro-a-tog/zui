//! A text element between a tape and a text system: its size for layout and
//! its records for paint.
//!
//! A tape and layout speak logical pixels and a text system speaks device
//! pixels, so the scale is applied here and nowhere else.
//!
//! Both functions take `system`, a pointer to a `text.System`, as
//! `Atlas.get` takes its stack: the type is known at compile time and the
//! calls are direct. Both hand the system the line they kept from the call
//! before, which is how a text that did not change is found without a hash.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const scene = @import("../scene.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");

/// The size of text `index` of `tape` in logical pixels, as the leaf
/// callback of `layout.run` asks for it: on one row for each hard line break
/// when `width` is null, else in a box `width` wide. Only a text that wraps
/// gets more rows in a narrower box.
pub fn measure(
    system: anytype,
    gpa: Allocator,
    tape: *Tape,
    index: u32,
    scale: f32,
    width: ?f32,
) @TypeOf(system.*).Error!geometry.Size {
    const run = &tape.texts.items[index];
    run.line = try system.line(gpa, run.line, tape.textBytes(run.*), run.font, run.size * scale, lineHeight(run.*, scale));
    const size = system.measure(run.line, limit(run.wrap, width, scale));
    return .{ .w = size.w / scale, .h = size.h / scale };
}

/// Appends the glyph records of text `index` of `tape` to `out`, with the
/// top-left corner of the first row at the corner of `rect`, wrapped as
/// `measure` wrapped it for the width of `rect`. New glyph bitmaps go to
/// `target` as uploads. Returns the size of the rows in logical pixels,
/// which is larger than `rect` where the text runs past it.
pub fn paint(
    system: anytype,
    gpa: Allocator,
    tape: *Tape,
    index: u32,
    rect: geometry.Rect,
    target: *scene.Scene,
    out: *std.ArrayList(scene.Record),
) @TypeOf(system.*).Error!geometry.Size {
    const scale = target.scale;
    const run = &tape.texts.items[index];
    run.line = try system.line(gpa, run.line, tape.textBytes(run.*), run.font, run.size * scale, lineHeight(run.*, scale));
    const width = limit(run.wrap, rect.w, scale);
    try system.emit(gpa, run.line, .{
        .origin = .{ .x = rect.x, .y = rect.y },
        .color = run.color,
        .scale = scale,
        .width = width,
    }, target, out);
    const size = system.measure(run.line, width);
    return .{ .w = size.w / scale, .h = size.h / scale };
}

/// The line height of a text in device pixels, or null for the font's own.
fn lineHeight(run: Tape.Text, scale: f32) ?f32 {
    return if (run.line_height > 0) run.line_height * scale else null;
}

/// The width in device pixels that a text in a box `width` logical pixels
/// wide wraps to, or null when it does not wrap.
fn limit(wrap: style.Wrap, width: ?f32, scale: f32) ?f32 {
    return switch (wrap) {
        .none => null,
        .words => if (width) |logical| logical * scale else null,
    };
}
