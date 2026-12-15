//! Sliders under a sheet that styles every part over zui's own look: the thumb
//! inside the track, a track that a class turns to read right to left, and
//! a needle for a thumb.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    _ = ui.slider(.named("quarter"), .{ .value = 0.25 });
    _ = ui.slider(.named("most"), .{ .value = 0.75 });
    _ = ui.slider(.named("mirrored"), .{ .value = 0.5, .classes = classes(&.{"mirrored"}) });
    _ = ui.slider(.named("needle"), .{ .value = 0.5, .classes = classes(&.{"needle"}) });
}
