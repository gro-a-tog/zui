//! The conditions of the conditional group rules: `@media` by Media Queries
//! Level 5, `@container` by CSS Conditional Rules Level 5 and CSS
//! Containment Level 3, and `@supports` by CSS Conditional Rules Level 3.
//!
//! `parse` reads a rule's prelude into the nodes of `Node`, `evaluate`
//! decides them, and `Gates` keeps those of a sheet read at run time, for
//! the cascade to apply a rule while the conditions around it hold.
//! `Container` reads what makes an element a query container.

pub const Container = @import("query/Container.zig");
pub const Gates = @import("query/Gates.zig");
pub const Node = @import("query/Node.zig");
pub const evaluate = @import("query/evaluate.zig");
pub const parse = @import("query/parse.zig");

pub const Environment = evaluate.Environment;
pub const Preferences = evaluate.Preferences;
pub const Truth = evaluate.Truth;

test {
    _ = Container;
    _ = Gates;
    _ = Node;
    _ = evaluate;
    _ = parse;
    _ = @import("query/examples.zig");
    _ = @import("query/frames.zig");
}
