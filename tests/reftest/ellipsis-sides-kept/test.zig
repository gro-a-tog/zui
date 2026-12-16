//! A text that keeps its end, or its two ends, around the ellipsis
//! (`style.Text.Overflow.ellipsis_start` and `ellipsis_middle`): a file
//! name and a line of Hebrew, each in a box 160 wide, and a name that
//! fits. The start of a line that reads right to left is at its right, so
//! the end it keeps stands at the left of the ellipsis, and the room left
//! over goes after the row's end, at the right of one that reads left to
//! right and the left of one that reads right to left.
//!
//! CSS has no ellipsis at the start of a line or in its middle, so
//! WebKitGTK's side writes the text zui keeps, the ellipsis among it, as
//! one string. What zui keeps is whole clusters, those that fit half the
//! room left of the ellipsis for the start, then the end in what the
//! start left, then the start again, with no blank beside the ellipsis.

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
