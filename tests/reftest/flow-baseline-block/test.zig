//! Flex rows that align their items by baseline, where an item is a block
//! container whose first or last child holds no line: a bar, or an empty
//! box. A block container takes its baselines from its line boxes
//! (css-align-3 section 9.1), so each item stands on its text, from a sheet
//! read at run time.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn leaf(ui: *zui.Ui, comptime name: []const u8) void {
    ui.close(ui.open(.{ .classes = classes(&.{name}) }));
}

fn side(ui: *zui.Ui) void {
    const box = ui.open(.{ .classes = classes(&.{"side"}) });
    defer ui.close(box);
    ui.write("Side", .{});
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        {
            const item = ui.open(.{ .classes = classes(&.{"block"}) });
            defer ui.close(item);
            leaf(ui, "bar");
            ui.write("after a bar", .{});
        }
        {
            const item = ui.open(.{ .classes = classes(&.{"block"}) });
            defer ui.close(item);
            leaf(ui, "empty");
            const inner = ui.open(.{ .classes = classes(&.{"inner"}) });
            defer ui.close(inner);
            leaf(ui, "bar");
            ui.write("nested", .{});
        }
        side(ui);
    }
    const row = ui.open(.{ .classes = classes(&.{ "row", "last" }) });
    defer ui.close(row);
    {
        const item = ui.open(.{ .classes = classes(&.{"block"}) });
        defer ui.close(item);
        ui.write("before a bar", .{});
        leaf(ui, "bar");
    }
    {
        const item = ui.open(.{ .classes = classes(&.{"block"}) });
        defer ui.close(item);
        ui.write("two\nlines", .{});
        leaf(ui, "empty");
    }
    side(ui);
}
