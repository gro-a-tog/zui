//! Blocks that a maximum height cuts, as a length, a share of the height
//! around them and over a `min-content` height, and beside a float, which
//! keep the margin of their last child inside, beside one that fits its
//! maximum and one that a minimum raises (CSS 2.2 §8.3.1 and §10.7).

const zui = @import("zui");

pub const known_difference = "WebKitGTK 2.54 lets the margin of a last child out of a block that max-height cuts, which WebKit stopped doing in 2.55.2, so the line under each of the first four blocks stands 34 lower in its picture";

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn column(ui: *zui.Ui, comptime kind: []const u8, has_float: bool) void {
    const around = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(around);
    {
        const box = ui.open(.{ .classes = classes(&.{ "box", kind }) });
        defer ui.close(box);
        if (has_float) ui.close(ui.open(.{ .classes = classes(&.{"float"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{"last"}) }));
    }
    ui.close(ui.open(.{ .classes = classes(&.{"line"}) }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    column(ui, "cut", false);
    column(ui, "share", false);
    column(ui, "least", false);
    column(ui, "cut", true);
    column(ui, "roomy", false);
    column(ui, "raised", false);
}
