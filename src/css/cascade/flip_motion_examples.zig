//! Tests of the motions of values that have none between two, which show one
//! and then the other (web-animations-1 §discrete).

const std = @import("std");
const testing = std.testing;
const style = @import("../../style.zig");
const text = @import("../../text.zig");
const deep = @import("../../style/deep.zig");
const image = @import("../../image.zig");
const text_decoration = @import("../../scene/text_decoration.zig");
const Core = @import("../../Window.zig");
const TestWindow = @import("../../testing.zig").Window;
const Harness = @import("../../testing.zig").Harness;
const Tape = @import("../../Tape.zig");
const Ui = @import("../../Ui.zig");
const classes = @import("../classes.zig");
const Motions = @import("../Motions.zig");
const examples = @import("examples.zig");
const Style = @import("Style.zig");
const Dial = @import("font_size_examples.zig").Dial;
const stepTo = @import("font_size_examples.zig").stepTo;

/// What the card shows of the properties that flip.
const Shown = struct {
    display: classes.Display,
    gradient: ?style.Gradient = null,
    layers: []const style.Background = &.{},
    masks: []const style.Background = &.{},
    /// What the layout reads of it.
    style: Style,
    columns: Style.Columns = .{},
    lines: ?style.TextDecoration = null,
    anchoring: Style.Anchoring = .{},
    /// What the texts inside it and inside the element in it take.
    texts: [2]style.TextSpacing = undefined,
    families: [2]text.Family = undefined,

    fn of(window: *const TestWindow, arena: std.mem.Allocator) !Shown {
        const tape = &window.core.views.items(.tape)[Core.root];
        const node = examples.find(window, .named("card"));
        const computed = examples.computed(window, .named("card"));
        var shown: Shown = .{ .display = computed.display, .style = try deep.dupe(arena, computed) };
        for (&shown.texts, &shown.families, [_]Tape.Id{ .named("card"), .named("inner") }) |*texts, *family, id| {
            const group = examples.inherited(window, id);
            texts.* = try deep.dupe(arena, window.core.groups.spacingOf(group.spacing));
            family.* = group.font.family;
        }
        if (Style.Records.of(tape, node).lengths) |lengths| shown.columns = .of(&lengths.columns);
        // Read by one with columns alone.
        shown.columns.column_em = 0;
        // Those of a side that gets a style move by themselves.
        shown.style.border_widths = .{};
        if (tape.anchors()) |declared| if (declared.find(node)) |entry| {
            shown.anchoring = try deep.dupe(arena, entry.properties);
        };
        const decor = &tape.decors.items[tape.decorOf(node) orelse return shown];
        if (text_decoration.Declared.get(tape, tape.decorOf(node).?)) |entry| shown.lines = entry.declared;
        shown.gradient = decor.gradient;
        shown.layers = try deep.dupe(arena, decor.effect.backgrounds);
        if (decor.effect.images) |images| shown.masks = try deep.dupe(arena, images.mask);
        return shown;
    }
};

const Flip = struct { css: []const u8, from: []const u8, to: []const u8 };

