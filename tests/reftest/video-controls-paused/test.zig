//! The controls of a video player under zui's own look: paused at the
//! fourth of ten seconds, with the sound at half. The reference draws the
//! same elements by hand, with the glyphs as SVG.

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

/// A player that plays nothing, for controls that show a fixed state: the
/// page declares no picture, so no window draws it and nothing decodes.
var player: Player = undefined;
var sound: zui.video.Sound = .{ .format = .{}, .samples = &.{}, .label = .{} };
var is_made = false;

fn fixedPlayer(ui: *zui.Ui) *Player {
    if (is_made) return &player;
    const made: zui.video.Made = .{ .width = 40, .height = 20, .count = 250 };
    player = .{ .gpa = ui.core.gpa, .io = ui.core.io, .source = .{ .made = made }, .info = made.info() };
    player.sound = &sound;
    player.clock.place = .fromSeconds(4);
    player.level = 0.5;
    is_made = true;
    return &player;
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    _ = ui.videoControls(fixedPlayer(ui), .{ .width = .{ .fixed = 434 } }, .{});
}
