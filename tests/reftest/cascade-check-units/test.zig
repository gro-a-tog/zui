//! The examples of css-values-4 on units and math functions that a page
//! can show, from a sheet read at run time: boxes sized in `em`, `rem`,
//! `lh`, `vw`, `vh` and `vmin`, a percentage of a font size and `larger`,
//! and `calc()`, `max()`, `clamp()`, `round()`, `mod()` and `hypot()` over
//! them, each computed for its element at restyle.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn leaf(ui: *zui.Ui, comptime name: []const u8) void {
    ui.close(ui.open(.{ .classes = classes(&.{name}) }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        inline for (.{ "em", "rem", "vw", "calc", "clamp", "lh" }) |name| leaf(ui, name);
    }
    const row = ui.open(.{ .classes = classes(&.{"row"}) });
    defer ui.close(row);
    leaf(ui, "pct");
    leaf(ui, "larger");
    {
        const parent = ui.open(.{ .classes = classes(&.{"parent"}) });
        defer ui.close(parent);
        const child = ui.open(.{ .classes = classes(&.{"child"}) });
        defer ui.close(child);
        leaf(ui, "dot");
    }
    leaf(ui, "root");
    leaf(ui, "math");
}
