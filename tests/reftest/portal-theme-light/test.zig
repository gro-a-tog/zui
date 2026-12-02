//! The theme's custom properties in a light color scheme: a card, the accent,
//! danger and text colors as swatches, and two buttons, each read with
//! `var()` from the sheet that `zui.theme.Schemes.default` writes.

const std = @import("std");
const zui = @import("zui");

comptime {
    @setEvalBranchQuota(200_000);
    const sheet = std.fmt.comptimePrint("{f}", .{zui.theme.Schemes.default});
    if (std.mem.find(u8, @embedFile("test.html"), sheet) == null) {
        @compileError("tests/reftest/portal-theme-light/test.html: its sheet no longer holds what zui.theme.Schemes.default writes. Put what `{f}` prints of it in the page.");
    }
}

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
    const card = ui.open(.{ .classes = classes(&.{"card"}) });
    defer ui.close(card);
    {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        inline for (.{ "accent", "accent-hover", "accent-pressed", "danger", "danger-pressed", "text", "muted" }) |name| {
            ui.close(ui.open(.{ .classes = classes(&.{ "swatch", name }) }));
        }
    }
    const row = ui.open(.{ .classes = classes(&.{"row"}) });
    defer ui.close(row);
    ui.close(ui.open(.{ .classes = classes(&.{"button"}) }));
    ui.close(ui.open(.{ .classes = classes(&.{"quiet"}) }));
}
