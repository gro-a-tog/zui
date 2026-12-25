//! Items that align by baseline across a column (css-align-3 §9.1), a subgrid
//! whose items and gap are percents (css-grid-2 §9), a float after a forced
//! break (CSS 2.2 §9.5.1), an inline box with shares around it (§8.3, §8.4),
//! and the old names of the flexbox properties.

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
        const column_2 = ui.open(.{ .classes = classes(&.{"column"}) });
        defer ui.close(column_2);
        leaf(ui, &.{"short"});
        leaf(ui, &.{"middle"});
        leaf(ui, &.{"long"});
    }
    {
        const column_2 = ui.open(.{ .classes = classes(&.{ "column", "rtl" }) });
        defer ui.close(column_2);
        leaf(ui, &.{"short"});
        leaf(ui, &.{"middle"});
        leaf(ui, &.{"long"});
    }
    {
        const column_2 = ui.open(.{ .classes = classes(&.{ "column", "last" }) });
        defer ui.close(column_2);
        leaf(ui, &.{"short"});
        leaf(ui, &.{"middle"});
        leaf(ui, &.{"long"});
    }
    {
        const column_2 = ui.open(.{ .classes = classes(&.{ "column", "mixed" }) });
        defer ui.close(column_2);
        leaf(ui, &.{ "short", "lined" });
        leaf(ui, &.{"middle"});
        leaf(ui, &.{ "long", "lined" });
    }
    {
        const grid_2 = ui.open(.{ .classes = classes(&.{"grid"}) });
        defer ui.close(grid_2);
        {
            const rows_3 = ui.open(.{ .classes = classes(&.{"rows"}) });
            defer ui.close(rows_3);
            leaf(ui, &.{"full"});
            leaf(ui, &.{"half"});
        }
        {
            const rows_3 = ui.open(.{ .classes = classes(&.{"rows"}) });
            defer ui.close(rows_3);
            leaf(ui, &.{"half"});
            leaf(ui, &.{"full"});
        }
    }
    {
        const grid_2 = ui.open(.{ .classes = classes(&.{ "grid", "tall" }) });
        defer ui.close(grid_2);
        {
            const wide_3 = ui.open(.{ .classes = classes(&.{"wide"}) });
            defer ui.close(wide_3);
            leaf(ui, &.{"bar"});
            leaf(ui, &.{"bar"});
        }
        {
            const shares_3 = ui.openParagraph(.{ .classes = classes(&.{"shares"}) }, .{});
            defer ui.closeParagraph(shares_3);
            ui.write("one", .{});
            {
                const share_4 = ui.open(.{ .classes = classes(&.{"share"}) });
                defer ui.close(share_4);
                ui.write("two", .{});
            }
            ui.write("three", .{});
        }
    }
    {
        const lines_2 = ui.openParagraph(.{ .classes = classes(&.{"lines"}) }, .{});
        defer ui.closeParagraph(lines_2);
        ui.write("one\n", .{});
        leaf(ui, &.{"float"});
        ui.write("two\nthree\n", .{});
        leaf(ui, &.{"float"});
    }
    {
        const old_2 = ui.open(.{ .classes = classes(&.{"old"}) });
        defer ui.close(old_2);
        leaf(ui, &.{"short"});
        leaf(ui, &.{ "short", "moved" });
        leaf(ui, &.{"long"});
    }
    {
        const pack_2 = ui.open(.{ .classes = classes(&.{"pack"}) });
        defer ui.close(pack_2);
        leaf(ui, &.{"short"});
        leaf(ui, &.{"flexed"});
    }
}
