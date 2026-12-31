//! Tests of the motions of the values that the layout and the paint read where
//! the cascade puts them.

const std = @import("std");
const testing = std.testing;
const animation = @import("../../animation.zig");
const geometry = @import("../../geometry.zig");
const text_decoration = @import("../../scene/text_decoration.zig");
const space = @import("../../space.zig");
const style = @import("../../style.zig");
const deep = @import("../../style/deep.zig");
const text = @import("../../text.zig");
const Tape = @import("../../Tape.zig");
const Core = @import("../../Window.zig");
const TestWindow = @import("../../testing.zig").Window;
const Ui = @import("../../Ui.zig");
const examples = @import("examples.zig");
const font_size_examples = @import("font_size_examples.zig");
const Dial = font_size_examples.Dial;
const stepTo = font_size_examples.stepTo;
const Style = @import("Style.zig");
const Value = Style.Value;

/// A line of boxes, each with the classes the props give it.
const Bars = struct {
    pub const Props = struct { names: *const []const []const u8 };

    pub fn render(_: *Bars, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .id = .named("page"), .classes = examples.classes(&.{"page"}) });
        defer ui.close(page);
        for (props.names.*, 0..) |names, i| {
            var each = std.mem.tokenizeScalar(u8, names, ' ');
            var classes: [4]Tape.Class = undefined;
            var len: usize = 0;
            while (each.next()) |name| : (len += 1) classes[len] = .fromName(name);
            ui.close(ui.open(.{ .id = .index(i), .classes = classes[0..len] }));
        }
    }

    fn open(names: *const []const []const u8, sheet: []const u8) !TestWindow {
        var window: TestWindow = try .init(testing.allocator, testing.io, Bars, .{ .names = names }, .{ .sheet = sheet });
        errdefer window.deinit();
        try window.frame();
        return window;
    }

    fn show(window: *TestWindow, names: *[]const []const u8, next: []const []const u8) !void {
        names.* = next;
        // As an event pass does before a body that it runs.
        window.core.allowKeep(0);
        window.invalidate();
        try window.frame();
    }
};

/// What the element named `id` shows of `property`.
pub fn shownOf(window: *const TestWindow, id: Tape.Id, property: Style.Property) Value {
    const group = examples.inherited(window, id);
    switch (property) {
        .line_height => return .{ .length = group.line_height },
        .font_weight => return .{ .weight = group.font.weight },
        .font_style, .font_stretch, .font_size_adjust, .font_palette, .font_variation_settings, .letter_spacing, .word_spacing, .text_indent, .tab_size => {
            const spacing = window.core.groups.spacingOf(group.spacing);
            return switch (property) {
                .font_style => .{ .font_style = .{ .italic = group.font.italic, .oblique = spacing.variant.oblique } },
                .font_stretch => .{ .font_stretch = spacing.variant.stretch },
                .font_size_adjust => .{ .font_size_adjust = spacing.variant.size_adjust },
                .font_palette => .{ .font_palette = spacing.variant.palette },
                .font_variation_settings => .{ .font_variation_settings = .{ .list = spacing.variant.variations } },
                .letter_spacing => .{ .word_spacing = spacing.letterSpacing() },
                .word_spacing => .{ .word_spacing = spacing.word_spacing },
                .text_indent => .{ .text_indent = spacing.text_indent },
                .tab_size => .{ .tab_size = spacing.tab_size },
                else => unreachable,
            };
        },
        .text_decoration_thickness, .text_underline_offset => {
            const declared = (lineOf(window, id) orelse return Style.initial.get(property)).declared;
            return if (property == .text_underline_offset) .{ .underline_offset = declared.underline_offset } else .{ .decoration_thickness = declared.thickness };
        },
        .column_width, .column_count, .column_height, .orphans, .widows => {
            const columns: style.columns.Columns = if (examples.computed(window, id).lengths) |lengths| lengths.columns else .{};
            return switch (property) {
                .column_width => .{ .distance = columns.column_width },
                .column_count => .{ .integer = columns.column_count },
                .column_height => .{ .distance = columns.column_height },
                .orphans => .{ .level = columns.orphans },
                else => .{ .level = columns.widows },
            };
        },
        .clip => {
            const tape = &window.core.views.items(.tape)[Core.root];
            const decor = tape.decorOf(examples.find(window, id)) orelse return .{ .clip_path = null };
            return .{ .clip_path = tape.decors.items[decor].effect.clip_path };
        },
        else => {},
    }
    return examples.computed(window, id).get(property);
}

/// Fails unless the element named `id` shows `expected` of `property`, in numbers
/// within what rounding leaves.
pub fn expectShown(window: *const TestWindow, id: Tape.Id, property: Style.Property, expected: Value) !void {
    const shown = shownOf(window, id, property);
    errdefer std.debug.print("{t}: {any}\n", .{ property, shown });
    switch (expected) {
        .length => |length| try testing.expectApproxEqAbs(length, shown.length, 0.001),
        .font_size_adjust => |adjust| {
            try testing.expectEqual(adjust.?.metric, shown.font_size_adjust.?.metric);
            try testing.expectApproxEqAbs(adjust.?.aspect(), shown.font_size_adjust.?.aspect(), 0.001);
        },
        .ratio => |ratio| {
            try testing.expectEqual(ratio.is_auto, shown.ratio.is_auto);
            try testing.expectApproxEqAbs(ratio.ratio, shown.ratio.ratio, 0.001);
        },
        .distance => |length| if (length) |px| try testing.expectApproxEqAbs(px, shown.distance.?, 0.001) else try testing.expectEqual(null, shown.distance),
        .clip_path => |clip| {
            const expected_clip = clip orelse return testing.expectEqual(null, shown.clip_path);
            try testing.expectEqualDeep(expected_clip.*, shown.clip_path.?.*);
        },
        else => try testing.expectEqual(expected, shown),
    }
}

fn isMoving(window: *const TestWindow) bool {
    return window.core.styles.?.isMovingCustoms();
}

/// A value on its way from `from` to `to`, a quarter and half way there.
const Way = struct {
    css: []const u8,
    property: Style.Property,
    from: []const u8,
    to: []const u8,
    quarter: Value,
    half: Value,
    end: Value,
};

fn number(value: f32) Value {
    return .{ .length = style.line_height.times(value) };
}

fn adjusted(share: f32) Value {
    return .{ .font_size_adjust = .of(.ex_height, share) };
}

fn weighed(weight: f32) Value {
    return .{ .weight = .of(weight) };
}

/// `font-variation-settings` of the axes `slnt` and `wght`.
fn varied(slant: f32, weight: f32) Value {
    return .{ .font_variation_settings = .{ .list = .of(&.{ .{ .variation = .{ .tag = "slnt".*, .value = slant } }, .{ .variation = .{ .tag = "wght".*, .value = weight } } }) } };
}

/// A palette of which `percentage` is of `to`, and the rest of `from`.
fn mixed(from: text.Palette, to: text.Palette, percentage: f64) Value {
    const mix: text.PaletteMix = .{ .parts = &.{ .{ .palette = from, .percentage = 100 - percentage }, .{ .palette = to, .percentage = percentage } } };
    return .{ .font_palette = mix.palette() };
}

fn slanted(degrees: f32) Value {
    return .{ .font_style = .ofAngle(degrees) };
}

fn stretched(percent: f32) Value {
    return .{ .font_stretch = .of(percent) };
}

const ways = [_]Way{
    .{ .css = "line-height", .property = .line_height, .from = "10px", .to = "30px", .quarter = .{ .length = 15 }, .half = .{ .length = 20 }, .end = .{ .length = 30 } },
    .{ .css = "line-height", .property = .line_height, .from = "1", .to = "2", .quarter = number(1.25), .half = number(1.5), .end = number(2) },
    .{ .css = "font-size-adjust", .property = .font_size_adjust, .from = "0.4", .to = "0.8", .quarter = adjusted(0.5), .half = adjusted(0.6), .end = adjusted(0.8) },
    .{ .css = "font-palette", .property = .font_palette, .from = "light", .to = "--ours", .quarter = mixed(.light, .named("--ours"), 25), .half = mixed(.light, .named("--ours"), 50), .end = .{ .font_palette = .named("--ours") } },
    .{ .css = "font-variation-settings", .property = .font_variation_settings, .from = "'wght' 200, 'slnt' 0", .to = "'slnt' -8, 'wght' 600", .quarter = varied(-2, 300), .half = varied(-4, 400), .end = varied(-8, 600) },
    .{ .css = "font-weight", .property = .font_weight, .from = "normal", .to = "800", .quarter = weighed(500), .half = weighed(600), .end = weighed(800) },
    .{ .css = "font-style", .property = .font_style, .from = "normal", .to = "oblique 20deg", .quarter = slanted(5), .half = slanted(10), .end = slanted(20) },
    .{ .css = "font-style", .property = .font_style, .from = "oblique -20deg", .to = "oblique 20deg", .quarter = slanted(-10), .half = slanted(0), .end = slanted(20) },
    .{ .css = "font-stretch", .property = .font_stretch, .from = "condensed", .to = "175%", .quarter = stretched(100), .half = stretched(125), .end = stretched(175) },
    .{ .css = "font-width", .property = .font_stretch, .from = "100%", .to = "condensed", .quarter = stretched(93.75), .half = stretched(87.5), .end = stretched(75) },
    .{ .css = "flex-grow", .property = .flex_grow, .from = "1", .to = "3", .quarter = .{ .length = 1.5 }, .half = .{ .length = 2 }, .end = .{ .length = 3 } },
    .{ .css = "flex-shrink", .property = .flex_shrink, .from = "3", .to = "1", .quarter = .{ .length = 2.5 }, .half = .{ .length = 2 }, .end = .{ .length = 1 } },
    .{ .css = "order", .property = .order, .from = "-2", .to = "3", .quarter = .{ .integer = -1 }, .half = .{ .integer = 1 }, .end = .{ .integer = 3 } },
    .{ .css = "z-index", .property = .z_index, .from = "2", .to = "6", .quarter = .{ .level = 3 }, .half = .{ .level = 4 }, .end = .{ .level = 6 } },
    .{ .css = "letter-spacing", .property = .letter_spacing, .from = "-2px", .to = "6px", .quarter = spaced(0, 0), .half = spaced(2, 0), .end = spaced(6, 0) },
    .{ .css = "letter-spacing", .property = .letter_spacing, .from = "normal", .to = "50%", .quarter = spaced(0, 0.125), .half = spaced(0, 0.25), .end = spaced(0, 0.5) },
    .{ .css = "word-spacing", .property = .word_spacing, .from = "4px", .to = "8px", .quarter = spaced(5, 0), .half = spaced(6, 0), .end = spaced(8, 0) },
    .{ .css = "text-indent", .property = .text_indent, .from = "-10px hanging", .to = "30px hanging", .quarter = indented(0), .half = indented(10), .end = indented(30) },
    .{ .css = "tab-size", .property = .tab_size, .from = "4", .to = "12", .quarter = tabbed(6, false), .half = tabbed(8, false), .end = tabbed(12, false) },
    .{ .css = "tab-size", .property = .tab_size, .from = "8px", .to = "24px", .quarter = tabbed(12, true), .half = tabbed(16, true), .end = tabbed(24, true) },
    // The logarithms of two ratios mix (css-values-4 §combine-ratio).
    .{ .css = "aspect-ratio", .property = .aspect_ratio, .from = "1", .to = "4 / 1", .quarter = shaped(@sqrt(2.0), false), .half = shaped(2, false), .end = shaped(4, false) },
    .{ .css = "aspect-ratio", .property = .aspect_ratio, .from = "auto 16", .to = "1 auto", .quarter = shaped(8, true), .half = shaped(4, true), .end = shaped(1, true) },
    .{ .css = "contain-intrinsic-width", .property = .contain_intrinsic_width, .from = "10px", .to = "30px", .quarter = extent(15, false), .half = extent(20, false), .end = extent(30, false) },
    .{ .css = "contain-intrinsic-height", .property = .contain_intrinsic_height, .from = "auto 30px", .to = "auto 10px", .quarter = extent(25, true), .half = extent(20, true), .end = extent(10, true) },
    .{ .css = "column-width", .property = .column_width, .from = "20px", .to = "60px", .quarter = .{ .distance = 30 }, .half = .{ .distance = 40 }, .end = .{ .distance = 60 } },
    .{ .css = "column-height", .property = .column_height, .from = "60px", .to = "20px", .quarter = .{ .distance = 50 }, .half = .{ .distance = 40 }, .end = .{ .distance = 20 } },
    .{ .css = "column-count", .property = .column_count, .from = "1", .to = "5", .quarter = .{ .integer = 2 }, .half = .{ .integer = 3 }, .end = .{ .integer = 5 } },
    .{ .css = "orphans", .property = .orphans, .from = "2", .to = "6", .quarter = .{ .level = 3 }, .half = .{ .level = 4 }, .end = .{ .level = 6 } },
    .{ .css = "widows", .property = .widows, .from = "6", .to = "2", .quarter = .{ .level = 5 }, .half = .{ .level = 4 }, .end = .{ .level = 2 } },
    .{ .css = "border-spacing", .property = .border_spacing, .from = "0px 10px", .to = "20px 30px", .quarter = apart(5, 15), .half = apart(10, 20), .end = apart(20, 30) },
    .{ .css = "vertical-align", .property = .vertical_align, .from = "-2px", .to = "6px", .quarter = .{ .vertical_align = .length(0) }, .half = .{ .vertical_align = .length(2) }, .end = .{ .vertical_align = .length(6) } },
    .{ .css = "vertical-align", .property = .vertical_align, .from = "10%", .to = "50%", .quarter = .{ .vertical_align = .percent(20) }, .half = .{ .vertical_align = .percent(30) }, .end = .{ .vertical_align = .percent(50) } },
    .{ .css = "baseline-shift", .property = .baseline_shift, .from = "-2px", .to = "6px", .quarter = .{ .vertical_align = .length(0) }, .half = .{ .vertical_align = .length(2) }, .end = .{ .vertical_align = .length(6) } },
};

