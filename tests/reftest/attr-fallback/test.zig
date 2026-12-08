//! attr() in `content` shows each element's own attribute, and its
//! fallback where the element has none, in a sheet read at run time.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn line(ui: *zui.Ui, comptime class: []const u8, attributes: []const zui.style.Attribute, words: []const u8) void {
    const p = ui.openParagraph(.{ .classes = classes(&.{class}), .attributes = attributes }, .{});
    defer ui.closeParagraph(p);
    ui.write(words, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    line(ui, "tip", &.{.{ .name = .named("data-label"), .value = "Save" }}, "writes the file");
    line(ui, "tip", &.{.{ .name = .named("data-label"), .value = "Open a file" }}, "reads one");
    line(ui, "tip", &.{}, "has no label");
    line(ui, "key", &.{.{ .name = .named("data-key"), .value = "Ctrl+Q" }}, "Quit");
}
