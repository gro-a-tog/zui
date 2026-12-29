//! The spacing and the case of text, as tests of what a user of zui sees:
//! elements declared in a window on the testing backend, styled by a sheet
//! read at run time, and where layout put their texts, for `line-height`,
//! `letter-spacing`, `word-spacing`, `text-indent`, `tab-size`,
//! `text-transform` and `font-family`.

const std = @import("std");
const testing = std.testing;
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const Ui = @import("../../Ui.zig");
const Language = @import("../../text.zig").Language;
const marksOf = @import("../../text.zig").emphasis.ofSpacing;
const TestWindow = @import("../../testing.zig").Window;
const examples = @import("examples.zig");
const classes = examples.classes;
const Element = examples.Element;

test "a unitless line height inherits as the number and multiplies each text's own font size" {
    const root: Element = .{ .box = .{ .id = .named("outer"), .classes = classes(&.{"outer"}) }, .children = &.{
        .{ .box = .{ .id = .named("small"), .classes = classes(&.{"small"}) }, .text = "a" },
        .{ .box = .{ .id = .named("large"), .classes = classes(&.{"large"}) }, .text = "b" },
    } };
    var window = try examples.open(&root, ".outer { font-size: 10px; line-height: 2 } .small { font-size: 12px } .large { font-size: 30px }");
    defer window.deinit();
    // Each text is one row as tall as its line height: twice its own size,
    // and not twice the outer element's 10 pixels.
    try testing.expectEqual(24, examples.rect(&window, .named("small")).h);
    try testing.expectEqual(60, examples.rect(&window, .named("large")).h);
}

test "a percentage line height computes to a length on its element, which the texts inside inherit" {
    const root: Element = .{ .box = .{ .id = .named("outer"), .classes = classes(&.{"outer"}) }, .children = &.{
        .{ .box = .{ .id = .named("large"), .classes = classes(&.{"large"}) }, .text = "b" },
    } };
    var window = try examples.open(&root, ".outer { font-size: 10px; line-height: 200% } .large { font-size: 30px }");
    defer window.deinit();
    try testing.expectEqual(20, examples.rect(&window, .named("large")).h);
}

/// The spacing that the element named `id` computed and hands down.
fn spacing(window: *const TestWindow, id: Tape.Id) style.TextSpacing {
    return window.core.groups.spacingOf(examples.inherited(window, id).spacing);
}

test "the spacing and the case inherit, each property on its own" {
    const root: Element = .{ .box = .{ .id = .named("outer"), .classes = classes(&.{"outer"}) }, .children = &.{
        .{ .box = .{ .id = .named("inner"), .classes = classes(&.{"inner"}) }, .text = "a" },
    } };
    var window = try examples.open(&root, ".outer { letter-spacing: 2px; text-transform: uppercase; tab-size: 4 } .inner { letter-spacing: normal; word-spacing: calc(3px + 10%) }");
    defer window.deinit();
    try testing.expectEqual(style.TextSpacing{
        .letter_spacing = 2,
        .tab_size = .{ .amount = 4 },
        .text_transform = .{ .case = .uppercase },
    }, spacing(&window, .named("outer")));
    try testing.expectEqual(style.TextSpacing{
        .word_spacing = .{ .distance = .{ .px = 3, .percent = 0.1 } },
        .tab_size = .{ .amount = 4 },
        .text_transform = .{ .case = .uppercase },
    }, spacing(&window, .named("inner")));
}

test "a letter spacing in em computes to pixels of its element's font size, which the elements inside inherit" {
    const root: Element = .{ .box = .{ .id = .named("outer"), .classes = classes(&.{"outer"}) }, .children = &.{
        .{ .box = .{ .id = .named("large"), .classes = classes(&.{"large"}) }, .text = "b" },
    } };
    var window = try examples.open(&root, ".outer { font-size: 10px; letter-spacing: 0.5em } .large { font-size: 30px }");
    defer window.deinit();
    try testing.expectEqual(5, spacing(&window, .named("large")).letter_spacing);
}

