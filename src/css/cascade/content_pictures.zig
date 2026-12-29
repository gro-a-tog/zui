//! The pictures a sheet puts into content: each image of the `content` of
//! `::before`, `::after` and `::marker` (css-content-3 §content-property),
//! and the `list-style-image` of a marker (css-lists-3 §image-markers).
//!
//! `Ui` declares a line in each generated box that may show one, with a box
//! for each picture among texts. The line is a paragraph of its own, or where
//! the generated box is inline, a part of the paragraph around it. A picture is
//! a background layer of its box, so that every image of css-images-4 is one.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Core = @import("../../Window.zig");
const geometry = @import("../../geometry.zig");
const composed_image = @import("../../scene/composed_image.zig");
const layers = @import("../../scene/layers.zig");
const inline_layout = @import("../../layout/inline.zig");
const pictures = @import("../../image.zig");
const classes = @import("../classes.zig");
const position = @import("../../layout/position.zig");
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const Sheet = @import("../Sheet.zig");
const tree = @import("../tree.zig");
const Generated = @import("Generated.zig");
const Style = @import("Style.zig");
const Styles = @import("Styles.zig");
const zooming = @import("zoom.zig");

/// What the picture boxes of one generated box show.
pub const Shown = union(enum) {
    none,
    /// The pictures among these parts, in order.
    parts: Sheet.Range,
    /// The `list-style-image` of a marker.
    marker: *const style.Background,

    /// The picture of the box at `node`, inside the line at `line`, whose
    /// children are an anchor and a text, then a box and a text for each.
    fn at(shown: Shown, generated: *const Generated, line: u32, node: u32) ?*const style.Background {
        const index = (node - line - 3) / 2;
        switch (shown) {
            .none => return null,
            .marker => |picture| return if (index == 0) picture else null,
            .parts => |range| {
                var seen: u32 = 0;
                for (generated.parts.items[range.start..range.end]) |part| {
                    if (part != .picture) continue;
                    if (seen == index) return generated.pictures.values()[part.picture];
                    seen += 1;
                }
                return null;
            },
        }
    }
};

/// The size of an image that is ready to draw.
pub const Extent = union(enum) {
    /// A gradient's, which takes the room it is given.
    open,
    natural: geometry.Size,
};

/// The size `image`, turned as `orientation` says, has in view `row`, or null
/// for one that is loading or gives no picture. Starts a picture that is not
/// loaded, and runs the view again once it arrives.
pub fn extentOf(core: *Core, row: u32, image: style.paint.Image, orientation: ?pictures.Store.Turn) Allocator.Error!?Extent {
    const views = core.views.slice();
    const look: style.Images = .{ .turn = orientation orelse .from_image };
    try layers.waitForPicture(&core.scene, core.gpa, core.io, core.wake, &views.items(.tape)[row], image, look.turn, views.items(.key)[row]);
    // Finding an image reads no atlas.
    _, const found = composed_image.find(.{ .target = &core.scene, .atlas = undefined, .decor = &.{ .node = 0, .shadow = null, .gradient = null, .opacity = 1, .effect = .{ .images = &look } } }, image) orelse return null;
    return if (found.size()) |size| .{ .natural = size } else .open;
}

/// `picture`, which stands in place of an element, as `look` fits and places it
/// in the element's content box (css-images-3 §5.5), in `placed` where a math
/// function places it. `scale-down` contains it.
pub fn fitted(picture: *const style.Background, look: *const Style.MoreLayers, placed: *style.paint.ComposedImage) style.Background {
    var layer = picture.*;
    if (look.object_fit) |fit| switch (fit) {
        .fill => {},
        .contain, .scale_down => layer.size = .contain,
        .cover => layer.size = .cover,
        .none => layer.size = .auto,
    };
    classes.placeAt(&layer, placed, look.object_position orelse .center);
    return layer;
}

