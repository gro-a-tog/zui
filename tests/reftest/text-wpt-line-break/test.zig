//! `line-break` says how strictly a Japanese line keeps a small kana, a mark or a
//! hyphen off its start (css-text-3 §5.3).

const zui = @import("zui");

pub const system_fonts = true;

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn in(comptime language: []const u8) []const zui.style.Attribute {
    return comptime &.{.{ .name = .named("lang"), .value = language }};
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    {
        const p = ui.openParagraph(.{ .classes = classes(&.{ "line", "loose" }), .attributes = in("ja") }, .{});
        defer ui.closeParagraph(p);
        ui.write("ああああぁいい", .{});
    }
    {
        const p = ui.openParagraph(.{ .classes = classes(&.{ "line", "normal" }), .attributes = in("ja") }, .{});
        defer ui.closeParagraph(p);
        ui.write("ああああぁいい", .{});
    }
    {
        const p = ui.openParagraph(.{ .classes = classes(&.{ "line", "strict" }), .attributes = in("ja") }, .{});
        defer ui.closeParagraph(p);
        ui.write("ああああぁいい", .{});
    }
    {
        const p = ui.openParagraph(.{ .classes = classes(&.{ "line", "loose" }), .attributes = in("ja") }, .{});
        defer ui.closeParagraph(p);
        ui.write("漢漢漢漢〜漢漢", .{});
    }
    {
        const p = ui.openParagraph(.{ .classes = classes(&.{ "line", "normal" }), .attributes = in("ja") }, .{});
        defer ui.closeParagraph(p);
        ui.write("漢漢漢漢〜漢漢", .{});
    }
}
