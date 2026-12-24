//! Flex containers on the baseline of a line and of a row (css-flexbox-1 §8.5).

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
        const text_2 = ui.openParagraph(.{ .classes = classes(&.{"text"}) }, .{});
        defer ui.closeParagraph(text_2);
        ui.write("On ", .{});
        {
            const flex_3 = ui.open(.{ .classes = classes(&.{"flex"}) });
            defer ui.close(flex_3);
            leaf(ui, &.{ "low", "late" });
            leaf(ui, &.{"high"});
        }
        ui.write(" a line ", .{});
        {
            const flex_3 = ui.open(.{ .classes = classes(&.{"flex"}) });
            defer ui.close(flex_3);
            leaf(ui, &.{"high"});
            leaf(ui, &.{ "low", "shared" });
        }
        ui.write(" of text", .{});
    }
    {
        const row_2 = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row_2);
        leaf(ui, &.{"mark"});
        {
            const across_3 = ui.open(.{ .classes = classes(&.{"across"}) });
            defer ui.close(across_3);
            leaf(ui, &.{"low"});
            leaf(ui, &.{ "high", "shared" });
        }
        {
            const across_3 = ui.open(.{ .classes = classes(&.{"across"}) });
            defer ui.close(across_3);
            leaf(ui, &.{ "low", "late" });
            leaf(ui, &.{"high"});
        }
        {
            const down_3 = ui.open(.{ .classes = classes(&.{"down"}) });
            defer ui.close(down_3);
            leaf(ui, &.{"low"});
            leaf(ui, &.{"low"});
        }
        {
            const up_3 = ui.open(.{ .classes = classes(&.{"up"}) });
            defer ui.close(up_3);
            leaf(ui, &.{"low"});
            leaf(ui, &.{"high"});
        }
        {
            const left_3 = ui.open(.{ .classes = classes(&.{"left"}) });
            defer ui.close(left_3);
            leaf(ui, &.{"low"});
            leaf(ui, &.{"high"});
        }
        {
            const wraps_3 = ui.open(.{ .classes = classes(&.{"wraps"}) });
            defer ui.close(wraps_3);
            leaf(ui, &.{"low"});
            leaf(ui, &.{"high"});
        }
        {
            const back_3 = ui.open(.{ .classes = classes(&.{"back"}) });
            defer ui.close(back_3);
            leaf(ui, &.{"low"});
            leaf(ui, &.{"high"});
        }
    }
    {
        const row_2 = ui.open(.{ .classes = classes(&.{ "row", "last" }) });
        defer ui.close(row_2);
        leaf(ui, &.{"mark"});
        {
            const across_3 = ui.open(.{ .classes = classes(&.{"across"}) });
            defer ui.close(across_3);
            leaf(ui, &.{"high"});
            leaf(ui, &.{"low"});
        }
        {
            const down_3 = ui.open(.{ .classes = classes(&.{"down"}) });
            defer ui.close(down_3);
            leaf(ui, &.{"low"});
            leaf(ui, &.{"low"});
        }
        {
            const wraps_3 = ui.open(.{ .classes = classes(&.{"wraps"}) });
            defer ui.close(wraps_3);
            leaf(ui, &.{"low"});
            leaf(ui, &.{"high"});
        }
    }
}
