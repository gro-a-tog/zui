//! Boxes with several shadows, outer and inset: a blurred outer shadow
//! under an inset ring, two outer shadows at opposite corners, a blurred
//! inset shadow inside a border, an inset shadow shrunk by its spread under
//! an outer ring, and an inset shadow beside an outer one grown by its
//! spread, as css-backgrounds-3 §box-shadow paints them.

const zui = @import("zui");

fn box(look: zui.style.Box) zui.style.Box {
    var sized = look;
    sized.width = .{ .fixed = 90 };
    sized.height = .{ .fixed = 60 };
    return sized;
}

pub fn declare(ui: *zui.Ui) void {
    {
        const row = ui.open(.{ .direction = .row, .gap = 32, .padding = .all(26) });
        defer ui.close(row);
        ui.close(ui.open(box(.{
            .background = .rgb(0xffffff),
            .radius = .all(10),
            .shadow = .{ .offset = .{ .x = 4, .y = 6 }, .blur = 8, .color = .rgba(0x00000080) },
            .more_shadows = comptime &.{ .list = &.{.{ .spread = 4, .color = .rgb(0x2563eb), .inset = true }} },
        })));
        ui.close(ui.open(box(.{
            .background = .rgb(0xffffff),
            .radius = .all(8),
            .shadow = .{ .offset = .{ .x = 6, .y = 6 }, .color = .rgb(0xf97316) },
            .more_shadows = comptime &.{ .list = &.{.{ .offset = .{ .x = -6, .y = -6 }, .color = .rgb(0x16a34a) }} },
        })));
        ui.close(ui.open(box(.{
            .background = .rgb(0xe5e7eb),
            .border = .{ .widths = .all(2), .color = .rgb(0x94a3b8) },
            .radius = .all(12),
            .shadow = .{ .offset = .{ .y = 4 }, .blur = 10, .color = .rgba(0x00000099), .inset = true },
        })));
    }
    const row = ui.open(.{ .direction = .row, .gap = 32, .padding = .symmetric(26, 0) });
    defer ui.close(row);
    ui.close(ui.open(box(.{
        .background = .rgb(0xfef3c7),
        .shadow = .{ .offset = .{ .x = 8, .y = 8 }, .spread = -2, .color = .rgb(0xdc2626), .inset = true },
        .more_shadows = comptime &.{ .list = &.{.{ .spread = 3, .color = .rgb(0x111827) }} },
    })));
    ui.close(ui.open(box(.{
        .background = .rgb(0xffffff),
        .border = .{ .widths = .all(3), .color = .rgb(0x0f172a) },
        .radius = .all(16),
        .shadow = .{ .offset = .{ .x = -6, .y = -4 }, .color = .rgb(0xa855f7), .inset = true },
        .more_shadows = comptime &.{ .list = &.{.{ .offset = .{ .x = 2, .y = 3 }, .spread = 2, .color = .rgb(0x64748b) }} },
    })));
}
