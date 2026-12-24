//! The align-content of block containers and table cells (css-align-3 §5.1.1).

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// An element with no child.
fn leaf(ui: *zui.Ui, comptime names: []const []const u8) void {
    ui.close(ui.open(.{ .classes = classes(names) }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const block_2 = ui.open(.{ .classes = classes(&.{ "block", "center" }) });
        defer ui.close(block_2);
        leaf(ui, &.{"item"});
        leaf(ui, &.{"item"});
    }
    {
        const block_2 = ui.open(.{ .classes = classes(&.{ "block", "end" }) });
        defer ui.close(block_2);
        leaf(ui, &.{"item"});
        leaf(ui, &.{"item"});
    }
    {
        const block_2 = ui.open(.{ .classes = classes(&.{ "block", "around" }) });
        defer ui.close(block_2);
        leaf(ui, &.{"item"});
    }
    {
        const block_2 = ui.open(.{ .classes = classes(&.{ "block", "last" }) });
        defer ui.close(block_2);
        leaf(ui, &.{"item"});
    }
    {
        const block_2 = ui.open(.{ .classes = classes(&.{ "block", "small", "center" }) });
        defer ui.close(block_2);
        leaf(ui, &.{"tall"});
    }
    {
        const block_2 = ui.open(.{ .classes = classes(&.{ "block", "small", "unsafe" }) });
        defer ui.close(block_2);
        leaf(ui, &.{"tall"});
    }
    {
        const block_2 = ui.open(.{ .classes = classes(&.{ "block", "small", "end" }) });
        defer ui.close(block_2);
        leaf(ui, &.{"tall"});
    }
    {
        const block_2 = ui.open(.{ .classes = classes(&.{ "block", "end" }) });
        defer ui.close(block_2);
        leaf(ui, &.{"side"});
        leaf(ui, &.{"item"});
    }
    {
        const block_2 = ui.open(.{ .classes = classes(&.{ "block", "center" }) });
        defer ui.close(block_2);
        leaf(ui, &.{"out"});
        leaf(ui, &.{"tall"});
        leaf(ui, &.{"out"});
    }
    {
        const block_2 = ui.open(.{ .classes = classes(&.{ "block", "end" }) });
        defer ui.close(block_2);
        leaf(ui, &.{"out"});
    }
    {
        const block_2 = ui.open(.{ .classes = classes(&.{ "block", "fitted", "center" }) });
        defer ui.close(block_2);
        leaf(ui, &.{"item"});
    }
    {
        const words_2 = ui.openParagraph(.{ .classes = classes(&.{ "words", "center" }) }, .{});
        defer ui.closeParagraph(words_2);
        ui.write("Two lines of text", .{});
    }
    {
        const table_2 = ui.open(.{ .classes = classes(&.{"table"}) });
        defer ui.close(table_2);
        {
            const line_3 = ui.open(.{ .classes = classes(&.{"line"}) });
            defer ui.close(line_3);
            {
                const cell_4 = ui.open(.{ .classes = classes(&.{"cell"}) });
                defer ui.close(cell_4);
                leaf(ui, &.{"dot"});
            }
            {
                const cell_4 = ui.open(.{ .classes = classes(&.{ "cell", "center" }) });
                defer ui.close(cell_4);
                leaf(ui, &.{"dot"});
            }
            {
                const cell_4 = ui.open(.{ .classes = classes(&.{ "cell", "end" }) });
                defer ui.close(cell_4);
                leaf(ui, &.{"dot"});
            }
        }
    }
    {
        const text_2 = ui.openParagraph(.{ .classes = classes(&.{"text"}) }, .{});
        defer ui.closeParagraph(text_2);
        ui.write("On ", .{});
        {
            const within_3 = ui.open(.{ .classes = classes(&.{"within"}) });
            defer ui.close(within_3);
            ui.write("a", .{});
        }
        ui.write(" line ", .{});
        {
            const within_3 = ui.open(.{ .classes = classes(&.{ "within", "low" }) });
            defer ui.close(within_3);
            ui.write("b", .{});
        }
    }
}
