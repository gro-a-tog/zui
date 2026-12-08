//! One shadow with no blur that a sheet gives a text, offset in red, and
//! one in currentcolor, which takes the color of its text.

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
    line(ui, "red", "Shadow below");
    line(ui, "own", "Its own color");
}

fn line(ui: *zui.Ui, comptime class: []const u8, bytes: []const u8) void {
    const box = ui.open(.{ .classes = classes(&.{class}) });
    defer ui.close(box);
    ui.write(bytes, .{});
}