const flips = [_]Flip{
    .{ .css = "background-image", .from = "linear-gradient(red, blue)", .to = "linear-gradient(90deg, lime, blue)" },
    .{ .css = "background-image", .from = "linear-gradient(red, blue)", .to = "none" },
    .{ .css = "background-image", .from = "none", .to = "radial-gradient(red, blue)" },
    .{ .css = "background-image", .from = "radial-gradient(red, blue), none", .to = "conic-gradient(red, blue), radial-gradient(red, blue)" },
    .{ .css = "background-image", .from = "radial-gradient(red, blue)", .to = "radial-gradient(red, blue), none" },
    .{ .css = "background-image", .from = "radial-gradient(red, blue)", .to = "linear-gradient(red, blue)" },
    .{ .css = "background-image", .from = "radial-gradient(red, blue), conic-gradient(red, blue)", .to = "conic-gradient(red, blue)" },
    .{ .css = "background", .from = "radial-gradient(red, blue)", .to = "conic-gradient(red, blue)" },
    .{ .css = "mask-image", .from = "none", .to = "radial-gradient(red, transparent)" },
    .{ .css = "mask-image", .from = "radial-gradient(red, transparent), none", .to = "conic-gradient(red, blue), radial-gradient(red, blue)" },
    .{ .css = "mask-image", .from = "linear-gradient(red, transparent)", .to = "radial-gradient(red, transparent)" },
    .{ .css = "mask", .from = "radial-gradient(red, transparent)", .to = "none" },
    .{ .css = "display", .from = "block", .to = "grid" },
    .{ .css = "display", .from = "flex", .to = "inline-block" },
    .{ .css = "float", .from = "left", .to = "right" },
    .{ .css = "clear", .from = "none", .to = "both" },
    .{ .css = "position", .from = "static", .to = "absolute" },
    .{ .css = "position", .from = "sticky", .to = "relative" },
    .{ .css = "box-sizing", .from = "content-box", .to = "border-box" },
    .{ .css = "overflow", .from = "hidden", .to = "visible" },
    .{ .css = "overflow", .from = "clip", .to = "scroll" },
    .{ .css = "overflow-x", .from = "auto", .to = "hidden" },
    .{ .css = "table-layout", .from = "auto", .to = "fixed" },
    .{ .css = "column-fill", .from = "balance", .to = "auto" },
    .{ .css = "column-wrap", .from = "wrap", .to = "nowrap" },
    .{ .css = "column-span", .from = "none", .to = "all" },
    .{ .css = "break-before", .from = "auto", .to = "column" },
    .{ .css = "break-after", .from = "avoid", .to = "column" },
    .{ .css = "break-inside", .from = "auto", .to = "avoid" },
    .{ .css = "display: flex; flex-direction", .from = "row", .to = "column-reverse" },
    .{ .css = "display: flex; flex-wrap", .from = "wrap", .to = "wrap-reverse" },
    .{ .css = "display: flex; justify-content", .from = "start", .to = "space-between" },
    .{ .css = "display: flex; align-items", .from = "center", .to = "end" },
    .{ .css = "display: flex; align-content", .from = "center", .to = "end" },
    .{ .css = "align-self", .from = "auto", .to = "center" },
    .{ .css = "display: grid; justify-content", .from = "start", .to = "space-around" },
    .{ .css = "display: grid; place-items", .from = "start", .to = "center" },
    .{ .css = "display: grid; align-content", .from = "center", .to = "stretch" },
    .{ .css = "justify-self", .from = "auto", .to = "end" },
    .{ .css = "border: 3px solid red; border-style", .from = "none", .to = "dotted" },
    .{ .css = "border: 3px solid red; border-style", .from = "double", .to = "dashed" },
    .{ .css = "border: 3px solid red; border-style", .from = "solid", .to = "none" },
    .{ .css = "background: radial-gradient(red, blue); background-repeat", .from = "repeat", .to = "round" },
    .{ .css = "background: radial-gradient(red, blue), conic-gradient(red, blue); background-repeat", .from = "no-repeat, space", .to = "round" },
    .{ .css = "background: none, radial-gradient(red, blue), conic-gradient(red, blue); background-clip", .from = "text, content-box, padding-box", .to = "border-box" },
    .{ .css = "background-color: red; background-clip", .from = "border-box", .to = "content-box" },
    .{ .css = "background: radial-gradient(red, blue); background-origin", .from = "content-box", .to = "border-box" },
    .{ .css = "background: radial-gradient(red, blue); background-attachment", .from = "scroll", .to = "fixed" },
    .{ .css = "background: radial-gradient(red, blue); background-blend-mode", .from = "multiply", .to = "screen" },
    .{ .css = "mask: radial-gradient(red, transparent); mask-repeat", .from = "repeat-x", .to = "space" },
    .{ .css = "mask: radial-gradient(red, transparent); mask-clip", .from = "border-box", .to = "content-box" },
    .{ .css = "mask: radial-gradient(red, transparent); mask-origin", .from = "content-box", .to = "border-box" },
    .{ .css = "mask: radial-gradient(red, transparent); mask-mode", .from = "alpha", .to = "luminance" },
    .{ .css = "mask: radial-gradient(red, transparent), conic-gradient(red, transparent); mask-composite", .from = "add", .to = "intersect" },
    .{ .css = "mix-blend-mode", .from = "normal", .to = "multiply" },
    .{ .css = "isolation", .from = "auto", .to = "isolate" },
    .{ .css = "backface-visibility", .from = "visible", .to = "hidden" },
    .{ .css = "transform-style", .from = "preserve-3d", .to = "flat" },
    .{ .css = "perspective: 100px; transform-box", .from = "border-box", .to = "content-box" },
    .{ .css = "text-decoration-color: red; text-decoration-line", .from = "none", .to = "underline" },
    .{ .css = "text-decoration: underline red; text-decoration-style", .from = "solid", .to = "wavy" },
    .{ .css = "white-space-collapse", .from = "collapse", .to = "preserve" },
    .{ .css = "white-space", .from = "nowrap", .to = "pre-wrap" },
    .{ .css = "text-wrap-style", .from = "auto", .to = "balance" },
    .{ .css = "overflow-wrap", .from = "normal", .to = "anywhere" },
    .{ .css = "word-break", .from = "normal", .to = "break-all" },
    .{ .css = "line-break", .from = "auto", .to = "loose" },
    .{ .css = "hyphens", .from = "manual", .to = "none" },
    .{ .css = "text-align-last", .from = "auto", .to = "center" },
    .{ .css = "text-justify", .from = "auto", .to = "inter-character" },
    .{ .css = "text-transform", .from = "none", .to = "uppercase" },
    .{ .css = "hanging-punctuation", .from = "none", .to = "first" },
    .{ .css = "text-autospace", .from = "normal", .to = "no-autospace" },
    .{ .css = "ruby-position", .from = "over", .to = "under" },
    .{ .css = "ruby-align", .from = "space-around", .to = "center" },
    .{ .css = "ruby-overhang", .from = "auto", .to = "none" },
    .{ .css = "dominant-baseline", .from = "auto", .to = "hanging" },
    .{ .css = "text-box-edge", .from = "text", .to = "cap alphabetic" },
    .{ .css = "text-emphasis-style", .from = "none", .to = "open circle" },
    .{ .css = "text-emphasis-style", .from = "'x'", .to = "'y'" },
    .{ .css = "text-emphasis-position", .from = "over right", .to = "under left" },
    .{ .css = "text-emphasis-skip", .from = "spaces", .to = "narrow" },
    .{ .css = "text-decoration: underline red; text-underline-position", .from = "auto", .to = "under" },
    .{ .css = "text-decoration: underline red; text-decoration-skip-ink", .from = "auto", .to = "none" },
    .{ .css = "font-family", .from = "serif", .to = "monospace" },
    .{ .css = "font-feature-settings", .from = "normal", .to = "'kern' 0" },
    .{ .css = "font-variant-ligatures", .from = "normal", .to = "no-contextual" },
    .{ .css = "font-variant-caps", .from = "normal", .to = "small-caps" },
    .{ .css = "font-variant-numeric", .from = "normal", .to = "tabular-nums ordinal" },
    .{ .css = "font-variant-east-asian", .from = "normal", .to = "jis78 ruby" },
    .{ .css = "font-variant-position", .from = "normal", .to = "sub" },
    .{ .css = "font-variant-emoji", .from = "normal", .to = "text" },
    .{ .css = "font-variant-alternates", .from = "normal", .to = "historical-forms" },
    .{ .css = "font-kerning", .from = "auto", .to = "none" },
    .{ .css = "font-synthesis", .from = "weight", .to = "none" },
    .{ .css = "font-synthesis-style", .from = "auto", .to = "none" },
    .{ .css = "font-synthesis-position", .from = "auto", .to = "none" },
    .{ .css = "font-synthesis-small-caps", .from = "auto", .to = "none" },
    .{ .css = "font-language-override", .from = "normal", .to = "'SRB '" },
    .{ .css = "border-collapse", .from = "separate", .to = "collapse" },
    .{ .css = "caption-side", .from = "top", .to = "bottom" },
    .{ .css = "empty-cells", .from = "show", .to = "hide" },
    .{ .css = "cursor", .from = "auto", .to = "pointer" },
    .{ .css = "display: inline-block; alignment-baseline", .from = "baseline", .to = "middle" },
    .{ .css = "display: inline-block; baseline-source", .from = "auto", .to = "last" },
    .{ .css = "background-image: conic-gradient(red, blue); image-rendering", .from = "auto", .to = "pixelated" },
    .{ .css = "background-image: conic-gradient(red, blue); image-orientation", .from = "from-image", .to = "none" },
    .{ .css = "anchor-name", .from = "none", .to = "--foo" },
    .{ .css = "anchor-name", .from = "--foo, --bar", .to = "--bar" },
    .{ .css = "anchor-scope", .from = "--foo", .to = "all" },
    .{ .css = "position-anchor", .from = "--foo", .to = "--bar" },
    .{ .css = "position: absolute; position-area", .from = "none", .to = "span-all left" },
    .{ .css = "position-try-fallbacks", .from = "none", .to = "flip-block" },
    .{ .css = "position: absolute; position-try-fallbacks", .from = "--foo, flip-inline", .to = "--bar" },
    .{ .css = "position-try-order", .from = "normal", .to = "most-width" },
    .{ .css = "position: absolute; position-area: center; align-self", .from = "anchor-center", .to = "start" },
    .{ .css = "position: absolute; position-area: center; position-visibility", .from = "always", .to = "no-overflow" },
    .{ .css = "overflow: clip; overflow-clip-margin", .from = "content-box", .to = "20px" },
};

