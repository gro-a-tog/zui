//! Meniscus's glass where no blur is to be had, which section 2.4 says
//! keeps the tint and drops the blur: a tint of 52% over a striped
//! wallpaper, a sidebar of utility glass with a selected row, and a page of
//! paper on a shadow, every corner rounded. A sheet styles both sides, and
//! its solid fallback for less transparency stays out of both, as neither
//! asks for it.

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
    const wallpaper = ui.open(.{ .classes = classes(&.{"wallpaper"}) });
    defer ui.close(wallpaper);
    const glass = ui.open(.{ .classes = classes(&.{"glass"}) });
    defer ui.close(glass);
    {
        const sidebar = ui.open(.{ .classes = classes(&.{"sidebar"}) });
        defer ui.close(sidebar);
        ui.close(ui.open(.{ .classes = classes(&.{ "row", "selected" }) }));
        ui.close(ui.open(.{ .classes = classes(&.{"row"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{"row"}) }));
    }
    ui.close(ui.open(.{ .classes = classes(&.{"paper"}) }));
}