fn extent(px: f32, is_auto: bool) Value {
    return .{ .contained_extent = .of(px, is_auto) };
}

fn shaped(ratio: f32, is_auto: bool) Value {
    return .{ .ratio = .{ .ratio = ratio, .is_auto = is_auto } };
}

fn apart(horizontal: f32, vertical: f32) Value {
    return .{ .spacing = .{ .horizontal = horizontal, .vertical = vertical } };
}

fn spaced(px: f32, percent: f32) Value {
    return .{ .word_spacing = .{ .distance = .{ .px = px, .percent = percent } } };
}

fn indented(px: f32) Value {
    return .{ .text_indent = .{ .length = .pixels(px), .hanging = true } };
}

fn tabbed(amount: f32, is_length: bool) Value {
    return .{ .tab_size = .{ .amount = amount, .is_length = is_length } };
}

test "a transition moves each value with no body run, and lays out only in a frame that shows another (css-transitions-1 §3)" {
    for (ways) |way| for ([_][]const u8{ way.css, "all", "opacity 9s, all" }) |name| {
        errdefer std.debug.print("{s} of {s}\n", .{ name, way.css });
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer, ".card {{ position: relative; {s}: {s}; transition: {s} 1s linear }} .on {{ {s}: {s} }}", .{ way.css, way.from, name, way.css, way.to }));
        defer dial.window.deinit();
        const core = &dial.window.core;
        const card: Tape.Id = .named("card");
        try dial.turn(true);
        try dial.step(250);
        try testing.expectEqual(0, core.stats.views_rendered);
        try testing.expectEqual(1, core.stats.layouts);
        try expectShown(&dial.window, card, way.property, way.quarter);
        // A whole number stays for more than a frame, which lays out nothing.
        if (way.half == .integer or way.half == .level) {
            try dial.step(251);
            try testing.expectEqual(0, core.stats.layouts);
        }
        try dial.step(500);
        try expectShown(&dial.window, card, way.property, way.half);
        // Back to where it came from, it takes as long as it went
        // (css-transitions-1 §reversing).
        try dial.turn(false);
        try expectShown(&dial.window, card, way.property, way.half);
        try dial.step(750);
        try expectShown(&dial.window, card, way.property, way.quarter);
        try dial.turn(true);
        try dial.step(2000);
        try expectShown(&dial.window, card, way.property, way.end);
        // One that rests asks for no frame and takes no restyle.
        try testing.expect(!isMoving(&dial.window));
        const restyled = core.styles.?.stats.elements;
        try dial.step(2100);
        try testing.expectEqual(0, core.stats.layouts);
        try testing.expectEqual(restyled, core.styles.?.stats.elements);
    };
}

/// What `clip` cuts away at each edge, from the top one around, and which
/// edges are `auto`.
fn cut(edges: [4]?f32) style.ClipPath {
    var autos: [4]bool = undefined;
    for (&autos, edges) |*is_auto, edge| is_auto.* = edge == null;
    return .{ .is_clip = true, .autos = autos, .shape = .{ .inset = .{
        .top = .pixels(edges[0] orelse 0),
        .right = if (edges[1]) |right| .{ .px = -right, .percent = 1 } else .{},
        .bottom = if (edges[2]) |bottom| .{ .px = -bottom, .percent = 1 } else .{},
        .left = .pixels(edges[3] orelse 0),
    } } };
}

test "a clip, a perspective and the place of a mask move, and lay out nothing (css-masking-1 §clip-property, css-transforms-2 §perspective-property)" {
    const half_clip = cut(.{ 5, 30, null, 10 });
    const places = [_]style.paint.AnyPosition{
        .{ .x = .pixels(20), .y = .pixels(5) }, .{ .x = .{ .distance = .{ .px = 5, .percent = 0.25 } }, .y = .pixels(5) },
    };
    for ([_]struct { []const u8, Style.Property, []const u8, []const u8, Value }{
        .{ "clip", .clip, "rect(0px, 20px, auto, 0px)", "rect(10px, 40px, auto, 20px)", .{ .clip_path = &half_clip } },
        .{ "perspective", .perspective, "100px", "300px", .{ .distance = 200 } },
        // The list repeats to the length of the other
        // (css-values-4 §combine-repeatable-list).
        .{ "mask-position", .mask_position, "10px 0px", "30px 10px, 50% 10px", .{ .positions = &places } },
    }) |case| for ([_][]const u8{ case[0], "all" }) |name| {
        const css, const property, const from, const to, const half = case;
        errdefer std.debug.print("{s} of {s}\n", .{ name, css });
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer, ".card {{ {s}mask-image: linear-gradient(red, blue), linear-gradient(blue, red); {s}: {s}; transition: {s} 1s linear }} .on {{ {s}: {s} }}", .{ if (property == .clip) "position: absolute; " else "", css, from, name, css, to }));
        defer dial.window.deinit();
        const core = &dial.window.core;
        try dial.turn(true);
        try dial.step(500);
        try testing.expectEqual(0, core.stats.views_rendered);
        try testing.expectEqual(0, core.stats.layouts);
        if (property == .mask_position) {
            for (half.positions, 0..) |place, i| try testing.expectEqualDeep(place, maskOf(&dial.window)[i].place());
        } else try expectShown(&dial.window, .named("card"), property, half);
        try dial.step(1500);
        try testing.expect(!isMoving(&dial.window));
    };
}

/// The layers of the mask of the element `card`.
fn maskOf(window: *const TestWindow) []const style.Background {
    const tape = &window.core.views.items(.tape)[Core.root];
    return tape.decors.items[tape.decorOf(examples.find(window, .named("card"))).?].effect.images.?.mask;
}

test "a clip and a mask that move for many frames keep a bounded number of values" {
    var dial: Dial = .{};
    try dial.init("@keyframes go { to { clip: rect(9px, 90px, 90px, 9px); mask-position: 90px 90px } } .card { position: absolute; mask-image: linear-gradient(red, blue); clip: rect(0px, 9px, 9px, 0px); mask-position: 0 0 } .on { animation: go 2s linear }");
    defer dial.window.deinit();
    try dial.turn(true);
    const styles = dial.window.core.styles.?;
    for (0..1500) |i| {
        try dial.step(@intCast(i));
        try testing.expect(styles.custom_motions.clips.held.items.len <= 257);
        try testing.expect(styles.rules.images.items.len <= 257);
    }
    try testing.expect(shownOf(&dial.window, .named("card"), .clip).clip_path.?.shape.?.inset.top.px > 6);
}

test "an axis goes past the ends of its motion with an easing that does, to the number that a person reckons, and a palette does not" {
    var names: []const []const u8 = &.{"bar"};
    var window = try Bars.open(&names,
        \\@keyframes go { from { font-variation-settings: 'wght' 150; font-palette: light } to { font-variation-settings: 'wght' 250; font-palette: dark } }
        \\.bar { animation: go 1s linear(-0.3, -0.3) -0.5s paused }
    );
    defer window.deinit();
    const weight: text.Variation = .{ .tag = "wght".*, .value = 120 };
    try testing.expectEqual(text.FeatureList.of(&.{.{ .variation = weight }}), shownOf(&window, .index(0), .font_variation_settings).font_variation_settings.?.list);
    try testing.expectEqual(text.Palette.light, shownOf(&window, .index(0), .font_palette).font_palette.?);
}