/// How a value of the card goes to another.
const Way = enum {
    /// By a transition that the card has from the start.
    transition,
    /// By one that comes with the change, for which nothing kept the value before.
    late_transition,
    /// By a transition that has no `allow-discrete`.
    plain_transition,
    keyframes,
    /// By keyframes that set what no rule does.
    keyframes_alone,
};

test "a value flips half way through keyframes and through a transition that allows it, and at once in another (css-transitions-2 §transition-behavior)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    for (flips) |flip| for (std.enums.values(Way)) |way| for ([_]?i96{ null, 400, 600, 1100 }) |time| {
        if (way == .keyframes_alone and time != 600) continue;
        errdefer std.debug.print("{s}: {s} to {s}, {t} at {?d}\n", .{ flip.css, flip.from, flip.to, way, time });
        var ends: [2]Shown = undefined;
        for (&ends, [_][]const u8{ flip.from, flip.to }) |*end, value| {
            var buffer: [512]u8 = undefined;
            var dial: Dial = .{};
            try dial.init(try std.mem.print(&buffer, ".card {{ {s}: {s} }}", .{ flip.css, value }));
            defer dial.window.deinit();
            end.* = try .of(&dial.window, arena.allocator());
        }
        var buffer: [1024]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer, "@keyframes go {{ from {{ {[css]s}: {[from]s} }} to {{ {[css]s}: {[to]s} }} }} .card {{ {[own]s}: {[from]s}; {[always]s} }} .on {{ {[own]s}: {[end]s}; {[on]s} }}", .{
            .css = flip.css,
            .own = if (way == .keyframes_alone) "--none" else flip.css,
            .from = flip.from,
            .to = flip.to,
            .end = if (way == .keyframes) flip.from else flip.to,
            .always = switch (way) {
                .transition => "transition: all 1s linear allow-discrete",
                .plain_transition => "transition: all 1s linear",
                else => "",
            },
            .on = switch (way) {
                .late_transition => "transition: all 1s linear allow-discrete",
                .keyframes, .keyframes_alone => "animation: go 1s linear forwards",
                else => "",
            },
        }));
        defer dial.window.deinit();
        // As for an event, whose handler changes what the view shows.
        dial.window.core.allowKeep(Core.root);
        try dial.turn(true);
        // What a frame shows outlives the lists of the one before it.
        if (time) |at| for (0..3) |i| try dial.step(at + @as(i96, @intCast(i)));
        const has_turned = way == .plain_transition or (time orelse 0) >= 500;
        try testing.expectEqualDeep(ends[@intFromBool(has_turned)], try Shown.of(&dial.window, arena.allocator()));
    };
}

