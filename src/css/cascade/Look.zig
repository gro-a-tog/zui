//! The plain look of a component, such as a slider: rules that style its
//! parts under any sheet a program gives its window, and that every rule
//! of the program's wins over.
//!
//! A look is rules of the user agent origin (css-cascade-5
//! §cascading-origins). A normal declaration of the program's sheet wins
//! over one of a look whatever the layer and the specificity of either,
//! and `revert` in the program's sheet rolls a property back to what the
//! look says (§default). A program names no look and puts no sheet of
//! zui's in front of its own.
//!
//! A component keeps its look as a constant and offers it in the body that
//! declares its parts:
//!
//!     pub const look: zui.css.Look = .{ .css = @embedFile("default.css") };
//!
//!     pub fn declare(ui: *zui.Ui) void {
//!         const is_styled = look.offer(ui);
//!         var box: zui.style.Box = if (is_styled) .{} else plain_box;
//!         box.classes = &.{.named("meter")};
//!         ui.close(ui.open(box));
//!     }
//!
//! **What a look holds.** Style rules, with whatever a sheet's rules may
//! hold: states, `:state()`, transitions, `@media`, nesting. The window
//! reads its looks as one sheet with the program's text, after it, so a
//! name a sheet has once, such as that of a `@keyframes`, a `@property` or
//! a `@counter-style` rule, is shared with the program's, and a look gives
//! such a thing a name of its component. An `!important` in a look ranks
//! as a normal declaration of the look, since `Rules.Rank` has no band
//! over the program's important ones. An error in a look is listed with
//! the program's in `Window.sheetDiagnostics`, at a place after the
//! program's text.
//!
//! **What it costs.** A window with no sheet takes no look and does no
//! work of the cascade. A window whose bodies offer no look holds none:
//! its sheet is the program's text and nothing else. The first offer of a
//! look under a sheet makes the restyle after the bodies read the sheet
//! once more, with the look after it, and restyle every view, as a new
//! sheet does. Each offer after that walks the looks the window holds,
//! which are as many as the kinds of components it has shown. A window in
//! which a look was offered runs every body once more when it gains its
//! first sheet or loses its last, as `offer` says.
//!
//! A look names the looks it is written over as a `std.Build.Step` names
//! its dependencies (std/Build/Step.zig), and the window takes each once,
//! before the look that names it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Ui = @import("../../Ui.zig");
const Diagnostics = @import("../Diagnostics.zig");
const Rules = @import("Rules.zig");
const Look = @This();

/// The rules, as the text of a sheet. It outlives every window that took
/// the look, as a file the compiler embeds does.
css: []const u8,
/// The looks this one is written over, whose rules come before its own
/// whichever a body offers first, so that its rule wins over one of
/// theirs of the same specificity. The look of a video player's controls
/// names the slider's, since its seek bar is a slider.
over: []const *const Look = &.{},

/// Offers the look to the window that the running body declares into, and
/// returns whether the window has a sheet. Call it in each body that
/// declares the component, before its parts.
///
/// A window with a sheet takes the look, once, and its rules style the
/// parts by their classes from the restyle that follows the bodies. The
/// component then declares no field of its look, since a field an element
/// sets in Zig wins over every normal rule.
///
/// A window with no sheet has no cascade to take it. The component then
/// sets the fields of its plain look itself, where it has them.
///
/// The answer changes when the window gains its first sheet or loses its
/// last. `Window.setSheet` then marks every body of a window in which a
/// look was offered to run, and each declares its component the other
/// way. A view has no mark to spare for the bodies that asked: the one
/// the states of the whole window share (`view.Watches.window`) would run
/// each of them at every press of a modifier key.
pub fn offer(look: *const Look, ui: *Ui) bool {
    const core = ui.core;
    const taken = &core.component_looks;
    taken.is_offered = true;
    if (core.styles == null) return false;
    taken.take(core.gpa, look) catch |err| {
        if (ui.err == null) ui.err = err;
    };
    return true;
}

/// The looks a window's sheet holds, in the order their rules stand in
/// it, and whether a body offered one that the sheet has yet to be read
/// with. A window keeps it beside its sheet and not in what the cascade
/// keeps for the sheet, `Styles`, whose fields the compiler orders by
/// itself: two fields more moved the slots that `Styles` shares styles
/// through by eight bytes, and each copy of a style in `cascade` then cost
/// an instruction more, in every window with a sheet
/// (`.audit/probes/component-looks/README.md`).
pub const Taken = struct {
    list: std.ArrayList(*const Look) = .empty,
    /// The text and the errors of the sheet as it was read before a look
    /// came, which the diagnostics a program was given of it point into,
    /// kept until the window takes another sheet.
    retired: std.ArrayList(Diagnostics) = .empty,
    is_wanting: bool = false,
    /// Whether a body offered a look since the window opened, under a
    /// sheet or none.
    is_offered: bool = false,

    pub fn deinit(taken: *Taken, gpa: Allocator) void {
        taken.list.deinit(gpa);
        taken.freeRetired(gpa);
        taken.retired.deinit(gpa);
        taken.* = undefined;
    }

    /// Frees what `retired` keeps.
    pub fn freeRetired(taken: *Taken, gpa: Allocator) void {
        for (taken.retired.items) |kept| Rules.freeText(gpa, kept);
        taken.retired.clearRetainingCapacity();
    }

    /// Forgets the looks, for a window that lost its sheet: the bodies
    /// offer them again under the next one.
    pub fn clear(taken: *Taken, gpa: Allocator) void {
        taken.list.clearRetainingCapacity();
        taken.freeRetired(gpa);
        taken.is_wanting = false;
    }

    /// Adds `look` after the looks it is written over, unless the list
    /// holds it. A look is known by its text, so a copy of one is the
    /// same look.
    pub fn take(taken: *Taken, gpa: Allocator, look: *const Look) Allocator.Error!void {
        for (taken.list.items) |held| {
            if (held.css.ptr == look.css.ptr and held.css.len == look.css.len) return;
        }
        return taken.add(gpa, look);
    }

    /// The rest of `take`, for a look the list does not hold. Out of line,
    /// since a window meets each look once.
    noinline fn add(taken: *Taken, gpa: Allocator, look: *const Look) Allocator.Error!void {
        for (look.over) |under| try taken.take(gpa, under);
        try taken.list.append(gpa, look);
        taken.is_wanting = true;
    }
};

test {
    _ = @import("look_examples.zig");
}