/// The style of the box `element` inside a generated box that shows `shown`,
/// which declared `declared`: that of the line, or of a picture, which is as
/// large as its image at the zoom around it, drawn as `look` says, and hidden
/// while it has none to show.
pub fn styleOf(styles: *Styles, core: *Core, element: tree.Element, shown: Shown, declared: *const Style, look: *const Style.MoreLayers) Allocator.Error!Style {
    const arena = styles.rare.allocator();
    var computed = declared.*;
    computed.display = .none;
    const tape = &core.views.items(.tape)[element.view];
    const nodes = tape.nodes.slice();
    const up = nodes.items(.parent)[element.node];
    if (tree.isGenerated(nodes, up)) {
        const is_inline = isInLines(tape, element.node);
        if (shown != .none) computed.display = if (is_inline) .contents else .block;
        // An inline box that no paragraph holds lays out as a flex container,
        // whose line takes the width that is left.
        computed.flex_shrink = 1;
        try setParagraph(core.gpa, tape, element.node, shown != .none and !is_inline);
        return computed;
    }
    const picture = shown.at(&styles.generated, up, element.node) orelse return computed;
    const zoom = if (styles.rules.has_zoom) zooming.insideOf(styles, core, element) else 1;
    switch (try extentOf(core, element.view, picture.image, look.image_orientation) orelse return computed) {
        .natural => |size| {
            computed.width = .{ .fixed = size.w * zoom };
            computed.height = .{ .fixed = size.h * zoom };
        },
        .open => {
            computed.width = .{ .percent = 1 };
            computed.height = .{ .percent = 1 };
        },
    }
    computed.display = .inline_block;
    // As far from the item's content as browsers put it.
    if (shown == .marker) computed.margin_right = .{ .fixed = 7 * zoom };
    var drawn = computed.rare(.layers).*;
    drawn.backgrounds = picture[0..1];
    try computed.setRare(arena, .layers, drawn);
    try computed.setRare(arena, .more_layers, look.*);
    return computed;
}

/// Whether the line at `n` of `tape`, inside a generated box, is among the
/// lines of a paragraph that holds the generated box as inline content.
fn isInLines(tape: *const Tape, n: u32) bool {
    const parents = tape.nodes.items(.parent);
    var at = n;
    while (parents[at] != at) {
        at = parents[at];
        if (paragraphOf(tape, at) != null) return true;
        switch (inline_layout.levelOf(tape, at)) {
            .atomic, .block, .hidden => return false,
            .box, .ruby, .none => {},
        }
        if (inline_layout.floatOf(tape, at) != .none or inline_layout.isOutOfFlow(tape, at)) return false;
        const display = position.rareLayoutOf(tape, at).display;
        if (display != .contents and !display.isInlineBox() and display.isTablePart()) return false;
    }
    return false;
}

/// The index of the paragraph at element `n` of `tape` in
/// `Tape.declaredParagraphs`, or null.
fn paragraphOf(tape: *const Tape, n: u32) ?u32 {
    const paragraphs = tape.paragraphScratch() orelse return null;
    return paragraphs.paragraphOfNode(n);
}

/// Makes the line at `node` of `tape` a paragraph of its own, or none.
fn setParagraph(gpa: Allocator, tape: *Tape, node: u32, is_paragraph: bool) Allocator.Error!void {
    const nodes = tape.nodes.slice();
    const anchor = nodes.items(.payload)[node + 1];
    const run = &tape.texts.items[anchor];
    run.len = 0;
    run.max_lines = if (is_paragraph) Tape.paragraph_lines else 0;
    const found = paragraphOf(tape, node);
    if (is_paragraph == (found != null)) return;
    if (found) |at| {
        _ = tape.paragraphScratch().?.declared.orderedRemove(at);
        return;
    }
    try tape.appendParagraph(gpa, nodes.items(.parent), .{ .node = node, .key = nodes.items(.key)[node], .anchor = anchor, .text_align = .start, .is_anonymous = true });
    const paragraphs = tape.paragraphScratch().?;
    paragraphs.has_early_anchors = true;
    const declared = paragraphs.declared.items;
    var at = declared.len - 1;
    while (at > 0 and declared[at - 1].node > node) : (at -= 1) std.mem.swap(Tape.Paragraph, &declared[at], &declared[at - 1]);
}

