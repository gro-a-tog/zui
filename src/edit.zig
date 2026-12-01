//! The model behind a text field, with no user interface in it: where the
//! caret can stand, and what each editing command does to the text and the
//! selection.

const std = @import("std");

pub const Field = @import("edit/Field.zig");
pub const grapheme = @import("edit/grapheme.zig");
pub const word = @import("edit/word.zig");

test {
    std.testing.refAllDecls(@This());
}
