//! The plain look of a component, such as a slider: rules of the user agent
//! origin (css-cascade-5 §cascading-origins) that style its parts under any
//! sheet the program gives its window. Every normal declaration of the
//! program's sheet wins over a look's, and `revert` rolls back to the look.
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
//! The looks are read as one sheet after the program's text, so the names of
//! `@keyframes`, `@property` and `@counter-style` rules are shared with it,
//! and a look's `!important` ranks as a normal declaration. A window in which
//! no body offered a look holds none and pays nothing.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Ui = @import("../../Ui.zig");
const Diagnostics = @import("../Diagnostics.zig");
const Rules = @import("Rules.zig");
const Look = @This();

/// The rules, as the text of a sheet. It outlives every window that took
/// the look, as a file the compiler embeds does.
css: []const u8,
/// The looks this one is written over, whose rules come before its own, so
/// that its rule wins over one of theirs of the same specificity.
over: []const *const Look = &.{},

/// Offers the look to the window that the running body declares into, and
/// returns whether the window has a sheet. Call it in each body that
/// declares the component, before its parts. With a sheet, the window takes
/// the look once, and the component declares no field of its look, since a
/// field set in Zig wins over every normal rule. With none, the component
/// sets its plain look itself. The answer changes when the window gains its
/// first sheet or loses its last, and `Window.setSheet` then runs every
/// body that offered a look.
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

/// The looks a window's sheet holds, in the order their rules stand, and
/// whether a body offered one the sheet has yet to be read with. The window
/// keeps it beside its sheet and not in `Styles`, where two more fields
/// moved the slots that styles are shared through and made each copy of a
/// style in the cascade cost one more instruction.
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
