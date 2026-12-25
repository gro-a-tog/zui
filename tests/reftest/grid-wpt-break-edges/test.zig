//! The start edge of an inline box that a line break follows with no text
//! between stays on the line that the break ends (css-break-3 §5.4).

const zui = @import("zui");

/// The Hebrew letters come from a font of the machine.
pub const system_fonts = true;

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// A paragraph with a box of the classes `names` around `inside`, after
/// `before`.
fn write(ui: *zui.Ui, comptime cell: []const []const u8, before: []const u8, comptime names: []const []const u8, inside: []const u8) void {
    const p = ui.openParagraph(.{ .classes = classes(cell) }, .{});
    defer ui.closeParagraph(p);
    ui.write(before, .{});
    const box = ui.open(.{ .classes = classes(names) });
    defer ui.close(box);
    ui.write(inside, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    write(ui, &.{"cell"}, "x", &.{"edge"}, "\nbb");
    write(ui, &.{"cell"}, "x ", &.{"edge"}, "\nbb");
    write(ui, &.{"cell"}, "x", &.{"edge"}, "\n\nbb");
    write(ui, &.{ "cell", "right" }, "x", &.{"edge"}, "\nbb");
    write(ui, &.{"cell"}, "", &.{"edge"}, "\nbb");
    write(ui, &.{"cell"}, "x", &.{ "edge", "clone" }, "\nbb");
    write(ui, &.{ "cell", "narrow" }, "aa", &.{"edge"}, " bb");
    write(ui, &.{ "cell", "narrow" }, "aa ", &.{"edge"}, " bb");
    write(ui, &.{ "cell", "narrow" }, "aa", &.{ "edge", "clone" }, " bb");
    {
        const p = ui.openParagraph(.{ .classes = classes(&.{"cell"}) }, .{});
        defer ui.closeParagraph(p);
        ui.write("x", .{});
        {
            const look = ui.open(.{ .classes = classes(&.{"look"}) });
            defer ui.close(look);
            const edge = ui.open(.{ .classes = classes(&.{"edge"}) });
            defer ui.close(edge);
            ui.write("\nbb", .{});
        }
        ui.write("y", .{});
    }
    {
        const p = ui.openParagraph(.{ .classes = classes(&.{ "cell", "narrow" }) }, .{});
        defer ui.closeParagraph(p);
        const look = ui.open(.{ .classes = classes(&.{"look"}) });
        defer ui.close(look);
        {
            const edge = ui.open(.{ .classes = classes(&.{"edge"}) });
            defer ui.close(edge);
            ui.write("aa", .{});
        }
        ui.write(" bb", .{});
    }
    write(ui, &.{"cell"}, "x", &.{ "edge", "turned" }, "\n\u{5d0}\u{5d1}");
}
