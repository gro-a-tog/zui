//! The `font` shorthand (css-fonts-4 §2.7), as tests of what a user of
//! zui sees: elements declared in a window on the testing backend, styled
//! by a sheet read at run time, and the font each computed and hands down.
//! Each part of the grammar alone and together, the longhands the
//! shorthand resets, values that break the grammar, the CSS-wide keywords,
//! `var()`, and the system font keywords. The last test reads the same
//! rules as classes compiled from a sheet, which order `font` against its
//! longhands as the cascade does.
//!
//! Modelled on `text_spacing_examples.zig`, with `examples.zig`'s page.

const std = @import("std");
const testing = std.testing;
const style = @import("../../style.zig");
const text = @import("../../text.zig");
const Tape = @import("../../Tape.zig");
const TestWindow = @import("../../testing.zig").Window;
const css_classes = @import("../classes.zig");
const examples = @import("examples.zig");
const classes = examples.classes;
const Element = examples.Element;
const times = style.line_height.times;

/// The font, size and line height the element named `id` computed.
fn fontOf(window: *const TestWindow, id: Tape.Id) style.Inherited.Resolved {
    return examples.inherited(window, id);
}

/// The variant of the font the element named `id` computed.
fn variantOf(window: *const TestWindow, id: Tape.Id) text.Variant {
    return window.core.groups.spacingOf(examples.inherited(window, id).spacing).variant;
}

/// A parent of class `p` around one element of each class in `names`,
/// whose id is its class.
fn Family(comptime names: []const []const u8) type {
    return struct {
        const children = list: {
            var made: [names.len]Element = undefined;
            for (names, &made) |name, *child| child.* = .{ .box = .{ .id = .named(name), .classes = classes(&.{name}) }, .text = "a" };
            const final = made;
            break :list final;
        };
        const root: Element = .{ .box = .{ .id = .named("p"), .classes = classes(&.{"p"}) }, .children = &children };
    };
}

test "each part of the grammar sets its longhand, alone and together" {
    const page = Family(&.{ "alone", "every", "oblique", "keyword", "normal" });
    var window = try examples.open(&page.root,
        \\.alone { font: 20px/1 Ahem }
        \\.every { font: italic small-caps bold condensed 12px serif }
        \\.oblique { font: oblique 10deg 900 30px/40px monospace }
        \\.keyword { font: x-large serif }
        \\.normal { font: normal normal normal normal 15px sans-serif }
    );
    defer window.deinit();
    const alone = fontOf(&window, .named("alone"));
    try testing.expectEqual(text.Font{ .family = .named("Ahem") }, alone.font);
    try testing.expectEqual(20, alone.size);
    try testing.expectEqual(times(1), alone.line_height);
    const every = fontOf(&window, .named("every"));
    try testing.expectEqual(text.Font{ .family = .serif, .weight = .bold, .italic = true }, every.font);
    try testing.expectEqual(12, every.size);
    try testing.expectEqual(0, every.line_height);
    try testing.expectEqual(text.Variant{ .features = .{ .caps = .small_caps }, .stretch = .condensed }, variantOf(&window, .named("every")));
    const oblique = fontOf(&window, .named("oblique"));
    try testing.expectEqual(text.Font{ .family = .mono, .weight = .black, .italic = true }, oblique.font);
    try testing.expectEqual(10, variantOf(&window, .named("oblique")).oblique);
    try testing.expectEqual(30, oblique.size);
    try testing.expectEqual(40, oblique.line_height);
    // An `<absolute-size>` takes WebKitGTK's size of it.
    try testing.expectEqual(24, fontOf(&window, .named("keyword")).size);
    const normal = fontOf(&window, .named("normal"));
    try testing.expectEqual(text.Font{}, normal.font);
    try testing.expectEqual(15, normal.size);
}

