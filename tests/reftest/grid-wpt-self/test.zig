//! The justify-self of blocks and of boxes out of flow (css-align-3 §6.1).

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
        const block_2 = ui.open(.{ .classes = classes(&.{"block"}) });
        defer ui.close(block_2);
        {
            const item_3 = ui.open(.{ .classes = classes(&.{ "item", "right" }) });
            defer ui.close(item_3);
            leaf(ui, &.{"dot"});
        }
        {
            const item_3 = ui.open(.{ .classes = classes(&.{ "item", "center" }) });
            defer ui.close(item_3);
            leaf(ui, &.{"dot"});
        }
        leaf(ui, &.{ "item", "end", "half" });
        leaf(ui, &.{ "item", "fill" });
        {
            const item_3 = ui.open(.{ .classes = classes(&.{ "item", "left" }) });
            defer ui.close(item_3);
            leaf(ui, &.{"dot"});
        }
        {
            const item_3 = ui.open(.{ .classes = classes(&.{ "item", "auto", "right" }) });
            defer ui.close(item_3);
            leaf(ui, &.{"dot"});
        }
    }
    {
        const block_2 = ui.open(.{ .classes = classes(&.{ "block", "rtl" }) });
        defer ui.close(block_2);
        {
            const item_3 = ui.open(.{ .classes = classes(&.{ "item", "right" }) });
            defer ui.close(item_3);
            leaf(ui, &.{"dot"});
        }
        {
            const item_3 = ui.open(.{ .classes = classes(&.{ "item", "center" }) });
            defer ui.close(item_3);
            leaf(ui, &.{"dot"});
        }
        leaf(ui, &.{ "item", "end", "half" });
        {
            const item_3 = ui.open(.{ .classes = classes(&.{ "item", "left" }) });
            defer ui.close(item_3);
            leaf(ui, &.{"dot"});
        }
        leaf(ui, &.{ "item", "selfend", "half" });
    }
    {
        const block_2 = ui.open(.{ .classes = classes(&.{"block"}) });
        defer ui.close(block_2);
        leaf(ui, &.{ "item", "wide", "center" });
        leaf(ui, &.{ "item", "wide", "safe" });
        {
            const item_3 = ui.open(.{ .classes = classes(&.{ "item", "apart", "end" }) });
            defer ui.close(item_3);
            leaf(ui, &.{"dot"});
        }
        leaf(ui, &.{ "item", "apart", "center", "half" });
    }
    {
        const block_2 = ui.open(.{ .classes = classes(&.{"block"}) });
        defer ui.close(block_2);
        leaf(ui, &.{"side"});
        {
            const item_3 = ui.open(.{ .classes = classes(&.{ "item", "end" }) });
            defer ui.close(item_3);
            leaf(ui, &.{"dot"});
        }
        leaf(ui, &.{ "item", "right", "half" });
    }
    {
        const block_2 = ui.open(.{ .classes = classes(&.{"block"}) });
        defer ui.close(block_2);
        {
            const out_3 = ui.open(.{ .classes = classes(&.{ "out", "all", "center", "down" }) });
            defer ui.close(out_3);
            leaf(ui, &.{"dot"});
        }
    }
    {
        const block_2 = ui.open(.{ .classes = classes(&.{"block"}) });
        defer ui.close(block_2);
        {
            const out_3 = ui.open(.{ .classes = classes(&.{ "out", "all", "end", "low" }) });
            defer ui.close(out_3);
            leaf(ui, &.{"dot"});
        }
    }
    {
        const block_2 = ui.open(.{ .classes = classes(&.{"block"}) });
        defer ui.close(block_2);
        leaf(ui, &.{ "out", "off", "center" });
        leaf(ui, &.{ "out", "off", "lower", "safe" });
        {
            const out_3 = ui.open(.{ .classes = classes(&.{ "out", "from", "end", "low" }) });
            defer ui.close(out_3);
            leaf(ui, &.{"dot"});
        }
    }
    {
        const block_2 = ui.open(.{ .classes = classes(&.{"block"}) });
        defer ui.close(block_2);
        leaf(ui, &.{ "out", "still", "center" });
        leaf(ui, &.{ "out", "still", "next", "end" });
        leaf(ui, &.{ "out", "still", "last", "right" });
    }
    {
        const block_2 = ui.open(.{ .classes = classes(&.{ "block", "rtl" }) });
        defer ui.close(block_2);
        leaf(ui, &.{ "out", "still", "center" });
        leaf(ui, &.{ "out", "still", "next", "end" });
        leaf(ui, &.{ "out", "still", "last", "right" });
    }
}
