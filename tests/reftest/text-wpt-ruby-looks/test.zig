//! A base and its annotation have looks of their own, a line makes room for its
//! annotations over it and under it, and an inline box with padding after the last
//! forced break has a line (css-ruby-1 §3.4 and CSS 2.2 §9.4.2).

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

/// What a line holds: text, a base with the annotation over it, or a box of text.
const Part = union(enum) { text: []const u8, ruby: [2][]const u8, box: []const u8 };

/// A paragraph of the class `line` and of `class`, which holds `parts`.
fn paragraph(ui: *zui.Ui, comptime class: []const u8, parts: []const Part) void {
    const p = ui.openParagraph(.{ .classes = classes(&.{ "line", class }) }, .{});
    defer ui.closeParagraph(p);
    for (parts) |part| switch (part) {
        .text => |words| ui.write(words, .{}),
        .ruby => |pair| {
            const ruby = ui.open(.{ .classes = classes(&.{"ruby"}) });
            defer ui.close(ruby);
            ui.write(pair[0], .{});
            const annotation = ui.openParagraph(.{ .classes = classes(&.{"annotation"}) }, .{});
            defer ui.closeParagraph(annotation);
            ui.write(pair[1], .{});
        },
        .box => |words| {
            const box = ui.open(.{ .classes = classes(&.{"box"}), .display = .@"inline" });
            defer ui.close(box);
            if (words.len != 0) ui.write(words, .{});
        },
    };
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const column = ui.open(.{ .classes = classes(&.{"column"}) });
        defer ui.close(column);
        paragraph(ui, "plain", &.{ .{ .text = "国" }, .{ .ruby = .{ "音", "おん" } }, .{ .text = "国" }, .{ .ruby = .{ "志", "こころざし" } }, .{ .text = "家" } });
        paragraph(ui, "tall", &.{ .{ .text = "国" }, .{ .ruby = .{ "音", "おん" } }, .{ .text = "国\n国" }, .{ .ruby = .{ "志", "こころ" } }, .{ .text = "家" } });
        paragraph(ui, "under", &.{ .{ .text = "国" }, .{ .ruby = .{ "音", "おん" } }, .{ .text = "国\n国" }, .{ .ruby = .{ "志", "こころ" } }, .{ .text = "家" } });
    }
    {
        const column = ui.open(.{ .classes = classes(&.{"column"}) });
        defer ui.close(column);
        paragraph(ui, "plain", &.{ .{ .text = "国家\n" }, .{ .box = "" } });
        paragraph(ui, "plain", &.{ .{ .text = "国家\n" }, .{ .box = "国" }, .{ .ruby = .{ "音", "おん" } } });
        paragraph(ui, "justify", &.{ .{ .text = "a " }, .{ .ruby = .{ "bcd", "x" } }, .{ .text = " c " }, .{ .ruby = .{ "d", "e" } }, .{ .text = " ab cd ef" } });
    }
}
