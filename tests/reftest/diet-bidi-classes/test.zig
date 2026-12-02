//! `direction` and `unicode-bidi` from classes compiled out of a sheet,
//! the same sheet as the page's: a paragraph reads right to left with a
//! Latin word and a number inside it, an inline box isolates its Hebrew
//! from what follows, the same box embedded lets the parenthesis join its
//! run, and `bidi-override` reads every character of a paragraph right to
//! left.

const zui = @import("zui");

pub const system_fonts = true;

const styles = zui.css.sheet(
    \\.page { padding: 10px; gap: 10px; }
    \\.para { width: 260px; padding: 8px; }
    \\.one { background-color: #f1f5f9; direction: rtl; }
    \\.two { background-color: #fef9c3; }
    \\.three { background-color: #dcfce7; }
    \\.four { background-color: #fce7f3; direction: rtl; unicode-bidi: bidi-override; }
    \\.name { direction: rtl; unicode-bidi: isolate; }
    \\.inside { direction: rtl; unicode-bidi: embed; }
);

/// Opens a paragraph with the classes `para` and `kind`, and gives it the
/// direction its class sets.
fn openParagraph(ui: *zui.Ui, comptime kind: []const u8) zui.Ui.Node {
    const class = comptime styles.class("para").with(styles.class(kind));
    const p = ui.openParagraph(comptime (zui.style.Box{}).with(class.box), class.line.look());
    if (class.line.direction) |direction| ui.styleDirection(direction);
    return p;
}

/// Opens an inline box with the class `kind`, and gives it the embedding
/// and the direction its class sets.
fn openInline(ui: *zui.Ui, comptime kind: []const u8) zui.Ui.Node {
    const class = comptime styles.class(kind);
    const span = ui.open(comptime (zui.style.Box{}).with(class.box));
    if (class.line.unicode_bidi) |embedding| ui.embedInline(embedding);
    if (class.line.direction) |direction| ui.styleDirection(direction);
    return span;
}

fn named(ui: *zui.Ui, comptime kind: []const u8, comptime box: []const u8) void {
    const p = openParagraph(ui, kind);
    defer ui.closeParagraph(p);
    ui.write("Name: ", .{});
    const span = openInline(ui, box);
    ui.write("\u{5d0}\u{5d1}\u{5d2}!", .{});
    ui.close(span);
    ui.write(" (ok)", .{});
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(comptime (zui.style.Box{}).with(styles.class("page").box));
    defer ui.close(page);
    ui.styleText(.{ .font = .{ .family = .named("Inter") }, .line_height = 20 });
    {
        const p = openParagraph(ui, "one");
        defer ui.closeParagraph(p);
        ui.write("\u{5e9}\u{5dc}\u{5d5}\u{5dd} world 123.", .{});
    }
    named(ui, "two", "name");
    named(ui, "three", "inside");
    {
        const p = openParagraph(ui, "four");
        defer ui.closeParagraph(p);
        ui.write("abc 123", .{});
    }
}
