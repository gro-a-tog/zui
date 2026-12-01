//! Margins collapse through a block with no height, no minimum, no border
//! or padding and no children that do not, together with the margins on
//! both sides of it: through an empty block, through a block of height zero
//! whose child is empty, and through blocks inside blocks. A minimum height
//! stops it, and an empty child's margins collapse with its parent's bottom
//! margin past the parent's top padding (CSS 2.2 section 8.3.1).

const zui = @import("zui");

fn margins(top: f32, bottom: f32) zui.style.Margin {
    return .{ .top = .{ .fixed = top }, .bottom = .{ .fixed = bottom } };
}

fn bar(ui: *zui.Ui, margin: zui.style.Margin, color: u24) void {
    ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 10 }, .margin = margin, .background = .rgb(color) }));
}

pub fn declare(ui: *zui.Ui) void {
    const outer = ui.open(.{ .display = .block, .width = .{ .fixed = 300 }, .background = .rgb(0xe5e7eb) });
    defer ui.close(outer);
    bar(ui, margins(0, 30), 0xfca5a5);
    ui.close(ui.open(.{ .display = .block, .margin = margins(-10, 5) }));
    bar(ui, margins(-25, 0), 0xfdba74);
    {
        const flat = ui.open(.{ .display = .block, .height = .{ .fixed = 0 }, .margin = margins(20, 0) });
        defer ui.close(flat);
        ui.close(ui.open(.{ .display = .block, .margin = margins(30, 30) }));
    }
    bar(ui, margins(10, 0), 0xfde68a);
    {
        const nest = ui.open(.{ .display = .block, .margin = margins(20, 20) });
        defer ui.close(nest);
        ui.close(ui.open(.{ .display = .block, .margin = margins(15, 15) }));
        ui.close(ui.open(.{ .display = .block }));
    }
    bar(ui, .{}, 0x86efac);
    ui.close(ui.open(.{ .display = .block, .min_height = .{ .fixed = 1 }, .margin = margins(20, 20), .background = .rgb(0x166534) }));
    bar(ui, .{}, 0x93c5fd);
    {
        const padded = ui.open(.{ .display = .block, .padding = .{ .top = 2 }, .margin = margins(10, 10), .background = .rgb(0x1e3a8a) });
        defer ui.close(padded);
        ui.close(ui.open(.{ .display = .block, .margin = margins(0, 15) }));
    }
    bar(ui, .{}, 0xc4b5fd);
}
