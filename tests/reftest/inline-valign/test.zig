//! Each value of `vertical-align` on a small box beside a tall one: the
//! tall box stands on the baseline and makes the line taller, and the small
//! one sits on the baseline, by its middle, at the line's top and at its
//! bottom.

const zui = @import("zui");

/// A box of a fixed size and color, mounted inline as an atomic inline.
fn Atom(comptime width: f32, comptime height: f32, comptime color: u24) type {
    return struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *zui.Ui, _: Props) !void {
            const box = ui.open(.{ .width = .{ .fixed = width }, .height = .{ .fixed = height }, .background = .rgb(color) });
            ui.close(box);
        }
    };
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .padding = .all(10), .gap = 8 });
    defer ui.close(column);
    const values = [_]zui.paragraph.VerticalAlign{ .baseline, .middle, .top, .bottom };
    const names = [_][]const u8{ "baseline", "middle", "top", "bottom" };
    for (values, names, 0..) |value, name, index| {
        const p = ui.openParagraph(.{ .id = .index(index), .width = .{ .fixed = 300 }, .background = .rgb(0xf1f5f9) }, .{});
        defer ui.closeParagraph(p);
        ui.write("Text ", .{});
        _ = ui.mount(Atom(12, 30, 0x94a3b8), .{}, .{});
        ui.write(" and ", .{});
        _ = ui.mount(Atom(16, 10, 0xdc2626), .{}, .{});
        ui.alignInline(value);
        ui.write(" ", .{});
        ui.write(name, .{});
    }
}
