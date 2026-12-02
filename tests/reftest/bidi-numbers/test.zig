//! Numbers in text that reads right to left: European digits and Arabic
//! digits each read left to right inside the right-to-left line, with
//! their separators and their percent sign, by rules W2 to W7 and I2.

const zui = @import("zui");

pub const system_fonts = true;

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .padding = .all(10), .gap = 10 });
    defer ui.close(column);
    ui.styleText(.{ .font = .{ .family = .named("Inter") }, .line_height = 20 });
    const lines = [_]struct { []const u8, zui.geometry.Color }{
        .{ "\u{5e2}\u{5de}\u{5d5}\u{5d3} 12 \u{5de}\u{5ea}\u{5d5}\u{5da} 345", .rgb(0xf1f5f9) },
        .{ "\u{5de}\u{5d7}\u{5d9}\u{5e8} 1,234.50 \u{5d5}\u{5d4}\u{5e0}\u{5d7}\u{5d4} 15% \u{5d1}\u{5e9}\u{5e0}\u{5ea} 2026", .rgb(0xfef9c3) },
        .{ "\u{627}\u{644}\u{635}\u{641}\u{62d}\u{629} \u{661}\u{662} \u{645}\u{646} \u{663}\u{664}\u{665}", .rgb(0xdcfce7) },
    };
    for (lines) |line| {
        const p = ui.openParagraph(.{ .width = .{ .fixed = 260 }, .padding = .all(8), .background = line[1] }, .{});
        defer ui.closeParagraph(p);
        ui.styleDirection(.right_to_left);
        ui.write(line[0], .{});
    }
}
