//! Opens one window styled only from `examples/styled.css`: a card with a
//! title, a count, and two buttons, one that adds one to the count and one
//! that sets it back to zero. The compiler parses the sheet, and each class
//! it names becomes a constant that an element's box is built from.
//!
//! The buttons' hover, pressed and focus looks come from the sheet's
//! `:hover`, `&:active` and `:focus` rules, and like any look they run no
//! app code. When the window closes it logs how often the app woke, how
//! many frames it drew, and how many times a view's body ran.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");

const styles = zui.css.sheet(@embedFile("styled.css"));

pub fn main(init: std.process.Init) !void {
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.styled" });
    defer app.deinit();
    defer std.log.info("{d} wakeups, {d} events, {d} frames, {d} bodies rendered, {d} bodies in event passes", .{
        app.stats.wakeups,
        app.stats.events,
        app.stats.frames,
        app.stats.views_rendered,
        app.stats.event_views,
    });
    _ = try app.openWindow(Styled, .{}, .{ .title = "Styled from CSS" });
    try app.run();
}

/// Opens an element whose box is `box` with the class `name` put over it,
/// and hands the class's text style to the texts inside it.
fn open(ui: *zui.Ui, comptime name: []const u8, box: zui.style.Box) zui.Ui.Node {
    const class = comptime styles.class(name);
    const node = ui.open(box.with(class.box));
    ui.styleText(class.text);
    return node;
}

const Styled = struct {
    count: u32 = 0,

    pub const Props = struct {};

    pub fn render(self: *Styled, ui: *zui.Ui, _: Props) !void {
        const page = open(ui, "page", .{});
        defer ui.close(page);
        const card = open(ui, "card", .{});
        defer ui.close(card);
        {
            const title = open(ui, "title", .{});
            defer ui.close(title);
            ui.write("Styled from CSS", .{});
        }
        ui.print("Clicked {d} times", .{self.count}, .{});
        const row = open(ui, "row", .{});
        defer ui.close(row);
        if (button(ui, "Increment", .{ .id = .named("increment") })) self.count += 1;
        if (button(ui, "Reset", .{ .id = .named("reset"), .quiet = true })) self.count = 0;
    }
};

pub const ButtonOptions = struct {
    id: zui.Tape.Id,
    /// Puts the class `quiet` over `button`.
    quiet: bool = false,
};

/// Declares a button that reads `label`, and returns whether this run of
/// the body is for a click on it.
pub fn button(ui: *zui.Ui, label: []const u8, options: ButtonOptions) bool {
    const class = if (options.quiet)
        comptime styles.class("button").with(styles.class("quiet"))
    else
        comptime styles.class("button");
    const node = ui.open((zui.style.Box{ .id = options.id, .clickable = true, .focusable = true }).with(class.box));
    defer ui.close(node);
    ui.styleText(class.text);
    ui.write(label, .{});
    return ui.wasClicked(node);
}
