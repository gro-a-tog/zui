//! Fields an element sets to zui's default with `style.Box.with`, which
//! hold over a sheet's rules as a style attribute does, beside an element
//! that leaves them to the sheet.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn dots(ui: *zui.Ui) void {
    ui.close(ui.open(.{ .classes = classes(&.{"dot"}) }));
    ui.close(ui.open(.{ .classes = classes(&.{"dot"}) }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    const card: zui.style.Box = .{ .classes = classes(&.{"card"}) };
    {
        const node = ui.open(card);
        defer ui.close(node);
        dots(ui);
    }
    {
        const node = ui.open(card.with(.{ .padding = .all(0), .direction = .column, .radius = .all(0) }));
        defer ui.close(node);
        dots(ui);
    }
    {
        const node = ui.open(card.with(.{ .gap = 0, .border = .{ .widths = .all(0) } }));
        defer ui.close(node);
        dots(ui);
    }
}