test "a size of the parent's font, and a line height of the element's own" {
    const page = Family(&.{ "em", "percent", "larger", "bolder", "calc" });
    var window = try examples.open(&page.root,
        \\.p { font-size: 10px; font-weight: 400 }
        \\.em { font: 2em/1.5em serif }
        \\.percent { font: 150%/200% serif }
        \\.larger { font: bold larger serif }
        \\.bolder { font: bolder 12px/2 serif }
        \\.calc { font: calc(1em + 2px)/1 serif }
    );
    defer window.deinit();
    const em = fontOf(&window, .named("em"));
    try testing.expectEqual(20, em.size);
    try testing.expectEqual(30, em.line_height);
    const percent = fontOf(&window, .named("percent"));
    try testing.expectEqual(15, percent.size);
    try testing.expectEqual(30, percent.line_height);
    // The weight and the line height take their parts of the value while
    // the size waits for the parent's.
    const larger = fontOf(&window, .named("larger"));
    try testing.expectApproxEqAbs(12, larger.size, 0.001);
    try testing.expectEqual(text.Font{ .family = .serif, .weight = .bold }, larger.font);
    try testing.expectEqual(0, larger.line_height);
    const bolder = fontOf(&window, .named("bolder"));
    try testing.expectEqual(text.Font{ .family = .serif, .weight = .bold }, bolder.font);
    try testing.expectEqual(12, bolder.size);
    try testing.expectEqual(times(2), bolder.line_height);
    try testing.expectEqual(12, fontOf(&window, .named("calc")).size);
}

test "font resets each longhand it leaves out, an earlier rule's too, and leaves font-synthesis" {
    const page = Family(&.{ "child", "earlier", "later" });
    var window = try examples.open(&page.root,
        \\.p { font: italic small-caps bold expanded 40px/3 serif; font-variant-numeric: oldstyle-nums; font-kerning: none; font-feature-settings: "liga" 0; font-synthesis: none; font-language-override: "TRK" }
        \\.child { font: 12px monospace }
        \\.earlier { font-variant-caps: all-small-caps; font-weight: 900; line-height: 5 }
        \\.earlier { font: 12px monospace }
        \\.later { font: 12px monospace; font-weight: 900; line-height: 2 }
    );
    defer window.deinit();
    const parent = variantOf(&window, .named("p"));
    try testing.expectEqual(text.Features.Kerning.none, parent.features.kerning);
    try testing.expect(parent.settings != .none);
    try testing.expectEqual(text.LanguageSystem.of("TRK").?, parent.language_override);
    const all_off: text.Synthesis = .{ .no_weight = true, .no_style = true, .no_small_caps = true, .no_position = true };
    inline for ([_][]const u8{ "child", "earlier" }) |name| {
        const font = fontOf(&window, .named(name));
        try testing.expectEqual(text.Font{ .family = .mono }, font.font);
        try testing.expectEqual(12, font.size);
        try testing.expectEqual(0, font.line_height);
        try testing.expectEqual(text.Variant{ .synthesis = all_off }, variantOf(&window, .named(name)));
    }
    // A longhand after the shorthand wins over it.
    const later = fontOf(&window, .named("later"));
    try testing.expectEqual(text.Font{ .family = .mono, .weight = .black }, later.font);
    try testing.expectEqual(times(2), later.line_height);
}

test "a value that breaks the grammar is dropped whole" {
    const invalid = [_][]const u8{
        // No family, no size, and a size after the family.
        "12px",
        "bold serif",
        "serif 12px",
        // `normal` given five times, a part given twice, and a system
        // keyword that is not alone.
        "normal normal normal normal normal 12px serif",
        "italic oblique 12px serif",
        "small-caps small-caps 12px serif",
        "menu icon",
        // A line height of nothing, a size or a line height below 0, and
        // a value of `font-width` past CSS 3's keywords.
        "12px/ serif",
        "-2px serif",
        "12px/-1 serif",
        "150% 12px serif",
        // Two names with no comma between.
        "12px \"a\" b",
    };
    const page = Family(&.{"c"});
    for (invalid) |value| {
        const sheet = try testing.allocator.print(".p {{ font: italic 10px/2 monospace }} .c {{ font: {s} }}", .{value});
        defer testing.allocator.free(sheet);
        var window = try examples.open(&page.root, sheet);
        defer window.deinit();
        const font = fontOf(&window, .named("c"));
        const kept = font.size == 10 and font.line_height == times(2) and std.meta.eql(font.font, text.Font{ .family = .mono, .italic = true });
        if (!kept) {
            std.debug.print("font: {s} applied\n", .{value});
            return error.TestExpectedEqual;
        }
    }
}