/// A picture whose class the props turn on.
const Photo = struct {
    pub const Props = struct { is_on: *const bool, bytes: []const u8 };

    pub fn render(_: *Photo, ui: *Ui, props: Props) !void {
        _ = ui.image(.{ .bytes = props.bytes }, .{ .id = .named("photo"), .classes = if (props.is_on.*) examples.classes(&.{ "photo", "on" }) else examples.classes(&.{"photo"}) }, .{});
    }
};

test "a picture is fitted another way half way through the transition" {
    const bytes = try image.encodePng(testing.allocator, 2, 1, &@as([8]u8, @splat(255)));
    defer testing.allocator.free(bytes);
    var is_on = false;
    var window: TestWindow = try .init(testing.allocator, testing.io, Photo, .{ .is_on = &is_on, .bytes = bytes }, .{ .sheet = ".photo { width: 40px; height: 40px } .on { object-fit: cover; transition: object-fit 1s linear allow-discrete }" });
    defer window.deinit();
    try window.frame();
    const tape = &window.core.views.items(.tape)[Core.root];
    const fitted = struct {
        fn of(shown: *const Tape) @FieldType(Tape.Image, "fit") {
            return shown.decors.items[0].image.?.fit;
        }
    }.of;
    const before = fitted(tape);
    try testing.expect(before != .cover);
    is_on = true;
    window.core.allowKeep(Core.root);
    window.invalidate();
    try window.frame();
    for ([_]i96{ 1, 499, 501, 1001 }) |time| {
        try stepTo(&window, time);
        try testing.expectEqual(if (time < 500) before else .cover, fitted(tape));
    }
}

/// A picture in an element that is on or off, one in a view of its own there, and
/// one with the class `own`.
const Album = struct {
    pub const Props = struct { is_on: *const bool, bytes: []const u8 };

    const Page = struct {
        pub const Props = struct { bytes: []const u8 };

        pub fn render(_: *Page, ui: *Ui, props: Page.Props) !void {
            photo(ui, props.bytes, "photo");
        }
    };

    pub fn render(_: *Album, ui: *Ui, props: Props) !void {
        const album = ui.open(.{ .id = .named("album"), .width = .fill, .height = .fill, .classes = if (props.is_on.*) examples.classes(&.{ "album", "on" }) else examples.classes(&.{"album"}) });
        defer ui.close(album);
        photo(ui, props.bytes, "photo");
        photo(ui, props.bytes, "own");
        _ = ui.mount(Page, .{ .bytes = props.bytes }, .{ .id = .named("page") });
    }

    fn photo(ui: *Ui, bytes: []const u8, comptime class: []const u8) void {
        _ = ui.image(.{ .bytes = bytes }, .{ .id = .named(class), .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 }, .classes = examples.classes(&.{class}) }, .{});
    }

    /// How the picture `n` of view `row` looks.
    fn lookOf(window: *const TestWindow, row: u32, n: usize) style.Images {
        var left = n;
        for (window.core.views.items(.tape)[row].decors.items) |*decor| if (decor.image) |*picture| {
            if (left == 0) return .{ .rendering = picture.rendering, .turn = if (decor.effect.images) |images| images.turn else .from_image };
            left -= 1;
        };
        unreachable;
    }

    /// Checks whether the pictures that inherit look as the class `on` says, and that
    /// the one with a look of its own keeps it.
    fn expectLook(window: *const TestWindow, is_on: bool) !void {
        for ([_]u32{ Core.root, 1 }) |row| {
            const look = lookOf(window, row, 0);
            try testing.expectEqual(is_on, look.rendering == .pixelated);
            try testing.expectEqual(is_on, look.turn == .none);
        }
        const own = lookOf(window, Core.root, 1);
        try testing.expectEqual(.crisp_edges, own.rendering);
        try testing.expectEqual(.from_image, own.turn);
    }
};

