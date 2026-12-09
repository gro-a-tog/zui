//! Background layers that blend with the layers and the color under them,
//! as compositing-1 §background-blend-mode blends them, inside the element
//! alone: multiply, screen and difference over a color, two layers of
//! different modes, overlay inside rounded corners, a layer that
//! multiplies with the one under it and no color, and a layer that
//! multiplies on a gray page and so draws as it is, since the layers blend
//! as an isolated group.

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
    inline for (.{ .{ "multiply", "screen", "difference" }, .{ "two", "rounded", "bare" } }) |names| {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        inline for (names) |name| box(ui, name);
    }
    const gray = ui.open(.{ .classes = classes(&.{"gray"}) });
    defer ui.close(gray);
    box(ui, "isolated");
}

fn box(ui: *zui.Ui, comptime class: []const u8) void {
    const element = ui.open(.{ .classes = classes(&.{class}) });
    ui.close(element);
}
