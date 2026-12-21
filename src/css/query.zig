//! The conditions of `@media` (Media Queries Level 5), `@container` (CSS
//! Conditional Rules Level 5, CSS Containment Level 3) and `@supports` (CSS
//! Conditional Rules Level 3).
//!
//! `parse` reads a prelude into `Node`s, `evaluate` decides them, and
//! `Gates` keeps a sheet's conditions for the cascade to check at run time.

pub const Container = @import("query/Container.zig");
pub const Gates = @import("query/Gates.zig");
pub const Node = @import("query/Node.zig");
pub const Units = @import("query/Units.zig");
pub const evaluate = @import("query/evaluate.zig");
pub const outcome = @import("query/outcome.zig");
pub const parse = @import("query/parse.zig");

pub const pick = outcome.pick;

pub const Environment = evaluate.Environment;
pub const Preferences = evaluate.Preferences;
pub const Truth = evaluate.Truth;

test {
    _ = Container;
    _ = Gates;
    _ = Node;
    _ = Units;
    _ = evaluate;
    _ = outcome;
    _ = parse;
    _ = @import("query/examples.zig");
    _ = @import("query/frames.zig");
}
