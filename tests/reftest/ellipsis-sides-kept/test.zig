//! A text that keeps its end, or both ends, around the ellipsis
//! (`style.Text.Overflow.ellipsis_start` and `ellipsis_middle`), reading
//! either way.
//!
//! CSS has no ellipsis at the start or in the middle, so WebKitGTK's side
//! writes the text zui keeps, ellipsis included, as one string.

const zui = @import("zui");

pub const system_fonts = true;

fn name(ui: *zui.Ui, words: []const u8, overflow: zui.style.Text.Overflow, direction: zui.text.bidi.Direction) void {
    const box = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 160 }, .background = .rgb(0xe2e8f0) });
    defer ui.close(box);
    if (direction == .right_to_left) ui.styleDirection(.right_to_left);
    ui.write(words, .{ .overflow = overflow, .wrap = .none });
}

const file = "holiday video from the beach 2026.mp4";
const hebrew = "\u{5e9}\u{5d5}\u{5e8}\u{5d4} \u{5d0}\u{5e8}\u{5d5}\u{5db}\u{5d4} \u{5de}\u{5d3}\u{5d9} \u{5dc}\u{5e8}\u{5d5}\u{5d7}\u{5d1}\u{5e9}\u{5dc}\u{5d4} \u{5e0}\u{5d7}\u{5ea}\u{5db}\u{5ea} \u{5d1}\u{5e1}\u{5d5}\u{5e3} \u{5e9}\u{5dc}\u{5d4}";

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .padding = .all(8), .gap = 6 });
    defer ui.close(column);
    ui.styleText(.{ .font = .{ .family = .named("Inter") }, .line_height = 20 });
    name(ui, file, .ellipsis_start, .left_to_right);
    name(ui, file, .ellipsis_middle, .left_to_right);
    name(ui, hebrew, .ellipsis_start, .right_to_left);
    name(ui, hebrew, .ellipsis_middle, .right_to_left);
    name(ui, "notes.txt", .ellipsis_middle, .left_to_right);
}
