//! A web address wider than its line, after a word and starting the line,
//! in an inline box and in a block's text, under `overflow-wrap` normal and
//! `anywhere`, and the min-content width of a paragraph that holds one under
//! `break-word`. zui breaks after the address's slashes before it breaks
//! between letters, as UAX #14 and css-text-3 §5.1 and §5.5 ask.

const zui = @import("zui");

pub const known_difference = "WebKit never breaks after a solidus between letters, against UAX #14, which allows a break after SY by LB31 as an opportunity for web addresses: the address overflows under normal, breaks only between letters under anywhere, and counts whole in the min-content width under break-word, as .audit/probes/url-break/README.md says.";

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

const words = "Look: ";
const address = "https://example.org/patches/412";

fn linked(ui: *zui.Ui, comptime names: []const []const u8, comptime before: []const u8) void {
    const p = ui.openParagraph(.{ .classes = classes(names) }, .{});
    defer ui.closeParagraph(p);
    if (before.len != 0) ui.write(before, .{});
    const link = ui.open(.{ .classes = classes(&.{"link"}) });
    defer ui.close(link);
    ui.write(address, .{});
}

fn plain(ui: *zui.Ui, comptime names: []const []const u8, comptime content: []const u8) void {
    const text = ui.open(.{ .classes = classes(names) });
    defer ui.close(text);
    ui.write(content, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        linked(ui, &.{"box"}, words);
        linked(ui, &.{"box"}, "");
        linked(ui, &.{ "box", "anywhere" }, words);
        linked(ui, &.{ "box", "anywhere" }, "");
    }
    const row = ui.open(.{ .classes = classes(&.{"row"}) });
    defer ui.close(row);
    plain(ui, &.{"box"}, words ++ address);
    plain(ui, &.{ "box", "anywhere" }, address);
    linked(ui, &.{ "box", "fit" }, words);
}
