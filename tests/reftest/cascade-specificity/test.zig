//! Cells that several rules of a sheet read at run time style at once,
//! where specificity decides between them and then the order of the
//! rules: a type and a class over a class, two classes over a later one,
//! an id over classes, a child combinator with a position, `:not()`, and
//! attribute selectors. The elements declare only what selectors read.

const zui = @import("zui");

const div: zui.Tape.Tag = .named("div");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn cell(ui: *zui.Ui, box: zui.style.Box) void {
    var declared = box;
    declared.tag = div;
    ui.close(ui.open(declared));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .tag = div, .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const row = ui.open(.{ .tag = div, .classes = classes(&.{"row"}) });
        defer ui.close(row);
        cell(ui, .{ .classes = classes(&.{"cell"}) });
        cell(ui, .{ .classes = classes(&.{ "cell", "hot" }) });
        cell(ui, .{ .id = .named("third"), .classes = classes(&.{ "cell", "hot" }) });
        cell(ui, .{ .classes = classes(&.{ "cell", "cold" }) });
    }
    const row = ui.open(.{ .tag = div, .classes = classes(&.{"row"}) });
    defer ui.close(row);
    cell(ui, .{ .classes = classes(&.{"cell"}), .attributes = &.{.{ .name = .named("data-kind"), .value = "wide" }} });
    cell(ui, .{ .classes = classes(&.{ "cell", "tall" }) });
    cell(ui, .{ .classes = classes(&.{ "cell", "cold", "hot" }) });
}
