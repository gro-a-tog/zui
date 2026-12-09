//! A root of fit-content wider than its space shrinks to it and wraps, an
//! item of fit-content across a column fits the column, and an item that
//! grows stops at a maximum of max-content (css-sizing-3 §3.2,
//! css-flexbox-1 §9.7).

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
        const column = ui.open(.{ .classes = classes(&.{"column"}) });
        defer ui.close(column);
        const fit = ui.open(.{ .classes = classes(&.{"fit"}) });
        defer ui.close(fit);
        leaf(ui, "b40");
        leaf(ui, "b60");
        leaf(ui, "b80");
    }
    {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        {
            const capped = ui.open(.{ .classes = classes(&.{"capped"}) });
            defer ui.close(capped);
            leaf(ui, "b50");
        }
        leaf(ui, "rest");
    }
    leaf(ui, "wide");
}