test "a text stack is told each mix of palettes and of axes that a motion shows, which stay few (css-fonts-4 §9.1, §8.2)" {
    var dial: Dial = .{};
    try dial.init(".card { --to: 'wght' 900; font-variation-settings: 'wght' 100; font-palette: normal; transition: all 2s linear } .on { font-variation-settings: var(--to); font-palette: palette-mix(in srgb, light, dark) }");
    defer dial.window.deinit();
    try dial.turn(true);
    const styles = dial.window.core.styles.?;
    const end = (text.PaletteMix{ .method = .{ .space = .srgb }, .parts = &.{ .{ .palette = .light, .percentage = 50 }, .{ .palette = .dark, .percentage = 50 } } }).palette();
    for (1..1500) |i| {
        try dial.step(@intCast(i));
        const named = &styles.resolver.named.?;
        try testing.expect(named.nameCount() <= 70);
        try testing.expect(styles.custom_motions.axes.lists.count() <= 3);
        const shown = shownOf(&dial.window, .named("card"), .font_variation_settings).font_variation_settings.?.list;
        const palette = shownOf(&dial.window, .named("card"), .font_palette).font_palette.?;
        try testing.expect(palette != .normal and palette != end);
        const lists = named.feature_lists.items;
        const mixes = named.mixes.items;
        try testing.expectEqual(shown, lists[lists.len - 1].list);
        try testing.expectEqual(palette, mixes[mixes.len - 1].palette());
        try testing.expectApproxEqAbs(100 + 0.4 * @as(f32, @floatFromInt(i)), lists[lists.len - 1].entries[0].variation.value, 0.01);
    }
}

test "a value of another kind takes the place of a ratio, a count, a clip or a raise half way through keyframes and at once in a transition" {
    const rest = "position: absolute";
    try expectFlips(&.{
        .{ .rest = rest, .css = "aspect-ratio", .property = .aspect_ratio, .from = "2", .to = "auto 4" },
        .{ .rest = rest, .css = "aspect-ratio", .property = .aspect_ratio, .from = "auto", .to = "4" },
        .{ .rest = rest, .css = "aspect-ratio", .property = .aspect_ratio, .from = "0 / 1", .to = "4" },
        .{ .rest = rest, .css = "contain-intrinsic-width", .property = .contain_intrinsic_width, .from = "none", .to = "10px" },
        .{ .rest = rest, .css = "contain-intrinsic-height", .property = .contain_intrinsic_height, .from = "auto 10px", .to = "20px" },
        .{ .rest = rest, .css = "column-width", .property = .column_width, .from = "auto", .to = "30px" },
        .{ .rest = rest, .css = "column-height", .property = .column_height, .from = "auto", .to = "30px" },
        .{ .rest = rest, .css = "column-count", .property = .column_count, .from = "auto", .to = "3" },
        .{ .rest = rest, .css = "vertical-align", .property = .vertical_align, .from = "4px", .to = "40%" },
        .{ .rest = rest, .css = "vertical-align", .property = .vertical_align, .from = "middle", .to = "4px" },
        .{ .rest = rest, .css = "perspective", .property = .perspective, .from = "none", .to = "30px" },
        .{ .rest = rest, .css = "clip", .property = .clip, .from = "auto", .to = "rect(1px, 9px, 9px, 1px)" },
        .{ .rest = rest, .css = "clip", .property = .clip, .from = "rect(auto, 9px, 9px, 1px)", .to = "rect(4px, 9px, 9px, 1px)" },
    });
}

/// A length of the lines of a text on its way from `from` to `to`.
const LineWay = struct { css: []const u8, from: []const u8, to: []const u8, quarter: style.paint.AnyDistance, half: style.paint.AnyDistance, end: style.paint.AnyDistance };

const line_ways = [_]LineWay{
    .{ .css = "text-decoration-thickness", .from = "2px", .to = "10px", .quarter = .pixels(4), .half = .pixels(6), .end = .pixels(10) },
    .{ .css = "text-decoration-thickness", .from = "0%", .to = "40%", .quarter = .share(0.1), .half = .share(0.2), .end = .share(0.4) },
    .{ .css = "text-underline-offset", .from = "-4px", .to = "4px", .quarter = .pixels(-2), .half = .pixels(0), .end = .pixels(4) },
    .{ .css = "text-underline-offset", .from = "4px", .to = "80%", .quarter = .{ .distance = .{ .px = 3, .percent = 0.2 } }, .half = .{ .distance = .{ .px = 2, .percent = 0.4 } }, .end = .share(0.8) },
};

/// The decoration that the element named `id` keeps.
fn lineOf(window: *const TestWindow, id: Tape.Id) ?text_decoration.Declared.Entry {
    const tape = &window.core.views.items(.tape)[Core.root];
    return text_decoration.Declared.get(tape, tape.decorOf(examples.find(window, id)) orelse return null);
}

/// The length that the element named `id` gives its lines by `css`.
fn lineLength(window: *const TestWindow, id: Tape.Id, css: []const u8) style.paint.AnyDistance {
    const declared = lineOf(window, id).?.declared;
    return (if (std.mem.eql(u8, css, "text-decoration-thickness")) declared.thickness.asDistance() else declared.underline_offset.?.asDistance()).?;
}

test "a transition moves the lengths of the lines of a text, and lays out nothing (css-text-decor-4 §2.3, §2.8)" {
    for (line_ways) |way| for ([_][]const u8{ way.css, "all" }) |name| {
        errdefer std.debug.print("{s} of {s}: {s} to {s}\n", .{ name, way.css, way.from, way.to });
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer, ".card {{ text-decoration-line: underline; {s}: {s}; transition: {s} 1s linear }} .on {{ {s}: {s} }}", .{ way.css, way.from, name, way.css, way.to }));
        defer dial.window.deinit();
        const core = &dial.window.core;
        const card: Tape.Id = .named("card");
        try dial.turn(true);
        for ([_]struct { i96, style.paint.AnyDistance }{ .{ 250, way.quarter }, .{ 500, way.half }, .{ 1001, way.end } }) |step| {
            try dial.step(step[0]);
            try testing.expectEqual(0, core.stats.views_rendered);
            try testing.expectEqual(0, core.stats.layouts);
            const shown = lineLength(&dial.window, card, way.css);
            try testing.expectApproxEqAbs(step[1].distance.px, shown.distance.px, 0.001);
            try testing.expectApproxEqAbs(step[1].distance.percent, shown.distance.percent, 0.001);
        }
        try testing.expect(!isMoving(&dial.window));
    };
}

/// The one line that `window` draws.
fn drawnLine(window: *TestWindow) !geometry.Rect {
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var found: ?geometry.Rect = null;
    for (records) |record| if (record.kind == .quad) {
        try testing.expectEqual(null, found);
        found = record.rect;
    };
    return found orelse error.TestExpectedEqual;
}

test "a length that moves draws the line anew, that of an element inside too, which inherits its offset (css-text-decor-4 §2.8)" {
    for ([_]struct { []const u8, []const u8, []const u8, []const u8, [3]f32 }{
        .{ "card", "text-decoration-thickness", "2px", "10px", .{ 4, 6, 10 } },
        .{ "card", "text-decoration-thickness", "0%", "40%", .{ 2, 3, 6 } },
        .{ "card", "text-underline-offset", "2px", "10px", .{ 2, 4, 8 } },
        .{ "inner", "text-underline-offset", "2px", "10px", .{ 2, 4, 8 } },
        .{ "inner", "text-underline-offset", "2px", "calc(2px + 50%)", .{ 2, 4, 8 } },
    }) |case| {
        const lined, const css, const from, const to, const expected = case;
        errdefer std.debug.print("{s} of {s}: {s} to {s}\n", .{ css, lined, from, to });
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer, ".{s} {{ text-decoration: underline; text-decoration-skip-ink: none }} .card {{ font-size: 16px; {s}: {s}; transition: {s} 1s linear }} .on {{ {s}: {s} }}", .{ lined, css, from, css, css, to }));
        defer dial.window.deinit();
        const start = try drawnLine(&dial.window);
        try dial.turn(true);
        try testing.expectEqual(start, try drawnLine(&dial.window));
        for ([_]i96{ 250, 500, 1001 }, expected) |at, length| {
            try dial.step(at);
            const line = try drawnLine(&dial.window);
            if (std.mem.eql(u8, css, "text-underline-offset")) {
                try testing.expectEqual(start.y + length, line.y);
                try testing.expectEqual(start.h, line.h);
            } else try testing.expectEqual(length, line.h);
        }
    }
}

test "a text whose spacing moves is shaped for its first step, and a tab size leaves one with no tab its line" {
    const Texts = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const outer = ui.open(.{ .classes = examples.classes(&.{"moves"}), .width = .fill });
            defer ui.close(outer);
            ui.write("one two three", .{ .wrap = .words });
            const paragraph = ui.openParagraph(.{ .width = .fill }, .{});
            defer ui.closeParagraph(paragraph);
            ui.write("four ", .{ .wrap = .words });
            const inner = ui.open(.{ .classes = examples.classes(&.{"inner"}) });
            defer ui.close(inner);
            ui.write("five", .{});
        }
    };
    for ([_]struct { []const u8, []const u8, bool }{
        .{ "letter-spacing: 1px", "letter-spacing: 5px", true },
        .{ "word-spacing: 1px", "word-spacing: 9px", true },
        .{ "text-indent: 1px", "text-indent: 9px", true },
        .{ "tab-size: 9", "tab-size: 14", false },
    }) |case| {
        var buffer: [256]u8 = undefined;
        const sheet = try std.mem.print(&buffer, ".moves {{ {s}; transition: all 1s linear }} .moves:hover {{ {s} }} .inner {{ font-weight: 700 }}", .{ case[0], case[1] });
        var window: TestWindow = try .init(testing.allocator, testing.io, Texts, .{}, .{ .sheet = sheet });
        defer window.deinit();
        try window.frame();
        try window.dispatch(.{ .pointer_move = .{ .x = 5, .y = 5 } });
        try stepTo(&window, 100);
        const stack = &window.text.stack;
        const lines = window.text.lines.count();
        const calls = stack.shape_calls;
        for (2..9) |i| {
            try stepTo(&window, @as(i96, i) * 100);
            try testing.expect(window.core.stats.layouts != 0);
        }
        try testing.expectEqual(calls, stack.shape_calls);
        try testing.expectEqual(case[2], window.text.lines.count() != lines);
    }
    // A step of an axis shapes, and keeps nothing beside its line.
    const sheet = "@property --a { syntax: '<number>'; inherits: true; initial-value: 100 } @keyframes a { to { --a: 900 } } .moves { font-variation-settings: 'wght' var(--a); animation: a 1s linear infinite }";
    var window: TestWindow = try .init(testing.allocator, testing.io, Texts, .{}, .{ .sheet = sheet });
    defer window.deinit();
    try window.frame();
    try stepTo(&window, 100);
    const lines = window.text.lines.count();
    try stepTo(&window, 200);
    try testing.expectEqual(lines + 3, window.text.lines.count());
}

