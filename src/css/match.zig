//! Matching at run time: which style rules of a sheet match each element of
//! a window. Names and values compare exactly, as in XML, since zui has no
//! HTML. A negative state such as `:enabled` matches every element that does
//! not declare its positive, and a pseudo-class whose input zui does not
//! keep, such as `:local-link`, matches nothing.

const tree = @import("tree.zig");

pub const Context = @import("match/check.zig").Context;
pub const Index = @import("match/Index.zig");
pub const Input = @import("match/Input.zig");
pub const Matched = @import("match/Matched.zig");
pub const namespaces = @import("match/namespaces.zig");
pub const Typographic = @import("match/Typographic.zig");

/// An element of a window, as matching names it.
pub const Element = tree.Element;

pub const random = @import("match/random.zig");

test {
    _ = Index;
    _ = Input;
    _ = Matched;
    _ = Typographic;
    _ = @import("match/check.zig");
    _ = @import("match/Filter.zig");
    _ = @import("match/Recall.zig");
    _ = @import("match/examples.zig");
    _ = @import("match/scope.zig");
}
