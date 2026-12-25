//! The first and the last baselines that a grid, a subgrid, a column and a row
//! that wrap, a table and a scroll container give the row they are in, and
//! those of a grid in a line of text (css-align-3 section 9.1).

const zui = @import("zui");

const Box = struct { classes: []const []const u8, children: []const Box = &.{} };

const boxes = [_]Box{
    .{ .classes = &.{"grid"}, .children = &.{ low, shared, .{ .classes = &.{ "low", "shared" } }, high } },
    .{ .classes = &.{"nested"}, .children = &.{ .{ .classes = &.{"subgrid"}, .children = &.{ low, shared, low } }, high } },
    .{ .classes = &.{"wrapped"}, .children = &.{ low, high, high, low } },
    .{ .classes = &.{"back"}, .children = &.{ wrap(low), wrap(high), wrap(high), wrap(low) } },
    .{ .classes = &.{"table"}, .children = &.{
        .{ .classes = &.{"table-row"}, .children = &.{ cell(low), cell(high) } },
        .{ .classes = &.{"table-row"}, .children = &.{ cell(high), cell(low) } },
    } },
    .{ .classes = &.{"under"}, .children = &.{high} },
    .{ .classes = &.{"over"}, .children = &.{.{ .classes = &.{"high"}, .children = &.{low} }} },
};

const low: Box = .{ .classes = &.{"low"} };
const high: Box = .{ .classes = &.{"high"} };
const shared: Box = .{ .classes = &.{ "high", "shared" } };

fn wrap(comptime child: Box) Box {
    return .{ .classes = &.{"wrap"}, .children = &.{child} };
}

fn cell(comptime child: Box) Box {
    return .{ .classes = &.{"cell"}, .children = &.{child} };
}

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn declareBox(ui: *zui.Ui, comptime box: Box) void {
    const node = ui.open(.{ .classes = classes(box.classes) });
    defer ui.close(node);
    inline for (box.children) |child| declareBox(ui, child);
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const text = ui.openParagraph(.{ .classes = classes(&.{"text"}) }, .{});
        defer ui.closeParagraph(text);
        ui.write("On ", .{});
        declareBox(ui, .{ .classes = &.{ "grid", "inline" }, .children = &.{ low, shared } });
        ui.write(" a line ", .{});
        declareBox(ui, .{ .classes = &.{ "grid", "inline" }, .children = &.{ high, .{ .classes = &.{ "low", "shared" } } } });
        ui.write(" of text", .{});
    }
    inline for (.{ &.{"row"}, &.{ "row", "last" } }) |names| {
        const row = ui.open(.{ .classes = classes(names) });
        defer ui.close(row);
        declareBox(ui, .{ .classes = &.{"mark"} });
        inline for (boxes) |box| declareBox(ui, box);
    }
}
