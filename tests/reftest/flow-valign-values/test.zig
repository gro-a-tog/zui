//! Every value of `vertical-align` (CSS 2.2 section 10.8.1) from a sheet
//! read at run time: `sub`, `super`, `text-top`, `text-bottom`, lengths of
//! either sign, and percentages of the line height, on inline boxes of a
//! smaller font and on atomic inlines beside text.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// A box that the sheet sizes and colors.
const Atom = struct {
    pub const Props = struct {};

    pub fn render(_: *Atom, ui: *zui.Ui, _: Props) !void {
        ui.close(ui.open(.{ .classes = classes(&.{"box"}) }));
    }
};

fn span(ui: *zui.Ui, comptime name: []const u8, words: []const u8) void {
    const box = ui.open(.{ .classes = classes(&.{ "small", name }) });
    defer ui.close(box);
    ui.write(words, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    {
        const p = ui.openParagraph(.{ .id = .index(0), .classes = classes(&.{"para"}) }, .{});
        defer ui.closeParagraph(p);
        ui.write("H", .{});
        span(ui, "sub", "sub");
        ui.write("O x", .{});
        span(ui, "super", "super");
        ui.write(" ", .{});
        span(ui, "text-top", "text-top");
        ui.write(" ", .{});
        span(ui, "text-bottom", "text-bottom");
    }
    {
        const p = ui.openParagraph(.{ .id = .index(1), .classes = classes(&.{"para"}) }, .{});
        defer ui.closeParagraph(p);
        ui.write("Up ", .{});
        span(ui, "up", "five");
        ui.write(" down ", .{});
        span(ui, "down", "quarter");
        ui.write(" half ", .{});
        span(ui, "half", "50%");
        ui.write(" under ", .{});
        span(ui, "under", "-30%");
    }
    const p = ui.openParagraph(.{ .id = .index(2), .classes = classes(&.{"para"}) }, .{});
    defer ui.closeParagraph(p);
    ui.write("Boxes ", .{});
    inline for (.{ "sub", "super", "text-top", "text-bottom", "up", "half", "under" }, 0..) |name, index| {
        _ = ui.mount(Atom, .{}, .{ .id = .index(index), .classes = classes(&.{name}) });
        ui.write(" ", .{});
    }
    ui.write("end", .{});
}