test "a picture takes how it looks from a motion of an element around it (css-images-3 §the-image-rendering)" {
    const bytes = try image.encodePng(testing.allocator, 2, 1, &@as([8]u8, @splat(255)));
    defer testing.allocator.free(bytes);
    for ([_][]const u8{
        ".album { transition: all 1s linear allow-discrete } .on { image-rendering: pixelated; image-orientation: none }",
        ".album { image-rendering: smooth; image-orientation: from-image; transition: all 1s linear allow-discrete } .on { image-rendering: pixelated; image-orientation: none }",
        "@keyframes go { to { image-rendering: pixelated; image-orientation: none } } .on { animation: go 1s linear forwards }",
        "@keyframes go { to { image-rendering: pixelated; image-orientation: none } } .album { image-rendering: auto } .on { animation: go 1s linear forwards }",
    }) |sheet| {
        errdefer std.debug.print("{s}\n", .{sheet});
        var buffer: [512]u8 = undefined;
        var is_on = false;
        var window: TestWindow = try .init(testing.allocator, testing.io, Album, .{ .is_on = &is_on, .bytes = bytes }, .{ .sheet = try std.mem.print(&buffer, "{s} .photo {{ opacity: 1 }} .own {{ image-rendering: crisp-edges; image-orientation: from-image }}", .{sheet}) });
        defer window.deinit();
        try window.frame();
        try Album.expectLook(&window, false);
        is_on = true;
        window.core.allowKeep(Core.root);
        window.invalidate();
        try window.frame();
        for ([_]i96{ 1, 499, 501, 1001 }) |time| {
            errdefer std.debug.print("at {d}\n", .{time});
            try stepTo(&window, time);
            try testing.expectEqual(0, window.core.stats.views_rendered);
            try Album.expectLook(&window, time > 500);
        }
        is_on = false;
        window.invalidate();
        try window.frame();
        try stepTo(&window, 2002);
        try Album.expectLook(&window, false);
        try testing.expectEqual(0, window.core.styles.?.custom_motions.looks.count());
    }
}

test "a picture shows less of itself all along a motion, and stands as high as that part makes it (css-images-5 §object-view-box)" {
    const bytes = try image.encodePng(testing.allocator, 4, 2, &@as([32]u8, @splat(255)));
    defer testing.allocator.free(bytes);
    for ([_][]const u8{
        ".photo { width: 60px; object-view-box: inset(0) } .on { object-view-box: inset(0 50% 0 0); transition: all 1s linear }",
        "@keyframes go { to { object-view-box: inset(0 50% 0 0) } } .photo { width: 60px; object-view-box: inset(0) } .on { animation: go 1s linear forwards }",
    }) |sheet| {
        var is_on = false;
        var window: TestWindow = try .init(testing.allocator, testing.io, Photo, .{ .is_on = &is_on, .bytes = bytes }, .{ .sheet = sheet });
        defer window.deinit();
        try window.frame();
        try testing.expectEqual(30, examples.rect(&window, .named("photo")).h);
        is_on = true;
        window.core.allowKeep(Core.root);
        window.invalidate();
        try window.frame();
        for ([_]i96{ 1, 500, 1001 }, [_]f32{ 0, 0.25, 0.5 }) |time, cut| {
            try stepTo(&window, time);
            const tape = &window.core.views.items(.tape)[Core.root];
            const shown = tape.decors.items[0].effect.images.?.view_box.?;
            try testing.expectApproxEqAbs(cut, shown.inset.right.percent, 2e-3);
            try testing.expectApproxEqAbs(30 / (1 - cut), examples.rect(&window, .named("photo")).h, 0.5);
        }
    }
}

test "an element on its way to no display shows until the end, beside the opacity that fades it (css-display-4 §display-animation)" {
    for ([_][]const u8{ "transition: opacity 1s linear, display 1s linear allow-discrete", "transition: all 1s linear allow-discrete" }) |way| {
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer, ".card {{ display: flex; order: 0; {s} }} .on {{ display: none; opacity: 0; order: 10 }}", .{way}));
        defer dial.window.deinit();
        try dial.turn(true);
        for ([_]i96{ 1, 400, 600, 999 }) |time| {
            errdefer std.debug.print("{s} at {d}\n", .{ way, time });
            try dial.step(time);
            const card = examples.computed(&dial.window, .named("card"));
            try testing.expectEqual(.flex, card.display);
            try testing.expectApproxEqAbs(1 - @as(f32, @floatFromInt(time)) / 1000, card.opacity, 0.01);
        }
        try dial.step(1001);
        try testing.expectEqual(.none, examples.computed(&dial.window, .named("card")).display);
        // It comes back at once, since it had no style to start from.
        try dial.turn(false);
        try testing.expectEqual(.flex, examples.computed(&dial.window, .named("card")).display);
        // Turned back on its way, it stays, and the opacity goes back from there.
        try dial.turn(true);
        try dial.step(1500);
        try dial.turn(false);
        try dial.step(1501);
        const card = examples.computed(&dial.window, .named("card"));
        try testing.expectEqual(.flex, card.display);
        try testing.expect(card.opacity > 0.4 and card.opacity < 0.6);
        try dial.step(2600);
        try testing.expectEqual(.flex, examples.computed(&dial.window, .named("card")).display);
        try testing.expectEqual(1, examples.computed(&dial.window, .named("card")).opacity);
    }
}

test "keyframes from no display show the other from their first moment on, and those to none until their last" {
    for ([_]struct { []const u8, []const u8, [3]classes.Display }{
        .{ "none", "grid", .{ .grid, .grid, .grid } },
        .{ "grid", "none", .{ .grid, .grid, .none } },
    }) |case| {
        const from, const to, const shown = case;
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer, "@keyframes go {{ from {{ display: {s} }} to {{ display: {s} }} }} .card {{ display: flex }} .on {{ animation: go 1s linear forwards }}", .{ from, to }));
        defer dial.window.deinit();
        try dial.turn(true);
        for (shown, [_]i96{ 100, 900, 1100 }) |display, time| {
            try dial.step(time);
            try testing.expectEqual(display, examples.computed(&dial.window, .named("card")).display);
        }
    }
}

