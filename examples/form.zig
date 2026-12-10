//! Opens one window with a form of two text fields that a sheet styles by
//! their states and pseudo-elements. The name is required: once the person
//! leaves it empty it shows `:user-invalid`, a pink field with a red
//! border, and once it holds text it is valid again. Its placeholder takes
//! the green of `::placeholder`, and a selection in it the pink of
//! `::selection`. The second field is optional and keeps its own look.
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

/// The sheet of the form. The field's own look is the element's own style,
/// which holds over a normal rule, so the rules that change its
/// background and border are important.
const sheet =
    \\.name:user-invalid { background-color: #ffe4e6 !important; border-color: #dc2626 !important }
    \\.name::placeholder { color: #15803d }
    \\.name::selection { background-color: #f0abfc }
;

pub fn main(init: std.process.Init) !void {
    var form: Form = .{};
    defer form.deinit(init.gpa);
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.form" });
    defer app.deinit();
    defer std.log.info("{d} wakeups, {d} events, {d} frames, {d} bodies rendered, {d} bodies in event passes", .{
        app.stats.wakeups,
        app.stats.events,
        app.stats.frames,
        app.stats.views_rendered,
        app.stats.event_views,
    });
    const window = try app.openWindow(Page, .{ .form = &form, .gpa = init.gpa }, .{ .title = "Form", .size = .{ .w = 360, .h = 200 }, .keymap = &keymap });
    var diagnostics: zui.css.Diagnostics = .{};
    try window.content.setSheet(sheet, &diagnostics);
    // An error in the sheet drops what CSS drops for it, and the rest styles
    // the window.
    for (diagnostics.errors) |dropped| std.log.warn("the sheet of examples/form.zig:{f}", .{diagnostics.fmt(dropped)});
    try app.run();
}

/// The texts of the two fields and their carets, which the app owns.
const Form = struct {
    name: std.ArrayList(u8) = .empty,
    note: std.ArrayList(u8) = .empty,
    name_field: zui.edit.Field = .{},
    note_field: zui.edit.Field = .{},

    fn deinit(form: *Form, gpa: Allocator) void {
        form.name.deinit(gpa);
        form.note.deinit(gpa);
    }
};

const page: Color = .rgb(0xf8fafc);
const label: Color = .rgb(0x52525b);

/// The window: a label and a field 240 wide for each text, one under the
/// other, from the top left.
const Page = struct {
    pub const Props = struct { form: *Form, gpa: Allocator };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const form = props.form;
        const column = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(20), .gap = 8, .background = page });
        defer ui.close(column);
        ui.write("Name", .{ .color = label });
        _ = ui.textField(.named("name"), &form.name_field, .{
            .text = &form.name,
            .gpa = props.gpa,
            .placeholder = "Required",
            .width = .{ .fixed = 240 },
            .classes = &.{.named("name")},
            .required = true,
        });
        ui.write("Note", .{ .color = label });
        _ = ui.textField(.named("note"), &form.note_field, .{ .text = &form.note, .gpa = props.gpa, .placeholder = "Optional", .width = .{ .fixed = 240 } });
    }
};
