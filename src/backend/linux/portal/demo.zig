//! Opens one window that follows the desktop through the XDG desktop
//! portal. Its colors are the custom properties that `zui.theme.Schemes`
//! writes, so the window turns dark or light with the desktop's color
//! scheme, and a badge for each preference shows while a `prefers-*` rule
//! of its sheet holds, all with no body run. A new accent color writes the
//! sheet again, which restyles every view and runs no body either. One
//! button asks the portal for a file and shows the path it gets, and
//! another opens a link.
//!
//! Each time the window's preferences change, it logs them with the frames
//! drawn and the bodies run so far. It logs each answer of a dialog, and
//! the totals when it closes.
//! Run it on a private bus with the fake portal that `fake.zig` serves, as
//! `.audit/probes/portal/session.sh` does, and never on the desktop's own.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");

const rules =
    \\.page { width: 100%; height: 100%; padding: 32px; gap: 20px; align-items: center; justify-content: center; background-color: var(--background); color: var(--text); }
    \\.card { width: 560px; padding: 24px; gap: 16px; background-color: var(--surface); border: 1px solid var(--border); border-radius: 12px; }
    \\.note { color: var(--text-muted); }
    \\.row { flex-direction: row; gap: 12px; align-items: center; }
    \\.badge { padding: 4px 10px; border-radius: 999px; border: 1px solid var(--border-hover); background-color: var(--surface-hover); }
    \\.badge.dark, .badge.more, .badge.still { display: none; }
    \\.button { padding: 8px 16px; border-radius: 6px; background-color: var(--surface-pressed); border: 1px solid var(--border); }
    \\.button:hover { border-color: var(--border-pressed); }
    \\.button.primary { background-color: var(--accent); border-color: var(--accent); color: var(--text-on-accent); }
    \\.button.primary:hover { background-color: var(--accent-hover); }
    \\@media (prefers-color-scheme: dark) {
    \\  .badge.light { display: none; }
    \\  .badge.dark { display: flex; }
    \\}
    \\@media (prefers-contrast: more) {
    \\  .badge.more { display: flex; }
    \\  .card { border: 3px solid var(--text); }
    \\}
    \\@media (prefers-reduced-motion) {
    \\  .badge.still { display: flex; }
    \\}
    \\
;

pub fn main(init: std.process.Init) !void {
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.portal" });
    defer app.deinit();
    defer std.log.info("{d} wakeups, {d} frames, {d} bodies rendered", .{ app.stats.wakeups, app.stats.frames, app.stats.views_rendered });
    const window = try app.openWindow(Page, .{}, .{ .title = "Portal" });
    var seen = window.content.core.preferences;
    try style(window, seen.accent_color);
    while (app.windows.items.len != 0) {
        try app.poll(.none);
        if (app.windows.items.len == 0) break;
        const now = window.content.core.preferences;
        if (std.meta.eql(now, seen)) continue;
        if (!std.meta.eql(now.accent_color, seen.accent_color)) try style(window, now.accent_color);
        seen = now;
        var accent_buffer: [7]u8 = undefined;
        const accent = if (now.accent_color) |color| std.mem.print(&accent_buffer, "#{x:0>2}{x:0>2}{x:0>2}", .{ color.r, color.g, color.b }) catch unreachable else "none";
        std.log.info("preferences: color scheme {t}, contrast {t}, less motion {}, accent {s}, after {d} frames and {d} bodies rendered", .{
            now.color_scheme,
            now.contrast,
            now.is_motion_reduced,
            accent,
            app.stats.frames,
            app.stats.views_rendered,
        });
    }
}

/// Gives the window its sheet: the theme's custom properties, with the
/// desktop's accent color where it says one, and the rules that read them.
fn style(window: *zui.App(Native).Window, accent: ?zui.geometry.Color) !void {
    var buffer: [16 * 1024]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buffer);
    try w.print("{f}{s}", .{ zui.theme.Schemes.default.withAccent(accent), rules });
    var diagnostics: zui.css.Diagnostics = .{};
    try window.content.setSheet(w.buffered(), &diagnostics);
    // An error in the sheet drops what CSS drops for it, and the rest styles
    // the window.
    for (diagnostics.errors) |dropped| std.log.warn("the demo's sheet:{f}", .{diagnostics.fmt(dropped)});
}

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// The window: a card with a title, a note, a badge for each preference,
/// two buttons, and what the dialog answered. Nothing in its body reads
/// the preferences.
const Page = struct {
    /// What the last dialog answered, as a person reads it.
    shown_buffer: [256]u8 = undefined,
    shown_len: usize = 0,

    pub const Props = struct {};

    pub fn render(page: *Page, ui: *zui.Ui, _: Props) !void {
        const root = ui.open(.{ .classes = classes(&.{"page"}) });
        defer ui.close(root);
        const card = ui.open(.{ .classes = classes(&.{"card"}) });
        defer ui.close(card);
        ui.write("Following the desktop", .{ .size = 22, .font = .{ .weight = .semibold } });
        {
            const note = ui.open(.{ .classes = classes(&.{"note"}) });
            defer ui.close(note);
            ui.write("Its colors come from the desktop portal's settings.", .{ .size = 14 });
        }
        {
            const badges = ui.open(.{ .classes = classes(&.{"row"}) });
            defer ui.close(badges);
            for ([_][]const zui.Tape.Class{
                classes(&.{ "badge", "light" }), classes(&.{ "badge", "dark" }), classes(&.{ "badge", "more" }), classes(&.{ "badge", "still" }),
            }, [_][]const u8{ "Light scheme", "Dark scheme", "More contrast", "Less motion" }) |kind, label| {
                const badge = ui.open(.{ .classes = kind });
                defer ui.close(badge);
                ui.write(label, .{ .size = 13 });
            }
        }
        {
            const actions = ui.open(.{ .classes = classes(&.{"row"}) });
            defer ui.close(actions);
            const open = ui.open(.{ .id = .named("open"), .classes = classes(&.{ "button", "primary" }), .clickable = true, .cursor = .pointer });
            ui.write("Choose a note", .{ .size = 14 });
            ui.close(open);
            if (ui.wasClicked(open)) ui.chooseFile(.named("open"), .{
                .title = "Choose a note",
                .filters = &.{.{ .name = "Notes", .patterns = &.{ .{ .glob = "*.txt" }, .{ .mime = "text/plain" } } }},
            });
            const link = ui.open(.{ .id = .named("link"), .classes = classes(&.{"button"}), .clickable = true, .cursor = .pointer });
            ui.write("Open ziglang.org", .{ .size = 14 });
            ui.close(link);
            if (ui.wasClicked(link)) ui.openLink("https://ziglang.org/");
        }
        if (ui.fileChosen(.named("open"))) |answer| {
            const shown = switch (answer) {
                .chosen => |paths| std.mem.print(&page.shown_buffer, "Chose {s}", .{paths.first()}),
                .cancelled => std.mem.print(&page.shown_buffer, "The dialog was cancelled", .{}),
                .failed => std.mem.print(&page.shown_buffer, "No dialog: the desktop has no portal", .{}),
            } catch std.mem.print(&page.shown_buffer, "Chose a path too long to show", .{}) catch unreachable;
            page.shown_len = shown.len;
            std.log.info("the dialog answered: {s}", .{shown});
        }
        const status = ui.open(.{ .id = .named("status"), .classes = classes(&.{"note"}) });
        defer ui.close(status);
        ui.write(if (page.shown_len == 0) "Nothing chosen yet" else page.shown_buffer[0..page.shown_len], .{ .size = 14 });
    }
};
