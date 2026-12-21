//! Matching at run time: which style rules of a sheet match each element of
//! a window. `Index` files a sheet's rules by their subjects' keys,
//! `Matched` keeps each element's rules between frames, and `Context`
//! checks one selector against one element, right to left over `tree.zig`.
//!
//! Names and values compare exactly, as in XML, since zui has no HTML. A
//! negative state such as `:enabled` matches every element that does not
//! declare its positive. User action pseudo-classes in a subject compound
//! are left to the cascade, so a change of them matches nothing again. A
//! pseudo-class whose input zui does not keep, such as `:visited`, matches
//! nothing, so `:not()` around it matches everything.

const tree = @import("tree.zig");

pub const Context = @import("match/check.zig").Context;
pub const Index = @import("match/Index.zig");
pub const Input = @import("match/Input.zig");
pub const Matched = @import("match/Matched.zig");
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
    _ = @import("match/examples.zig");
    _ = @import("match/scope.zig");
}
