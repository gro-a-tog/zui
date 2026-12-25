//! Items smaller than their content, shares of a size that fits, a table as a
//! flex item, and items that clip (css-flexbox-1 §4.5 and §9.4,
//! css-sizing-3 §5.2.1).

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
        const line_2 = ui.open(.{ .classes = classes(&.{"line"}) });
        defer ui.close(line_2);
        {
            const item_3 = ui.open(.{ .classes = classes(&.{"item"}) });
            defer ui.close(item_3);
            leaf(ui, &.{"wide"});
        }
    }
    {
        const fit_2 = ui.open(.{ .classes = classes(&.{"fit"}) });
        defer ui.close(fit_2);
        {
            const half_3 = ui.open(.{ .classes = classes(&.{"half"}) });
            defer ui.close(half_3);
            leaf(ui, &.{"thick"});
        }
    }
    {
        const row_2 = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row_2);
        {
            const table_3 = ui.open(.{ .classes = classes(&.{"table"}) });
            defer ui.close(table_3);
            {
                const tr_4 = ui.open(.{ .classes = classes(&.{"tr"}) });
                defer ui.close(tr_4);
                {
                    const td_5 = ui.open(.{ .classes = classes(&.{"td"}) });
                    defer ui.close(td_5);
                    leaf(ui, &.{"thick"});
                }
            }
        }
    }
    {
        const row_2 = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row_2);
        {
            const clip_3 = ui.open(.{ .classes = classes(&.{"clip"}) });
            defer ui.close(clip_3);
            leaf(ui, &.{"thick"});
        }
        {
            const hide_3 = ui.open(.{ .classes = classes(&.{"hide"}) });
            defer ui.close(hide_3);
            leaf(ui, &.{"thick"});
        }
    }
}
