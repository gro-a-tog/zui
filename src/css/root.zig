//! CSS, parsed whole at compile time and at run time.

pub const Diagnostics = @import("Diagnostics.zig");
pub const Sheet = @import("Sheet.zig");

pub const parser = @import("parser.zig");
pub const properties = @import("properties.zig");
pub const selector = @import("selector.zig");
pub const tokenizer = @import("tokenizer.zig");

test {
    @import("std").testing.refAllDecls(@This());
}
