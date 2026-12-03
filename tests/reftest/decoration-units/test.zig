//! Lengths in `cap` and `lh` from a sheet read at run time, which take the
//! height of Inter's capitals and its line height under `line-height:
//! normal`: a decoration's thickness and offset, and the size of a box.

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
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    line(ui, "thick", "An underline a fifth of a cap thick");
    line(ui, "lowered", "An underline a quarter of a line below");
    line(ui, "struck", "A line through a tenth of a cap, in 20px");
    ui.close(ui.open(.{ .classes = classes(&.{"bar"}) }));
    ui.close(ui.open(.{ .classes = classes(&.{"root-bar"}) }));
}

fn line(ui: *zui.Ui, comptime name: []const u8, bytes: []const u8) void {
    const box = ui.open(.{ .classes = classes(&.{name}) });
    defer ui.close(box);
    ui.write(bytes, .{});
}