/// Whether the generated box at `node` of `nodes` has a line for pictures.
pub fn hasBoxes(nodes: std.MultiArrayList(Tape.Element).Slice, node: u32) bool {
    return nodes.items(.end)[node] > node + 2;
}

const testing = std.testing;
const examples = @import("examples.zig");
const Harness = @import("../../testing/Harness.zig");
const TestWindow = @import("../../testing.zig").Window;
const Ui = @import("../../Ui.zig");

/// A picture two pixels wide and high.
const dot = "url(data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAEUlEQVR4nGMQaDD4D8IMMAYAOfQG/UzXkzcAAAAASUVORK5CYII=)";

/// The texts and the pictures of the box `which` of the element named `id`, in
/// order, each picture as its size.
fn shownBy(window: *const TestWindow, id: Tape.Id, which: Tape.Generated, buffer: []u8) []const u8 {
    const core = &window.core;
    const tape = &core.views.items(.tape)[Core.root];
    const nodes = tape.nodes.slice();
    const box = Tape.generatedBoxes(nodes, examples.find(window, id))[@backingInt(which)].?;
    var w: std.Io.Writer = .fixed(buffer);
    for (box + 1..nodes.items(.end)[box]) |i| {
        const node: u32 = @intCast(i);
        switch (nodes.items(.kind)[node]) {
            .text => w.writeAll(tape.textBytes(tape.texts.items[nodes.items(.payload)[node]])) catch unreachable,
            else => if (position.rareLayoutOf(tape, node).display == .inline_block) {
                const rect = nodes.items(.rect)[node];
                w.print("[{d}x{d}]", .{ rect.w, rect.h }) catch unreachable;
            },
        }
    }
    return w.buffered();
}

test "an image of content is a picture of its own size among the strings, and a counter counts around it (css-content-3 §content-property)" {
    var buffer: [128]u8 = undefined;
    const root: examples.Element = .{ .children = &.{
        .{ .box = .{ .id = .named("a"), .classes = examples.classes(&.{"a"}) }, .text = "x" },
        .{ .box = .{ .id = .named("b"), .classes = examples.classes(&.{"b"}) }, .text = "x" },
        .{ .box = .{ .id = .named("c"), .classes = examples.classes(&.{"c"}) }, .text = "x" },
    } };
    var window = try examples.open(&root,
        \\:root { counter-reset: n }
        \\.a::before { content: "<" 
    ++ dot ++
        \\ ">" 
    ++ dot ++
        \\ }
        \\.b::after { counter-increment: n; content: counter(n) 
    ++ dot ++
        \\ counter(n) "." }
        \\.c::before { content: url(missing.png) "alone" }
        \\.b:hover::after { content: "text" }
    );
    defer window.deinit();
    try testing.expectEqualStrings("<[2x2]>[2x2]", shownBy(&window, .named("a"), .before, &buffer));
    try testing.expectEqualStrings("1[2x2]1.", shownBy(&window, .named("b"), .after, &buffer));
    // A picture that does not load leaves its place empty.
    try testing.expectEqualStrings("alone", shownBy(&window, .named("c"), .before, &buffer));
}

test "the pictures of a generated box stand on one line with its strings, whatever its display (css-content-3 §content-property)" {
    const root: examples.Element = .{ .children = &.{
        .{ .box = .{ .id = .named("block"), .classes = examples.classes(&.{ "box", "block" }) } },
        .{ .box = .{ .id = .named("table"), .classes = examples.classes(&.{ "box", "table" }) } },
        .{ .box = .{ .id = .named("inline"), .classes = examples.classes(&.{"box"}) } },
    } };
    var window = try examples.open(&root,
        \\.box { display: block; font-size: 10px; line-height: 12px }
        \\.box::before { content: "a" 
    ++ dot ++
        \\ "b" }
        \\.block::before { display: block }
        \\.table::before { display: table }
    );
    defer window.deinit();
    const nodes = window.core.views.items(.tape)[Core.root].nodes.slice();
    for ([_]Tape.Id{ .named("block"), .named("table"), .named("inline") }) |id| {
        try testing.expectEqual(12, nodes.items(.rect)[examples.find(&window, id)].h);
    }
}

