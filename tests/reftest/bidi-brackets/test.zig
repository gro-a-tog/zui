//! Paired brackets: rule N0 gives a pair the direction of its content and
//! its context, and in a run that reads right to left each bracket draws
//! as its mirror, by rule L4.

const zui = @import("zui");

pub const system_fonts = true;

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .padding = .all(10), .gap = 10 });
    defer ui.close(column);
    ui.styleText(.{ .font = .{ .family = .named("Inter") }, .line_height = 20 });
    const lines = [_]struct { []const u8, zui.geometry.Color, bool }{
        .{ "\u{5e9}\u{5dc}\u{5d5}\u{5dd} (\u{5e2}\u{5d5}\u{5dc}\u{5dd}) [ab] \u{5e1}\u{5d5}\u{5e3}", .rgb(0xf1f5f9), true },
        .{ "The text \u{5d0}\u{5d1}\u{5d2} (\u{5d3}\u{5d4}\u{5d5}) ends here.", .rgb(0xfef9c3), false },
        .{ "\u{5d0}\u{5d1}\u{5d2} (abc) \u{5d3}\u{5d4}\u{5d5}", .rgb(0xdcfce7), true },
    };
    for (lines) |line| {
        const p = ui.openParagraph(.{ .width = .{ .fixed = 260 }, .padding = .all(8), .background = line[1] }, .{});
        defer ui.closeParagraph(p);
        if (line[2]) ui.styleDirection(.right_to_left);
        ui.write(line[0], .{});
    }
}
