//! Border boxes whose sizes are less than their borders and padding.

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
    inline for (.{ "block", "share", "most", "row", "across", "basis", "portion", "down", "floats", "grid", "cross", "out" }) |name| {
        const cell = ui.open(.{ .classes = classes(&.{ "cell", name }) });
        defer ui.close(cell);
        ui.close(ui.open(.{ .classes = classes(&.{"one"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{"two"}) }));
    }
}