test "a generated box with a picture gives a row the baseline of its line, whatever its display (css-align-3 §9.1)" {
    const root: examples.Element = .{ .children = &.{
        .{ .box = .{ .id = .named("row"), .classes = examples.classes(&.{"row"}) }, .children = &.{
            .{ .box = .{ .id = .named("item"), .classes = examples.classes(&.{"item"}) }, .text = "x" },
        } },
    } };
    var block: f32 = 0;
    inline for (.{ "display: block;", "", "display: inline;", "display: flex; flex-direction: row;", "display: flex; flex-direction: column-reverse;" }) |display| {
        var window = try examples.open(&root, ".row { display: flex; flex-direction: row; align-items: baseline; font-size: 40px } .item { display: block; font-size: 10px } .row::before { " ++ display ++ " content: \"a\" " ++ dot ++ " }");
        defer window.deinit();
        const top = examples.rect(&window, .named("item")).y;
        if (block == 0) block = top;
        try testing.expect(top > 0);
        try testing.expectEqual(block, top);
    }
}

test "list-style-image is the marker, and list-style-type where the image does not load (css-lists-3 §3.2)" {
    var buffer: [128]u8 = undefined;
    const root: examples.Element = .{ .children = &.{
        .{ .box = .{ .id = .named("a"), .classes = examples.classes(&.{ "item", "dot" }) }, .text = "x" },
        .{ .box = .{ .id = .named("b"), .classes = examples.classes(&.{ "item", "missing" }) }, .text = "x" },
        .{ .box = .{ .id = .named("c"), .classes = examples.classes(&.{ "item", "dot", "own" }) }, .text = "x" },
        .{ .box = .{ .id = .named("outer"), .classes = examples.classes(&.{ "inline", "dot" }) }, .children = &.{
            .{ .box = .{ .id = .named("d"), .classes = examples.classes(&.{"item"}) } },
        } },
    } };
    var window = try examples.open(&root,
        \\:root { counter-reset: list-item }
        \\.item { display: list-item; list-style-type: decimal }
        \\.inline { display: inline }
        \\.dot { list-style-image: 
    ++ dot ++
        \\ }
        \\.missing { list-style: url(missing.png) }
        \\.own::marker { content: "own" }
    );
    defer window.deinit();
    try testing.expectEqualStrings("[2x2]", shownBy(&window, .named("a"), .marker, &buffer));
    try testing.expectEqualStrings("\u{2022} ", shownBy(&window, .named("b"), .marker, &buffer));
    try testing.expectEqualStrings("own", shownBy(&window, .named("c"), .marker, &buffer));
    try testing.expectEqualStrings("[2x2]", shownBy(&window, .named("d"), .marker, &buffer));
}

test "a marker with a picture keeps the space at its end, unless it says otherwise (css-lists-3 §ua-stylesheet)" {
    const root: examples.Element = .{ .children = &.{
        .{ .box = .{ .id = .named("tight"), .classes = examples.classes(&.{ "item", "tight" }) }, .text = "x" },
        .{ .box = .{ .id = .named("spaced"), .classes = examples.classes(&.{ "item", "spaced" }) }, .text = "x" },
        .{ .box = .{ .id = .named("normal"), .classes = examples.classes(&.{ "item", "spaced", "normal" }) }, .text = "x" },
    } };
    var window = try examples.open(&root,
        \\.item { display: list-item; font-size: 16px }
        \\.tight::marker { content: 
    ++ dot ++
        \\ }
        \\.spaced::marker { content: 
    ++ dot ++
        \\ " " }
        \\.normal::marker { white-space: normal }
    );
    defer window.deinit();
    const nodes = window.core.views.items(.tape)[Core.root].nodes.slice();
    var widths: [3]f32 = undefined;
    for (&widths, [_]Tape.Id{ .named("tight"), .named("spaced"), .named("normal") }) |*width, id| {
        const box = Tape.generatedBoxes(nodes, examples.find(&window, id))[@backingInt(Tape.Generated.marker)].?;
        width.* = nodes.items(.rect)[box].w;
    }
    try testing.expectEqual([3]f32{ 2, 10, 2 }, widths);
}