test "the CSS-wide keywords set every longhand, and var() waits for substitution" {
    const page = Family(&.{ "inherit", "initial", "unset", "variable", "missing" });
    var window = try examples.open(&page.root,
        \\.p { font: italic small-caps bold 30px/2 serif; --f: oblique 25px/3 monospace; font-kerning: none }
        \\.inherit { font-size: 50px; font: inherit }
        \\.initial { font: initial }
        \\.unset { font: unset }
        \\.variable { font: var(--f) }
        \\.missing { font-size: 50px; font: var(--none) }
    );
    defer window.deinit();
    const parent_font: text.Font = .{ .family = .serif, .weight = .bold, .italic = true };
    inline for ([_][]const u8{ "inherit", "unset", "missing" }) |name| {
        const font = fontOf(&window, .named(name));
        try testing.expectEqual(parent_font, font.font);
        try testing.expectEqual(30, font.size);
        try testing.expectEqual(times(2), font.line_height);
        try testing.expectEqual(text.Features.Caps.small_caps, variantOf(&window, .named(name)).features.caps);
    }
    const initial = fontOf(&window, .named("initial"));
    try testing.expectEqual(text.Font{}, initial.font);
    try testing.expectEqual(16, initial.size);
    try testing.expectEqual(0, initial.line_height);
    // `font: initial` resets `font-kerning`, which the parent set.
    try testing.expectEqual(text.Variant{}, variantOf(&window, .named("initial")));
    const variable = fontOf(&window, .named("variable"));
    try testing.expectEqual(text.Font{ .family = .mono, .italic = true }, variable.font);
    try testing.expectEqual(25, variable.size);
    try testing.expectEqual(times(3), variable.line_height);
    try testing.expectEqual(text.Variant{ .oblique = 14 }, variantOf(&window, .named("variable")));
}

test "each system font keyword sets zui's own text font whole" {
    const keywords = [_][]const u8{ "caption", "icon", "menu", "message-box", "small-caption", "status-bar" };
    const page = Family(&keywords);
    const sheet = comptime list: {
        var made: []const u8 = ".p { font: italic small-caps bold condensed 40px/3 serif; font-kerning: none }";
        for (keywords) |keyword| made = made ++ " ." ++ keyword ++ " { font: " ++ keyword ++ " }";
        break :list made;
    };
    var window = try examples.open(&page.root, sheet);
    defer window.deinit();
    const own: style.Inherited.Resolved = .{};
    inline for (keywords) |keyword| {
        const font = fontOf(&window, .named(keyword));
        try testing.expectEqual(own.font, font.font);
        try testing.expectEqual(own.size, font.size);
        try testing.expectEqual(0, font.line_height);
        try testing.expectEqual(text.Variant{}, variantOf(&window, .named(keyword)));
    }
}

test "a class compiled from a sheet orders font against its longhands as the cascade does" {
    const app = comptime css_classes.sheet(
        \\.before { font-weight: bold; line-height: 3; font-variant-caps: small-caps; font: 12px serif }
        \\.after { font: 12px serif; font-weight: bold; line-height: 3 }
        \\.em-after { font: 20px serif; padding: 1em }
        \\.em-before { padding: 1em; font: 20px serif }
        \\.system { font: status-bar }
    );
    // No field of a box holds a font's longhands, so the class lists each
    // declaration that set one last as waiting for the cascade, as it
    // does a `font-family`, and reads the rest.
    for (app.unmapped) |unmapped| try testing.expectEqual(css_classes.Unmapped.Reason.context, unmapped.reason);
    const before = app.class("before").text;
    try testing.expectEqual(text.Font.Weight.regular, before.weight.?);
    try testing.expectEqual(0, before.line_height.?);
    try testing.expectEqual(12, before.size.?);
    const after = app.class("after").text;
    try testing.expectEqual(text.Font.Weight.bold, after.weight.?);
    try testing.expectEqual(times(3), after.line_height.?);
    // `em` sees the size `font` gives, wherever it is written.
    try testing.expectEqual(20, app.class("em-after").box.padding.?.top);
    try testing.expectEqual(20, app.class("em-before").box.padding.?.top);
    const own: style.Inherited.Resolved = .{};
    try testing.expectEqual(own.size, app.class("system").text.size.?);
}
