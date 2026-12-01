//! A last child's bottom margin and its parent's: they collapse when the
//! parent's height is `auto`, whatever its minimum or maximum, and the
//! child's margin is dropped when a minimum makes the parent taller than
//! its content, as WebKitGTK does where CSS 2.2 section 8.3.1 asks for a
//! minimum of zero. A parent with a height keeps the child's margin inside.

const zui = @import("zui");

fn margins(top: f32, bottom: f32) zui.style.Margin {
    return .{ .top = .{ .fixed = top }, .bottom = .{ .fixed = bottom } };
}

fn gray(ui: *zui.Ui) void {
    ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 10 }, .background = .rgb(0x94a3b8) }));
}

fn child(ui: *zui.Ui, bottom: f32, color: u24) void {
    ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 10 }, .margin = margins(0, bottom), .background = .rgb(color) }));
}

pub fn declare(ui: *zui.Ui) void {
    const outer = ui.open(.{ .display = .block, .width = .{ .fixed = 300 }, .background = .rgb(0xe5e7eb) });
    defer ui.close(outer);
    {
        const raised = ui.open(.{ .display = .block, .min_height = .{ .fixed = 30 }, .margin = margins(0, 20), .background = .rgb(0xfca5a5) });
        defer ui.close(raised);
        child(ui, 50, 0x7f1d1d);
    }
    gray(ui);
    {
        const low = ui.open(.{ .display = .block, .min_height = .{ .fixed = 5 }, .margin = margins(0, 20), .background = .rgb(0xfdba74) });
        defer ui.close(low);
        child(ui, 50, 0x7c2d12);
    }
    gray(ui);
    {
        const capped = ui.open(.{ .display = .block, .max_height = .{ .fixed = 5 }, .background = .rgb(0xfde68a) });
        defer ui.close(capped);
        child(ui, 30, 0x713f12);
    }
    gray(ui);
    {
        const sized = ui.open(.{ .display = .block, .height = .{ .fixed = 40 }, .margin = margins(0, 6), .background = .rgb(0x86efac) });
        defer ui.close(sized);
        child(ui, 50, 0x14532d);
    }
    gray(ui);
}
