//! Items aligned in their areas, by the container and by themselves, with auto margins and a maximum.
//!
//! Written by `.audit/probes/layout-grid/webkit.zig`, from the case
//! `self-align` that it also checks the grid module against WebKitGTK with.

const zui = @import("zui");
const grid = zui.grid;

const template: grid.Template = .{
    .columns = &.{ .{ .track = .fixed(120) }, .{ .track = .fixed(120) }, .{ .track = .fixed(120) } },
    .rows = &.{ .{ .track = .fixed(80) }, .{ .track = .fixed(80) } },
    .column_gap = .{ .fixed = 0 },
    .row_gap = .{ .fixed = 0 },
    .justify_items = .center,
};

fn words(ui: *zui.Ui, count: usize) void {
    for (0..count) |index| {
        const word = ui.open(.{ .id = .index(index), .width = .{ .fixed = 10 }, .height = .{ .fixed = 20 } });
        ui.close(word);
    }
}

pub fn declare(ui: *zui.Ui) void {
    const container = ui.open(.{ .width = .{ .fixed = 380 }, .grid = &template });
    defer ui.close(container);
    {
        const item = ui.open(.{ .id = .index(0), .background = .rgb(0xe6194b), .direction = .row, .wrap = .wrap });
        defer ui.close(item);
        words(ui, 4);
    }
    {
        const item = ui.open(.{ .id = .index(1), .background = .rgb(0x3cb44b), .direction = .row, .wrap = .wrap, .justify_self = .start, .align_self = .end });
        defer ui.close(item);
        words(ui, 3);
    }
    {
        const item = ui.open(.{ .id = .index(2), .background = .rgb(0x4363d8), .direction = .row, .wrap = .wrap, .justify_self = .end, .align_self = .center });
        defer ui.close(item);
        words(ui, 2);
    }
    {
        const item = ui.open(.{ .id = .index(3), .background = .rgb(0xf58231), .direction = .row, .wrap = .wrap, .justify_self = .stretch, .align_self = .start });
        defer ui.close(item);
        words(ui, 5);
    }
    {
        const item = ui.open(.{ .id = .index(4), .background = .rgb(0x911eb4), .direction = .row, .wrap = .wrap, .margin = .{ .top = .auto, .right = .{ .fixed = 0 }, .bottom = .{ .fixed = 0 }, .left = .auto } });
        defer ui.close(item);
        words(ui, 6);
    }
    {
        const item = ui.open(.{ .id = .index(5), .background = .rgb(0x46f0f0), .direction = .row, .wrap = .wrap, .justify_self = .stretch, .max_width = .{ .fixed = 70 }, .margin = .{ .top = .{ .fixed = 10 }, .right = .{ .fixed = 10 }, .bottom = .{ .fixed = 10 }, .left = .{ .fixed = 10 } } });
        defer ui.close(item);
        words(ui, 3);
    }
}