test "a letter spacing keeps its percentage, which each text takes of its own font size (css-text-4 §8.2)" {
    const root: Element = .{ .box = .{ .id = .named("outer"), .classes = classes(&.{"outer"}) }, .children = &.{
        .{ .box = .{ .id = .named("large"), .classes = classes(&.{"large"}) }, .text = "b" },
    } };
    var window = try examples.open(&root, ".outer { font-size: 10px; letter-spacing: calc(0.1em + 5%) } .large { font-size: 30px }");
    defer window.deinit();
    try testing.expectEqual(style.TextSpacing{ .letter_spacing = 1, .letter_share = 0.05 }, spacing(&window, .named("large")));
}

test "text-autospace takes its boundaries in any order, insert or replace alone mean normal, and each inherits (css-text-4 §8.4)" {
    const root: Element = .{ .box = .{ .id = .named("outer"), .classes = classes(&.{"outer"}) }, .children = &.{
        .{ .box = .{ .id = .named("a"), .classes = classes(&.{"a"}) }, .text = "a" },
        .{ .box = .{ .id = .named("b"), .classes = classes(&.{"b"}) }, .text = "b" },
        .{ .box = .{ .id = .named("c"), .classes = classes(&.{"c"}) }, .text = "c" },
        .{ .box = .{ .id = .named("d"), .classes = classes(&.{"d"}) }, .text = "d" },
    } };
    var window = try examples.open(&root,
        \\.outer { text-autospace: replace; text-autospace-size: 0.25 }
        \\.a { text-autospace: insert ideograph-numeric punctuation }
        \\.b { text-autospace: no-autospace }
        \\.c { text-autospace: ideograph-alpha ideograph-alpha; text-autospace-size: -1 }
        \\.d { text-autospace: normal }
    );
    defer window.deinit();
    const Autospace = @import("../../text.zig").autospace.Autospace;
    const outer: Autospace = .{ .alpha = true, .numeric = true, .replaces = true };
    try testing.expectEqual(outer, spacing(&window, .named("outer")).autospace);
    try testing.expectEqual(Autospace{ .numeric = true, .punctuation = true }, spacing(&window, .named("a")).autospace);
    try testing.expectEqual(0.25, spacing(&window, .named("a")).autospace_size);
    try testing.expectEqual(Autospace.none, spacing(&window, .named("b")).autospace);
    // Neither value of `.c` reads, so it inherits both.
    try testing.expectEqual(outer, spacing(&window, .named("c")).autospace);
    try testing.expectEqual(0.25, spacing(&window, .named("c")).autospace_size);
    try testing.expectEqual(Autospace.normal, spacing(&window, .named("d")).autospace);
}

test "hanging-punctuation takes each keyword once and one of the two ends, and inherits (css-text-3 §8.2)" {
    const Hanging = style.text_spacing.Hanging;
    const root: Element = .{ .box = .{ .id = .named("outer"), .classes = classes(&.{"outer"}) }, .children = &.{
        .{ .box = .{ .id = .named("inner"), .classes = classes(&.{"inner"}) }, .text = "a" },
    } };
    const outer: Hanging = .{ .last = true };
    const cases = [_]struct { []const u8, Hanging }{
        .{ "none", .none },
        .{ "last allow-end first", .{ .first = true, .last = true, .end = .allow } },
        .{ "force-end", .{ .end = .force } },
        .{ "first first", outer },
        .{ "first none", outer },
        .{ "allow-end first force-end", outer },
    };
    var buffer: [128]u8 = undefined;
    for (cases) |case| {
        const value, const expected = case;
        var window = try examples.open(&root, try std.mem.print(&buffer, ".outer {{ hanging-punctuation: last }} .inner {{ hanging-punctuation: {s} }}", .{value}));
        defer window.deinit();
        try testing.expectEqual(expected, spacing(&window, .named("inner")).hanging);
    }
}