const Broken = struct {
    pub const Props = struct {};

    pub fn render(_: *Broken, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .display = .block });
        defer ui.close(root);
        const lines = ui.openParagraph(.{ .display = .block }, .{});
        defer ui.closeParagraph(lines);
        const around = ui.open(.{ .display = .@"inline", .classes = examples.classes(&.{"dot"}) });
        defer ui.close(around);
        const item = ui.open(.{ .classes = examples.classes(&.{"item"}) });
        ui.close(item);
    }
};

test "the picture of a list item that breaks a line is laid out with its marker (css-lists-3 §3.2)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Broken, .{}, .{ .sheet =
        \\.item { display: list-item }
        \\.dot { list-style-image: 
    ++ dot ++
        \\ }
    });
    defer window.deinit();
    try window.frame();
}

/// The layers that paint in the element `id` of a window of any backend, the
/// first on top.
fn layersOf(window: anytype, id: Tape.Id) []const style.Background {
    const tape = &window.core.views.items(.tape)[Core.root];
    const found = tape.decorOf(examples.find(window, id)) orelse return &.{};
    return tape.decors.items[found].effect.backgrounds;
}

/// The size layout gave the element `id` of a window of any backend.
fn sizeOf(window: anytype, id: Tape.Id) geometry.Size {
    const rect = window.core.views.items(.tape)[Core.root].nodes.items(.rect)[examples.find(window, id)];
    return .{ .w = rect.w, .h = rect.h };
}

test "an element whose content is one image is a picture as large as it, with nothing inside, over its own background (css-content-3 §content-property)" {
    const inside: []const examples.Element = &.{.{ .box = .{ .width = .{ .fixed = 50 }, .height = .{ .fixed = 50 } } }};
    const root: examples.Element = .{ .children = &.{
        .{ .box = .{ .id = .named("alone"), .classes = examples.classes(&.{"dot"}) }, .children = inside },
        .{ .box = .{ .id = .named("wide"), .classes = examples.classes(&.{ "dot", "wide" }) }, .children = inside },
        .{ .box = .{ .id = .named("gradient"), .classes = examples.classes(&.{"gradient"}) }, .children = inside },
        .{ .box = .{ .id = .named("string"), .classes = examples.classes(&.{"string"}) }, .children = inside },
        .{ .box = .{ .id = .named("missing"), .classes = examples.classes(&.{"missing"}) }, .children = inside },
    } };
    var window = try examples.open(&root,
        \\.dot { content: 
    ++ dot ++
        \\ }
        \\.wide { width: 20px; object-fit: none; object-position: right 3px top 0; background: linear-gradient(red, blue) }
        \\.gradient { content: linear-gradient(red, blue) }
        \\.string { content: "text" }
        \\.missing { content: url(missing.png) }
    );
    defer window.deinit();
    try testing.expectEqual(geometry.Size{ .w = 2, .h = 2 }, sizeOf(&window, .named("alone")));
    try testing.expectEqual(geometry.Size{ .w = 20, .h = 20 }, sizeOf(&window, .named("wide")));
    // The default size of an image that has none (css-images-3 §4.3).
    try testing.expectEqual(geometry.Size{ .w = 300, .h = 150 }, sizeOf(&window, .named("gradient")));
    // A layer with no image, whose clip is the color's.
    const alone = layersOf(&window, .named("alone"));
    try testing.expectEqual(2, alone.len);
    try testing.expect(alone[1].image == .none);
    try testing.expectEqual(.border_box, alone[1].clip);
    const wide = layersOf(&window, .named("wide"));
    try testing.expectEqual(2, wide.len);
    try testing.expect(wide[0].image == .url);
    try testing.expectEqual(style.paint.LayerSize.auto, wide[0].size);
    try testing.expectEqual(style.Distance{ .px = -3, .percent = 1 }, wide[0].position.x);
    try testing.expect(wide[1].image != .url);
    // A string replaces nothing, and neither does an image that does not load.
    for ([_]Tape.Id{ .named("string"), .named("missing") }) |id| {
        try testing.expectEqual(50, sizeOf(&window, id).h);
        try testing.expectEqual(0, layersOf(&window, id).len);
    }
}

