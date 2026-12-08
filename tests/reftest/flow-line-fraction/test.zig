//! Lines whose height has a fraction of a pixel: 1.25 at 14 pixels is
//! 17.5, which WebKit keeps, so three lines end at 52.5 and not at 54. A
//! text on its own and a paragraph keep the fraction, each baseline lands
//! on the nearest pixel down the lines, and an odd leading puts the half
//! pixel above the text, as WebKit's inline layout does. Each bar is 3.5
//! pixels tall, so that every box of text starts on a whole pixel: zui
//! rounds a baseline within its line and then again at the box's corner
//! (.audit/probes/css-flow/README.md).

const zui = @import("zui");

const words = "one two three four five six seven eight nine ten";

fn bar(ui: *zui.Ui) void {
    ui.close(ui.open(.{ .width = .{ .fixed = 150 }, .height = .{ .fixed = 3.5 }, .background = .rgb(0x2563eb) }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .direction = .row, .padding = .all(10), .gap = 10 });
    defer ui.close(page);
    ui.styleText(.{ .font = .{ .family = .named("Inter") } });
    {
        const column = ui.open(.{});
        defer ui.close(column);
        {
            const box = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 150 }, .background = .rgb(0xf1f5f9) });
            defer ui.close(box);
            ui.write(words, .{ .line_height = zui.style.line_height.times(1.25), .wrap = .words });
        }
        bar(ui);
        {
            const box = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 150 }, .background = .rgb(0xfef9c3) });
            defer ui.close(box);
            ui.write(words, .{ .line_height = 18.5, .wrap = .words });
        }
        bar(ui);
        {
            const box = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 150 }, .background = .rgb(0xdcfce7) });
            defer ui.close(box);
            ui.write(words, .{ .line_height = 20, .wrap = .words });
        }
        bar(ui);
    }
    const column = ui.open(.{});
    defer ui.close(column);
    {
        const p = ui.openParagraph(.{ .width = .{ .fixed = 150 }, .background = .rgb(0xf1f5f9) }, .{});
        defer ui.closeParagraph(p);
        ui.styleText(.{ .line_height = zui.style.line_height.times(1.25) });
        ui.write("one two ", .{});
        const span = ui.open(.{ .background = .rgb(0xfde68a) });
        ui.write("three four", .{});
        ui.close(span);
        ui.write(" five six seven eight nine ten", .{});
    }
    bar(ui);
    {
        const p = ui.openParagraph(.{ .width = .{ .fixed = 150 }, .background = .rgb(0xfef9c3) }, .{});
        defer ui.closeParagraph(p);
        ui.styleText(.{ .line_height = 18.5 });
        ui.write(words, .{});
    }
    bar(ui);
}