test "an indent takes its keywords in either order, and a tab size a length" {
    const root: Element = .{ .box = .{ .id = .named("p"), .classes = classes(&.{"p"}) }, .text = "a" };
    var window = try examples.open(&root, ".p { text-indent: each-line 5% hanging; tab-size: 20px }");
    defer window.deinit();
    try testing.expectEqual(style.TextSpacing{
        .text_indent = .{ .length = .share(0.05), .hanging = true, .each_line = true },
        .tab_size = .{ .amount = 20, .is_length = true },
    }, spacing(&window, .named("p")));
}

test "an inherited or an initial keyword sets one property back, and a sheet that sets none hands down none" {
    const root: Element = .{ .box = .{ .id = .named("outer"), .classes = classes(&.{"outer"}) }, .children = &.{
        .{ .box = .{ .id = .named("inner"), .classes = classes(&.{"inner"}) }, .children = &.{
            .{ .box = .{ .id = .named("plain"), .classes = classes(&.{"plain"}) }, .text = "a" },
        } },
    } };
    var window = try examples.open(&root, ".outer { letter-spacing: 3px; text-transform: lowercase } .inner { text-transform: initial; letter-spacing: inherit } .plain { color: red }");
    defer window.deinit();
    try testing.expectEqual(style.TextSpacing{ .letter_spacing = 3 }, spacing(&window, .named("inner")));
    try testing.expectEqual(style.TextSpacing{ .letter_spacing = 3 }, spacing(&window, .named("plain")));

    var bare = try examples.open(&root, ".plain { color: red }");
    defer bare.deinit();
    try testing.expectEqual(style.text_spacing.Id.none, examples.inherited(&bare, .named("plain")).spacing);
}

test "a transform follows the case rules of the language of the nearest lang attribute" {
    const lang: Tape.Attribute.Name = .fromName("lang");
    const root: Element = .{ .box = .{ .id = .named("outer"), .attributes = &.{.{ .name = lang, .value = "tr-TR" }} }, .children = &.{
        .{ .box = .{ .id = .named("upper"), .classes = classes(&.{"upper"}) }, .text = "i" },
        .{ .box = .{ .id = .named("english"), .classes = classes(&.{"upper"}), .attributes = &.{.{ .name = lang, .value = "en" }} }, .text = "i" },
    } };
    var window = try examples.open(&root, ".upper { text-transform: uppercase }");
    defer window.deinit();
    try testing.expectEqual(style.text_spacing.Language.turkic, spacing(&window, .named("upper")).text_transform.language);
    try testing.expectEqual(style.text_spacing.Language.other, spacing(&window, .named("english")).text_transform.language);
}

test "a lang attribute gives the case rules of a transform that its element inherits (css-text-3 §2.1.1)" {
    const lang: Tape.Attribute.Name = .fromName("lang");
    const root: Element = .{ .box = .{ .id = .named("upper"), .classes = classes(&.{"upper"}) }, .children = &.{
        .{ .box = .{ .id = .named("turkish"), .attributes = &.{.{ .name = lang, .value = "tr" }} }, .children = &.{
            .{ .box = .{ .id = .named("inside"), .classes = classes(&.{"spaced"}) }, .text = "i" },
        } },
    } };
    var window = try examples.open(&root, ".upper { text-transform: uppercase } .spaced { letter-spacing: 1px }");
    defer window.deinit();
    const Transform = @TypeOf(spacing(&window, .named("upper")).text_transform);
    try testing.expectEqual(Transform{ .case = .uppercase }, spacing(&window, .named("upper")).text_transform);
    for ([_]Tape.Id{ .named("turkish"), .named("inside") }) |id| {
        try testing.expectEqual(Transform{ .case = .uppercase, .language = .turkic }, spacing(&window, id).text_transform);
    }
}

/// The emphasis marks that the element named `id` computed and hands down.
fn emphasisOf(window: *const TestWindow, id: Tape.Id) style.Emphasis {
    return if (spacing(window, id).emphasis) |emphasis| emphasis.* else .{};
}

