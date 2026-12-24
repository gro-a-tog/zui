//! Shares of a height that nothing makes definite, floats with a share of a
//! definite height, the names and the last track of a subgrid, and a column whose
//! item takes its width from its flexed height (css-sizing-3 §5.2.1,
//! css-grid-2 §9, css-flexbox-1 §9.8).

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
        const flow_2 = ui.open(.{ .classes = classes(&.{"flow"}) });
        defer ui.close(flow_2);
        {
            const share_3 = ui.open(.{ .classes = classes(&.{"share"}) });
            defer ui.close(share_3);
            leaf(ui, &.{"deep"});
        }
        leaf(ui, &.{"last"});
        leaf(ui, &.{"bare"});
        leaf(ui, &.{"last"});
        leaf(ui, &.{"sum"});
    }
    {
        const root_2 = ui.open(.{ .classes = classes(&.{"root"}) });
        defer ui.close(root_2);
        leaf(ui, &.{"left"});
        leaf(ui, &.{"right"});
        leaf(ui, &.{"beside"});
    }
    {
        const column_2 = ui.open(.{ .classes = classes(&.{"column"}) });
        defer ui.close(column_2);
        leaf(ui, &.{"square"});
    }
    {
        const grid_2 = ui.open(.{ .classes = classes(&.{"grid"}) });
        defer ui.close(grid_2);
        leaf(ui, &.{"area"});
        {
            const sub_3 = ui.open(.{ .classes = classes(&.{"sub"}) });
            defer ui.close(sub_3);
            leaf(ui, &.{"named"});
            leaf(ui, &.{"past"});
            leaf(ui, &.{"item"});
            leaf(ui, &.{"item"});
            leaf(ui, &.{"item"});
        }
    }
}
