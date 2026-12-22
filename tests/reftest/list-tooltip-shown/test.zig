//! A tooltip shows 4 under its element, in the top layer, after the pointer
//! rests there 500 milliseconds. The page shows it by a transition of
//! `visibility` that waits 450 milliseconds after `:hover`.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const trigger = ui.open(.{ .width = .{ .fixed = 60 }, .height = .{ .fixed = 20 }, .background = .rgb(0x3b82f6), .clickable = true });
    ui.close(trigger);
    if (ui.openTooltip(trigger, .{ .look = .sheet })) |tip| {
        defer ui.close(tip);
        ui.close(ui.open(.{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 16 }, .background = .rgb(0x111827) }));
    }
}