test "a line that moves for many frames keeps two decorations, with what a math function made of each" {
    for ([_]struct { []const u8, []const u8 }{ .{ "2px", "10px" }, .{ "min(2px, 90%)", "max(10px, 1%)" } }) |ends| {
        var buffer: [512]u8 = undefined;
        var names: []const []const u8 = &.{ "bar on", "bar", "bar on" };
        var window = try Bars.open(&names, try std.mem.print(&buffer, "@keyframes go {{ from {{ text-decoration-thickness: {s} }} to {{ text-decoration-thickness: {s} }} }} .bar {{ text-decoration: underline red 1px }} .on {{ animation: go 1s linear infinite alternate }}", ends));
        defer window.deinit();
        const tape = &window.core.views.items(.tape)[Core.root];
        const css = "text-decoration-thickness";
        for (1..60) |i| {
            const ms: i96 = @intCast(i * 40);
            try stepTo(&window, ms);
            const way: f32 = @floatFromInt(@mod(ms, 2000));
            const expected = if (way <= 1000) 2 + 8 * way / 1000 else 18 - 8 * way / 1000;
            for ([_]usize{ 0, 2 }) |bar| try testing.expectApproxEqAbs(expected, lineLength(&window, .index(bar), css).resolve(100), 0.01);
            try testing.expectEqualDeep(style.paint.AnyDistance.pixels(1), lineLength(&window, .index(1), css));
            // The one that the bars share, and two for each that moves.
            try testing.expect(tape.decorations.?.entries.items.len <= 5);
        }
        // They go with the elements.
        try Bars.show(&window, &names, &.{"bar"});
        try testing.expectEqualDeep(style.paint.AnyDistance.pixels(1), lineLength(&window, .index(0), css));
    }
}

test "a rule that brings the length of a line, or takes it away, starts its transition from what the line had" {
    for ([_][]const u8{ "text-decoration-thickness", "text-underline-offset" }) |css| {
        errdefer std.debug.print("{s}\n", .{css});
        var buffer: [512]u8 = undefined;
        var names: []const []const u8 = &.{"bar wide"};
        // Nothing is kept of a bar whose transition may move no value it has.
        var window = try Bars.open(&names, try std.mem.print(&buffer, ".bar {{ text-decoration: underline }} .wide {{ {s}: 10px }} .thin {{ {s}: 2px; transition: all 1s linear }}", .{ css, css }));
        defer window.deinit();
        try testing.expectEqual(0, window.core.styles.?.custom_motions.values.count());
        try Bars.show(&window, &names, &.{"bar thin"});
        for ([_]struct { i96, f32 }{ .{ 0, 10 }, .{ 500, 6 }, .{ 1001, 2 } }) |step| {
            if (step[0] != 0) try stepTo(&window, step[0]);
            try testing.expectApproxEqAbs(step[1], lineLength(&window, .index(0), css).distance.px, 0.001);
        }
    }
}

test "a line moves its color beside its thickness" {
    var dial: Dial = .{};
    try dial.init(".card { text-decoration: underline #000000 2px; transition: all 1s linear } .on { text-decoration: underline #0000c8 10px }");
    defer dial.window.deinit();
    try dial.turn(true);
    for ([_]struct { i96, f32, u8 }{ .{ 250, 4, 50 }, .{ 500, 6, 100 }, .{ 1001, 10, 200 } }) |step| {
        try dial.step(step[0]);
        const declared = lineOf(&dial.window, .named("card")).?.declared;
        try testing.expectApproxEqAbs(step[1], declared.thickness.length, 0.001);
        try testing.expectApproxEqAbs(@as(f32, @floatFromInt(step[2])), @as(f32, @floatFromInt(declared.color.?.b)), 1);
    }
}

/// The slices, the widths and the outsets that a border image goes through, in
/// a sheet that gives it a gradient.
const bordered_ways = [_]Way{
    .{ .css = "border-image-slice", .property = .border_image_slice, .from = "10% 4 fill", .to = "50% 12 fill", .quarter = sliced(0.2, 6), .half = sliced(0.3, 8), .end = sliced(0.5, 12) },
    .{ .css = "mask-border-slice", .property = .mask_border_slice, .from = "10% 4 fill", .to = "50% 12 fill", .quarter = sliced(0.2, 6), .half = sliced(0.3, 8), .end = sliced(0.5, 12) },
    .{ .css = "border-image-width", .property = .border_image_width, .from = "4px 1", .to = "8px 3", .quarter = widened(5, 1.5), .half = widened(6, 2), .end = widened(8, 3) },
    .{ .css = "mask-border-width", .property = .mask_border_width, .from = "4px 1", .to = "8px 3", .quarter = widened(5, 1.5), .half = widened(6, 2), .end = widened(8, 3) },
    .{ .css = "border-image-outset", .property = .border_image_outset, .from = "4px 1", .to = "8px 3", .quarter = widened(5, 1.5), .half = widened(6, 2), .end = widened(8, 3) },
    .{ .css = "mask-border-outset", .property = .mask_border_outset, .from = "4px 1", .to = "8px 3", .quarter = widened(5, 1.5), .half = widened(6, 2), .end = widened(8, 3) },
};

fn sliced(share: f32, px: f32) Value {
    const across: style.Distance = .share(share);
    const down: style.Distance = .pixels(px);
    return .{ .slice = .{ .sides = .{ across, down, across, down }, .shares = .{ .mask = 0b0101 }, .fill = true } };
}

fn widened(px: f32, times: f32) Value {
    const length: style.paint.ImageWidth = .{ .length = .pixels(px) };
    return .{ .image_widths = .{ length, .{ .times = times }, length, .{ .times = times } } };
}

/// What the element `card` shows of `property` of its border's image or of its
/// mask's, in `arena`.
fn borderOf(window: *const TestWindow, arena: std.mem.Allocator, property: Style.Property) !Value {
    var shown: Style = .{};
    const tape = &window.core.views.items(.tape)[Core.root];
    try shown.setBorderImages(arena, tape.decors.items[tape.decorOf(examples.find(window, .named("card"))).?].effect.images.?);
    return switch (shown.get(property)) {
        // The window has what an image points at.
        .image => |image| .{ .image = try deep.dupe(arena, image) },
        else => |value| value,
    };
}

test "a border image and that of a mask move their slices, widths and outsets, and lay out nothing (css-backgrounds-3 §border-images)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    for (bordered_ways) |way| for ([_][]const u8{ way.css, "all" }) |name| {
        errdefer std.debug.print("{s} of {s}\n", .{ name, way.css });
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer, ".card {{ border: 2px solid; border-image-source: linear-gradient(red, blue); mask-border-source: linear-gradient(red, blue); {s}: {s}; transition: {s} 1s linear }} .on {{ {s}: {s} }}", .{ way.css, way.from, name, way.css, way.to }));
        defer dial.window.deinit();
        const core = &dial.window.core;
        try dial.turn(true);
        for ([_]struct { i96, Value }{ .{ 250, way.quarter }, .{ 500, way.half }, .{ 1500, way.end } }) |step| {
            try dial.step(step[0]);
            try testing.expectEqual(0, core.stats.views_rendered);
            try testing.expectEqual(0, core.stats.layouts);
            try testing.expectEqualDeep(step[1], try borderOf(&dial.window, arena.allocator(), way.property));
        }
        try testing.expect(!isMoving(&dial.window));
    };
}

test "a border image takes another picture, or a value of another kind, half way through keyframes and at once in a transition" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    for ([_]struct { []const u8, Style.Property, []const u8, []const u8 }{
        .{ "border-image-source", .border_image_source, "linear-gradient(red, blue)", "linear-gradient(blue, red)" },
        .{ "border-image-repeat", .border_image_repeat, "round", "space" },
        .{ "border-image-slice", .border_image_slice, "10%", "10" },
        .{ "border-image-slice", .border_image_slice, "0%", "10" },
        .{ "border-image-slice", .border_image_slice, "10 fill", "20" },
        .{ "border-image-width", .border_image_width, "2px", "3" },
        .{ "border-image-width", .border_image_width, "auto", "3px" },
        .{ "mask-border-mode", .mask_border_mode, "alpha", "luminance" },
    }) |case| {
        const css, const property, const from, const to = case;
        errdefer std.debug.print("{s}: {s} to {s}\n", .{ css, from, to });
        var values: [2]Value = undefined;
        for ([_]?i96{ null, 400, 600 }) |time| {
            var buffer: [512]u8 = undefined;
            var dial: Dial = .{};
            try dial.init(try std.mem.print(&buffer, "@keyframes go {{ from {{ {s}: {s} }} to {{ {s}: {s} }} }} .card {{ border-image-source: linear-gradient(red, green); mask-border-source: linear-gradient(red, green); {s}: {s}; transition: all 1s linear }} .on {{ {s}: {s}; animation: {s} 1s linear }}", .{ css, from, css, to, css, from, css, to, if (time == null) "none" else "go" }));
            defer dial.window.deinit();
            if (time == null) values[0] = try borderOf(&dial.window, arena.allocator(), property);
            try dial.turn(true);
            if (time) |at| try dial.step(at);
            const shown = try borderOf(&dial.window, arena.allocator(), property);
            if (time == null) values[1] = shown else try testing.expectEqualDeep(values[if (time.? < 500) 0 else 1], shown);
        }
        try testing.expect(!Style.eqlDeep(values[0], values[1]));
    }
}

/// A list of tracks on its way from `from` to `to`, and where its second line
/// lies at rest, a quarter and half way there and at the end, in a grid of 100
/// pixels.
const TrackWay = struct { css: []const u8, from: []const u8, to: []const u8, lines: [4]f32 };

const track_ways = [_]TrackWay{
    .{ .css = "grid-template-columns", .from = "10px 1fr", .to = "30px 1fr", .lines = .{ 10, 15, 20, 30 } },
    .{ .css = "grid-template-rows", .from = "10px 1fr", .to = "30px 1fr", .lines = .{ 10, 15, 20, 30 } },
    .{ .css = "grid-template-columns", .from = "10px 1fr", .to = "50% 1fr", .lines = .{ 10, 20, 30, 50 } },
    .{ .css = "grid-template-columns", .from = "1fr 3fr", .to = "1fr 1fr", .lines = .{ 25, 100.0 / 3.5, 100.0 / 3.0, 50 } },
    .{ .css = "grid-template-rows", .from = "minmax(10px, 1fr) 90px", .to = "minmax(30px, 1fr) 90px", .lines = .{ 10, 15, 20, 30 } },
    .{ .css = "grid-template-rows", .from = "[a] repeat(2, 5px [b])", .to = "repeat(2, 15px)", .lines = .{ 5, 7.5, 10, 15 } },
    .{ .css = "grid-auto-columns", .from = "10px", .to = "30px", .lines = .{ 10, 15, 20, 30 } },
    .{ .css = "grid-auto-rows", .from = "10px 5px", .to = "30px 5px", .lines = .{ 10, 15, 20, 30 } },
};

test "the tracks of a grid move one by one, and a grid at rest lays out nothing (css-grid-2 §7.2)" {
    for (track_ways) |way| for ([_][]const u8{ way.css, "all" }) |name| {
        errdefer std.debug.print("{s} of {s}: {s} to {s}\n", .{ name, way.css, way.from, way.to });
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer, ".card {{ display: grid; width: 100px; height: 100px; padding: 0; {s}: {s}; transition: {s} 1s linear }} .on {{ {s}: {s} }} .inner {{ grid-area: 2 / 2; width: 1px; height: 1px }}", .{ way.css, way.from, name, way.css, way.to }));
        defer dial.window.deinit();
        const core = &dial.window.core;
        const is_across = std.mem.endsWith(u8, way.css, "columns");
        try dial.turn(true);
        for ([_]i96{ 0, 250, 500, 1500 }, way.lines) |at, line| {
            if (at != 0) {
                try dial.step(at);
                try testing.expectEqual(0, core.stats.views_rendered);
                try testing.expectEqual(1, core.stats.layouts);
            }
            const outer = examples.rect(&dial.window, .named("card"));
            const inner = examples.rect(&dial.window, .named("inner"));
            // Layout puts a box on whole pixels.
            try testing.expectApproxEqAbs(line, if (is_across) inner.x - outer.x else inner.y - outer.y, 0.5);
        }
        try testing.expect(!isMoving(&dial.window));
        try dial.step(1600);
        try testing.expectEqual(0, core.stats.layouts);
    };
}

