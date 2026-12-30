//! Lets go of what the text stack keeps for the fonts of texts that no window
//! shows any more. A font whose axes or whose `font-size-adjust` move is another
//! at each step.

const std = @import("std");
const Allocator = std.mem.Allocator;
const text = @import("../text.zig");
const Tape = @import("../Tape.zig");
const Core = @import("../Window.zig");

/// Closes each face of `system` that no text of `core` asks for, that drew no
/// glyph of a text or a paragraph there, and that no such face needs. Out of
/// line, as a window whose fonts stay calls it never.
pub noinline fn closeUnused(core: *Core, system: anytype) Allocator.Error!void {
    var faces: text.FaceSet = .empty;
    for (core.views.items(.tape)) |*tape| noteTape(core, system, &faces, tape);
    for (core.spares.items) |spare| {
        if (spare.tape) |tape| noteTape(core, system, &faces, tape);
    }
    try system.closeFaces(core.gpa, &faces);
}

/// Has `system` forget each list of features and each `palette-mix()` that a
/// value computed to and that no text of `core` names, and the sheet's resolver
/// each value, which may name one. Out of line, as `closeUnused` is.
pub noinline fn forgetNames(core: *Core, system: anytype) @TypeOf(system.*).Error!void {
    const gpa = core.gpa;
    var used: text.Names = .empty;
    defer used.deinit(gpa);
    if (core.groups.spacings) |table| for (table.values.keys()) |*key| {
        try used.note(gpa, &key.variant);
    };
    try system.retainNames(gpa, &used);
    core.styles.?.resolver.forgetValues();
}

fn noteTape(core: *const Core, system: anytype, faces: *text.FaceSet, tape: *const Tape) void {
    for ([_][]const Tape.Text{ tape.texts.items, tape.last_texts.items }) |texts| for (texts) |*run| {
        const spacing = core.groups.spacingOf(run.spacing);
        system.noteMatched(faces, run.font, &spacing.variant);
        if (system.lines.isLive(run.line)) system.noteLine(faces, system.lines.at(run.line));
        if (spacing.emphasis != null) system.noteEmphases(faces, run.font);
    };
    const paragraphs = tape.paragraphScratch() orelse return;
    for (paragraphs.kept.items) |*kept| {
        for ([_][]const text.ShapedGlyph{ kept.shaped.glyphs.items, kept.marks.glyphs.items, kept.typographic.letter_glyphs.items }) |glyphs| {
            text.noteFaces(faces, glyphs);
        }
    }
}
