//! CSS, parsed at compile time or at run time and compiled into zui's styles.
//! `sheet` parses a sheet in the compiler and turns each class it names into
//! a `Class`, and `Sheet.parse` reads one at run time and refuses invalid
//! CSS. `sheetRecovering` and `Sheet.parseRecovering` drop what CSS drops for
//! an error and list each in `Sheet.errors`.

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
pub const color = @import("color.zig");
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
pub const tree = @import("tree.zig");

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
    _ = @import("path_data.zig");
    _ = query;
    _ = @import("timelines.zig");
}
