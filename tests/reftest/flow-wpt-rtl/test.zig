//! Blocks in a container that reads from right to left: an over-constrained
//! block keeps its right margin, a float and a box beside it, and absolutely
//! positioned boxes with no insets, which stand where the flow would put
//! them, or with too many, of which the left gives way (CSS 2.2 sections
//! 10.3.3, 10.3.7 and 10.6.4).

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
    {
        const page = ui.open(.{ .classes = classes(&.{"page"}) });
        defer ui.close(page);
        {
            const around = ui.open(.{ .classes = classes(&.{"column"}) });
            defer ui.close(around);
            ui.close(ui.open(.{ .classes = classes(&.{"plain"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"over"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"auto"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"wider"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"static"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"left"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"beside"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"last"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"static"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"many"}) }));
        }
        {
            const around = ui.open(.{ .classes = classes(&.{ "column", "reversed" }) });
            defer ui.close(around);
            ui.close(ui.open(.{ .classes = classes(&.{"plain"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"over"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"auto"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"wider"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"static"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"left"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"beside"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"last"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"static"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"many"}) }));
        }
    }
}
