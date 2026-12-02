//! A tooltip waits for its delay: 400 milliseconds after a move onto the blue
//! box, of the 500 it waits, nothing shows under it, as the page's
//! transition of `visibility` still holds its tooltip hidden then.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const trigger = ui.open(.{ .width = .{ .fixed = 60 }, .height = .{ .fixed = 20 }, .background = .rgb(0x3b82f6), .clickable = true });
    ui.close(trigger);
    if (ui.openTooltip(trigger, .{ .look = .sheet })) |tip| {
        defer ui.close(tip);
        ui.close(ui.open(.{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 16 }, .background = .rgb(0x111827) }));
    }
}
