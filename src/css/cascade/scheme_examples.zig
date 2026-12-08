//! The colors of CSS Color Level 5 that need what only an element knows,
//! as computed-style tests through a window styled by a sheet read at run
//! time: the system colors and `light-dark()`, which its used color scheme
//! picks, and the relative colors of `currentcolor`. A change of the color
//! scheme the user prefers, or of the accent, restyles them with no body
//! run.
//!
//! Modelled on `color_examples.zig`, with `examples.zig`'s page.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const system_colors = @import("../system_colors.zig");
const examples = @import("examples.zig");
const Color = geometry.Color;
const Element = examples.Element;
const classes = examples.classes;
const computed = examples.computed;
const open = examples.open;

test "a system color takes the color of the element's scheme (css-color-4 §css-system-colors)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("canvas"), .classes = classes(&.{"canvas"}) } },
        .{ .box = .{ .classes = classes(&.{"dark"}) }, .children = &.{
            .{ .box = .{ .id = .named("inside"), .classes = classes(&.{"canvas"}) } },
        } },
        .{ .box = .{ .id = .named("mark"), .classes = classes(&.{"mark"}) } },
    } };
    var window = try open(&root,
        \\.canvas { background-color: Canvas; border: 2px solid CanvasText }
        \\.dark { color-scheme: dark }
        \\.mark { background-color: color-mix(in srgb, Mark, black) }
    );
    defer window.deinit();
    try testing.expectEqual(system_colors.light.get(.canvas), computed(&window, .named("canvas")).background);
    try testing.expectEqual(system_colors.light.get(.canvas_text), computed(&window, .named("canvas")).border_color);
    // `color-scheme` inherits, and picks the dark palette beneath it.
    try testing.expectEqual(system_colors.dark.get(.canvas), computed(&window, .named("inside")).background);
    try testing.expectEqual(system_colors.dark.get(.canvas_text), computed(&window, .named("inside")).border_color);
    try testing.expectEqual(Color.rgb(0x808000), computed(&window, .named("mark")).background);
}

test "light-dark() picks by color-scheme and the scheme the user prefers (css-color-5 §light-dark)" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"root"}) }, .children = &.{
        .{ .box = .{ .id = .named("both"), .classes = classes(&.{"swatch"}) } },
        .{ .box = .{ .classes = classes(&.{"light"}) }, .children = &.{
            .{ .box = .{ .id = .named("light"), .classes = classes(&.{"swatch"}) } },
        } },
        .{ .box = .{ .id = .named("normal"), .classes = classes(&.{ "normal", "swatch" }) } },
    } };
    var window = try open(&root,
        \\.root { color-scheme: light dark }
        \\.light { color-scheme: light }
        \\.normal { color-scheme: normal }
        \\.swatch { background-color: light-dark(#ffffff, #101010); color: light-dark(black, white) }
    );
    defer window.deinit();
    try testing.expectEqual(Color.rgb(0xffffff), computed(&window, .named("both")).background);
    try testing.expectEqual(Color.rgb(0x000000), examples.inherited(&window, .named("both")).color);

    // The user prefers dark: the elements that offer it switch, and no body
    // runs.
    window.setDesktopPreferences(.{ .color_scheme = .dark });
    try window.frame();
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqual(Color.rgb(0x101010), computed(&window, .named("both")).background);
    try testing.expectEqual(Color.rgb(0xffffff), examples.inherited(&window, .named("both")).color);
    // An element that offers light alone stays light, and so does one that
    // says nothing of its schemes.
    try testing.expectEqual(Color.rgb(0xffffff), computed(&window, .named("light")).background);
    try testing.expectEqual(Color.rgb(0xffffff), computed(&window, .named("normal")).background);
}

test "AccentColor follows the desktop's accent with no body run" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("accent"), .classes = classes(&.{"accent"}) } },
    } };
    var window = try open(&root,
        \\:root { --on: AccentColorText }
        \\.accent { background-color: AccentColor; border: 1px solid var(--on) }
    );
    defer window.deinit();
    try testing.expectEqual(system_colors.light.get(.accent_color), computed(&window, .named("accent")).background);
    window.setDesktopPreferences(.{ .accent_color = .rgb(0x1c71d8) });
    try window.frame();
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqual(Color.rgb(0x1c71d8), computed(&window, .named("accent")).background);
    try testing.expectEqual(Color.rgb(0xffffff), computed(&window, .named("accent")).border_color);
}

test "a relative color of currentcolor takes the element's color (css-color-5 §relative-colors)" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"red"}) }, .children = &.{
        .{ .box = .{ .id = .named("half"), .classes = classes(&.{"half"}) } },
        .{ .box = .{ .id = .named("contrast"), .classes = classes(&.{"contrast"}) } },
    } };
    var window = try open(&root,
        \\.red { color: #ff0000 }
        \\.half { background-color: rgb(from currentcolor r g b / 50%) }
        \\.contrast { background-color: contrast-color(currentcolor) }
    );
    defer window.deinit();
    try testing.expectEqual(Color.rgba(0xff000080), computed(&window, .named("half")).background);
    try testing.expectEqual(Color.rgb(0x000000), computed(&window, .named("contrast")).background);
}

test "an invalid color-scheme is dropped, and the element inherits" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"dark"}) }, .children = &.{
        .{ .box = .{ .id = .named("child"), .classes = classes(&.{"bad"}) } },
    } };
    var window = try open(&root,
        \\.dark { color-scheme: dark }
        \\.bad { color-scheme: normal dark; background-color: light-dark(white, black) }
    );
    defer window.deinit();
    try testing.expectEqual(Color.rgb(0x000000), computed(&window, .named("child")).background);
}
