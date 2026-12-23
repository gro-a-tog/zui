const std = @import("std");
const zui = @import("zui");

pub fn main() void {
    std.debug.print("check icon is {d} by {d}\n", .{ zui.icon.set.check.width, zui.icon.set.check.height });
}
