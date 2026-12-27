//! A video in elements that a transform turns, scales, slants and moves,
//! with an opacity, with rounded corners and inside a filter's group. The
//! reference paints a box of the two colors of the video's picture.

const std = @import("std");
const zui = @import("zui");
const Player = zui.video.Player;

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// Six cards that show one player, which the view opens and destroys.
const Cards = struct {
    player: ?*Player = null,

    pub const Props = struct {};

    pub fn deinit(cards: *Cards, _: std.Io) void {
        if (cards.player) |player| player.destroy();
    }

    pub fn render(cards: *Cards, ui: *zui.Ui, _: Props) !void {
        const player = cards.player orelse try open(ui);
        cards.player = player;
        const page = ui.open(.{ .classes = classes(&.{"page"}) });
        defer ui.close(page);
        inline for (.{ "turned", "scaled", "slanted", "faded", "rounded", "grouped" }) |name| {
            const card = ui.open(.{ .classes = classes(&.{ "card", name }) });
            defer ui.close(card);
            ui.video(player, .{ .classes = classes(&.{"video"}) }, .{});
        }
    }

    /// A player that shows its picture from the first frame on.
    fn open(ui: *zui.Ui) !*Player {
        const player = try Player.createMade(ui.core.gpa, ui.core.io, .{ .width = 100, .height = 60, .count = 1 });
        player.begin(.{ .format = .rgba });
        player.waitQueued(1);
        _ = player.step(.zero);
        return player;
    }
};

pub fn declare(ui: *zui.Ui) void {
    _ = ui.mount(Cards, .{}, .{ .width = .fill, .height = .fill });
}
