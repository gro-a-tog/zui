//! Opens a window with a row of four cards seen through a perspective, each
//! with a front face and a back face. A click on a card turns it over in a
//! second, by a transition of its `transform`, and a click while it turns
//! sends it back from where it is, at the speed it has. Each face hides its
//! back, so a card shows one face at a time, and a click lands on the card
//! where the pointer sees it.
//!
//! The frames of a turn run no app code, lay nothing out and paint nothing:
//! each moves the card's plane, so the renderer uploads no record for it.
//! When the window closes the example logs how often the app woke, how many
//! frames it drew, how many times a view's body ran, how many tapes were
//! laid out and segments painted, and how many records the renderer
//! uploaded, which is how a turn shows that it ran nothing.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");
const Color = zui.geometry.Color;
const Mat4 = zui.space.Mat4;

pub fn main(init: std.process.Init) !void {
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.cards" });
    defer app.deinit();
    defer std.log.info("{d} wakeups, {d} events, {d} frames, {d} bodies rendered, {d} bodies in event passes, {d} layouts, {d} segments painted, {d} records uploaded", .{
        app.stats.wakeups,
        app.stats.events,
        app.stats.frames,
        app.stats.views_rendered,
        app.stats.event_views,
        app.stats.layouts,
        app.stats.segments_painted,
        app.stats.records_uploaded,
    });
    _ = try app.openWindow(Cards, .{}, .{ .title = "Cards", .size = .{ .w = 960, .h = 480 } });
    try app.run();
}

const page: Color = .rgb(0x14161a);
const ink: Color = .rgb(0xf4f5f7);

/// The colors of each card's faces: its front, and its back.
const fronts = [_]Color{ .rgb(0x3e63dd), .rgb(0x30a46c), .rgb(0xe5484d), .rgb(0xf5a524) };
const backs = [_]Color{ .rgb(0x1f2a5c), .rgb(0x163d2b), .rgb(0x5c1f22), .rgb(0x5c3f0c) };
const suits = [_][]const u8{ "Spades", "Clubs", "Hearts", "Diamonds" };

/// A turn over that takes a second, slow at both ends.
const turn: zui.style.Transition = .{ .timing = .{ .eased = .{ .duration = .fromSeconds(1), .easing = .ease_in_out } } };

/// One cell, where both faces of a card lie, as CSS stacks two faces with
/// `grid-area: 1 / 1`.
const one_cell: zui.grid.Template = .{};

const Cards = struct {
    /// Which cards show their backs, or turn to.
    flipped: [fronts.len]bool = @splat(false),

    pub const Props = struct {};

    pub fn render(self: *Cards, ui: *zui.Ui, _: Props) !void {
        const row = ui.open(.{
            .width = .fill,
            .height = .fill,
            .direction = .row,
            .align_main = .center,
            .align_cross = .center,
            .gap = 32,
            .background = page,
            .perspective = 900,
        });
        defer ui.close(row);
        for (&self.flipped, 0..) |*flipped, i| {
            const card = ui.open(.{
                .id = .index(i),
                .grid = &one_cell,
                .transform_style = .preserve_3d,
                .transform = if (flipped.*) .rotationY(std.math.pi) else null,
                .transition = &turn,
                .clickable = true,
                .cursor = .pointer,
            });
            defer ui.close(card);
            if (ui.wasClicked(card)) flipped.* = !flipped.*;
            face(ui, fronts[i], suits[i], null);
            face(ui, backs[i], "Back", .rotationY(std.math.pi));
        }
    }
};

/// Declares one face of a card in its cell: in `color`, reading `label`,
/// turned by `back` for the face on the back, and hidden while its back
/// faces the viewer.
fn face(ui: *zui.Ui, color: Color, label: []const u8, back: ?Mat4) void {
    const node = ui.open(.{
        .width = .{ .fixed = 180 },
        .height = .{ .fixed = 240 },
        .grid_column = &.at(1),
        .grid_row = &.at(1),
        .align_main = .center,
        .align_cross = .center,
        .gap = 8,
        .background = color,
        .radius = .all(16),
        .transform = back,
        .backface_visibility = .hidden,
    });
    defer ui.close(node);
    ui.write(label, .{ .size = 28, .color = ink });
}
