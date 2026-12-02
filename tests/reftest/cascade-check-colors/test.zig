//! The examples of css-color-4 on computed colors that a page can show,
//! from a sheet read at run time: lime written four ways, `currentcolor`
//! from the element's own color and from the color it inherits, a border
//! whose color is the initial `currentcolor`, names and functions in any
//! case with `calc()` and clamping inside, colors of other spaces, and a
//! mix whose missing hue takes the other color's.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn swatch(ui: *zui.Ui, comptime name: []const u8) void {
    ui.close(ui.open(.{ .classes = classes(&.{ "s", name }) }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        inline for (.{ "lime1", "lime2", "lime3", "lime4", "foo" }) |name| swatch(ui, name);
        {
            const blue = ui.open(.{ .classes = classes(&.{"blue"}) });
            defer ui.close(blue);
            swatch(ui, "span");
        }
        swatch(ui, "initial");
    }
    {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        inline for (.{ "purple", "hsl", "calc", "hslcalc", "clamped" }) |name| swatch(ui, name);
    }
    const row = ui.open(.{ .classes = classes(&.{"row"}) });
    defer ui.close(row);
    inline for (.{ "lch", "oklch", "p3", "xyz", "mix" }) |name| swatch(ui, name);
}