/// What the element `card` shows of `property`, in `arena`.
fn cardOf(window: *const TestWindow, arena: std.mem.Allocator, property: Style.Property) !Value {
    return switch (shownOf(window, .named("card"), property)) {
        // The window has what these point at.
        inline .tracks, .track_sizes, .areas, .line, .offset_path, .clip_path => |held, tag| @unionInit(Value, @tagName(tag), try deep.dupe(arena, held)),
        else => |value| value,
    };
}

/// A property and two values that a motion goes between half way, of an element
/// that `rest` styles too.
const Flip = struct { rest: []const u8, css: []const u8, property: Style.Property, from: []const u8, to: []const u8 };

fn expectFlips(flips: []const Flip) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    for (flips) |flip| {
        const css = flip.css;
        const from = flip.from;
        const to = flip.to;
        errdefer std.debug.print("{s}: {s} to {s}\n", .{ css, from, to });
        var values: [2]Value = undefined;
        for ([_]?i96{ null, 400, 600 }) |time| {
            var buffer: [512]u8 = undefined;
            var dial: Dial = .{};
            try dial.init(try std.mem.print(&buffer, "@keyframes go {{ from {{ {s}: {s} }} to {{ {s}: {s} }} }} .card {{ {s}; {s}: {s}; transition: all 1s linear }} .on {{ {s}: {s}; animation: {s} 1s linear }}", .{ css, from, css, to, flip.rest, css, from, css, to, if (time == null) "none" else "go" }));
            defer dial.window.deinit();
            if (time == null) values[0] = try cardOf(&dial.window, arena.allocator(), flip.property);
            try dial.turn(true);
            // What a frame shows outlives the lists of the one before it.
            if (time) |at| for (0..3) |i| try dial.step(at + @as(i96, @intCast(i)));
            const shown = try cardOf(&dial.window, arena.allocator(), flip.property);
            if (time == null) values[1] = shown else try testing.expectEqualDeep(values[if (time.? < 500) 0 else 1], shown);
        }
        try testing.expect(!Style.eqlDeep(values[0], values[1]));
    }
}

test "a grid takes a list of other tracks, other areas or another line half way through keyframes and at once in a transition" {
    const grid = "display: grid";
    try expectFlips(&.{
        .{ .rest = grid, .css = "grid-template-columns", .property = .grid_template_columns, .from = "[a] 10px [b]", .to = "[c] 10px [d] 20px" },
        .{ .rest = grid, .css = "grid-template-columns", .property = .grid_template_columns, .from = "none", .to = "10px" },
        .{ .rest = grid, .css = "grid-template-rows", .property = .grid_template_rows, .from = "repeat(2, 10px)", .to = "repeat(3, 10px)" },
        .{ .rest = grid, .css = "grid-template-rows", .property = .grid_template_rows, .from = "repeat(auto-fill, 10px)", .to = "repeat(auto-fill, 20px)" },
        .{ .rest = grid, .css = "grid-template-areas", .property = .grid_template_areas, .from = "'a b'", .to = "'b a'" },
        .{ .rest = grid, .css = "grid-auto-columns", .property = .grid_auto_columns, .from = "10px", .to = "10px 20px" },
        .{ .rest = grid, .css = "grid-auto-rows", .property = .grid_auto_rows, .from = "auto", .to = "10px" },
        .{ .rest = grid, .css = "grid-auto-flow", .property = .grid_auto_flow, .from = "row", .to = "column dense" },
        .{ .rest = "top: 0", .css = "grid-column-start", .property = .grid_column_start, .from = "2", .to = "span 3 end" },
        .{ .rest = "top: 0", .css = "grid-row-end", .property = .grid_row_end, .from = "start", .to = "4 start" },
        .{ .rest = "display: grid-lanes", .css = "grid-lanes-direction", .property = .grid_lanes_direction, .from = "row", .to = "column fill-reverse" },
        .{ .rest = "display: grid-lanes", .css = "grid-lanes-pack", .property = .grid_lanes_pack, .from = "normal", .to = "dense" },
    });
}

test "the tolerance of lanes moves between lengths, and is not below zero (css-grid-3 §placement-tolerance)" {
    for ([_]struct { []const u8, []const u8, []const u8, style.Distance }{
        .{ "linear", "10px", "30px", .pixels(20) },
        .{ "linear", "10px", "50%", .{ .px = 5, .percent = 0.25 } },
        .{ "cubic-bezier(0, -9, 1, -9)", "10px", "30px", .pixels(0) },
        .{ "linear", "infinite", "30px", .pixels(30) },
        .{ "linear", "normal", "30px", .pixels(30) },
    }) |case| {
        const easing, const from, const to, const half = case;
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer, ".card {{ display: grid-lanes; fit-tolerance: {s}; transition: fit-tolerance 1s {s} }} .on {{ fit-tolerance: {s} }}", .{ from, easing, to }));
        defer dial.window.deinit();
        try dial.turn(true);
        try dial.step(500);
        try testing.expectEqualDeep(Value{ .fit_tolerance = .{ .distance = half } }, shownOf(&dial.window, .named("card"), .fit_tolerance));
    }
}

/// A path that a box of 10 pixels follows, on its way from `from` to `to`, and
/// how far it stands from its own place half way there.
const PathWay = struct { css: []const u8, rest: []const u8 = "", from: []const u8, to: []const u8, half: [2]f32 };

const path_ways = [_]PathWay{
    .{ .css = "offset-path", .rest = "offset-distance: 10px;", .from = "path('M 0 0 L 40 0')", .to = "path('M 20 40 L 60 40')", .half = .{ 15, 15 } },
    .{ .css = "offset-path", .rest = "offset-distance: 10px;", .from = "path('M 0 0 L 40 0')", .to = "shape(from 20px 40px, line to 60px 40px)", .half = .{ 15, 15 } },
    .{ .css = "offset-path", .rest = "offset-distance: 10px;", .from = "ray(0deg at 0 0)", .to = "ray(180deg at 40px 40px)", .half = .{ 25, 15 } },
    .{ .css = "offset-path", .from = "polygon(0 0, 10px 0, 0 10px)", .to = "polygon(20px 40px, 10px 0, 0 10px)", .half = .{ 5, 15 } },
    .{ .css = "offset-position", .rest = "offset-path: ray(90deg); offset-distance: 10px;", .from = "10px 0", .to = "30px 60px", .half = .{ 25, 25 } },
    .{ .css = "offset-anchor", .rest = "offset-path: path('M 0 0 L 40 0');", .from = "-10px 0", .to = "-30px -100%", .half = .{ 20, 5 } },
    .{ .css = "offset", .from = "ray(90deg at 0 0) 10px", .to = "ray(90deg at 20px 20px) 30px", .half = .{ 25, 5 } },
};

/// The transform that puts the element `card` on its path.
fn onPath(window: *const TestWindow) space.Mat4 {
    const tape = &window.core.views.items(.tape)[Core.root];
    return animation.restOf(tape, &tape.declaredTransforms()[tape.transformOf(examples.find(window, .named("card"))).?]);
}

test "a motion path, its start and the point on it move, and lay out nothing (motion-1 §offset-path-property)" {
    for (path_ways) |way| for ([_][]const u8{ way.css, "all" }) |name| {
        errdefer std.debug.print("{s} of {s}: {s} to {s}\n", .{ name, way.css, way.from, way.to });
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer, ".card {{ width: 10px; height: 10px; padding: 0; offset-rotate: 0deg; {s} {s}: {s}; transition: {s} 1s linear }} .on {{ {s}: {s} }}", .{ way.rest, way.css, way.from, name, way.css, way.to }));
        defer dial.window.deinit();
        const core = &dial.window.core;
        try dial.turn(true);
        try dial.step(500);
        try testing.expectEqual(0, core.stats.views_rendered);
        try testing.expectEqual(0, core.stats.layouts);
        const matrix = onPath(&dial.window);
        try testing.expectApproxEqAbs(way.half[0], matrix.r0.w, 0.01);
        try testing.expectApproxEqAbs(way.half[1], matrix.r1.w, 0.01);
        try dial.step(1500);
        try testing.expect(!isMoving(&dial.window));
    };
}

test "an element turns on a path that moves beside its turn" {
    var dial: Dial = .{};
    try dial.init(".card { width: 10px; height: 10px; padding: 0; offset: path('M 0 0 L 40 0') 10px 0deg; transition: all 1s linear } .on { offset: path('M 20 40 L 60 40') 10px 90deg }");
    defer dial.window.deinit();
    try dial.turn(true);
    for ([_]struct { i96, f32, f32 }{ .{ 500, 15, @sqrt(0.5) }, .{ 1500, 25, 0 } }) |case| {
        try dial.step(case[0]);
        const matrix = onPath(&dial.window);
        try testing.expectApproxEqAbs(case[1], matrix.r0.w, 0.01);
        try testing.expectApproxEqAbs(case[2], matrix.r0.x, 0.01);
    }
}

test "a path of another kind, box or size takes its place half way through keyframes and at once in a transition" {
    const ray = "offset-path: ray(0deg)";
    try expectFlips(&.{
        .{ .rest = "top: 0", .css = "offset-path", .property = .offset_path, .from = "path('M 0 0 L 9 0')", .to = "none" },
        .{ .rest = "top: 0", .css = "offset-path", .property = .offset_path, .from = "path('M 0 0 H 9')", .to = "path('M 0 0 V 9')" },
        .{ .rest = "top: 0", .css = "offset-path", .property = .offset_path, .from = "polygon(0 0, 9px 0, 0 9px)", .to = "inset(1px)" },
        .{ .rest = "top: 0", .css = "offset-path", .property = .offset_path, .from = "circle(10px) padding-box", .to = "circle(20px) content-box" },
        .{ .rest = "top: 0", .css = "offset-path", .property = .offset_path, .from = "ray(10deg)", .to = "ray(20deg contain)" },
        .{ .rest = "top: 0", .css = "offset-path", .property = .offset_path, .from = "ray(10deg sides)", .to = "ray(20deg)" },
        .{ .rest = "top: 0", .css = "offset-path", .property = .offset_path, .from = "ray(10deg at 0 0)", .to = "ray(20deg)" },
        .{ .rest = ray, .css = "offset-position", .property = .offset_position, .from = "auto", .to = "10px 20px" },
        .{ .rest = ray, .css = "offset-anchor", .property = .offset_anchor, .from = "auto", .to = "10px 20px" },
    });
}

