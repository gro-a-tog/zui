//! Matching at run time: which style rules of a sheet match each element of
//! a window. `Index` files a `Sheet`'s rules by the keys of their subjects,
//! `Matched` keeps the rules of each element between frames and finds a
//! view's again when its body ran, and `Context` checks one selector
//! against one element, right to left over the tree of `tree.zig`, across
//! the views of the window.
//!
//! What matches:
//!
//!   - Type, universal, class and id selectors, and attribute selectors with
//!     every matcher and the `i` and `s` flags. Names and values compare
//!     exactly, as XML compares them, since zui has no HTML. Every element
//!     is in the sheet's default namespace, or in none when `@namespace`
//!     declares no default, so `ns|a` matches when `ns` stands for the
//!     default's name and `|a` when there is no default.
//!   - The descendant, child, next-sibling and subsequent-sibling
//!     combinators.
//!   - `:is()`, `:where()`, `:not()` and `:has()`, and `&` in nested rules,
//!     whose selectors without `&` are relative to the rule around them.
//!   - `:root`, `:empty`, `:first-child`, `:last-child`, `:only-child`,
//!     `:nth-child()` and `:nth-last-child()` with `of S`, and the
//!     `-of-type` forms, by tag. An element with no tag is of one type with
//!     every other element with no tag.
//!   - `:scope`, which with no scoping root is `:root`, and `:defined`,
//!     which every element is.
//!   - The declared states of `Tape.Selectable.State`: `:disabled`,
//!     `:checked`, `:open`, `:invalid`, `:read-only`,
//!     `:placeholder-shown`, `:required`, `:indeterminate`, `:default`,
//!     `:autofill`, `:in-range`, `:out-of-range`, `:blank`, `:link` and
//!     `:any-link`, `:target`, `:modal`, `:fullscreen` and `:popover-open`,
//!     which every anchored element declares, and the negatives
//!     `:enabled`, `:closed`, `:valid`, `:read-write` and `:optional`. zui
//!     knows no element that lacks such a state, so a negative matches
//!     every element that does not declare its positive, where HTML
//!     matches only the elements that have the state. `:user-valid` and
//!     `:user-invalid` match an element that declares `interacted`, HTML's
//!     user validity, and is valid or invalid. `:target-within` matches an
//!     element that declares `target` or holds one that does.
//!   - `:lang()`, by the `lang` attribute of the element or of the nearest
//!     one around it that has one, and `:dir()`, by its `dir` attribute,
//!     the direction its body declared, or its parent's, as `check` says.
//!   - `:state()`, by the custom states an element declares among its
//!     classes with `Tape.custom_state`.
//!   - `::before` and `::after`, which `Generated` files for the boxes the
//!     sheet makes, and `::first-line` and `::first-letter`, which
//!     `Typographic` files for the cascade of a block's first line and
//!     first letter. Each matches what its selector without the
//!     pseudo-element matches, and never an element itself.
//!   - The user action pseudo-classes `:hover`, `:active`, `:focus`,
//!     `:focus-visible` and `:focus-within`, from what `Input` says the
//!     pointer and the keyboard are doing. Those in an entry's subject
//!     compound, outside any argument, are left to the cascade, which
//!     applies the entry while its element matches them, so a change of
//!     them on an element matches nothing again. The rest are read as
//!     matching runs, and `css.invalidate` finds what a change of them
//!     reaches.
//!
//! What matches nothing yet:
//!
//!   - `:visited`, since zui keeps no history of links; `:local-link`,
//!     `:current`, `:past` and `:future`, since zui has no address and no
//!     timeline; the resource states such as
//!     `:playing`; `:picture-in-picture`; `:nth-col()` and
//!     `:nth-last-col()`; `:host` and `:host-context()`, since a view is no
//!     shadow tree; and a vendor's pseudo-classes. The element tree holds
//!     nothing they read.
//!   - A selector with any other pseudo-element, or with a pseudo-element
//!     before its last part, an attribute with a namespace prefix, since
//!     zui's attributes are in no namespace, and the column combinator.
//!   - Rules inside `@scope`, which the cascade adds with its scoping roots.
//!
//! A pseudo-class that matches nothing makes `:not()` around it match
//! everything: `:not(:target)` matches every element.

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