/// A text in English inside a card that the class `on` moves.
const English = struct {
    pub const Props = struct {};

    pub fn render(_: *English, ui: *Ui, _: Props) !void {
        const card = ui.open(.{ .id = .named("card"), .classes = &.{.named("on")}, .attributes = &.{.{ .name = .named("lang"), .value = "en-us" }} });
        defer ui.close(card);
        ui.write("hyphenation", .{});
    }
};

test "a text that keyframes alone hyphenate has the language of its element (css-text-3 §hyphens-property)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, English, .{}, .{ .sheet = "@keyframes go { from { hyphens: none } to { hyphens: auto } } .on { animation: go 1s linear }" });
    defer window.deinit();
    try window.frame();
    for ([_]i96{ 400, 600 }, [_]bool{ false, true }) |time, hyphenates| {
        try stepTo(&window, time);
        const spacing = window.core.groups.spacingOf(examples.inherited(&window, .named("card")).spacing);
        try testing.expectEqual(hyphenates, spacing.hyphenation.language != .none);
    }
}

/// Two anchors and a tip that stands below one of them.
const Tip = struct {
    pub const Props = struct { renders: *u32 };

    pub fn render(_: *Tip, ui: *Ui, props: Props) !void {
        props.renders.* += 1;
        const page = ui.open(.{ .classes = &.{.named("page")} });
        defer ui.close(page);
        inline for (.{ "first", "second", "tip" }) |name| {
            ui.close(ui.open(.{ .id = .named(name), .classes = &.{.named(name)}, .clickable = true }));
        }
    }

    /// How far right the tip stands in `window`, of any backend.
    fn placeIn(window: anytype) f32 {
        return window.core.views.items(.tape)[Core.root].nodes.items(.rect)[examples.find(window, .named("tip"))].x;
    }
};

/// Whether the tape of `window`, a `*Core.Window` of any backend, points to the
/// anchor of the tip in the transition that shows it, which ends before the tape.
fn isNameOfRun(window: anytype) bool {
    const core = &window.core;
    const entry = core.views.items(.tape)[Core.root].anchors().?.find(examples.find(window, .named("tip"))).?;
    const runs = core.styles.?.custom_motions.values.values()[0].runs.items;
    return for (runs[0].ends) |end| {
        if (end.value.position_anchor.name.ptr == entry.properties.position_anchor.name.ptr) break true;
    } else false;
}

test "a box goes from one anchor to another half way and stays there, also where its body runs before" {
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Tip, .{ .renders = &renders }, .{
        .size = .{ .w = 400, .h = 300 },
        .sheet =
        \\.page { position: relative; width: 400px; height: 300px }
        \\.first, .second { position: absolute; top: 0; width: 100px; height: 20px }
        \\.first { left: 0; anchor-name: --first }
        \\.second { left: 200px; anchor-name: --second }
        \\.tip { position: absolute; width: 100px; height: 20px; position-anchor: --first; position-area: bottom; transition: all 1s linear allow-discrete }
        \\.page:has(.second:hover) .tip { position-anchor: --second }
        ,
    });
    try testing.expectEqual(0, Tip.placeIn(&driver.window));
    // Back again, with a body that runs before each half and a layout after each end.
    for ([_]f32{ 250, 50, 250 }, [_][2]f32{ .{ 0, 200 }, .{ 200, 0 }, .{ 0, 200 } }) |x, ends| {
        try driver.moveTo(.{ .x = x, .y = 10 });
        for ([_]i64{ 1, 400, 200, 500, 10 }, [_]usize{ 0, 0, 1, 1, 1 }) |more, end| {
            try harness.advance(.fromMilliseconds(more));
            try testing.expectEqual(ends[end], Tip.placeIn(&driver.window));
            if (end != 0) continue;
            try testing.expect(!isNameOfRun(&driver.window));
            if (more == 1) driver.window.invalidate();
        }
        try driver.window.resize(.{ .w = 400, .h = 300 + ends[1] / 10 }, 1);
        try harness.advance(.fromMilliseconds(10));
        try testing.expectEqual(ends[1], Tip.placeIn(&driver.window));
    }
    try testing.expectEqual(1 + 3, renders);
    try testing.expectEqual(0, driver.window.core.styles.?.custom_motions.under_way);
}

test "match-parent is the alignment around an element in keyframes and in a custom property too (css-text-3 §text-align-property)" {
    var renders: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Tip, .{ .renders = &renders }, .{ .sheet =
        \\@keyframes go { from { text-align-last: end } to { text-align-last: match-parent } }
        \\.page { text-align: center; --last: match-parent }
        \\.first { animation: go 1s linear forwards }
        \\.second { text-align-last: var(--last) }
    });
    defer window.deinit();
    try window.frame();
    try stepTo(&window, 600);
    for ([_]Tape.Id{ .named("first"), .named("second") }) |id| {
        const spacing = window.core.groups.spacingOf(examples.inherited(&window, id).spacing);
        try testing.expectEqual(.center, spacing.wrapping.align_last);
    }
}

test "a part of a table that keyframes bring to an element that floats is a block (css-display-3 §2.7)" {
    var dial: Dial = .{};
    try dial.init("@keyframes go { from { display: table-cell } to { display: table-cell } } .card { float: left } .on { animation: go 1s linear }");
    defer dial.window.deinit();
    try dial.turn(true);
    try dial.step(500);
    try testing.expectEqual(.block, examples.computed(&dial.window, .named("card")).display);
}

