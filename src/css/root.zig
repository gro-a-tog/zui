//! CSS, parsed whole at compile time and at run time, and compiled into
//! zui's styles.
//!
//! `sheet` parses a sheet in the compiler and turns each class it names
//! into a `Class`: `zui.css.sheet(@embedFile("app.css")).class("card")`.
//! `Sheet.parse` reads a sheet at run time, and `compile` compiles its
//! classes as `sheet` does in the compiler. Both accept all of CSS Syntax
//! Level 3 and Selectors Level 4, and refuse text that is not valid CSS,
//! whose author can fix it. `sheetRecovering` and `Sheet.parseRecovering`
//! read a sheet someone else wrote as CSS reads one: an error drops the
//! declaration or the rule that holds it, and `Sheet.errors` lists each.
//! A window reads its sheet so (`Window.setSheet`).
//! `classes.zig` says which rules become classes and why the rest wait for
//! the cascade.

const classes = @import("classes.zig");
const syntax = @import("syntax.zig");

pub const Class = classes.Class;
pub const Compiled = classes.Compiled;
pub const Diagnostics = syntax.Diagnostics;
pub const Look = cascade.Look;
pub const Sheet = syntax.Sheet;
pub const State = classes.State;
pub const Unmapped = classes.Unmapped;

pub const cascade = @import("cascade.zig");
pub const fonts = @import("fonts.zig");
pub const imports = @import("imports.zig");
pub const invalidate = @import("invalidate.zig");
pub const match = @import("match.zig");
pub const Motions = @import("Motions.zig");
pub const parser = syntax.parser;
pub const query = @import("query.zig");
pub const properties = syntax.properties;
pub const selector = syntax.selector;
pub const tokenizer = syntax.tokenizer;

pub const compile = classes.compile;
pub const sheet = classes.sheet;
pub const sheetRecovering = classes.sheetRecovering;

test {
    @import("std").testing.refAllDecls(syntax);
    _ = classes;
    _ = cascade;
    _ = fonts;
    _ = @import("hyphenation.zig");
    _ = imports;
    _ = invalidate;
    _ = match;
    _ = Motions;
    _ = query;
}
