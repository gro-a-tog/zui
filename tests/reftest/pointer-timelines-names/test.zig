//! Bars that grow by the timeline that the chart around them names, and a
//! strip that follows the last box of the page.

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
    inline for (.{ "wide", "narrow" }) |width| {
        const chart = ui.open(.{ .classes = classes(&.{ "chart", width }) });
        defer ui.close(chart);
        inline for (.{ "b0", "b1", "b2", "b3", "b4" }) |name| ui.close(ui.open(.{ .classes = classes(&.{ "bar", name }) }));
    }
    ui.close(ui.open(.{ .classes = classes(&.{"strip"}) }));
    ui.close(ui.open(.{ .classes = classes(&.{"last"}) }));
}