test "keyframes move each value over the element's own, which it shows again after them (css-animations-1 §3)" {
    for (ways) |way| {
        errdefer std.debug.print("{s}\n", .{way.css});
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer, "@keyframes go {{ to {{ {s}: {s} }} }} .card {{ position: relative; {s}: {s} }} .on {{ animation: go 1s linear }}", .{ way.css, way.to, way.css, way.from }));
        defer dial.window.deinit();
        const card: Tape.Id = .named("card");
        const own = shownOf(&dial.window, card, way.property);
        try dial.turn(true);
        try dial.step(250);
        try testing.expectEqual(0, dial.window.core.stats.views_rendered);
        try expectShown(&dial.window, card, way.property, way.quarter);
        try dial.step(500);
        try expectShown(&dial.window, card, way.property, way.half);
        try dial.step(1001);
        try expectShown(&dial.window, card, way.property, own);
        try testing.expect(!isMoving(&dial.window));
    }
}

test "a value of no kind that moves changes at once, and half way where the transition allows it (css-transitions-2 §transition-behavior)" {
    for ([_]struct { []const u8, Style.Property, []const u8, []const u8, Value, Value }{
        .{ "z-index", .z_index, "auto", "4", .{ .level = null }, .{ .level = 4 } },
        .{ "line-height", .line_height, "normal", "2", .{ .length = 0 }, number(2) },
        .{ "line-height", .line_height, "20px", "2", .{ .length = 20 }, number(2) },
        .{ "font-size-adjust", .font_size_adjust, "none", "0.5", .{ .font_size_adjust = .none }, adjusted(0.5) },
        .{ "font-size-adjust", .font_size_adjust, "0.4", "cap-height 0.5", adjusted(0.4), .{ .font_size_adjust = .of(.cap_height, 0.5) } },
        .{ "font-variation-settings", .font_variation_settings, "normal", "'wght' 5, 'slnt' 6", .{ .font_variation_settings = .normal }, varied(6, 5) },
        .{ "font-variation-settings", .font_variation_settings, "'wght' 5, 'slnt' 6", "normal", varied(6, 5), .{ .font_variation_settings = .normal } },
        .{ "font-style", .font_style, "normal", "italic", slanted(0), .{ .font_style = .{ .italic = true } } },
        .{ "font-style", .font_style, "italic", "oblique 20deg", .{ .font_style = .{ .italic = true } }, slanted(20) },
        .{ "text-indent", .text_indent, "0px", "5px hanging", .{ .text_indent = .{} }, indented(5) },
        .{ "tab-size", .tab_size, "4", "4px", tabbed(4, false), tabbed(4, true) },
        .{ "text-decoration-thickness", .text_decoration_thickness, "auto", "4px", .{ .decoration_thickness = .auto }, .{ .decoration_thickness = .{ .length = 4 } } },
        .{ "text-underline-offset", .text_underline_offset, "4px", "auto", .{ .underline_offset = .{ .length = 4 } }, .{ .underline_offset = .auto } },
    }) |case| for ([_]bool{ false, true }) |is_allowed| {
        const css, const property, const from, const to, const start, const end = case;
        errdefer std.debug.print("{s} {s} {}\n", .{ css, from, is_allowed });
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer, ".card {{ position: relative; text-decoration-line: underline; {s}: {s}; transition: all 1s linear {s} }} .on {{ {s}: {s} }}", .{ css, from, if (is_allowed) "allow-discrete" else "", css, to }));
        defer dial.window.deinit();
        try dial.turn(true);
        try dial.step(400);
        try expectShown(&dial.window, .named("card"), property, if (is_allowed) start else end);
        try testing.expectEqual(is_allowed, isMoving(&dial.window));
        try dial.step(600);
        try expectShown(&dial.window, .named("card"), property, end);
    };
}

test "an easing takes no value past the range of its property (css-values-4 §combining-range)" {
    for ([_]struct { []const u8, Style.Property, Value }{
        .{ "flex-grow", .flex_grow, .{ .length = 0 } },
        .{ "flex-shrink", .flex_shrink, .{ .length = 0 } },
        .{ "font-size-adjust", .font_size_adjust, adjusted(0) },
        .{ "line-height", .line_height, .{ .length = 0 } },
        .{ "order", .order, .{ .integer = -1 } },
        .{ "tab-size", .tab_size, tabbed(0, false) },
        .{ "orphans", .orphans, .{ .level = 1 } },
        .{ "column-count", .column_count, .{ .integer = 1 } },
    }) |case| {
        const css, const property, const expected = case;
        errdefer std.debug.print("{s}\n", .{css});
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer, ".card {{ {s}: 4; transition: {s} 1s cubic-bezier(0, 2, 1, 2) }} .on {{ {s}: 1 }}", .{ css, css, css }));
        defer dial.window.deinit();
        try dial.turn(true);
        try dial.step(700);
        try expectShown(&dial.window, .named("card"), property, expected);
        // A line height of no height is no `normal`.
        if (property == .line_height) try testing.expect(shownOf(&dial.window, .named("card"), property).length != 0);
    }
}

test "`flex` in a transition moves the basis and the two shares (css-transitions-1 §transition-property-property)" {
    var dial: Dial = .{};
    try dial.init(".card { flex: 1 3 10px; transition: flex 1s linear } .on { flex: 3 1 50px }");
    defer dial.window.deinit();
    const card: Tape.Id = .named("card");
    try dial.turn(true);
    try dial.step(500);
    try expectShown(&dial.window, card, .flex_grow, .{ .length = 2 });
    try expectShown(&dial.window, card, .flex_shrink, .{ .length = 2 });
    try testing.expectEqual(style.Basis{ .fixed = 30 }, shownOf(&dial.window, card, .flex_basis).mixed_basis.length);
}

const added_clip = cut(.{ 3, 60, 35, null });

test "a number of a keyframe adds to the one under it, and a keyword takes what it names (css-animations-2 §animation-composition, css-cascade-5 §defaulting-keywords)" {
    for ([_]struct { []const u8, []const u8, []const u8, Style.Property, Value }{
        .{ "order: 3", "order: 4", "add", .order, .{ .integer = 7 } },
        .{ "z-index: 3", "z-index: -4", "accumulate", .z_index, .{ .level = -1 } },
        .{ "z-index: auto", "z-index: -4", "add", .z_index, .{ .level = -4 } },
        .{ "flex-grow: 3", "flex-grow: 4", "add", .flex_grow, .{ .length = 7 } },
        .{ "line-height: 10px", "line-height: 20px", "add", .line_height, .{ .length = 30 } },
        .{ "line-height: 1", "line-height: 20px", "add", .line_height, .{ .length = 20 } },
        .{ "font-size-adjust: 0.2", "font-size-adjust: 0.3", "add", .font_size_adjust, adjusted(0.5) },
        .{ "font-weight: 200", "font-weight: 500", "add", .font_weight, weighed(700) },
        .{ "font-weight: 700", "font-weight: 600", "add", .font_weight, weighed(1000) },
        .{ "font-weight: 200", "font-weight: bolder", "replace", .font_weight, weighed(700) },
        .{ "font-variation-settings: 'wght' 200, 'slnt' 1", "font-variation-settings: 'wght' 50, 'slnt' 2", "add", .font_variation_settings, varied(3, 250) },
        .{ "font-variation-settings: 'wght' 200", "font-variation-settings: 'wght' 50, 'slnt' 2", "add", .font_variation_settings, varied(2, 50) },
        .{ "font-palette: light", "font-palette: dark", "add", .font_palette, .{ .font_palette = .dark } },
        .{ "font-style: oblique 10deg", "font-style: oblique 20deg", "add", .font_style, slanted(30) },
        .{ "font-style: italic", "font-style: oblique 20deg", "add", .font_style, slanted(20) },
        .{ "font-stretch: 50%", "font-stretch: 75%", "accumulate", .font_stretch, stretched(125) },
        .{ "letter-spacing: 1px", "letter-spacing: calc(2px + 50%)", "add", .letter_spacing, spaced(3, 0.5) },
        .{ "word-spacing: 1px", "word-spacing: 2px", "accumulate", .word_spacing, spaced(3, 0) },
        .{ "text-indent: 1px hanging", "text-indent: 2px hanging", "add", .text_indent, indented(3) },
        .{ "text-indent: 1px", "text-indent: 2px hanging", "add", .text_indent, indented(2) },
        .{ "tab-size: 1", "tab-size: 2", "add", .tab_size, tabbed(3, false) },
        .{ "tab-size: 1", "tab-size: 2px", "add", .tab_size, tabbed(2, true) },
        .{ "letter-spacing: 1px", "letter-spacing: inherit", "replace", .letter_spacing, spaced(7, 0) },
        .{ "word-spacing: 1px", "word-spacing: unset", "replace", .word_spacing, spaced(8, 0) },
        .{ "tab-size: 1", "tab-size: inherit", "add", .tab_size, tabbed(4, false) },
        .{ "line-height: 1", "line-height: inherit", "replace", .line_height, .{ .length = 40 } },
        .{ "line-height: 1", "line-height: unset", "replace", .line_height, .{ .length = 40 } },
        .{ "flex-shrink: 4", "flex-shrink: initial", "replace", .flex_shrink, .{ .length = 1 } },
        .{ "order: 4", "order: revert-layer", "replace", .order, .{ .integer = 4 } },
        .{ "order: 4", "order: inherit", "replace", .order, .{ .integer = 9 } },
        .{ "aspect-ratio: 2", "aspect-ratio: 3", "add", .aspect_ratio, shaped(6, false) },
        .{ "aspect-ratio: 2", "aspect-ratio: auto 3", "add", .aspect_ratio, shaped(3, true) },
        .{ "contain-intrinsic-width: 2px", "contain-intrinsic-width: 3px", "add", .contain_intrinsic_width, extent(5, false) },
        .{ "column-width: 20px", "column-width: 30px", "add", .column_width, .{ .distance = 50 } },
        .{ "column-count: 2", "column-count: 3", "add", .column_count, .{ .integer = 5 } },
        .{ "column-count: auto", "column-count: 3", "add", .column_count, .{ .integer = 3 } },
        .{ "border-spacing: 1px 2px", "border-spacing: 3px 4px", "add", .border_spacing, apart(4, 6) },
        .{ "border-spacing: 1px", "border-spacing: inherit", "replace", .border_spacing, apart(6, 7) },
        .{ "widows: 5", "widows: unset", "replace", .widows, .{ .level = 7 } },
        .{ "orphans: 5", "orphans: inherit", "add", .orphans, .{ .level = 12 } },
        .{ "vertical-align: 2px", "vertical-align: 3px", "add", .vertical_align, .{ .vertical_align = .length(5) } },
        .{ "vertical-align: 2px", "vertical-align: 30%", "add", .vertical_align, .{ .vertical_align = .percent(30) } },
        .{ "clip: rect(1px, 20px, 30px, auto)", "clip: rect(2px, 40px, 5px, auto)", "add", .clip, .{ .clip_path = &added_clip } },
    }) |case| {
        const own, const frame, const composition, const property, const expected = case;
        errdefer std.debug.print("{s} {s}\n", .{ own, frame });
        var buffer: [512]u8 = undefined;
        var names: []const []const u8 = &.{"bar"};
        var window = try Bars.open(&names, try std.mem.print(&buffer,
            \\@keyframes go {{ from, to {{ {s} }} }}
            \\.page {{ line-height: 40px; order: 9; letter-spacing: 7px; word-spacing: 8px; tab-size: 3; border-spacing: 6px 7px; orphans: 7; widows: 7 }}
            \\.bar {{ position: absolute; {s}; animation: go 1s linear -0.5s paused; animation-composition: {s} }}
        , .{ frame, own, composition }));
        defer window.deinit();
        try expectShown(&window, .index(0), property, expected);
    }
}

