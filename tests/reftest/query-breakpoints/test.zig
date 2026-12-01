//! A page that stacks at a narrow width, puts its sidebar beside the
//! content from 480 pixels, and adds a third column from 720, drawn at a
//! width on each side of both breakpoints.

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
    ui.close(ui.open(.{ .classes = classes(&.{"header"}) }));
    const main = ui.open(.{ .classes = classes(&.{"main"}) });
    defer ui.close(main);
    ui.close(ui.open(.{ .classes = classes(&.{"side"}) }));
    ui.close(ui.open(.{ .classes = classes(&.{"content"}) }));
    ui.close(ui.open(.{ .classes = classes(&.{"extra"}) }));
}
