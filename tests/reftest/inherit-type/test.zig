//! `font-weight` and `line-height` in a sheet read at run time reach the
//! texts below the element that sets them, and a `font-size` beside a line
//! height in pixels leaves the line height as it is.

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
    {
        const bold = ui.open(.{ .classes = classes(&.{"bold"}) });
        defer ui.close(bold);
        ui.write("Bold from the box around", .{});
        const below = ui.open(.{});
        defer ui.close(below);
        ui.write("Still bold a box below", .{});
    }
    {
        const semi = ui.open(.{ .classes = classes(&.{"semi"}) });
        defer ui.close(semi);
        ui.write("Semibold at eighteen", .{});
    }
    {
        const loose = ui.open(.{ .classes = classes(&.{"loose"}) });
        defer ui.close(loose);
        ui.write("Lines thirty-one pixels apart", .{});
        ui.write("The second of them", .{});
    }
    {
        const tight = ui.open(.{ .classes = classes(&.{"tight"}) });
        defer ui.close(tight);
        ui.write("Twenty on lines of fourteen", .{});
    }
}