test "a value that an element inherits moves in its own transition, and goes along with one around it (css-transitions-1 §3)" {
    for ([_]struct { []const u8, []const u8, [3]f32 }{
        // The element around it jumps, so that its own transition runs.
        .{ "", "all 1s linear", .{ 10, 20, 30 } },
        .{ "", "line-height 1s linear", .{ 10, 20, 30 } },
        // The element around it moves, and carries it.
        .{ "line-height 1s linear", "all 1s linear", .{ 10, 20, 30 } },
        .{ "line-height 1s linear", "all 0.1s linear 5s", .{ 10, 20, 30 } },
        .{ "", "order 1s linear", .{ 30, 30, 30 } },
    }) |case| {
        const outer, const inner, const expected = case;
        for ([_]struct { []const u8, Style.Property }{ .{ "line-height", .line_height }, .{ "letter-spacing", .letter_spacing }, .{ "text-indent", .text_indent }, .{ "text-underline-offset", .text_underline_offset } }) |inherited| {
            const css, const property = inherited;
            errdefer std.debug.print("{s}: {s}, {s}\n", .{ css, outer, inner });
            var buffer: [512]u8 = undefined;
            var transitions: [2][64]u8 = undefined;
            var dial: Dial = .{};
            try dial.init(try std.mem.print(&buffer, ".card {{ {s}: 10px; transition: {s} }} .on {{ {s}: 30px }} .inner {{ text-decoration: underline; text-decoration-skip-ink: none; transition: {s} }}", .{
                css, try transitionOf(&transitions[0], outer, css), css, try transitionOf(&transitions[1], inner, css),
            }));
            defer dial.window.deinit();
            const start = try drawnLine(&dial.window);
            try dial.turn(true);
            for ([_]i96{ 0, 500, 1001 }, expected) |at, length| {
                try dial.step(at);
                switch (property) {
                    .line_height => try expectShown(&dial.window, .named("inner"), property, .{ .length = length }),
                    .letter_spacing => try expectShown(&dial.window, .named("inner"), property, spaced(length, 0)),
                    .text_indent => try expectShown(&dial.window, .named("inner"), property, .{ .text_indent = .{ .length = .pixels(length) } }),
                    // Only the element that sets one keeps it.
                    else => try testing.expectEqual(start.y + length - 10, (try drawnLine(&dial.window)).y),
                }
            }
            try testing.expect(!isMoving(&dial.window));
        }
    }
}

test "a weight, a slant and a width that an element inherits move in its own transition, and go along with those around it (css-transitions-1 §3)" {
    const Shown = struct { Style.Property, [3]Value };
    for ([_][2][]const u8{ .{ "none", "all 1s linear" }, .{ "font 1s linear", "none" }, .{ "font 1s linear", "all 0.1s linear 5s" } }) |transitions| {
        errdefer std.debug.print("{s}, {s}\n", .{ transitions[0], transitions[1] });
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer, ".card {{ transition: {s} }} .on {{ font-weight: 800; font-style: oblique 20deg; font-stretch: 200% }} .inner {{ transition: {s} }}", .{ transitions[0], transitions[1] }));
        defer dial.window.deinit();
        try dial.turn(true);
        for ([_]i96{ 0, 500, 1001 }, 0..) |at, i| {
            try dial.step(at);
            for ([_]Shown{
                .{ .font_weight, .{ weighed(400), weighed(600), weighed(800) } },
                .{ .font_style, .{ slanted(0), slanted(10), slanted(20) } },
                .{ .font_stretch, .{ stretched(100), stretched(150), stretched(200) } },
            }) |shown| try expectShown(&dial.window, .named("inner"), shown[0], shown[1][i]);
        }
        try testing.expect(!isMoving(&dial.window));
    }
}

/// `named`, a transition of `line-height`, as one of `css`.
fn transitionOf(buffer: []u8, named: []const u8, css: []const u8) ![]const u8 {
    if (named.len == 0) return "none";
    const rest = std.mem.cutPrefix(u8, named, "line-height") orelse return named;
    return std.mem.print(buffer, "{s}{s}", .{ css, rest });
}

test "a weight bolder than one that moves takes its step where the weight around it does (css-fonts-4 §2.2.1)" {
    var dial: Dial = .{};
    try dial.init(".card { font-weight: 100; transition: font-weight 1s linear } .on { font-weight: 900 } .inner { font-weight: bolder }");
    defer dial.window.deinit();
    try dial.turn(true);
    for ([_]i96{ 0, 250, 500, 1001 }, [_]f32{ 400, 400, 700, 900 }) |at, weight| {
        try dial.step(at);
        try expectShown(&dial.window, .named("inner"), .font_weight, weighed(weight));
    }
}

test "an easing takes a weight, a slant and a width no further than CSS allows (css-fonts-4 §2.2, §2.3, §2.4)" {
    for ([_]struct { []const u8, Style.Property, []const u8, []const u8, Value }{
        .{ "font-weight", .font_weight, "300", "900", weighed(1000) },
        .{ "font-weight", .font_weight, "900", "300", weighed(1) },
        .{ "font-style", .font_style, "oblique 10deg", "oblique 80deg", slanted(90) },
        .{ "font-style", .font_style, "oblique 10deg", "oblique -80deg", slanted(-90) },
        .{ "font-stretch", .font_stretch, "100%", "200%", stretched(200) },
        .{ "font-stretch", .font_stretch, "100%", "50%", stretched(50) },
    }) |case| {
        const css, const property, const from, const to, const expected = case;
        errdefer std.debug.print("{s} {s}\n", .{ css, to });
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer, ".card {{ {s}: {s}; transition: {s} 1s cubic-bezier(0, 3, 1, 3) }} .on {{ {s}: {s} }}", .{ css, from, css, css, to }));
        defer dial.window.deinit();
        try dial.turn(true);
        try dial.step(500);
        try expectShown(&dial.window, .named("card"), property, expected);
    }
}

test "a line height in em that a transition moves goes to what the end size makes it, beside the size" {
    var dial: Dial = .{};
    try dial.init(".card { font-size: 10px; line-height: 2em; transition: font-size 2s linear, line-height 1s linear } .on { font-size: 20px }");
    defer dial.window.deinit();
    try dial.turn(true);
    try dial.step(500);
    try expectShown(&dial.window, .named("card"), .line_height, .{ .length = 30 });
    try dial.step(1500);
    try expectShown(&dial.window, .named("card"), .line_height, .{ .length = 40 });
}

test "zoom multiplies a line height once, at rest and under way (css-viewport-1 §zoom-property)" {
    var dial: Dial = .{};
    try dial.init(".card { zoom: 2; line-height: 10px; transition: line-height 1s linear } .on { line-height: 30px } .inner { transition: all 1s linear }");
    defer dial.window.deinit();
    for ([_]Tape.Id{ .named("card"), .named("inner") }) |id| try expectShown(&dial.window, id, .line_height, .{ .length = 20 });
    try dial.turn(true);
    try dial.step(500);
    for ([_]Tape.Id{ .named("card"), .named("inner") }) |id| try expectShown(&dial.window, id, .line_height, .{ .length = 40 });
    try dial.step(1001);
    for ([_]Tape.Id{ .named("card"), .named("inner") }) |id| try expectShown(&dial.window, id, .line_height, .{ .length = 60 });
    try testing.expect(!isMoving(&dial.window));
}

test "zoom multiplies the spacings that keyframes take from around the element once (css-viewport-1 §zoom-property)" {
    for ([_]struct { []const u8, []const u8, f32 }{
        .{ "inherit", "", 6 },
        .{ "5px", "", 10 },
        .{ "inherit", "zoom: 3;", 18 },
        .{ "5px", "zoom: 3;", 30 },
    }) |case| {
        const frame, const own, const expected = case;
        errdefer std.debug.print("{s} {s}\n", .{ frame, own });
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer, "@keyframes go {{ from, to {{ letter-spacing: {s}; text-indent: {s} }} }} .card {{ zoom: 2; letter-spacing: 3px; text-indent: 3px }} .inner {{ {s} letter-spacing: 1px; text-indent: 1px; animation: go 1s linear -0.5s paused }}", .{ frame, frame, own }));
        defer dial.window.deinit();
        try expectShown(&dial.window, .named("inner"), .letter_spacing, spaced(expected, 0));
        try expectShown(&dial.window, .named("inner"), .text_indent, .{ .text_indent = .{ .length = .pixels(expected) } });
    }
}

test "of elements with the same rules, each shows the value of its own transition, which ends with its element" {
    var names: []const []const u8 = &.{ "bar", "bar", "bar" };
    var window = try Bars.open(&names, ".bar { order: 0; height: 10px; transition: order 1s linear } .on { order: 10 }");
    defer window.deinit();
    const motions = &window.core.styles.?.custom_motions;
    try testing.expectEqual(3, motions.values.count());
    try Bars.show(&window, &names, &.{ "bar on", "bar", "bar" });
    try stepTo(&window, 500);
    try Bars.show(&window, &names, &.{ "bar on", "bar on", "bar on" });
    try stepTo(&window, 700);
    for ([_]i32{ 7, 2, 2 }, 0..) |order, i| try expectShown(&window, .index(i), .order, .{ .integer = order });
    try testing.expectEqual(3, motions.under_way);
    try Bars.show(&window, &names, &.{"bar on"});
    try testing.expectEqual(1, motions.under_way);
    try testing.expectEqual(1, motions.values.count());
    try window.setSheet(".bar { order: 5 }", null);
    try window.frame();
    try testing.expectEqual(0, motions.under_way);
    try testing.expectEqual(0, motions.values.count());
}

test "each element goes on with its own animations as those of others start and end, and looks at no other's" {
    var names: []const []const u8 = &.{ "both", "grow", "order", "both" };
    var window = try Bars.open(&names,
        \\.both { animation: grow 1s linear, order 1s linear } .grow { animation: grow 1s linear } .order { animation: none, order 1s linear }
        \\@keyframes grow { from { flex-grow: 0 } to { flex-grow: 10 } } @keyframes order { from { order: 0 } to { order: 10 } }
    );
    defer window.deinit();
    const motions = &window.core.styles.?.custom_motions;
    try stepTo(&window, 500);
    try expectMotions(&window, &.{ .{ 5, 5 }, .{ 5, 0 }, .{ 0, 5 }, .{ 5, 5 } }, &.{ 2, 1, 1, 2 });
    try Bars.show(&window, &names, &.{ "grow", "none", "both", "order" });
    try stepTo(&window, 700);
    try expectMotions(&window, &.{ .{ 7, 0 }, .{ 0, 0 }, .{ 2, 7 }, .{ 0, 7 } }, &.{ 1, 0, 2, 1 });
    try Bars.show(&window, &names, &.{ "none", "grow", "both" });
    try stepTo(&window, 800);
    try expectMotions(&window, &.{ .{ 0, 0 }, .{ 1, 0 }, .{ 3, 8 } }, &.{ 0, 1, 2 });
    try Bars.show(&window, &names, &.{"none"});
    try testing.expectEqual(0, motions.animated.items.len);
    try testing.expectEqual(0, motions.chains.count());
}

