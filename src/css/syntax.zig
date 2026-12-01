//! The syntax of CSS: CSS Syntax Level 3 and Selectors Level 4, parsed
//! into a `Sheet`. It imports nothing of zui's styles, so a tool can build
//! it as a module of its own.

pub const Diagnostics = @import("Diagnostics.zig");
pub const Sheet = @import("Sheet.zig");

pub const parser = @import("parser.zig");
pub const properties = @import("properties.zig");
pub const selector = @import("selector.zig");
pub const tokenizer = @import("tokenizer.zig");

test {
    @import("std").testing.refAllDecls(@This());
}
