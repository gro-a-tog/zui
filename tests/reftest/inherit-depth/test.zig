//! Forty nested elements, each setting its own text color with `styleText`,
//! and texts at some depths, past 32 included, in their parent's color.

const zui = @import("zui");

const depth = 40;

/// The depths that hold a text.
const shown = [_]usize{ 1, 8, 16, 24, 32, 33, 40 };

fn color(level: usize) zui.geometry.Color {
    return .{ .r = @truncate(level * 6), .g = 0x30, .b = @truncate(255 - (level * 6)), .a = 255 };
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .padding = .all(12) });
    defer ui.close(page);
    var nodes: [depth]zui.Ui.Node = undefined;
    for (&nodes, 1..) |*node, level| {
        node.* = ui.open(.{ .padding = .{ .left = 4 } });
        ui.styleText(.{ .color = color(level) });
        for (shown) |at| {
            if (at == level) ui.print("Depth {d} sets its own color", .{level}, .{});
        }
    }
    var at: usize = depth;
    while (at > 0) {
        at -= 1;
        ui.close(nodes[at]);
    }
}
