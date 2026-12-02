//! An `inline-block` and an `inline-flex` from a sheet read at run time,
//! each an atomic inline at the start of a paragraph that wraps
//! (css-display-3 §2.1). The inline-block stands on the baseline of its
//! text and the inline-flex on that of its first item (CSS 2.2 §10.8.1,
//! css-flexbox-1 §8.5), the line grows to hold their padding and borders,
//! and the runs after them share the line. Each starts its line and has a
//! width of whole pixels, so that its text starts on a whole pixel, as a
//! text inside a box does in zui.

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
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    {
        const p = ui.openParagraph(.{ .classes = classes(&.{"para"}) }, .{});
        defer ui.closeParagraph(p);
        {
            const block = ui.open(.{ .classes = classes(&.{"ib"}) });
            defer ui.close(block);
            ui.write("a block", .{});
        }
        ui.write(" and the text after it, on lines that wrap at the paragraph's width.", .{});
    }
    {
        const p = ui.openParagraph(.{ .classes = classes(&.{"para"}) }, .{});
        defer ui.closeParagraph(p);
        {
            const flex = ui.open(.{ .classes = classes(&.{"if"}) });
            defer ui.close(flex);
            inline for (.{ "one", "two" }) |word| {
                const item = ui.open(.{ .classes = classes(&.{"item"}) });
                defer ui.close(item);
                ui.write(word, .{});
            }
        }
        ui.write(" a flex box of two items, and the words after it.", .{});
    }
}
