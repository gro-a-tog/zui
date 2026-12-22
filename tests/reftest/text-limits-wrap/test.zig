//! A text declared in Zig with no `wrap` wraps, as `white-space: normal`
//! does, and takes `min(max-content, max(min-content, room))` of
//! css-sizing-3 §5.1 wherever it stands. `.none` and an inherited `nowrap`
//! keep it on one row.

const zui = @import("zui");
const grid = zui.grid;

const words = "Words that wrap at the edge";

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

const template: grid.Template = .{ .columns = &.{.{ .track = .fixed(120) }} };

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .padding = .all(8), .gap = 6 });
    defer ui.close(page);
    {
        const column = ui.open(.{ .width = .{ .fixed = 120 }, .gap = 4, .background = .rgb(0xe2e8f0) });
        defer ui.close(column);
        ui.write(words, .{});
        ui.write("One row past the edge", .{ .wrap = .none });
    }
    for ([_]bool{ false, true }) |is_flexbox| {
        const row = ui.open(.{ .direction = .row, .width = .{ .fixed = 200 }, .background = .rgb(0xe2e8f0), .align_content = if (is_flexbox) .start else .stretch });
        defer ui.close(row);
        ui.close(ui.open(.{ .width = .{ .fixed = 50 }, .height = .{ .fixed = 20 }, .background = .rgb(0x3b82f6) }));
        ui.write(words, .{});
    }
    {
        const cell = ui.open(.{ .grid = &template, .background = .rgb(0xe2e8f0) });
        defer ui.close(cell);
        ui.write(words, .{});
    }
    {
        const row = ui.open(.{ .direction = .row, .width = .{ .fixed = 200 }, .background = .rgb(0xe2e8f0) });
        defer ui.close(row);
        ui.close(ui.open(.{ .width = .{ .fixed = 50 }, .height = .{ .fixed = 20 }, .background = .rgb(0x3b82f6) }));
        ui.write("Words on one row past the edge", .{ .wrap = .none });
    }
    {
        const kept = ui.open(.{ .width = .{ .fixed = 120 }, .background = .rgb(0xe2e8f0), .classes = classes(&.{"keep"}) });
        defer ui.close(kept);
        ui.write("Words a sheet keeps on one row", .{});
    }
}
