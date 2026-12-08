//! An overline that skips the ink of capitals whose marks rise into it,
//! one that crosses it, and a line through that crosses every glyph.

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
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    line(ui, "over");
    line(ui, "cross");
    line(ui, "through");
}

fn line(ui: *zui.Ui, comptime class: []const u8) void {
    const box = ui.open(.{ .classes = classes(&.{class}) });
    defer ui.close(box);
    ui.write("ẤẦẪ Ǻ Ộ", .{});
}
