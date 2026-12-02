//! The outcome of a compile-time class's `@media` rules for the window a
//! body runs in. `classes.Compiled.queried` folds a constant for each
//! outcome in the compiler. `pick` gives a body the one its window holds,
//! and the window notes which conditions the body read, so that when the
//! window crosses one of them it runs that body again and no other.
//!
//! Modelled on `Ui.isHovered`, which answers a body and notes what it
//! asked about, so that a change of the answer runs the body again.

const classes = @import("../classes.zig");
const evaluate = @import("evaluate.zig");
const Ui = @import("../../Ui.zig");

/// The class of the outcome of `queried` that holds for the window of the
/// running body. A body that renders runs again when the window crosses
/// one of the class's conditions, and a crossing of another runs it not.
pub fn pick(ui: *Ui, queried: classes.Queried) classes.Class {
    const holds = holdsOf(queried.conditions, ui.core.environment());
    if (ui.mode == .render and ui.err == null) {
        ui.core.notePicked(ui.current, queried.conditions, holds) catch |err| {
            ui.err = err;
        };
    }
    return queried.outcomes[holds];
}

/// Which of `conditions` hold for `environment`: bit `i` for condition
/// `i`, which makes the index of their outcome.
pub fn holdsOf(conditions: []const classes.Queried.Condition, environment: evaluate.Environment) usize {
    var holds: usize = 0;
    for (conditions, 0..) |condition, i| {
        if (evaluate.media(condition.nodes, condition.root, environment)) holds |= @as(usize, 1) << @intCast(i);
    }
    return holds;
}
