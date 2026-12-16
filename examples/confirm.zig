//! A list of files, each with a button that deletes it once its user says
//! so in a modal dialog. The button asks with `Ui.chooseAnswer`, and the
//! answer comes back to the list's body in `Ui.answerChosen`: Delete
//! deletes the file, Keep keeps it, and Escape cancels. While the dialog
//! shows, the rest of the window takes no click, no key and no focus, Tab
//! goes through the answers alone, and Enter picks the focused answer,
//! which is Keep until the focus moves. The focus goes back to the button
//! once the dialog closes. Closing the window while the dialog shows
//! cancels it first.
//!
//! "Go to line 7" starts the action `confirm.go_to_line` from code with
//! `Ui.dispatchAction`, with its data, as Ctrl+G starts it from the keymap
//! with line 1, and the list reads it with `Ui.actionData`. The status line
//! under the list says what the last answer or action did.
//!
//! With `--sheet` the window takes a sheet, and the dialog draws from
//! zui's own look of it in place of fields.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");
const Ui = zui.Ui;

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const has_sheet = args.len == 2 and std.mem.eql(u8, args[1], "--sheet");
    if (args.len > 2 or (args.len == 2 and !has_sheet)) std.process.fatal("usage: example-confirm [--sheet]", .{});
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.confirm" });
    defer app.deinit();
    const window = try app.openWindow(Files, .{}, .{ .title = "Confirm", .size = .{ .w = 480, .h = 320 }, .keymap = &keymap });
    if (has_sheet) {
        var diagnostics: zui.css.Diagnostics = .{};
        try window.content.setSheet(sheet, &diagnostics);
        for (diagnostics.errors) |dropped| std.log.warn("sheet:{f}", .{diagnostics.fmt(dropped)});
    }
    try app.run();
}

/// An action that carries the line to go to, which a binding or a body
/// gives.
const GoToLine = struct {
    pub const action_name = "confirm.go_to_line";
    line: u32 = 1,
};

const keymap = zui.input.default_keymap ++ zui.input.keymap(.{
    .{ "ctrl+g", GoToLine{ .line = 1 } },
});

/// A sheet that styles the page alone, so that the dialog's look is zui's.
const sheet =
    \\.page { background-color: #ffffff; }
;

const classes: zui.theme.Classes = .init(.light);

/// What the last answer or action did.
const Status = union(enum) {
    none,
    deleted: usize,
    kept: usize,
    cancelled: usize,
    line: u32,
};

const Files = struct {
    names: [3][]const u8 = .{ "notes.txt", "draft.md", "photo.png" },
    is_kept: [3]bool = @splat(true),
    /// The file the question that shows asks about.
    asking: usize = 0,
    status: Status = .none,

    pub const Props = struct {};

    pub fn render(self: *Files, ui: *Ui, _: Props) !void {
        var page_box = classes.surface;
        page_box.classes = &.{.named("page")};
        const page = ui.open(page_box);
        defer ui.close(page);
        ui.styleText(classes.text);
        ui.write("Files", classes.heading);

        for (self.names, self.is_kept, 0..) |name, is_kept, i| {
            if (!is_kept) continue;
            const row = ui.open(.{ .id = .index(i), .direction = .row, .width = .fill, .align_cross = .center, .gap = 12 });
            defer ui.close(row);
            const label = ui.open(.{ .width = .fill });
            ui.write(name, .{});
            ui.close(label);
            if (button(ui, .named("delete"), "Delete", .danger)) {
                self.asking = i;
                var buffer: [64]u8 = undefined;
                ui.chooseAnswer(.named("delete"), .{
                    .level = .destructive,
                    .message = std.mem.print(&buffer, "Delete {s}?", .{name}) catch "Delete the file?",
                    .detail = "It cannot be had back.",
                    .choices = &.{ .{ .label = "Keep" }, .{ .label = "Delete", .is_destructive = true } },
                    .default_choice = 0,
                });
            }
        }
        if (ui.answerChosen(.named("delete"))) |answer| switch (answer) {
            .chosen => |index| if (index == 1) {
                self.is_kept[self.asking] = false;
                self.status = .{ .deleted = self.asking };
            } else {
                self.status = .{ .kept = self.asking };
            },
            .cancelled => self.status = .{ .cancelled = self.asking },
        };

        if (button(ui, .named("go"), "Go to line 7", .quiet)) ui.dispatchAction(GoToLine{ .line = 7 });
        if (ui.actionData(GoToLine)) |go| self.status = .{ .line = go.line };

        switch (self.status) {
            .none => ui.write("Delete a file, or go to a line.", .{ .color = .rgb(0x52525b) }),
            .deleted => |i| ui.print("Deleted {s}", .{self.names[i]}, .{}),
            .kept => |i| ui.print("Kept {s}", .{self.names[i]}, .{}),
            .cancelled => |i| ui.print("Cancelled, {s} stays", .{self.names[i]}, .{}),
            .line => |line| ui.print("Line {d}", .{line}, .{}),
        }
    }
};

const Kind = enum { danger, quiet };

/// A button of the theme with `label` in it, which says it is a button to
/// a screen reader. Returns whether it was clicked.
fn button(ui: *Ui, id: zui.Tape.Id, label: []const u8, kind: Kind) bool {
    var box = switch (kind) {
        .danger => classes.button.with(classes.danger),
        .quiet => classes.button.with(classes.quiet),
    };
    box.id = id;
    const node = ui.open(box);
    defer ui.close(node);
    ui.styleText(switch (kind) {
        .danger => classes.danger_text,
        .quiet => classes.quiet_text,
    });
    ui.write(label, .{});
    ui.describe(node, .{ .role = .button });
    return ui.wasClicked(node);
}
