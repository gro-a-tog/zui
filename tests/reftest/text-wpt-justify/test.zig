//! `text-align: justify` spreads a Japanese line beside each of its characters,
//! across an inline box too, and `text-align-last` gives the last line a side of
//! its own (css-text-3 §6).

const zui = @import("zui");

pub const system_fonts = true;

pub const known_difference = "WebKitGTK spreads a line at its spaces alone, so its Japanese lines keep their widths";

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
        const p = ui.openParagraph(.{ .classes = classes(&.{"spread"}), .attributes = comptime &.{.{ .name = .named("lang"), .value = "ja" }} }, .{});
        defer ui.closeParagraph(p);
        ui.write("日本語の文章はこの幅に", .{});
        const span = ui.open(.{ .classes = classes(&.{"mark"}) });
        ui.write("合わせて両", .{});
        ui.close(span);
        ui.write("端がそろえられて並ぶ", .{});
    }
}
