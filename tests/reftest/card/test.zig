//! A card as an app declares one: a title, a paragraph, a progress bar and
//! two buttons, with a border, rounded corners and text in three weights.
//! A border in zui takes no layout space, so where the page has a CSS
//! border, the padding here is the page's padding plus the border. The
//! labels are words whose widths round up to the pixel they round to, which
//! `text-width` says why.

const zui = @import("zui");

const gray_300: zui.geometry.Color = .rgb(0xd1d5db);

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .width = .{ .fixed = 400 }, .height = .{ .fixed = 300 }, .padding = .all(20), .background = .rgb(0xe5e7eb) });
    defer ui.close(page);
    const card = ui.open(.{
        .width = .{ .fixed = 360 },
        .padding = .all(16 + 1),
        .gap = 12,
        .background = .rgb(0xffffff),
        .border = .{ .widths = .all(1), .color = gray_300 },
        .radius = .all(12),
    });
    defer ui.close(card);

    ui.write("Storage almost full", .{ .size = 20, .font = .{ .weight = .semibold }, .color = .rgb(0x111827) });
    ui.write("You have used 9.2 GB of your 10 GB. Free some space or upgrade your plan to keep syncing.", .{
        .color = .rgb(0x4b5563),
        .width = .fill,
        .wrap = .words,
    });
    {
        const track = ui.open(.{ .width = .fill, .height = .{ .fixed = 8 }, .background = .rgb(0xe5e7eb), .radius = .all(4) });
        defer ui.close(track);
        const used = ui.open(.{ .width = .{ .percent = 0.92 }, .height = .{ .fixed = 8 }, .background = .rgb(0xdc2626), .radius = .all(4) });
        ui.close(used);
    }
    {
        const actions = ui.open(.{ .direction = .row, .width = .fill, .align_main = .end, .gap = 8 });
        defer ui.close(actions);
        {
            const settings = ui.open(.{ .padding = .symmetric(14 + 1, 8 + 1), .border = .{ .widths = .all(1), .color = gray_300 }, .radius = .all(6) });
            defer ui.close(settings);
            ui.write("Settings", .{ .color = .rgb(0x374151) });
        }
        {
            const upgrade = ui.open(.{ .padding = .symmetric(14, 8), .background = .rgb(0x2563eb), .radius = .all(6) });
            defer ui.close(upgrade);
            ui.write("Upgrade", .{ .font = .{ .weight = .medium }, .color = .rgb(0xffffff) });
        }
    }
}
