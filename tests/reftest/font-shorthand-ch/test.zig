//! `ch` from a sheet read at run time is the advance of "0" in each
//! element's own font, which the `font` shorthand sets: bars 10ch wide in
//! Inter, the generic serif and the generic monospace at one size, 22ch of
//! monospace at another, a padding in `ch`, and a family that a later rule
//! sets. The machine's fonts stay on, so that both sides find the same
//! installed serif and monospace faces.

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
    inline for (.{
        &.{ "bar", "inter" },
        &.{ "bar", "serif" },
        &.{ "bar", "mono" },
        &.{ "bar", "small" },
    }) |names| ui.close(ui.open(.{ .classes = classes(names) }));
    {
        const padded = ui.open(.{ .classes = classes(&.{ "bar", "padded" }) });
        defer ui.close(padded);
        ui.close(ui.open(.{ .classes = classes(&.{"inner"}) }));
    }
    ui.close(ui.open(.{ .classes = classes(&.{ "bar", "later" }) }));
}
