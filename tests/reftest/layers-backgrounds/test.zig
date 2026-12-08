//! Background layers from a sheet read at run time: a gradient clipped to
//! the text of a heading and to the texts of two children, a color
//! clipped to the text, and layers placed by three and four values and by
//! the longhands of `background-position`.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn line(ui: *zui.Ui, comptime name: []const u8, bytes: []const u8) void {
    const box = ui.open(.{ .classes = classes(&.{name}) });
    defer ui.close(box);
    ui.write(bytes, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    line(ui, "heading", "Gradient text");
    {
        const children = ui.open(.{ .classes = classes(&.{"children"}) });
        defer ui.close(children);
        ui.write("Two", .{});
        ui.write("children", .{});
    }
    line(ui, "colored", "A color clipped");
    const row = ui.open(.{ .classes = classes(&.{"row"}) });
    defer ui.close(row);
    inline for (.{ "four", "three", "longhands" }) |name| ui.close(ui.open(.{ .classes = classes(&.{ "tile", name }) }));
}
