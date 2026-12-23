//! An inline box paints a gradient and the colors of its border on each line
//! it reaches (css-break-3 §5.4), and `text-box-trim` cuts its background to
//! the height of its capitals (css-inline-3 §6.2).

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn stretch(ui: *zui.Ui, comptime class: []const u8, words: []const u8) void {
    const span = ui.open(.{ .classes = classes(&.{class}) });
    defer ui.close(span);
    ui.write(words, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    inline for (.{
        .{ "graded", "a graded stretch that goes on" },
        .{ "edged", "an edged stretch that goes on" },
        .{ "framed", "a framed stretch that goes on" },
    }) |case| {
        const p = ui.openParagraph(.{ .classes = classes(&.{"line"}) }, .{});
        defer ui.closeParagraph(p);
        ui.write("A line and ", .{});
        stretch(ui, case[0], case[1]);
        ui.write(" after it", .{});
    }
    const p = ui.openParagraph(.{ .classes = classes(&.{"line"}) }, .{});
    defer ui.closeParagraph(p);
    stretch(ui, "capped", "HEIGHT");
    ui.write(" of the capitals, ", .{});
    stretch(ui, "padded", "PADDED");
}
