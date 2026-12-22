//! The outcome of a compile-time class's `@media` rules for the window a
//! body runs in. `pick` gives a body the outcome its window holds and notes
//! the conditions it read, so the body runs again only when one of them flips.

const classes = @import("../classes.zig");
const evaluate = @import("evaluate.zig");
const Ui = @import("../../Ui.zig");

/// The class of `queried` that holds for the running body's window. The
/// body runs again when the window crosses one of that class's conditions.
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
