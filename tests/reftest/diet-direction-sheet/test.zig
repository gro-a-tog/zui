//! `direction` and `unicode-bidi` from a sheet read at run time, which the
//! body never declares: a paragraph reads right to left and starts each
//! line at the right, an inline box isolates its Hebrew from the number
//! after it, the same box with no isolate lets the number join the Hebrew
//! run, and `plaintext` gives a paragraph the direction of its first strong
//! character.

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

fn paragraph(ui: *zui.Ui, comptime kind: []const u8, text: []const u8) void {
    const p = ui.openParagraph(.{ .classes = classes(&.{ "para", kind }) }, .{});
    defer ui.closeParagraph(p);
    ui.write(text, .{});
}

fn named(ui: *zui.Ui, comptime kind: []const u8, comptime box: []const []const u8) void {
    const p = ui.openParagraph(.{ .classes = classes(&.{ "para", kind }) }, .{});
    defer ui.closeParagraph(p);
    ui.write("User ", .{});
    const span = ui.open(.{ .classes = classes(box) });
    ui.write("\u{5e9}\u{5dc}\u{5d5}\u{5dd}", .{});
    ui.close(span);
    ui.write(" 3 posts", .{});
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    ui.styleText(.{ .font = .{ .family = .named("Inter") }, .line_height = 20 });
    paragraph(ui, "one", "\u{5e9}\u{5d5}\u{5e8}\u{5d4} \u{5e8}\u{5d0}\u{5e9}\u{5d5}\u{5e0}\u{5d4} \u{5de}\u{5d9}\u{5d5}\u{5e9}\u{5e8}\u{5ea} \u{5dc}\u{5d9}\u{5de}\u{5d9}\u{5df}.");
    named(ui, "two", &.{ "name", "alone" });
    named(ui, "three", &.{"name"});
    paragraph(ui, "four", "\u{5e1}\u{5d5}\u{5e3} \u{5d4}\u{5d3}\u{5e8}\u{5da}, ok.");
}
