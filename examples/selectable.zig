//! Opens one window of text a person can select: drag across it, double
//! click a word, triple click a paragraph, hold Shift and click to extend,
//! and press Ctrl+C to copy. On Wayland a selection also goes to the
//! primary selection when the button comes up, which a middle click
//! pastes.
//!
//! The sheet says what selects and how it looks. The note under the title
//! is `user-select: none`, so a drag across it leaves it out. The command
//! is `user-select: all`, so a click on any of it takes all of it. A
//! selection that starts in the boxed quotation stays inside it, since the
//! box is `user-select: contain`. The second paragraph paints its
//! selection as its `::selection` rule says, and every other text takes
//! the desktop's accent color. The button's label is no text to select,
//! as zui's look for an element that takes a click has it.
//!
//! The line at the foot counts the bytes selected, which its body reads
//! with `Ui.selectedText`: a drag runs no body, and the line runs once
//! when the button comes up. When the window closes it logs how often the
//! app woke, how many frames it drew, and how many times a view's body
//! ran.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");

const sheet =
    \\.page { width: 100%; height: 100%; padding: 32px; gap: 14px; background-color: #f8fafc }
    \\.title { font-size: 26px; font-weight: 700; color: #0f172a }
    \\.note { font-size: 13px; color: #64748b; user-select: none }
    \\.text { width: 100%; font-size: 16px; line-height: 24px; color: #1e293b }
    \\.marked::selection { background-color: #1d4ed8; color: #ffffff }
    \\.command { font-size: 15px; color: #0f766e; user-select: all }
    \\.quote { width: 100%; padding: 12px; gap: 6px; background-color: #e2e8f0; border-radius: 8px; user-select: contain }
    \\.foot { font-size: 13px; color: #475569; user-select: none }
;

pub fn main(init: std.process.Init) !void {
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.selectable" });
    defer app.deinit();
    defer std.log.info("{d} wakeups, {d} events, {d} frames, {d} bodies rendered", .{
        app.stats.wakeups,
        app.stats.events,
        app.stats.frames,
        app.stats.views_rendered,
    });
    const window = try app.openWindow(Page, .{}, .{ .title = "Selectable text", .size = .{ .w = 640, .h = 520 } });
    var diagnostics: zui.css.Diagnostics = .{};
    try window.content.setSheet(sheet, &diagnostics);
    // An error in the sheet drops what CSS drops for it, and the rest styles
    // the window.
    for (diagnostics.errors) |dropped| std.log.warn("examples/selectable.zig sheet:{f}", .{diagnostics.fmt(dropped)});
    try app.run();
}

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// The window: a title, texts that select each in its own way, a button
/// that clears the selection, and a count of what is selected.
const Page = struct {
    pub const Props = struct {};

    pub fn render(_: *Page, ui: *zui.Ui, _: Props) !void {
        const page = ui.open(.{ .classes = classes(&.{"page"}) });
        defer ui.close(page);
        line(ui, "title", "Text a person can select");
        line(ui, "note", "This note is no part of any selection.");
        {
            const p = ui.openParagraph(.{ .classes = classes(&.{"text"}) }, .{});
            defer ui.closeParagraph(p);
            ui.write("Drag across these lines to select them. A double click takes a word, a " ++
                "triple click takes the paragraph, and a drag after either goes on by words " ++
                "or by paragraphs. Shift with a click extends what is selected to the click.", .{});
        }
        {
            const p = ui.openParagraph(.{ .classes = classes(&.{ "text", "marked" }) }, .{});
            defer ui.closeParagraph(p);
            ui.write("This paragraph paints its selection as its sheet says, white on blue, " ++
                "and it mixes directions: \u{05e9}\u{05dc}\u{05d5}\u{05dd} \u{05e2}\u{05d5}\u{05dc}\u{05dd} " ++
                "reads from right to left inside a line that reads from left to right.", .{});
        }
        line(ui, "command", "zig build example-selectable");
        {
            const quote = ui.open(.{ .classes = classes(&.{"quote"}) });
            defer ui.close(quote);
            line(ui, "text", "A selection that starts in this box stays in it,");
            line(ui, "text", "however far the pointer goes.");
        }
        const clear = ui.open(.{
            .id = .named("clear"),
            .padding = .symmetric(12, 6),
            .radius = .all(6),
            .background = .rgb(0x1e293b),
            .hover = .{ .background = .rgb(0x334155) },
            .clickable = true,
        });
        ui.write("Select nothing", .{ .size = 14, .color = .rgb(0xf8fafc) });
        ui.close(clear);
        if (ui.wasClicked(clear)) ui.clearSelection();

        const foot = ui.open(.{ .classes = classes(&.{"foot"}) });
        defer ui.close(foot);
        ui.print("{d} bytes selected", .{ui.selectedText().len}, .{});
    }
};

/// One text in a box of class `class`.
fn line(ui: *zui.Ui, comptime class: []const u8, text: []const u8) void {
    const box = ui.open(.{ .classes = classes(&.{class}) });
    defer ui.close(box);
    ui.write(text, .{});
}