test "a background or a mask that gets an image moves nothing of how it repeats, where the lists say what none does" {
    for ([_][2][]const u8{ .{ "background: red", "background: conic-gradient(red, blue)" }, .{ "mask: none", "mask: linear-gradient(red, blue)" }, .{ "background-repeat: repeat", "background-image: conic-gradient(red, blue); background-repeat: repeat, repeat; background-blend-mode: normal" } }) |looks| {
        errdefer std.debug.print("{s}\n", .{looks[1]});
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer, ".card {{ {s}; transition: all 1s linear allow-discrete }} .on {{ {s} }}", .{ looks[0], looks[1] }));
        defer dial.window.deinit();
        try dial.turn(true);
        try testing.expectEqual(1, dial.window.core.styles.?.custom_motions.values.values()[0].runs.items.len);
    }
}

test "a sheet whose transitions allow no flip keeps none of an element" {
    var dial: Dial = .{};
    try dial.init(".card { display: flex; background-image: radial-gradient(red, blue); mask-image: linear-gradient(red, blue); transition: all 1s linear } .on { display: grid; background-image: none; mask-image: none }");
    defer dial.window.deinit();
    const styles = dial.window.core.styles.?;
    try testing.expectEqual(0, styles.motions.value_steps.intersectWith(Motions.Stepped.flips).count());
    try dial.turn(true);
    try testing.expectEqual(0, styles.custom_motions.under_way);
    try testing.expectEqual(0, styles.custom_motions.values.count());
}

test "keyframes that flip restyle their element where one turns and where they end, and in no frame between" {
    for ([_][]const u8{ "linear", "ease-in-out", "steps(4)" }) |easing| {
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer,
            \\@keyframes go {{ from {{ display: flex; background-image: none }} 50% {{ background-image: conic-gradient(red, blue) }} to {{ display: grid; background-image: none }} }}
            \\.card {{ display: flex }} .on {{ animation: go 1s {s} 100ms }}
        , .{easing}));
        defer dial.window.deinit();
        const styles = dial.window.core.styles.?;
        try dial.turn(true);
        const alone = styles.stats.alone;
        var turns: u64 = 0;
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        var last: Shown = try .of(&dial.window, arena.allocator());
        for (1..121) |frame| {
            try dial.step(@as(i96, @intCast(frame)) * 10);
            const shown: Shown = try .of(&dial.window, arena.allocator());
            if (!deep.eql(last, shown)) turns += 1;
            last = shown;
        }
        // The image comes and goes and the display turns once, and at the end the
        // element has its own again.
        try testing.expectEqual(4, turns);
        errdefer std.debug.print("{s}: {d} turns, {d} restyles\n", .{ easing, turns, styles.stats.alone - alone });
        // The start and each keyframe take a restyle too.
        try testing.expect(styles.stats.alone - alone <= turns + 3);
        try testing.expect(!dial.window.hasFrameTimers());
    }
}

test "a flip restyles its element where it turns and where it ends, and in no frame between" {
    var dial: Dial = .{};
    try dial.init(".card { background-image: radial-gradient(red, blue); transition: background-image 1s linear allow-discrete } .on { background-image: conic-gradient(red, blue) }");
    defer dial.window.deinit();
    const styles = dial.window.core.styles.?;
    try dial.turn(true);
    for ([_]i96{ 100, 300, 499, 501, 700, 999, 1001 }, [_]u32{ 0, 0, 0, 1, 0, 0, 1 }) |time, restyled| {
        errdefer std.debug.print("{d}\n", .{time});
        const alone = styles.stats.alone;
        try dial.step(time);
        try testing.expectEqual(restyled, styles.stats.alone - alone);
        try testing.expectEqual(0, dial.window.core.stats.views_rendered);
    }
    try testing.expectEqual(0, styles.custom_motions.under_way);
}

/// A panel that a sheet takes away, with a button and a view with a timer inside,
/// after a button that stays.
const Panel = struct {
    pub const Props = struct { log: *Log };

    const Log = struct {
        leaves: bool = false,
        is_declared: bool = true,
        is_dialog: bool = false,
        clicks: u32 = 0,
        mounts: u32 = 0,
        ticks: u32 = 0,
    };

    const sheet =
        \\.panel { width: 100px; height: 60px; transition: opacity 1s linear, display 1s allow-discrete }
        \\.gone { opacity: 0; display: none }
        \\@media (prefers-reduced-motion) { .panel { transition-duration: 0s } }
    ;

    pub fn render(_: *Panel, ui: *Ui, props: Props) !void {
        const log = props.log;
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        if (ui.wasClicked(button(ui, .named("outside")))) log.clicks += 1;
        if (!log.is_declared) return;
        const names = if (log.leaves) examples.classes(&.{ "panel", "gone" }) else examples.classes(&.{"panel"});
        const panel = if (log.is_dialog) ui.openModal(.{ .id = .named("panel"), .classes = names }, .{}).node else ui.open(.{ .id = .named("panel"), .classes = names });
        defer ui.close(panel);
        _ = button(ui, .named("inside"));
        _ = ui.mount(Clock, .{ .log = log }, .{ .id = .named("clock") });
    }

    fn button(ui: *Ui, id: Tape.Id) Tape.Node {
        const node = ui.open(.{ .id = id, .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .clickable = true, .focusable = true });
        ui.close(node);
        return node;
    }

    const Clock = struct {
        is_mounted: bool = false,

        pub const Props = struct { log: *Log };

        pub fn render(clock: *Clock, ui: *Ui, props: Clock.Props) !void {
            const tick: Tape.Id = .named("tick");
            if (!clock.is_mounted) props.log.mounts += 1;
            clock.is_mounted = true;
            if (ui.isDue(tick)) props.log.ticks += 1;
            ui.runEvery(tick, .fromMilliseconds(100));
        }
    };

    fn open(harness: *Harness, log: *Log) !*Harness.Driver {
        return harness.openWindow(Panel, .{ .log = log }, .{ .size = .{ .w = 300, .h = 200 }, .sheet = sheet });
    }

    fn change(driver: *Harness.Driver) !void {
        driver.window.invalidate();
        try driver.settle();
    }

    fn isShown(driver: *const Harness.Driver) bool {
        const found = driver.find(.{ .id = .named("panel") }) catch return false;
        return found.rect.w > 0;
    }
};