test "the pictures of content turn and scale as the elements around them say (css-images-3 §5.6 and §6.1)" {
    const root: examples.Element = .{ .box = .{ .classes = examples.classes(&.{"around"}) }, .children = &.{
        .{ .box = .{ .id = .named("element"), .classes = examples.classes(&.{"element"}) } },
        .{ .box = .{ .id = .named("own"), .classes = examples.classes(&.{ "element", "own" }) } },
    } };
    var window = try examples.open(&root,
        \\.around { image-rendering: pixelated; image-orientation: none }
        \\.element { content: 
    ++ dot ++
        \\ }
        \\.own { image-rendering: auto }
    );
    defer window.deinit();
    const tape = &window.core.views.items(.tape)[Core.root];
    const element = tape.decors.items[tape.decorOf(examples.find(&window, .named("element"))).?].effect.images.?;
    try testing.expectEqual(.pixelated, element.rendering);
    try testing.expectEqual(.none, element.turn);
    const own = tape.decors.items[tape.decorOf(examples.find(&window, .named("own"))).?].effect.images.?;
    try testing.expectEqual(.auto, own.rendering);
}

test "zoom multiplies the size of a picture in content and of one that replaces an element" {
    const root: examples.Element = .{ .box = .{ .classes = examples.classes(&.{"around"}) }, .children = &.{
        .{ .box = .{ .id = .named("before"), .classes = examples.classes(&.{"before"}) } },
        .{ .box = .{ .id = .named("element"), .classes = examples.classes(&.{"element"}) } },
        .{ .box = .{ .id = .named("open"), .classes = examples.classes(&.{"open"}) } },
    } };
    var window = try examples.open(&root,
        \\.around { zoom: 2; display: block }
        \\.before { zoom: 3 }
        \\.before::before { content: 
    ++ dot ++
        \\ }
        \\.element { content: 
    ++ dot ++
        \\ }
        \\.open { content: linear-gradient(red, blue) }
    );
    defer window.deinit();
    var buffer: [64]u8 = undefined;
    try testing.expectEqualStrings("[12x12]", shownBy(&window, .named("before"), .before, &buffer));
    try testing.expectEqual(geometry.Size{ .w = 4, .h = 4 }, sizeOf(&window, .named("element")));
    try testing.expectEqual(geometry.Size{ .w = 600, .h = 300 }, sizeOf(&window, .named("open")));
}

const Pointed = struct {
    pub const Props = struct {};

    pub fn render(_: *Pointed, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .display = .block });
        defer ui.close(root);
        const box = ui.open(.{ .id = .named("box"), .classes = examples.classes(&.{"box"}), .display = .block, .clickable = true });
        defer ui.close(box);
        const inside = ui.open(.{ .width = .{ .fixed = 50 }, .height = .{ .fixed = 50 } });
        ui.close(inside);
    }
};

test "a picture that a hover puts in place of an element comes and goes with no body run (css-content-3 §content-property)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Pointed, .{}, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.box { width: 40px }
        \\.box:hover { content: linear-gradient(red, blue) }
    });
    const window = driver.window;
    try testing.expectEqual(50, sizeOf(window, .named("box")).h);
    try driver.moveTo(.{ .x = 20, .y = 10 });
    try harness.advance(.zero);
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    try testing.expectEqual(150, sizeOf(window, .named("box")).h);
    try testing.expectEqual(2, layersOf(window, .named("box")).len);
    try driver.moveTo(.{ .x = 300, .y = 200 });
    try harness.advance(.zero);
    try testing.expectEqual(50, sizeOf(window, .named("box")).h);
    try testing.expectEqual(0, layersOf(window, .named("box")).len);
}
