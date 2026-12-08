//! The cascade's side of css-text-decor-3's `text-shadow`: what a sheet
//! gives each element goes into the list of its tape that paint reads,
//! `scene.text_shadow.Declared`.
//!
//! The property inherits. An element whose rules set it, `none` among
//! the values, has an entry, and an element whose rules set none has
//! none, so that paint finds the shadows of a text by walking up to the
//! innermost element with an entry. A view takes those of the element its
//! slot sits in, which `begin` hands it from the tape of the view around.
//!
//! A restyle of a whole view fills the list again from `begin` to `finish`,
//! which says that the view paints again when what it gives changed. One
//! of a single element changes its entry alone with `noteAlone`. The
//! values point into the sheet, so `forgetAll` empties every list before
//! the sheet goes.
//!
//! Modelled on `typographic.zig`, whose `begin` and `finish` bracket the
//! restyle of a view, with lists that keep their capacity as
//! `std.ArrayList.clearRetainingCapacity` lets them, so that a steady frame
//! allocates nothing.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Core = @import("../../Window.zig");
const inherit = @import("../../inherit.zig");
const text_shadow = @import("../../scene/text_shadow.zig");
const Tape = @import("../../Tape.zig");
const Rules = @import("Rules.zig");
const Style = @import("Style.zig");
const Declared = text_shadow.Declared;

/// Whether the restyle of view `row` writes the shadows of its elements:
/// when its sheet sets `text-shadow`, when its tape has a list from a
/// sheet before, or when the view around hands it shadows.
pub fn isWriting(rules: *const Rules, core: *const Core, row: u32) bool {
    if (rules.sets.contains(.text_shadow)) return true;
    if (core.views.items(.tape)[row].text_shadows != null) return true;
    return handedOf(core, row).list().len != 0;
}

/// Starts the restyle of view `row`, which `isWriting` said writes its
/// shadows: keeps what its elements gave, empties their list for `note`
/// to fill, and takes what the slot of the view hands it.
pub fn begin(gpa: Allocator, core: *Core, row: u32) Allocator.Error!void {
    const tape = &core.views.items(.tape)[row];
    const declared = try Declared.of(gpa, &tape.text_shadows);
    declared.begin(handedOf(core, row));
}

/// Gives element `node` of `tape` what `computed`, its style, sets of
/// `text-shadow`, after the elements before it in declaration order.
pub fn note(gpa: Allocator, tape: *Tape, node: u32, computed: *const Style) Allocator.Error!void {
    const shadows = computed.rare(.text_shadows).text_shadow orelse return;
    const declared = tape.text_shadows.?;
    try declared.entries.append(gpa, .{ .node = node, .shadows = shadows });
}

/// Ends the restyle of a view whose shadows `begin` started, and returns
/// what it must do again: paint, when what its elements give changed.
pub fn finish(tape: *const Tape) inherit.Change {
    const declared = tape.text_shadows orelse return .none;
    return if (declared.isUnchanged()) .none else .paint;
}

/// Gives element `node` of `tape`, restyled alone, what `computed` sets of
/// `text-shadow`, and returns whether that changed what it gives.
pub fn noteAlone(gpa: Allocator, tape: *Tape, node: u32, computed: *const Style) Allocator.Error!bool {
    const shadows = computed.rare(.text_shadows).text_shadow;
    if (shadows == null and tape.text_shadows == null) return false;
    const declared = try Declared.of(gpa, &tape.text_shadows);
    return declared.put(gpa, node, shadows);
}

/// Whether the view at row `child`, mounted in slot `slot` of `tape`, was
/// handed other shadows than the slot hands it now.
pub fn isHandedNew(core: *const Core, tape: *const Tape, slot: u32, child: u32) bool {
    const views = core.views.slice();
    if (child >= views.len) return false;
    const now: Declared.Entry = if (tape.text_shadows) |declared| declared.around(tape, slot).* else .{ .node = 0, .shadows = &.{} };
    const held: Declared.Entry = if (views.items(.tape)[child].text_shadows) |declared| declared.handed else .{ .node = 0, .shadows = &.{} };
    return !Declared.Entry.eql(now, held);
}

/// Empties the shadows of every tape, whose values point into a sheet
/// that goes.
pub fn forgetAll(core: *Core) void {
    for (core.views.items(.tape)) |*tape| {
        const declared = tape.text_shadows orelse continue;
        declared.forget();
    }
}

/// What the slot of view `row` hands it: the shadows of the element the
/// slot sits in, in the tape of the view around it.
fn handedOf(core: *const Core, row: u32) Declared.Entry {
    if (row == Core.root) return .{ .node = 0, .shadows = &.{} };
    const views = core.views.slice();
    const up = views.items(.parent)[row];
    if (up >= views.len) return .{ .node = 0, .shadows = &.{} };
    const tape = &views.items(.tape)[up];
    const declared = tape.text_shadows orelse return .{ .node = 0, .shadows = &.{} };
    return declared.around(tape, views.items(.slot)[row]).*;
}
