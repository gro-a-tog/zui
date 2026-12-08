//! `cap` and `lh` from a sheet read at run time measure each element's own
//! font: the height of its capitals, and its line height, which `normal`
//! takes from the font. Bars in Inter stand beside bars in the generic serif,
//! whose capitals and lines differ, and one bar sets its family in the
//! rule that measures it. The machine's fonts stay on, so that both sides
//! find the same installed serif face.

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
    {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        inline for (.{
            &.{ "inter", "cap" },        &.{ "serif", "cap" },
            &.{ "inter", "lh" },         &.{ "serif", "lh" },
            &.{ "inter", "lh", "tall" }, &.{ "serif", "lh", "tall" },
        }) |names| ui.close(ui.open(.{ .classes = classes(names) }));
    }
    const row = ui.open(.{ .classes = classes(&.{ "row", "inter" }) });
    defer ui.close(row);
    ui.close(ui.open(.{ .classes = classes(&.{"own"}) }));
    ui.close(ui.open(.{ .classes = classes(&.{"cap"}) }));
}