test "text-emphasis sets the style and the color, resets neither the position nor the skip, and all of them inherit (css-text-decor-4 3)" {
    const root: Element = .{ .box = .{ .id = .named("outer"), .classes = classes(&.{"outer"}) }, .children = &.{
        .{ .box = .{ .id = .named("inner"), .classes = classes(&.{"inner"}) }, .text = "a" },
    } };
    var window = try examples.open(&root, ".outer { text-emphasis-position: left under; text-emphasis-skip: symbols; text-emphasis: open #ff0000 dot }");
    defer window.deinit();
    // A color between the two words of the style is no value.
    try testing.expectEqual(style.Emphasis{
        .position = .{ .side = .under, .vertical = .left },
        .skip = .{ .spaces = false, .punctuation = false, .symbols = true },
    }, emphasisOf(&window, .named("outer")));
    const whole = ".outer { text-emphasis-position: left under; text-emphasis-skip: symbols; text-emphasis: #ff0000 open dot }\n";
    const outer: style.Emphasis = .{
        .mark = .ofShape(.dot, .open),
        .color = .rgb(0xff0000),
        .position = .{ .side = .under, .vertical = .left },
        .skip = .{ .spaces = false, .punctuation = false, .symbols = true },
    };
    var inner = outer;
    inner.color = null;
    try window.setSheet(whole ++ ".inner { text-emphasis-color: currentcolor }", null);
    try window.frame();
    try testing.expectEqual(outer, emphasisOf(&window, .named("outer")));
    try testing.expectEqual(inner, emphasisOf(&window, .named("inner")));
    inner = .{ .position = outer.position, .skip = outer.skip };
    try window.setSheet(whole ++ ".inner { text-emphasis: none }", null);
    try window.frame();
    try testing.expectEqual(inner, emphasisOf(&window, .named("inner")));
}

test "text-emphasis-position: auto puts the marks under Chinese and over any other language" {
    const lang: Tape.Attribute.Name = .fromName("lang");
    const root: Element = .{ .box = .{ .id = .named("outer"), .classes = classes(&.{"outer"}) }, .children = &.{
        .{ .box = .{ .id = .named("zh"), .attributes = &.{.{ .name = lang, .value = "zh" }} }, .text = "a" },
        .{ .box = .{ .id = .named("ja"), .attributes = &.{.{ .name = lang, .value = "ja" }} }, .text = "a" },
    } };
    var window = try examples.open(&root, ".outer { text-emphasis: dot; text-emphasis-position: auto }");
    defer window.deinit();
    try testing.expectEqual(.under, marksOf(spacing(&window, .named("zh"))).?.position.side);
    try testing.expectEqual(.over, marksOf(spacing(&window, .named("ja"))).?.position.side);
}

test "text-emphasis-style takes a shape, a fill or both, or the first character of a string (css-text-decor-4 3.1)" {
    const root: Element = .{ .box = .{ .id = .named("p"), .classes = classes(&.{"p"}) }, .text = "a" };
    var window = try examples.open(&root, ".p { text-emphasis-style: none }");
    defer window.deinit();
    const Mark = @FieldType(style.Emphasis, "mark");
    for ([_]struct { []const u8, Mark }{
        .{ ".p { text-emphasis-style: filled }", .filled },
        .{ ".p { text-emphasis-style: sesame }", .ofShape(.sesame, .filled) },
        .{ ".p { text-emphasis-style: double-circle open }", .ofShape(.double_circle, .open) },
        .{ ".p { text-emphasis-style: 'xy' }", .of("x") },
        .{ ".p { text-emphasis-style: 'x'; text-emphasis-style: 'y' open; text-emphasis-style: open filled }", .of("x") },
    }) |case| {
        try window.setSheet(case[0], null);
        try window.frame();
        try testing.expectEqual(case[1], emphasisOf(&window, .named("p")).mark);
    }
}