test "a view and the focus inside an element on its way out stay until it goes" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Panel.Log = .{};
    const driver = try Panel.open(&harness, &log);
    try driver.key("tab");
    try driver.key("tab");
    try testing.expect(try driver.isFocused(.{ .id = .named("inside") }));
    log.leaves = true;
    try Panel.change(driver);
    for (1..10) |tick| {
        try harness.advance(.fromMilliseconds(100));
        try testing.expect(Panel.isShown(driver));
        try testing.expect(try driver.isFocused(.{ .id = .named("inside") }));
        try testing.expectEqual(tick, log.ticks);
    }
    try harness.advance(.fromMilliseconds(101));
    try testing.expect(!Panel.isShown(driver));
    // As any element without a box, it keeps no focus.
    try testing.expectEqual(null, driver.window.core.focused);
    try testing.expectEqual(1, log.mounts);
}

test "an element that its body leaves out on its way goes at once, with what moves it" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    for ([_]bool{ false, true }) |is_dialog| {
        var log: Panel.Log = .{ .is_dialog = is_dialog };
        const driver = try Panel.open(&harness, &log);
        log.leaves = true;
        try Panel.change(driver);
        try harness.advance(.fromMilliseconds(500));
        try testing.expect(Panel.isShown(driver));
        const motions = &driver.window.core.styles.?.custom_motions;
        try testing.expectEqual(1, motions.under_way);
        log.is_declared = false;
        try Panel.change(driver);
        try testing.expect(!Panel.isShown(driver));
        try testing.expectEqual(0, motions.under_way);
        try testing.expectEqual(0, motions.values.count());
        try testing.expectEqual(null, driver.window.nextDeadline());
    }
}

test "a dialog on its way out keeps the input until its body leaves it out" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Panel.Log = .{ .is_dialog = true };
    const driver = try Panel.open(&harness, &log);
    log.leaves = true;
    try Panel.change(driver);
    try harness.advance(.fromMilliseconds(500));
    try testing.expect(Panel.isShown(driver));
    try driver.clickAt(.{ .id = .named("outside") }, .{ .x = 10, .y = 10 });
    try testing.expectEqual(0, log.clicks);
    log.is_declared = false;
    try Panel.change(driver);
    try driver.click(.{ .id = .named("outside") });
    try testing.expectEqual(1, log.clicks);
}

test "an element goes at once where the sheet takes the time from its way out for reduced motion" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Panel.Log = .{};
    const driver = try Panel.open(&harness, &log);
    driver.window.setPreferences(.{ .is_motion_reduced = true });
    try driver.settle();
    log.leaves = true;
    try Panel.change(driver);
    try testing.expect(!Panel.isShown(driver));
    try testing.expectEqual(0, driver.window.core.styles.?.custom_motions.under_way);
}

test "an element comes from its @starting-style at once and leaves with its display last (css-transitions-2 §defining-before-change-style)" {
    var dial: Dial = .{};
    try dial.init(
        \\.card { display: flex; width: 100px; opacity: 1; transition: opacity 1s linear, width 1s linear, display 1s allow-discrete }
        \\.on { display: none; width: 0; opacity: 0 }
        \\@starting-style { .card { width: 0; opacity: 0 } }
    );
    defer dial.window.deinit();
    // It comes, leaves, and comes again, a second each and one between them.
    for ([_]bool{ false, true, false }, [_]i96{ 0, 2000, 4000 }) |leaves, start| {
        errdefer std.debug.print("from {d}\n", .{start});
        if (start != 0) {
            try dial.step(start);
            try dial.turn(leaves);
        }
        for ([_]i96{ 1, 250, 500, 750 }) |time| {
            try dial.step(start + time);
            const gone = @as(f32, @floatFromInt(time)) / 1000;
            const share = if (leaves) 1 - gone else gone;
            const card = examples.computed(&dial.window, .named("card"));
            try testing.expectEqual(.flex, card.display);
            try testing.expectApproxEqAbs(share, card.opacity, 0.01);
            try testing.expectApproxEqAbs(share * 100, examples.rect(&dial.window, .named("card")).w, 1);
        }
        try dial.step(start + 1001);
        try testing.expectEqual(leaves, examples.computed(&dial.window, .named("card")).display == .none);
    }
}
