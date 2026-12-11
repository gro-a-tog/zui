//! Strings in `content` make a box before and after each element's text,
//! and two strings end to end make one text, in a sheet read at run time.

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
    {
        const quote = ui.open(.{ .classes = classes(&.{"quote"}) });
        defer ui.close(quote);
        ui.write("middle", .{});
    }
    const step = ui.open(.{ .classes = classes(&.{ "quote", "step" }) });
    defer ui.close(step);
    ui.write("the first step", .{});
}
