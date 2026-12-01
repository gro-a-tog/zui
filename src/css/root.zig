//! Styles written in CSS files and parsed at compile time into zui's styles.

pub const parse = @import("parse.zig");
pub const tokenizer = @import("tokenizer.zig");

test {
    @import("std").testing.refAllDecls(@This());
}
