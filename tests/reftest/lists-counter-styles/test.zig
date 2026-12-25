//! @counter-style rules of each system, with a prefix, a suffix, a pad, a
//! negative sign, a range whose fallback writes the values past it, and a
//! rule that extends another, in a sheet read at run time.

const zui = @import("zui");

pub const files: []const zui.text.File = &.{.{ .name = "Inter-Whole-Subset.ttf", .bytes = @embedFile("Inter-Whole-Subset.ttf") }};

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn item(ui: *zui.Ui, words: []const u8) void {
    const p = ui.openParagraph(.{ .classes = classes(&.{"li"}) }, .{});
    defer ui.closeParagraph(p);
    ui.write(words, .{});
}

fn list(ui: *zui.Ui, comptime style: []const u8, comptime words: []const []const u8) void {
    const ol = ui.open(.{ .classes = classes(&.{ "ol", style }) });
    defer ui.close(ol);
    inline for (words) |each| item(ui, each);
}

fn row(ui: *zui.Ui, comptime styles: []const []const u8, comptime words: []const []const []const u8) void {
    const r = ui.open(.{ .classes = classes(&.{"row"}) });
    defer ui.close(r);
    inline for (styles, words) |style, each| list(ui, style, each);
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    const counted: []const []const u8 = &.{ "one", "two", "three" };
    row(ui, &.{ "paren", "few", "ab" }, &.{ counted, counted, counted });
    row(ui, &.{ "marks", "padded", "coins" }, &.{ counted, &.{ "eight", "nine", "ten" }, &.{ "14", "15", "16" } });
    row(ui, &.{ "signed", "stars", "low" }, &.{ &.{ "-1", "0", "1" }, counted, counted });
}
