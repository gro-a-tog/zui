//! A shadow in currentcolor that inherits from the page, under a link
//! whose hover look turns it from red to blue.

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
    line(ui, "link", "Hovered link");
    line(ui, "plain", "Plain text");
}

fn line(ui: *zui.Ui, comptime class: []const u8, bytes: []const u8) void {
    const box = ui.open(.{ .classes = classes(&.{class}) });
    defer ui.close(box);
    ui.write(bytes, .{});
}
