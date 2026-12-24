//! `ex` from a sheet measures each element's own font, and `rex` the root's.
//! System fonts stay on so that both sides find the same installed faces.

const zui = @import("zui");

pub const system_fonts = true;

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
    inline for (.{ "wide", "tall" }) |shape| {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        inline for (.{ "inter", "serif", "mono" }) |family| ui.close(ui.open(.{ .classes = classes(&.{ family, shape }) }));
    }
    ui.close(ui.open(.{ .classes = classes(&.{ "root", "serif" }) }));
}
