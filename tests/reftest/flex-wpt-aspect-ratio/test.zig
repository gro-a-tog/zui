//! What an aspect ratio gives a block and a flex item (css-sizing-4 §5.1,
//! css-flexbox-1 §9.2). Two blocks whose ratio gives their height stack,
//! since neither is empty to margin collapsing. A box that clips is no
//! taller than its ratio makes it, whatever it holds. A height's maximum
//! applies before the ratio gives the width, and a maximum height alone
//! caps an automatic width. A percent of an indefinite height is `auto`,
//! which the ratio fills. A flex item takes its width from the height it
//! stretches to in a row of definite height, and from its own height under
//! a basis of `content`. The last item is wider than its column and keeps
//! its minimum width.
//!
//! The page leaves out a child's bottom margin in a box whose ratio gives
//! its height: WebKitGTK 2.54 lets it out below the box, where the
//! specification and `block-aspect-ratio-with-margin-collapsing-004.html`
//! of web-platform-tests keep it inside, which a test of `src/layout.zig`
//! checks.

const zui = @import("zui");

fn ratio(width: f32, value: f32, color: u24) zui.style.Box {
    return .{ .display = .block, .width = .{ .fixed = width }, .aspect_ratio = value, .background = .rgb(color) };
}

fn gray(ui: *zui.Ui) void {
    ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 10 }, .background = .rgb(0x94a3b8) }));
}

pub fn declare(ui: *zui.Ui) void {
    const outer = ui.open(.{ .display = .block, .width = .{ .fixed = 300 }, .background = .rgb(0xe5e7eb) });
    defer ui.close(outer);
    ui.close(ui.open(ratio(100, 4, 0xfca5a5)));
    ui.close(ui.open(ratio(100, 4, 0x7f1d1d)));
    gray(ui);
    {
        var box = ratio(100, 4, 0xfde68a);
        box.clip = true;
        const clipped = ui.open(box);
        defer ui.close(clipped);
        ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 60 }, .width = .{ .fixed = 20 }, .background = .rgb(0x713f12) }));
    }
    ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 300 }, .max_height = .{ .fixed = 20 }, .aspect_ratio = 4, .background = .rgb(0x86efac) }));
    ui.close(ui.open(.{ .display = .block, .max_height = .{ .fixed = 20 }, .aspect_ratio = 2, .background = .rgb(0x14532d) }));
    {
        const holder = ui.open(.{ .display = .block, .width = .{ .fixed = 100 } });
        defer ui.close(holder);
        ui.close(ui.open(.{ .display = .block, .height = .{ .percent = 1 }, .aspect_ratio = 4, .background = .rgb(0x93c5fd) }));
    }
    {
        const row = ui.open(.{ .display = .flex, .direction = .row, .align_cross = .stretch, .height = .{ .fixed = 30 } });
        defer ui.close(row);
        ui.close(ui.open(.{ .aspect_ratio = 2, .min_width = .zero, .background = .rgb(0x1e3a8a) }));
    }
    {
        const row = ui.open(.{ .display = .flex, .direction = .row, .align_cross = .start });
        defer ui.close(row);
        ui.close(ui.open(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .aspect_ratio = 3, .min_width = .zero, .flex = .{ .basis = .content }, .background = .rgb(0xc4b5fd) }));
    }
    {
        const column = ui.open(.{ .display = .flex, .direction = .column, .align_cross = .start, .width = .{ .fixed = 20 } });
        defer ui.close(column);
        ui.close(ui.open(.{ .min_width = .{ .fixed = 60 }, .height = .{ .fixed = 10 }, .background = .rgb(0x4c1d95) }));
    }
}
