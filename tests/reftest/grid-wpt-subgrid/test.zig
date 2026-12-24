//! Subgrids with gaps of their own and with bare edges (css-grid-2 §9), a grid
//! that its maximum height cuts, and items that overlap in their `order`
//! (css-flexbox-1 §5.4).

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
        const grid_2 = ui.open(.{ .classes = classes(&.{"grid"}) });
        defer ui.close(grid_2);
        {
            const sub_3 = ui.open(.{ .classes = classes(&.{"sub"}) });
            defer ui.close(sub_3);
            leaf(ui, &.{"item"});
            leaf(ui, &.{"item"});
            leaf(ui, &.{"item"});
        }
        {
            const sub_3 = ui.open(.{ .classes = classes(&.{ "sub", "wide" }) });
            defer ui.close(sub_3);
            leaf(ui, &.{"item"});
            leaf(ui, &.{"item"});
            leaf(ui, &.{"item"});
        }
        {
            const sub_3 = ui.open(.{ .classes = classes(&.{ "sub", "wide" }) });
            defer ui.close(sub_3);
            {
                const sub_4 = ui.open(.{ .classes = classes(&.{ "sub", "wide" }) });
                defer ui.close(sub_4);
                leaf(ui, &.{"item"});
                leaf(ui, &.{"item"});
                leaf(ui, &.{"item"});
            }
        }
        {
            const sub_3 = ui.open(.{ .classes = classes(&.{ "sub", "none" }) });
            defer ui.close(sub_3);
            leaf(ui, &.{"item"});
            leaf(ui, &.{"item"});
            leaf(ui, &.{"item"});
        }
    }
    {
        const auto_2 = ui.open(.{ .classes = classes(&.{"auto"}) });
        defer ui.close(auto_2);
        {
            const edges_3 = ui.open(.{ .classes = classes(&.{"edges"}) });
            defer ui.close(edges_3);
            leaf(ui, &.{"one"});
        }
    }
    {
        const cut_2 = ui.open(.{ .classes = classes(&.{"cut"}) });
        defer ui.close(cut_2);
        leaf(ui, &.{"top"});
        leaf(ui, &.{"item"});
    }
    {
        const over_2 = ui.open(.{ .classes = classes(&.{"over"}) });
        defer ui.close(over_2);
        leaf(ui, &.{"a"});
        leaf(ui, &.{"b"});
        leaf(ui, &.{"c"});
        leaf(ui, &.{"out"});
    }
}
