//! Opens one window with two text fields that hold Latin and Hebrew
//! together: the first reads left to right, and the second reads right to
//! left, as an HTML input with `dir="rtl"` does, from the element around
//! it. The arrow keys move each caret one place on screen, each edge of a
//! run of the other direction is a place, Home and End go to the ends of
//! the line, and a selection paints each stretch of the line it covers.
//!
//! The app owns the texts and the fields' carets. When the window closes it
//! logs how often the app woke, how many frames it drew, and how many times
//! a view's body ran.

const std = @import("std");
const Allocator = std.mem.Allocator;
const zui = @import("zui");
const Native = @import("native");
const Color = zui.geometry.Color;
const Ui = zui.Ui;

const keymap = zui.input.default_keymap ++ zui.field.keymap;

pub fn main(init: std.process.Init) !void {
    var texts: Texts = .{};
    defer texts.deinit(init.gpa);
    try texts.ltr.appendSlice(init.gpa, "ab \u{5d0}\u{5d1}\u{5d2} cd");
    try texts.rtl.appendSlice(init.gpa, "\u{5e9}\u{5dc}\u{5d5}\u{5dd} abc");
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.field" });
    defer app.deinit();
    defer std.log.info("{d} wakeups, {d} events, {d} frames, {d} bodies rendered, {d} bodies in event passes", .{
        app.stats.wakeups,
        app.stats.events,
        app.stats.frames,
        app.stats.views_rendered,
        app.stats.event_views,
    });
    _ = try app.openWindow(Fields, .{ .texts = &texts, .gpa = init.gpa }, .{ .title = "Fields", .size = .{ .w = 480, .h = 200 }, .keymap = &keymap });
    try app.run();
}

/// The texts of the two fields and their carets, which the app owns.
const Texts = struct {
    ltr: std.ArrayList(u8) = .empty,
    rtl: std.ArrayList(u8) = .empty,
    ltr_field: zui.edit.Field = .{},
    rtl_field: zui.edit.Field = .{},

    fn deinit(texts: *Texts, gpa: Allocator) void {
        texts.ltr.deinit(gpa);
        texts.rtl.deinit(gpa);
    }
};

const page: Color = .rgb(0xf8fafc);
const label: Color = .rgb(0x52525b);

/// The window: a label and a field 240 wide for each direction, one under
/// the other, from the top left.
const Fields = struct {
    pub const Props = struct { texts: *Texts, gpa: Allocator };

    pub fn render(_: *Fields, ui: *Ui, props: Props) !void {
        const texts = props.texts;
        const column = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(20), .gap = 8, .background = page });
        defer ui.close(column);
        ui.write("Left to right", .{ .color = label });
        _ = ui.textField(.named("ltr"), &texts.ltr_field, .{ .text = &texts.ltr, .gpa = props.gpa, .placeholder = "Type here", .width = .{ .fixed = 240 } });
        ui.write("Right to left", .{ .color = label });
        const reading = ui.open(.{});
        defer ui.close(reading);
        ui.styleDirection(.right_to_left);
        _ = ui.textField(.named("rtl"), &texts.rtl_field, .{ .text = &texts.rtl, .gpa = props.gpa, .placeholder = "\u{5d7}\u{5d9}\u{5e4}\u{5d5}\u{5e9}", .width = .{ .fixed = 240 } });
    }
};