test "the lang of an element gives the texts inside it their language, and a lang inside goes over it" {
    const lang: Tape.Attribute.Name = .named("lang");
    const root: Element = .{ .box = .{ .id = .named("outer"), .attributes = &.{.{ .name = lang, .value = "ja" }} }, .children = &.{
        .{ .box = .{ .id = .named("plain") }, .text = "直" },
        .{ .box = .{ .id = .named("spaced"), .classes = classes(&.{"spaced"}) }, .text = "直" },
        .{ .box = .{ .id = .named("chinese"), .attributes = &.{.{ .name = lang, .value = "zh-Hant" }} }, .text = "直" },
        .{ .box = .{ .id = .named("unknown"), .attributes = &.{.{ .name = lang, .value = "" }} }, .text = "直" },
    } };
    var window = try examples.open(&root, ".spaced { letter-spacing: 1px }");
    defer window.deinit();
    try testing.expectEqual(Language.of("ja"), spacing(&window, .named("outer")).variant.language);
    // An element inside inherits it with the spacing, and one whose
    // spacing the sheet computes keeps it.
    try testing.expectEqual(Language.of("ja"), spacing(&window, .named("plain")).variant.language);
    try testing.expectEqual(Language.of("ja"), spacing(&window, .named("spaced")).variant.language);
    try testing.expectEqual(1, spacing(&window, .named("spaced")).letter_spacing);
    try testing.expectEqual(Language.of("zh-Hant"), spacing(&window, .named("chinese")).variant.language);
    // An empty lang says that the language is unknown.
    try testing.expectEqual(Language.none, spacing(&window, .named("unknown")).variant.language);
}

test "the paragraphs inside a lang take its language, under a sheet that sets their font and their case" {
    const Page = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const column = ui.open(.{ .id = .named("column"), .classes = classes(&.{"column"}), .attributes = &.{.{ .name = .named("lang"), .value = "zh-Hans" }} });
            defer ui.close(column);
            paragraph(ui, .named("plain"), classes(&.{}), &.{});
            paragraph(ui, .named("upper"), classes(&.{"upper"}), &.{});
            paragraph(ui, .named("japanese"), classes(&.{}), &.{.{ .name = .named("lang"), .value = "ja" }});
        }

        fn paragraph(ui: *Ui, id: Tape.Id, names: []const Tape.Class, attributes: []const style.Attribute) void {
            const p = ui.openParagraph(.{ .id = id, .classes = names, .attributes = attributes }, .{});
            defer ui.closeParagraph(p);
            ui.write("直骨化", .{});
        }
    };
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{}, .{ .sheet = ".column { padding: 8px; font: 24px serif } .upper { text-transform: uppercase }" });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(Language.of("zh-Hans"), spacing(&window, .named("plain")).variant.language);
    try testing.expectEqual(Language.of("zh-Hans"), spacing(&window, .named("upper")).variant.language);
    try testing.expectEqual(Language.of("ja"), spacing(&window, .named("japanese")).variant.language);
    // Each text of the paragraphs shapes in one of the two.
    for (window.core.views.items(.tape)[0].texts.items) |run| {
        const language = window.core.groups.spacingOf(run.spacing).variant.language;
        try testing.expect(std.meta.eql(language, Language.of("zh-Hans")) or std.meta.eql(language, Language.of("ja")));
    }
}

test "a spacing a body declares stands over a sheet's normal rules, and a sheet's other properties go over the rest of it" {
    const Page = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const node = ui.open(.{ .id = .named("p"), .classes = classes(&.{"p"}) });
            defer ui.close(node);
            ui.styleText(.{ .spacing = &.{ .letter_spacing = 4 } });
            ui.write("a", .{});
        }
    };
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{}, .{ .sheet = ".p { letter-spacing: 1px; text-transform: uppercase }" });
    defer window.deinit();
    try window.frame();
    // The body's spacing holds every property, so the sheet's transform
    // goes over its `none` only with `!important`, as an element's own
    // field stands over a normal rule.
    try testing.expectEqual(style.TextSpacing{ .letter_spacing = 4 }, spacing(&window, .named("p")));
}

