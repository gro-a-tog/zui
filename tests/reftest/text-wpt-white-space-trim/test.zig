//! `white-space-trim` drops the white space inside the ends of a box and around it
//! (css-text-4 §4.2).

const zui = @import("zui");

pub const known_difference = "WebKitGTK reads no white-space-trim and keeps the spaces";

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
    {
        const p = ui.openParagraph(.{ .classes = classes(&.{"line"}) }, .{});
        defer ui.closeParagraph(p);
        ui.write("a ", .{});
        {
            const span = ui.open(.{ .classes = classes(&.{ "look", "inner" }) });
            defer ui.close(span);
            ui.write(" inner ", .{});
        }
        ui.write(" b", .{});
    }
    {
        const p = ui.openParagraph(.{ .classes = classes(&.{"line"}) }, .{});
        defer ui.closeParagraph(p);
        ui.write("a ", .{});
        {
            const span = ui.open(.{ .classes = classes(&.{ "look", "around" }) });
            defer ui.close(span);
            ui.write(" around ", .{});
        }
        ui.write(" b", .{});
    }
}
