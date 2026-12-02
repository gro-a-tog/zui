//! Cells on their row's baseline, CSS 2.2 section 17.5.3, from a sheet
//! read at run time: texts of different sizes whose first lines stand on
//! one baseline, though one wraps to two lines and one cell has more
//! padding above its text. Each cell has a width of its own, so that every
//! text starts on a whole pixel.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn cell(ui: *zui.Ui, comptime names: []const []const u8, bytes: []const u8, size: f32) void {
    const element = ui.open(.{ .classes = classes(names) });
    defer ui.close(element);
    ui.write(bytes, .{ .size = size, .width = .fill, .wrap = .words });
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    const table = ui.open(.{ .classes = classes(&.{"table"}) });
    defer ui.close(table);
    const row = ui.open(.{ .classes = classes(&.{"row"}) });
    defer ui.close(row);
    cell(ui, &.{"cell"}, "Small", 13);
    cell(ui, &.{"cell"}, "Large text", 24);
    cell(ui, &.{ "cell", "low" }, "Padded", 16);
}