test "a language a body declares stays with its text under a sheet that styles the element" {
    const Page = struct {
        pub const Props = struct {};

        /// A constant, as a body's spacing must outlive its frame.
        const traditional: style.TextSpacing = .{ .variant = .{ .language = .of("zh-Hant") } };

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const node = ui.open(.{ .id = .named("p"), .classes = classes(&.{"p"}) });
            defer ui.close(node);
            ui.styleText(.{ .spacing = &traditional });
            ui.write("骨", .{});
        }
    };
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{}, .{ .sheet = ".p { max-width: 100px }" });
    defer window.deinit();
    try window.frame();
    // No property sets the language, so the sheet's restyle carries it
    // from the body's spacing to the text's.
    try testing.expectEqual(Page.traditional.variant.language, spacing(&window, .named("p")).variant.language);
}

test "a font family is its whole list, which falls back to its first generic family, and inherits in the font" {
    const root: Element = .{ .box = .{ .id = .named("outer"), .classes = classes(&.{"outer"}) }, .children = &.{
        .{ .box = .{ .id = .named("serif"), .classes = classes(&.{"serif"}) }, .text = "a" },
        .{ .box = .{ .id = .named("inter"), .classes = classes(&.{"inter"}) }, .text = "b" },
        .{ .box = .{ .id = .named("unknown"), .classes = classes(&.{"unknown"}) }, .text = "c" },
        .{ .box = .{ .id = .named("quoted"), .classes = classes(&.{"quoted"}) }, .text = "d" },
        .{ .box = .{ .id = .named("bad"), .classes = classes(&.{"bad"}) }, .text = "e" },
    } };
    var window = try examples.open(&root,
        \\.outer { font-family: monospace; font-weight: bold }
        \\.serif { font-family: "Liberation Serif", Liberation Serif, serif, monospace }
        \\.inter { font-family: inter, serif }
        \\.unknown { font-family: Nowhere }
        \\.quoted { font-family: "serif", monospace }
        \\.bad { font-family: serif 2px }
    );
    defer window.deinit();
    const Font = @import("../../text.zig").Font;
    try testing.expectEqual(Font{ .family = .mono, .weight = .bold }, examples.inherited(&window, .named("outer")).font);
    const Family = @import("../../text.zig").Family;
    const liberation: Family = .list(&.{ .{ .name = "Liberation Serif" }, .{ .name = "Liberation Serif" }, .{ .generic = .serif }, .{ .generic = .mono } });
    try testing.expectEqual(Font{ .family = liberation, .weight = .bold }, examples.inherited(&window, .named("serif")).font);
    try testing.expectEqual(Family.serif, liberation.generic());
    // Names compare without regard to case.
    try testing.expectEqual(Font{ .family = .list(&.{ .{ .name = "Inter" }, .{ .generic = .serif } }), .weight = .bold }, examples.inherited(&window, .named("inter")).font);
    // A list of one name falls back to the family a text has by default,
    // and a quoted generic name is a family's name.
    try testing.expectEqual(Font{ .family = .named("Nowhere"), .weight = .bold }, examples.inherited(&window, .named("unknown")).font);
    try testing.expectEqual(Family.sans, examples.inherited(&window, .named("unknown")).font.family.generic());
    try testing.expectEqual(Font{ .family = .list(&.{ .{ .name = "serif" }, .{ .generic = .mono } }), .weight = .bold }, examples.inherited(&window, .named("quoted")).font);
    // A value that does not read is dropped, and the family inherits.
    try testing.expectEqual(Font{ .family = .mono, .weight = .bold }, examples.inherited(&window, .named("bad")).font);
    // A family sets no spacing.
    try testing.expectEqual(style.text_spacing.Id.none, examples.inherited(&window, .named("serif")).spacing);
}
