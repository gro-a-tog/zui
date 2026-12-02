//! `unicode-bidi: isolate` on an inline box: the Hebrew name inside reads
//! apart from the number after it, which stays on the left-to-right side,
//! while the same box with no isolate lets the number join the Hebrew run.

const zui = @import("zui");

pub const system_fonts = true;

fn line(ui: *zui.Ui, before: []const u8, inside: []const u8, after: []const u8, background: zui.geometry.Color, is_isolate: bool) void {
    const p = ui.openParagraph(.{ .width = .{ .fixed = 260 }, .padding = .all(8), .background = background }, .{});
    defer ui.closeParagraph(p);
    ui.write(before, .{});
    const span = ui.open(.{});
    if (is_isolate) ui.embedInline(.isolate);
    ui.styleDirection(.right_to_left);
    ui.write(inside, .{});
    ui.close(span);
    ui.write(after, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .padding = .all(10), .gap = 10 });
    defer ui.close(column);
    ui.styleText(.{ .font = .{ .family = .named("Inter") }, .line_height = 20 });
    line(ui, "User ", "\u{5e9}\u{5dc}\u{5d5}\u{5dd}", " 3 posts", .rgb(0xf1f5f9), true);
    line(ui, "User ", "\u{5e9}\u{5dc}\u{5d5}\u{5dd}", " 3 posts", .rgb(0xfef9c3), false);
    line(ui, "Name: ", "\u{5d0}\u{5d1}\u{5d2}!", " (ok)", .rgb(0xdcfce7), true);
}
