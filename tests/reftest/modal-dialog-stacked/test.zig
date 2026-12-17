//! A modal dialog declared inside another stands over it with a backdrop
//! of its own, which dims the outer dialog and the page twice. The sheet
//! sizes and centres the outer one, and places the inner one by its
//! insets, where it fits its content.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

pub fn declare(ui: *zui.Ui) void {
    for ([_]u24{ 0x93c5fd, 0x86efac, 0xfca5a5, 0xc4b5fd }, 0..) |color, i| {
        ui.close(ui.open(.{ .id = .index(i), .width = .{ .fixed = 400 }, .height = .{ .fixed = 75 }, .background = .rgb(color) }));
    }

    const outer = ui.openModal(.{ .classes = classes(&.{"outer"}) }, .{ .name = "Your keys" });
    defer ui.close(outer.node);
    const title = ui.openParagraph(.{}, .{});
    ui.write("Your keys", .{});
    ui.closeParagraph(title);

    const inner = ui.openModal(.{ .classes = classes(&.{"inner"}) }, .{ .name = "Sign out" });
    defer ui.close(inner.node);
    ui.close(ui.open(.{ .width = .{ .fixed = 128 }, .height = .{ .fixed = 20 }, .background = .rgb(0xb45309) }));
    const buttons = ui.open(.{ .direction = .row, .gap = 8 });
    defer ui.close(buttons);
    ui.close(ui.open(.{ .width = .{ .fixed = 60 }, .height = .{ .fixed = 24 }, .background = .rgb(0x1d4ed8) }));
    ui.close(ui.open(.{ .width = .{ .fixed = 60 }, .height = .{ .fixed = 24 }, .background = .rgb(0xe2e8f0) }));
}