/// Expects of each bar the `flex-grow` and the `order` that `shown` gives, and as
/// many animations as `counts`, all of them its own.
fn expectMotions(window: *const TestWindow, shown: []const [2]f32, counts: []const u32) !void {
    const motions = &window.core.styles.?.custom_motions;
    var total: usize = 0;
    for (shown, counts, 0..) |values, count, i| {
        try expectShown(window, .index(i), .flex_grow, .{ .length = values[0] });
        try expectShown(window, .index(i), .order, .{ .integer = @intFromFloat(values[1]) });
        const key = window.core.views.items(.tape)[Core.root].nodes.items(.key)[examples.find(window, .index(i))];
        var own = motions.animationsOf(key);
        var found: u32 = 0;
        while (own.next()) |animated| : (found += 1) try testing.expectEqual(key, animated.element);
        try testing.expectEqual(count, found);
        total += found;
    }
    try testing.expectEqual(total, motions.animated.items.len);
}

test "a rule that brings a value, or takes it away, starts its transition, and an element that shows first starts none (css-transitions-1 §starting)" {
    var names: []const []const u8 = &.{"bar"};
    var window = try Bars.open(&names, ".bar { transition: all 1s linear } .on { order: 10 } .gone { display: none }");
    defer window.deinit();
    const motions = &window.core.styles.?.custom_motions;
    // No rule of the element sets a value, so nothing is kept of it.
    try testing.expectEqual(0, motions.values.count());
    try Bars.show(&window, &names, &.{"bar on"});
    try stepTo(&window, 500);
    try expectShown(&window, .index(0), .order, .{ .integer = 5 });
    try Bars.show(&window, &names, &.{"bar"});
    try expectShown(&window, .index(0), .order, .{ .integer = 5 });
    try stepTo(&window, 700);
    try expectShown(&window, .index(0), .order, .{ .integer = 3 });
    try stepTo(&window, 1100);
    try testing.expectEqual(0, motions.values.count());
    try Bars.show(&window, &names, &.{ "bar", "bar on" });
    try expectShown(&window, .index(1), .order, .{ .integer = 10 });
    try Bars.show(&window, &names, &.{ "bar", "bar gone" });
    try Bars.show(&window, &names, &.{ "bar", "bar on" });
    try expectShown(&window, .index(1), .order, .{ .integer = 10 });
    try testing.expect(!isMoving(&window));
}

test "a rule that brings a transition beside a value moves from the value that stood before it (css-transitions-2 §before-change-style)" {
    for (ways) |way| for ([_][]const u8{ "", "display: inline-block;" }) |display| {
        errdefer std.debug.print("{s} {s}\n", .{ way.css, display });
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer, ".card {{ position: relative; {s} {s}: {s} }} .on {{ {s}: {s}; transition: {s} 1s linear }}", .{ display, way.css, way.from, way.css, way.to, way.css }));
        defer dial.window.deinit();
        // As an event pass does before a body that it runs.
        dial.window.core.allowKeep(0);
        try dial.turn(true);
        try dial.step(500);
        try expectShown(&dial.window, .named("card"), way.property, way.half);
    };
}

test "a transition that a custom property names moves a value that none named before" {
    var names: []const []const u8 = &.{"bar"};
    var window = try Bars.open(&names, ".bar { --what: flex-grow; flex-grow: 1; order: 0; transition: var(--what) 1s linear } .late { --what: order } .on { order: 10 }");
    defer window.deinit();
    try Bars.show(&window, &names, &.{"bar late"});
    try Bars.show(&window, &names, &.{"bar late on"});
    try stepTo(&window, 500);
    try expectShown(&window, .index(0), .order, .{ .integer = 5 });
}

test "a transition that a custom property names moves a value that only a body declares" {
    const Growing = struct {
        pub const Props = struct { share: *const f32 };

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            ui.close(ui.open(.{ .id = .named("card"), .classes = examples.classes(&.{"card"}), .flex = .{ .grow = props.share.* } }));
        }
    };
    var share: f32 = 2;
    var window: TestWindow = try .init(testing.allocator, testing.io, Growing, .{ .share = &share }, .{ .sheet = ".card { --what: flex-grow; transition: var(--what) 1s linear }" });
    defer window.deinit();
    try window.frame();
    share = 4;
    window.core.allowKeep(0);
    window.invalidate();
    try window.frame();
    try stepTo(&window, 500);
    try expectShown(&window, .named("card"), .flex_grow, .{ .length = 3 });
}

const still_sheet =
    \\.page { flex-shrink: 1 }
    \\.bar { width: 10px; height: 10px; background: #ff0000 }
    \\.bar:hover { background: #0000ff }
    \\.other { order: 3; z-index: 2; flex-grow: 1; text-decoration: underline 2px }
    \\
;

/// `still_sheet` with values that the bars inherit.
const inheriting_sheet = still_sheet ++
    \\.page { letter-spacing: 1px; text-indent: 2px; text-underline-offset: 3px }
    \\.other { word-spacing: 4px; tab-size: 2 }
    \\
;

/// `inheriting_sheet` with values that flip where a transition allows it.
const flipping_sheet = inheriting_sheet ++
    \\.page { hyphens: auto; font-family: monospace; cursor: pointer }
    \\.other { display: flex; justify-content: center; background-image: none; position: relative }
    \\
;

/// The transitions of every property, that of a sheet that allows no flip and
/// that of one that does.
const all_moves = [_][]const u8{ ".bar { transition: all 1s linear }", ".bar { transition: all 1s linear allow-discrete }" };

/// How many of forty bars of the classes `name` take the style of another in
/// `sheet`, the first time and the next.
fn sharedIn(name: []const u8, sheet: []const u8) ![2]u64 {
    var names: []const []const u8 = &@as([40][]const u8, @splat("bar"));
    names = switch (name.len) {
        3 => names,
        else => &@as([40][]const u8, @splat("bar other")),
    };
    var window = try Bars.open(&names, sheet);
    defer window.deinit();
    const stats = &window.core.styles.?.stats;
    const first = stats.shared;
    window.invalidate();
    try window.frame();
    return .{ first, stats.shared - first };
}

test "`transition: all` that changes no value shares styles as a sheet without it does, and keeps nothing of an element that sets none" {
    inline for (all_moves) |moves| {
        const moving = still_sheet ++ moves;
        for ([_][]const u8{ "bar", "bar other" }) |name| {
            try testing.expectEqual(try sharedIn(name, still_sheet), try sharedIn(name, moving));
            try testing.expectEqual(try sharedIn(name, inheriting_sheet), try sharedIn(name, inheriting_sheet ++ moves));
            try testing.expectEqual(try sharedIn(name, flipping_sheet), try sharedIn(name, flipping_sheet ++ moves));
        }
    }
    var names: []const []const u8 = &.{ "bar", "bar other", "bar" };
    var window = try Bars.open(&names, still_sheet ++ all_moves[0]);
    defer window.deinit();
    const styles = window.core.styles.?;
    try testing.expect(styles.rules.features.contains(.value_motions));
    try testing.expectEqual(1, styles.custom_motions.values.count());
}

test "elements that a transition may move share the room in which a restyle reads their values" {
    var rooms: [2]usize = undefined;
    var list: usize = undefined;
    inline for (&rooms, .{ 1, 100 }) |*room, count| {
        var names: []const []const u8 = &@as([count][]const u8, @splat("bar other"));
        var window = try Bars.open(&names, flipping_sheet ++ all_moves[1]);
        defer window.deinit();
        window.invalidate();
        try window.frame();
        const styles = window.core.styles.?;
        try testing.expectEqual(count, styles.custom_motions.values.count());
        room.* = styles.rare.queryCapacity() + styles.custom_motions.scratch.promote(testing.allocator).queryCapacity();
        list = styles.motions.value_steps.count() * @sizeOf(Value);
    }
    // One list for each element would take that much more.
    try testing.expect(rooms[1] - rooms[0] < 99 * list / 4);
}

test "a warm frame of `transition: all` that changes no value lays out, restyles and allocates nothing" {
    inline for (.{ still_sheet, inheriting_sheet, flipping_sheet }) |sheet| inline for (all_moves) |moves| try expectWarm(sheet ++ moves);
}

/// Checks that frames in which only a color of a sheet with `transition: all`
/// moves cost no more than the color.
fn expectWarm(comptime sheet: []const u8) !void {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var names: []const []const u8 = &.{ "bar", "bar other", "bar" };
    var window: TestWindow = try .init(failing.allocator(), testing.io, Bars, .{ .names = &names }, .{ .sheet = sheet });
    defer window.deinit();
    const core = &window.core;
    const styles = core.styles.?;
    try window.frame();
    // The background of the first moves, and no value.
    try window.dispatch(.{ .pointer_move = .{ .x = 5, .y = 5 } });
    try window.frame();
    for (1..8) |i| {
        const allocations = failing.allocations;
        const before = styles.stats;
        try stepTo(&window, @as(i96, i) * 100);
        try testing.expect(core.stats.records_patched != 0);
        try testing.expectEqual(0, core.stats.views_rendered);
        try testing.expectEqual(0, core.stats.layouts);
        try testing.expectEqual(before, styles.stats);
        if (i > 2) try testing.expectEqual(allocations, failing.allocations);
    }
}

test "a value that a rule gives outright moves beside a custom property and a font size of its element" {
    const sheet =
        \\@property --n { syntax: "<integer>"; inherits: false; initial-value: 0 }
        \\@keyframes counts { to { --n: 100 } }
        \\@keyframes grows { to { font-size: 100px } }
        \\.counts { animation: counts 10s linear }
        \\.grows { font-size: 10px; animation: grows 10s linear }
        \\.a { order: 0; transition: order 1s linear }
        \\.b { order: 100 }
        \\.reads { order: calc(100 + var(--n)) }
    ;
    for ([_][]const u8{ "counts a", "grows a" }, [_][]const u8{ "counts a b", "grows a b" }) |before, after| {
        errdefer std.debug.print("{s}\n", .{after});
        var names: []const []const u8 = &.{before};
        var window = try Bars.open(&names, sheet);
        defer window.deinit();
        try stepTo(&window, 100);
        try Bars.show(&window, &names, &.{after});
        try stepTo(&window, 600);
        try expectShown(&window, .index(0), .order, .{ .integer = 50 });
    }
    // What the custom property moves goes along it.
    var names: []const []const u8 = &.{"counts a reads"};
    var window = try Bars.open(&names, sheet);
    defer window.deinit();
    try stepTo(&window, 1000);
    try expectShown(&window, .index(0), .order, .{ .integer = 110 });
}
