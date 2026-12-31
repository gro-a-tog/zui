//! The plain copy of the restyle, which a view takes when it needs none of
//! the work that `Rules.features` and `Styles.isExtended` name. A window held
//! to it with a sheet that uses a feature shows none of that feature's work,
//! so a feature whose work or data moves into the plain copy fails the
//! second test.

const std = @import("std");
const testing = std.testing;
const Ui = @import("../../Ui.zig");
const Tape = @import("../../Tape.zig");
const TestWindow = @import("../../testing.zig").Window;
const position = @import("../../layout/position.zig");
const Rules = @import("Rules.zig");

/// A copy of `source` in `bench/zui/sheet.zig`, the benchmark's sheet,
/// which uses no feature that `Rules.Feature` names.
const bench_sheet =
    \\@layer base, theme;
    \\@layer base {
    \\  .grid { padding: 8px; gap: 2px }
    \\  .row { padding: 1px; background-color: #202020; border-radius: 4px }
    \\  .cells { flex-direction: row; gap: 2px }
    \\  .cell { height: 6px; border: 1px solid #ffffff; border-radius: 3px; background-color: #e5e7eb }
    \\}
    \\@layer theme {
    \\  .c1 { background-color: #3b82f6 }
    \\  .c2 { background-color: #10b981 }
    \\  .c3 { background-color: #f59e0b }
    \\  .c4 { background-color: #b91c1c }
    \\}
    \\.cell:nth-child(2n+1) { flex-grow: 1 }
    \\.cell:nth-child(2n) { width: 8px }
    \\.row:nth-child(2n) .c5 { background-color: #8b5cf6 }
    \\.cell.hot { border-color: #111827 }
    \\.grid .row .c6 { background-color: #ec4899 !important }
    \\.cell.on { background-color: #ff0000 }
    \\.cell:hover { background-color: #ffff00 }
;

/// The benchmark's grid, smaller: rows, each a view, of cells of every
/// class its sheet names.
const Grid = struct {
    const rows = 4;
    const cells = 14;
    const kinds = [_][]const Tape.Class{
        &.{ .named("cell"), .named("c0") },
        &.{ .named("cell"), .named("c1"), .named("hot") },
        &.{ .named("cell"), .named("c2") },
        &.{ .named("cell"), .named("c3"), .named("on") },
        &.{ .named("cell"), .named("c4") },
        &.{ .named("cell"), .named("c5") },
        &.{ .named("cell"), .named("c6") },
    };

    pub const Props = struct {};

    pub fn render(_: *Grid, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .classes = &.{.named("grid")} });
        defer ui.close(root);
        for (0..rows) |row| _ = ui.mount(Row, .{}, .{ .id = .index(row), .width = .fill, .classes = &.{.named("row")} });
    }

    const Row = struct {
        pub const Props = struct {};

        pub fn render(_: *Row, ui: *Ui, _: Row.Props) !void {
            const box = ui.open(.{ .width = .fill, .classes = &.{.named("cells")} });
            defer ui.close(box);
            for (0..cells) |index| ui.close(ui.open(.{ .classes = kinds[index % kinds.len] }));
        }
    };
};

test "the benchmark's sheet uses no feature and restyles every view with the plain copy" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Grid, .{}, .{ .sheet = bench_sheet });
    defer window.deinit();
    try window.frame();
    const styles = window.core.styles.?;
    try testing.expectEqual(0, styles.rules.features.count());
    try testing.expect(styles.stats.views > Grid.rows);
    try testing.expectEqual(0, styles.stats.extended);
}

test "a lang attribute takes its view to the extended copy under a sheet that uses no feature" {
    const Page = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const box = ui.open(.{ .id = .named("box"), .classes = &.{.named("grid")}, .attributes = &.{.{ .name = .named("lang"), .value = "ja" }} });
            defer ui.close(box);
            ui.write("直", .{});
        }
    };
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{}, .{ .sheet = bench_sheet });
    defer window.deinit();
    try window.frame();
    const styles = window.core.styles.?;
    try testing.expectEqual(0, styles.rules.features.count());
    try testing.expect(styles.stats.extended != 0);
}

/// A box with a paragraph, two like boxes and a view inside, which each
/// feature's sheet styles.
const Note = struct {
    pub const Props = struct {};

    pub fn render(_: *Note, ui: *Ui, _: Props) !void {
        const box = ui.open(.{ .classes = &.{.named("a")} });
        defer ui.close(box);
        const paragraph = ui.openParagraph(.{ .classes = &.{.named("p")} }, .{});
        defer ui.closeParagraph(paragraph);
        ui.write("some words", .{});
        ui.close(ui.open(.{ .classes = &.{.named("b")} }));
        ui.close(ui.open(.{ .classes = &.{.named("b")} }));
        _ = ui.mount(Inner, .{}, .{ .id = .named("inner") });
    }

    const Inner = struct {
        pub const Props = struct {};

        pub fn render(_: *Inner, ui: *Ui, _: Inner.Props) !void {
            ui.close(ui.open(.{}));
        }
    };
};

/// A sheet that uses `feature` on the box of `Note`.
fn sheetOf(feature: Rules.Feature) []const u8 {
    return switch (feature) {
        .cursor => ".a { cursor: pointer }",
        .pointer_events => ".a { pointer-events: auto }",
        .text_align => ".a { text-align: center }",
        .flow => ".a { direction: rtl }",
        .generated => ".a::before { content: \"x\" }",
        .replaced => ".a { content: linear-gradient(#ff0000, #0000ff) }",
        .floats => ".a { float: left; display: table-cell; align-content: center }",
        .firsts => ".p::first-line { color: #ff0000 }",
        .text_fit => ".a { text-fit: grow }",
        .text_shadows => ".a { text-shadow: 1px 1px #000000 }",
        .text_fill => ".a { -webkit-text-fill-color: #00ff00 }",
        .scrollbar_colors => ".a { scrollbar-color: #ff0000 #0000ff }",
        .scrolling => ".a { scroll-snap-align: start }",
        .text_overflow => ".a { overflow: hidden; text-overflow: ellipsis }",
        .line_clamp => ".a { line-clamp: 2 } .p { display: flow-root }",
        .important_wrap_mode => ".a { white-space: nowrap !important }",
        .hyphenation => ".a { hyphenate-character: \"=\" }",
        .attributes => ".b { width: attr(data-width px, 5px) }",
        .corner_radii => ".a { border-radius: 50% }",
        .anchors => ".a { anchor-name: --a }",
        .inline_align => ".p { white-space-trim: discard-inner; wrap-inside: avoid }",
        .font_sizes => ".a { font-size: 10px; transition: font-size 1s }",
        .float_shape_motions => ".a { float: left; shape-outside: circle(10px); transition: shape-outside 1s }",
        .value_motions => ".a { order: 1; transition: order 1s }",
        .timelines => ".a { pointer-timeline: --card }",
        .moved_inherited => ".a { visibility: hidden; transition: visibility 1s }",
        .waiting_motions => ".a { animation: grow 1s } @keyframes grow { to { width: inherit } }",
        .moved_customs => ".a { caret-color: #ff0000; transition: all 1s }",
        .measures => ".a { font-size: 30px; counter-reset: n calc(10 + sign(2em - 40px) * 5) }",
        .gutters => ".a { overflow: auto; scrollbar-gutter: stable }",
        .starting_styles => ".a { display: none; order: 1; transition: order 1s } @starting-style { .a { order: 0 } }",
    };
}

/// Whether a window of `Note` styled by `feature`'s sheet holds what that
/// feature's work writes in the restyle, held to the plain copy or not.
fn holdsWork(feature: Rules.Feature, is_plain_forced: bool) !bool {
    var window: TestWindow = try .init(testing.allocator, testing.io, Note, .{}, .{ .sheet = sheetOf(feature) });
    defer window.deinit();
    const styles = window.core.styles.?;
    styles.is_plain_forced = is_plain_forced;
    try window.frame();
    try testing.expect(styles.rules.features.contains(feature));
    const view = &styles.views.items[0];
    const tape = &window.core.views.items(.tape)[0];
    return switch (feature) {
        .cursor => view.weighs_cursor,
        .pointer_events => if (tape.targetOf(0)) |target| tape.targets.items[target].flags.restores else false,
        .text_align => view.aligns.items.len != 0,
        .flow => view.flows.items.len != 0,
        .generated => view.rooms.list.items.len != 0,
        .replaced => if (tape.decorOf(0)) |decor| tape.decors.items[decor].effect.backgrounds.len != 0 else false,
        // The block that the cell becomes aligns what is inside it.
        .floats => position.rareLayoutOf(tape, 0).display == .flow_root,
        .firsts, .text_fit => if (tape.paragraphScratch()) |paragraphs| paragraphs.firsts.items.len != 0 else false,
        .text_shadows => if (tape.text_shadows) |shadows| shadows.entries.items.len != 0 else false,
        .text_fill => std.meta.eql(tape.texts.items[0].color, .rgb(0x00ff00)),
        .scrollbar_colors => window.core.scrollbars.styled.count() != 0,
        .scrolling => window.core.scrolling.styled.count() != 0,
        // The paragraph inside takes no `text-overflow` from the box.
        .text_overflow => tape.texts.items[0].spacing == .none or tape.spacings.?.get(tape.texts.items[0].spacing).wrapping.overflow == .unset,
        // The clamp of the box counts no line of a formatting context inside it.
        .line_clamp => tape.texts.items[0].spacing == .none or !tape.spacings.?.get(tape.texts.items[0].spacing).wrapping.isClamped(),
        // The box hands its texts a mode marked important.
        .important_wrap_mode => window.core.groups.spacingOf(window.core.groups.get(view.groups.items[0]).spacing).wrapping.is_mode_important,
        // The box hands its texts the string its sheet gives a hyphen.
        .hyphenation => !window.core.groups.spacingOf(window.core.groups.get(view.groups.items[0]).spacing).hyphenation.character.isAuto(),
        // Neither box takes the style of the other.
        .attributes => styles.stats.shared == 0,
        .corner_radii => tape.contourOf(0) != null,
        .anchors => if (tape.anchors()) |declared| declared.entries.items.len != 0 else false,
        .inline_align => if (tape.paragraphScratch()) |paragraphs| paragraphs.is_trimming and paragraphs.has_avoids else false,
        .font_sizes => styles.custom_motions.sizes.count() != 0,
        .float_shape_motions => styles.custom_motions.shapes.count() != 0,
        .value_motions => styles.custom_motions.values.count() != 0,
        .timelines => window.core.scene.animations.timelines.named.count() != 0,
        // The view inside notes what it inherits, for its transitions.
        .moved_inherited => styles.views.items[1].handed_visibility == .hidden,
        // The keyframes are those of the element.
        .waiting_motions => styles.own_keyframes.memo.count() != 0,
        .moved_customs => kept: {
            try styles.restyleAll(&window.core);
            break :kept styles.custom_motions.kept_maps.items.len != 0;
        },
        // The `em` is that of the box, not of what is around it.
        .measures => for (styles.counters.views.items[0].steps.items) |step| {
            if (step.node == 0) break styles.counters.ops.items[step.reset.start].value == 15;
        } else false,
        .gutters => tape.nodes.items(.layout)[0].padding.right != 0,
        // The box starts anew once it has a display.
        .starting_styles => styles.starting.hidden.count() != 0,
    };
}

test "a window held to the plain copy holds none of the work of each feature its sheet uses" {
    for (std.enums.values(Rules.Feature)) |feature| {
        errdefer std.debug.print("feature {t}\n", .{feature});
        try testing.expect(try holdsWork(feature, false));
        try testing.expect(!try holdsWork(feature, true));
    }
}
