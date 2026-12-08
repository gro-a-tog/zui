//! open-quote and close-quote nest, each depth taking its pair of quotes,
//! the no- forms move the depth and show nothing, and quotes: auto takes
//! the quotes of the element's language, in a sheet read at run time.

const zui = @import("zui");

pub const known_difference = "every quote is the one WebKit draws, and about 40 pixels of the letters beside the quote boxes of the first, fifth and sixth lines differ, " ++
    "where WebKit stands a text after a box whose width has a fraction of a pixel apart from zui, as generated-strings records (.audit/probes/generated-content/README.md)";

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn quoted(ui: *zui.Ui, comptime names: []const []const u8, words: []const u8) void {
    const q = ui.open(.{ .classes = classes(names) });
    defer ui.close(q);
    ui.write(words, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const q = ui.open(.{ .classes = classes(&.{"q"}) });
        defer ui.close(q);
        ui.write("she said ", .{});
        quoted(ui, &.{"q"}, "no");
        ui.write(" twice", .{});
    }
    {
        const q = ui.open(.{ .classes = classes(&.{ "q", "custom" }) });
        defer ui.close(q);
        ui.write("outer ", .{});
        quoted(ui, &.{"q"}, "inner");
        ui.write(" outer", .{});
    }
    {
        const skip = ui.open(.{ .classes = classes(&.{"skip"}) });
        defer ui.close(skip);
        quoted(ui, &.{"q"}, "skipped a level");
    }
    quoted(ui, &.{ "q", "none" }, "no quotes at all");
    {
        const de = ui.open(.{ .classes = classes(&.{"de"}), .attributes = &.{.{ .name = .named("lang"), .value = "de" }} });
        defer ui.close(de);
        const q = ui.open(.{ .classes = classes(&.{"q"}) });
        defer ui.close(q);
        ui.write("sagte ", .{});
        quoted(ui, &.{"q"}, "nein");
    }
    const outer = ui.open(.{ .classes = classes(&.{"q"}) });
    defer ui.close(outer);
    const middle = ui.open(.{ .classes = classes(&.{"q"}) });
    defer ui.close(middle);
    quoted(ui, &.{"q"}, "three deep");
}
