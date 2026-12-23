//! Boxes among the lines of a paragraph that take a share of its height, and boxes
//! out of flow that stand where its lines would have put them (CSS 2.2 sections
//! 10.3.7, 10.5 and 10.6.4).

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
        const page_box = ui.open(.{ .classes = classes(&.{"page"}) });
        defer ui.close(page_box);
        {
            const column_box = ui.open(.{ .classes = classes(&.{"column"}) });
            defer ui.close(column_box);
            {
                const tall_box = ui.openParagraph(.{ .classes = classes(&.{"tall"}) }, .{});
                defer ui.closeParagraph(tall_box);
                ui.close(ui.open(.{ .display = .@"inline", .classes = classes(&.{"side"}) }));
                ui.write("Text ", .{});
                ui.close(ui.open(.{ .display = .@"inline", .classes = classes(&.{"half"}) }));
                ui.write(" and ", .{});
                ui.close(ui.open(.{ .display = .@"inline", .classes = classes(&.{"least"}) }));
                ui.write(" more", .{});
            }
            {
                const share_box = ui.openParagraph(.{ .classes = classes(&.{"share"}) }, .{});
                defer ui.closeParagraph(share_box);
                ui.close(ui.open(.{ .display = .@"inline", .classes = classes(&.{"side"}) }));
                ui.write("Text ", .{});
                ui.close(ui.open(.{ .display = .@"inline", .classes = classes(&.{"half"}) }));
                ui.write(" and ", .{});
                ui.close(ui.open(.{ .display = .@"inline", .classes = classes(&.{"least"}) }));
                ui.write(" more", .{});
            }
        }
        {
            const column_box = ui.open(.{ .classes = classes(&.{"column"}) });
            defer ui.close(column_box);
            {
                const free_box = ui.openParagraph(.{ .classes = classes(&.{"free"}) }, .{});
                defer ui.closeParagraph(free_box);
                ui.close(ui.open(.{ .display = .@"inline", .classes = classes(&.{"side"}) }));
                ui.write("Text ", .{});
                ui.close(ui.open(.{ .display = .@"inline", .classes = classes(&.{"half"}) }));
                ui.write(" and ", .{});
                ui.close(ui.open(.{ .display = .@"inline", .classes = classes(&.{"least"}) }));
                ui.write(" more", .{});
            }
        }
        {
            const column_box = ui.open(.{ .classes = classes(&.{"column"}) });
            defer ui.close(column_box);
            {
                const broken_box = ui.openParagraph(.{ .classes = classes(&.{"broken"}) }, .{});
                defer ui.closeParagraph(broken_box);
                ui.close(ui.open(.{ .display = .@"inline", .classes = classes(&.{"dot"}) }));
                ui.close(ui.open(.{ .display = .@"inline", .classes = classes(&.{"bar"}) }));
                ui.write("\nText", .{});
                ui.close(ui.open(.{ .display = .@"inline", .classes = classes(&.{"dot"}) }));
                ui.write("\nmore", .{});
                ui.close(ui.open(.{ .display = .@"inline", .classes = classes(&.{"bar"}) }));
                ui.close(ui.open(.{ .display = .@"inline", .classes = classes(&.{"dot"}) }));
                ui.write("words", .{});
            }
            {
                const broken_box = ui.openParagraph(.{ .classes = classes(&.{ "broken", "turned" }) }, .{});
                defer ui.closeParagraph(broken_box);
                ui.close(ui.open(.{ .display = .@"inline", .classes = classes(&.{"dot"}) }));
                ui.close(ui.open(.{ .display = .@"inline", .classes = classes(&.{"bar"}) }));
                ui.write("\nText", .{});
                ui.close(ui.open(.{ .display = .@"inline", .classes = classes(&.{"dot"}) }));
                ui.write("\nmore", .{});
                ui.close(ui.open(.{ .display = .@"inline", .classes = classes(&.{"bar"}) }));
                ui.close(ui.open(.{ .display = .@"inline", .classes = classes(&.{"dot"}) }));
                ui.write("words", .{});
            }
        }
    }
}
