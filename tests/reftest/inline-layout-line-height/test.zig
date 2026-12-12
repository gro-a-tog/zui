//! An `inline-block` whose own `line-height` sets the height of its own
//! lines, larger and then smaller than that of the paragraph it stands
//! in, whose line grows to hold it (CSS 2.2 §10.8.1).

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
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    inline for (.{ .{ "tall", "two lines far apart" }, .{ "tight", "two lines close by" } }) |entry| {
        const p = ui.openParagraph(.{ .classes = classes(&.{"para"}) }, .{});
        defer ui.closeParagraph(p);
        ui.write("Before ", .{});
        {
            const block = ui.openParagraph(.{ .classes = classes(&.{entry[0]}) }, .{});
            defer ui.closeParagraph(block);
            ui.write(entry[1], .{});
        }
        ui.write(" and the text after the box.", .{});
    }
}
