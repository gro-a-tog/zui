//! Tests of how many faces the font stack holds open while a font moves.

const std = @import("std");
const testing = std.testing;
const zui = @import("zui");
const text = zui.text;

/// A window that draws nothing, with the font stack of this directory.
const Backend = struct {
    pub const Platform = zui.testing.Backend.Platform;
    pub const Renderer = zui.testing.Backend.Renderer;
    pub const Text = @import("Text.zig");
};
const Text = Backend.Text;
const Window = zui.Window(Backend);

const inter: text.Font = .{ .family = .named("Inter") };

/// Checks that face `id` of `stack` shapes, draws and measures letters as face
/// `expected_id` of `expected` does.
fn expectDrawnAlike(expected: *Text, expected_id: text.FontId, stack: *Text, id: text.FontId) !void {
    const gpa = testing.allocator;
    var drawn: [2]std.ArrayList(text.ShapedGlyph) = @splat(.empty);
    defer for (&drawn) |*glyphs| glyphs.deinit(gpa);
    var bitmaps: [2]std.ArrayList(u8) = @splat(.empty);
    defer for (&bitmaps) |*bitmap| bitmap.deinit(gpa);
    var images: [2]text.GlyphImage = undefined;
    for ([_]*Text{ expected, stack }, [_]text.FontId{ expected_id, id }, &drawn, &bitmaps, &images) |shaping, font, *glyphs, *bitmap, *image| {
        try shaping.shape(gpa, "Hxg", font, 16, .left_to_right, glyphs);
        image.* = try shaping.rasterize(gpa, .{ .font = glyphs.items[1].font, .glyph = glyphs.items[1].glyph, .size = 16 * 64, .subpixel_x = 0 }, bitmap);
        try testing.expectEqual(font, glyphs.items[0].font);
    }
    for (drawn[0].items, drawn[1].items) |a, b| try testing.expectEqual([2]f32{ a.x, a.advance }, .{ b.x, b.advance });
    try testing.expectEqual(images[0], images[1]);
    try testing.expectEqualSlices(u8, bitmaps[0].items, bitmaps[1].items);
    try testing.expectEqual(expected.metrics(expected_id, 16), stack.metrics(id, 16));
}

test "faces that differ in font-size-adjust alone share one open font, and each draws at its size" {
    const gpa = testing.allocator;
    var stack: Text = try .init(gpa, testing.io, .{ .system_fonts = false });
    defer stack.deinit();
    const aspects = [_]f32{ 0.4, 0.55, 0.7 };
    var ids: [aspects.len]text.FontId = undefined;
    for (aspects, &ids) |aspect, *id| id.* = try stack.matchVariant(inter, &.{ .size_adjust = .of(.ex_height, aspect) });
    const plain = try stack.matchFont(inter);
    try testing.expect(ids[0] != ids[1] and ids[1] != ids[2] and ids[2] != plain);
    // Each in turn, so that each finds the size that another left.
    for (0..2) |_| for (aspects, ids) |aspect, id| {
        var alone: Text = try .init(gpa, testing.io, .{ .system_fonts = false });
        defer alone.deinit();
        try expectDrawnAlike(&alone, try alone.matchVariant(inter, &.{ .size_adjust = .of(.ex_height, aspect) }), &stack, id);
    };
    var alone: Text = try .init(gpa, testing.io, .{ .system_fonts = false });
    defer alone.deinit();
    try expectDrawnAlike(&alone, try alone.matchFont(inter), &stack, plain);
    var handles: usize = 0;
    for (stack.faces.items) |face| handles += @intFromBool(face.owner == null and face.lender == null);
    try testing.expectEqual(1, handles);
}

/// Texts whose fonts move, each of its own class.
const Moving = struct {
    pub const Props = struct {};

    pub fn render(_: *Moving, ui: *zui.Ui, _: Props) !void {
        const column = ui.open(.{});
        defer ui.close(column);
        inline for (.{ "aspect", "axes", "listed", "tagged", "zero", "still" }) |name| {
            const box = ui.open(.{ .id = .named(name), .classes = &.{.named(name)} });
            defer ui.close(box);
            ui.write("Moves on", .{});
        }
    }
};

/// The one axis of text `index` of the window, whose glyphs stand as `alone`, a
/// stack that was told it before anything else, sets them.
fn expectAxis(window: *Window, alone: *Text, index: usize) !f32 {
    const run = window.core.views.items(.tape)[0].texts.items[index];
    const variant = window.core.groups.spacingOf(run.spacing).variant;
    const entries = window.text.stack.feature_lists.get(variant.variations).?;
    try testing.expectEqual(1, entries.len);
    _ = try alone.addFeatures(variant.variations, entries);
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(testing.allocator);
    try alone.shape(testing.allocator, "Moves on", try alone.matchVariant(run.font, &variant), run.size, .left_to_right, &glyphs);
    const line = window.text.lines.at(run.line);
    try testing.expectEqual(glyphs.items.len, line.glyphs.len);
    for (glyphs.items, line.glyphs) |expected, glyph| try testing.expectEqual([2]f32{ expected.x, expected.advance }, .{ glyph.x, glyph.advance });
    return entries[0].variation.value;
}

test "a font that moves for a thousand frames leaves nothing behind, and each frame lays its texts out once" {
    var counting: testing.FailingAllocator = .init(testing.allocator, .{});
    var none: void = {};
    var window: Window = try .initShared(counting.allocator(), testing.io, &none, Moving, .{}, .{ .sheet =
        \\@property --aspect { syntax: "<number>"; inherits: false; initial-value: 0.4 }
        \\@property --weight { syntax: "<number>"; inherits: false; initial-value: 300 }
        \\@keyframes aspect { from { --aspect: 0.4 } to { --aspect: 0.7 } }
        \\@keyframes weight { from { --weight: 300 } to { --weight: 800 } }
        \\.aspect { font-size-adjust: var(--aspect); animation: aspect 19.77s linear infinite }
        \\.axes { font-variation-settings: "wght" var(--weight); animation: weight 20s linear infinite }
        \\.listed { font-family: Inter, sans-serif; font-variation-settings: "wght" var(--weight); animation: weight 17.1s linear infinite }
        \\.tagged { font-variation-settings: "ZZZZ" var(--weight); animation: weight 16.3s linear infinite }
        \\.zero { font-size-adjust: var(--aspect); width: 9ch; animation: aspect 15.7s linear infinite }
    }, .{ .stack = .{ .system_fonts = false } });
    defer window.deinit();
    window.core.groups.limit = 200;
    var alone: Text = try .init(testing.allocator, testing.io, .{ .system_fonts = false });
    defer alone.deinit();
    const stack = &window.text.stack;
    // The most that is held at once in either half.
    var held: [2]usize = @splat(0);
    for (0..1000) |frame| {
        try window.runTimers(.fromNanoseconds(@intCast(frame * 16_613_709)));
        try window.runFrameTimers();
        try window.frame();
        held[frame / 500] = @max(held[frame / 500], counting.allocated_bytes - counting.freed_bytes);
        try testing.expectEqual(1, window.core.stats.layouts);
        try testing.expect(stack.faces.items.len < 140 and stack.feature_lists.count() < 300);
        try testing.expect(window.core.styles.?.fonts.list.items.len < 300);
        if (frame % 111 != 0) continue;
        try testing.expectApproxEqAbs(300 + 500 * @as(f32, @floatFromInt(frame)) * 0.016613709 / 20, try expectAxis(&window, &alone, 1), 0.1);
        _ = try expectAxis(&window, &alone, 2);
    }
    try testing.expect(held[1] < held[0] + held[0] / 100);
}

test "a list and a mix that values computed to go once nothing names them, and a sheet's stay" {
    const gpa = testing.allocator;
    var stack: Text = try .init(gpa, testing.io, .{ .system_fonts = false });
    defer stack.deinit();
    var entries: [3][1]text.FeatureList.Entry = undefined;
    var lists: [3]text.FeatureList = undefined;
    for (&entries, &lists, 0..) |*entry, *list, i| {
        entry.* = .{.{ .variation = .{ .tag = "wght".*, .value = 100 * @as(f32, @floatFromInt(i + 1)) } }};
        list.* = .of(entry);
        try stack.nameFeatures(list.*, entry);
    }
    // The sheet names one that a value named before.
    try testing.expect(!try stack.addFeatures(lists[2], &entries[2]));
    const inner: text.PaletteMix = .{ .parts = &.{ .{ .palette = .light }, .{ .palette = .dark, .percentage = 30 } } };
    const outer: text.PaletteMix = .{ .parts = &.{ .{ .palette = inner.palette() }, .{ .palette = .dark } } };
    const unused: text.PaletteMix = .{ .parts = &.{ .{ .palette = .light }, .{ .palette = .dark, .percentage = 31 } } };
    for ([_]text.PaletteMix{ inner, outer, unused }) |mix| try stack.namePaletteMix(mix);

    var used: text.Names = .empty;
    defer used.deinit(gpa);
    try used.note(gpa, &.{ .variations = lists[1], .palette = outer.palette() });
    try stack.retainNames(gpa, &used);
    for (lists, [_]bool{ false, true, true }) |list, is_kept| try testing.expectEqual(is_kept, stack.feature_lists.contains(list));
    try testing.expectEqual(2, stack.palette_mixes.items.len);
    for ([_]text.PaletteMix{ inner, outer }, stack.palette_mixes.items) |expected, mix| try testing.expectEqual(expected.palette(), mix.palette());
    // One that went is told anew.
    try stack.nameFeatures(lists[0], &entries[0]);
    try testing.expectEqualSlices(text.FeatureList.Entry, &entries[0], stack.feature_lists.get(lists[0]).?);
}

test "past the most faces that may be open a text draws in one that is" {
    // The stack logs it.
    testing.log_level = .err;
    defer testing.log_level = .warn;
    var stack: Text = try .init(testing.allocator, testing.io, .{ .system_fonts = false });
    defer stack.deinit();
    stack.face_limit = 3;
    stack.crowd = 3;
    const upright = try stack.matchFont(inter);
    const italic = try stack.matchFont(.{ .family = inter.family, .italic = true });
    _ = try stack.matchFont(.{ .family = inter.family, .weight = .bold });
    try testing.expectEqual(upright, try stack.matchFont(.{ .family = inter.family, .weight = .black }));
    try testing.expectEqual(italic, try stack.matchFont(.{ .family = inter.family, .weight = .black, .italic = true }));
    try testing.expect(stack.isCrowded() and stack.has_stood_in);

    // Once another face closed, the font is found.
    var used: text.FaceSet = .empty;
    used.set(@backingInt(italic));
    try stack.closeFaces(&used);
    const black = try stack.matchFont(.{ .family = inter.family, .weight = .black });
    try testing.expect(black != italic);
    try testing.expectEqual(900, stack.faces.items[@backingInt(black)].settings.weight);
}

test "of the faces that go at once, each that opens closes two" {
    var stack: Text = try .init(testing.allocator, testing.io, .{ .system_fonts = false });
    defer stack.deinit();
    for (1..10) |i| _ = try stack.matchFont(.{ .family = inter.family, .weight = .of(@floatFromInt(100 * i)) });
    var used: text.FaceSet = .empty;
    try stack.closeFaces(&used);
    for ([_]usize{ 9, 7, 5, 3, 1, 0, 0 }, 1..) |waiting, i| {
        try testing.expectEqual(waiting, stack.closing.items.len);
        _ = try stack.matchFont(.{ .family = inter.family, .weight = .of(@floatFromInt(100 * i)) });
    }
}

test "a window whose texts ask for more faces than may be open draws every frame" {
    // The stack logs it.
    testing.log_level = .err;
    defer testing.log_level = .warn;
    var none: void = {};
    var window: Window = try .initShared(testing.allocator, testing.io, &none, Moving, .{}, .{ .sheet =
        \\@property --weight { syntax: "<number>"; inherits: false; initial-value: 300 }
        \\@keyframes weight { from { --weight: 300 } to { --weight: 800 } }
        \\.axes, .listed { font-variation-settings: "wght" var(--weight); animation: weight 20s linear infinite }
    }, .{ .stack = .{ .system_fonts = false } });
    defer window.deinit();
    const stack = &window.text.stack;
    stack.face_limit = 8;
    for (0..20) |frame| {
        try window.runTimers(.fromNanoseconds(@intCast(frame * 16_613_709)));
        try window.runFrameTimers();
        try window.frame();
        for (window.core.views.items(.tape)[0].texts.items) |run| try testing.expect(window.text.lines.isLive(run.line));
    }
    try testing.expect(stack.has_stood_in and stack.faces.items.len == 8);
}

test "a text looks the same once the faces it had were closed" {
    const gpa = testing.allocator;
    var stack: Text = try .init(gpa, testing.io, .{});
    defer stack.deinit();
    const font: text.Font = .{ .family = .serif };
    const words = "Aé\u{4e00}\u{1f642}";
    const variant: text.Variant = .{ .size_adjust = .of(.ex_height, 0.6) };
    var before: std.ArrayList(text.ShapedGlyph) = .empty;
    defer before.deinit(gpa);
    const face = try stack.matchVariant(font, &variant);
    try stack.shape(gpa, words, face, 16, .left_to_right, &before);
    const orders = stack.sorted.items.len;
    // The step of a font that moves sorts the installed fonts no more.
    for (0..20) |i| _ = try stack.matchVariant(font, &.{ .size_adjust = .of(.ex_height, 0.3 + @as(f32, @floatFromInt(i)) / 100) });
    try testing.expectEqual(orders, stack.sorted.items.len);

    var all: text.FaceSet = .empty;
    all.set(@backingInt(face));
    text.noteFaces(&all, before.items);
    var first: text.FaceSet = .empty;
    first.set(@backingInt(face));
    var after: std.ArrayList(text.ShapedGlyph) = .empty;
    defer after.deinit(gpa);
    for ([_]text.FaceSet{ all, first, .empty }) |kept| {
        var used = kept;
        try stack.closeFaces(&used);
        try testing.expectEqual(used.count(), stack.faces.items.len - stack.closed_count);
        after.clearRetainingCapacity();
        try stack.shape(gpa, words, try stack.matchVariant(font, &variant), 16, .left_to_right, &after);
        try testing.expectEqual(before.items.len, after.items.len);
        for (before.items, after.items) |a, b| {
            try testing.expectEqual([3]f32{ a.x, a.y, a.advance }, .{ b.x, b.y, b.advance });
            try testing.expectEqual(a.glyph, b.glyph);
            if (kept.eql(all)) try testing.expectEqual(a.font, b.font);
        }
    }
}

/// Texts of one weight whose rows show each kind of mark.
const Marked = struct {
    pub const Props = struct { weight: *const text.Font.Weight };

    pub fn render(_: *Marked, ui: *zui.Ui, props: Props) !void {
        const column = ui.open(.{ .width = .{ .fixed = 60 } });
        defer ui.close(column);
        ui.styleText(.{ .weight = props.weight.* });
        ui.write("An ellipsis ends it", .{ .wrap = .none, .overflow = .ellipsis });
        inline for (.{ "hyphen", "string", "emphasis" }) |name| {
            const box = ui.open(.{ .id = .named(name), .classes = &.{.named(name)} });
            defer ui.close(box);
            ui.write("The hyphen\u{ad}ation", .{});
        }
    }
};

test "a mark goes with the face it is drawn in, and comes back with it" {
    var weight: text.Font.Weight = .regular;
    var none: void = {};
    var window: Window = try .initShared(testing.allocator, testing.io, &none, Marked, .{ .weight = &weight }, .{ .sheet =
        \\.hyphen { hyphens: manual }
        \\.string { white-space: nowrap; overflow: hidden; text-overflow: "~" }
        \\.emphasis { text-emphasis: "x" }
    }, .{ .stack = .{ .system_fonts = false } });
    defer window.deinit();
    const system = &window.text;
    var widths: [2][4]f32 = undefined;
    // The second time, the first weights have closed.
    for (0..2) |round| for (0..200) |step| {
        weight = .of(@floatFromInt(104 + 4 * step));
        window.invalidate();
        try window.frame();
        const texts = window.core.views.items(.tape)[0].texts.items;
        var lines: [3]*text.LineCache.Line = undefined;
        for (texts[0..lines.len], &lines) |run, *line| line.* = system.lines.at(run.line);
        const face = lines[0].glyphs[0].font;
        const cut = system.ellipses.get(.{ .font = lines[0].key.font, .size = lines[0].key.size }).?;
        const string = system.strings.at(lines[2].string_mark - 1);
        const hyphen = system.hyphenOf(lines[1]);
        const emphasis = for (system.emphases.keys(), system.emphases.values()) |key, mark| {
            if (key.font.weight == weight) break mark;
        } else return error.TestUnexpectedResult;
        for ([_][]const text.ShapedGlyph{ cut.glyphs, string.glyphs, hyphen.glyphs, emphasis.glyphs }) |glyphs| {
            try testing.expectEqual(face, glyphs[0].font);
        }
        try testing.expectEqual(weight.number(), system.stack.faces.items[@backingInt(face.face())].settings.weight);
        try testing.expect(system.stack.faces.items.len < 140 and system.ellipses.count() < 140 and system.emphases.count() < 140);
        if (step == 0) widths[round] = .{ cut.width, string.width, hyphen.width, emphasis.width };
    };
    try testing.expectEqual(widths[0], widths[1]);
}

/// A text system with Roboto in its one weight: the weights under 600 share its
/// face, and those from there on that face made bold.
fn robotoSystem() !text.System(Text) {
    var system: text.System(Text) = try .init(testing.allocator, testing.io, .{ .stack = .{
        .system_fonts = false,
        .files = &.{.{ .name = "Roboto-Subset.ttf", .bytes = @embedFile("testdata/fonts/Roboto-Subset.ttf") }},
    } });
    errdefer system.deinit(testing.allocator);
    _ = try system.stack.addFamily(roboto, &.{.{ .name = "Roboto" }});
    return system;
}

const roboto: text.Family = .named("Roboto");

/// What a text may ask besides its font: a spacing, and what chooses a face.
const devices = [_]text.spacing.Device{
    .{ .letter = 2 },
    .{ .letter = 2, .is_respaced = true },
    .{ .variant = .{ .language = .of("ja") } },
    .{ .variant = .{ .synthesis = .{ .no_style = true } } },
    .{ .variant = .{ .synthesis = .{ .no_weight = true } } },
};

/// The lines of one text of `weight`, plain and with each of `devices`, each as a
/// text of its own and as a stretch of a paragraph.
fn weightLines(system: *text.System(Text), weight: f32) ![2 + 2 * devices.len]text.LineRef {
    const gpa = testing.allocator;
    const font: text.Font = .{ .family = roboto, .weight = .of(weight) };
    const words = "Some words";
    var refs: [2 + 2 * devices.len]text.LineRef = undefined;
    refs[0] = try system.line(gpa, .none, words, font, 16, null, .{});
    refs[1] = try system.item(gpa, words, font, 16, &.{}, 0, &.{});
    for (&devices, 0..) |device, i| {
        refs[2 + 2 * i] = try system.spacedLine(gpa, words, font, 16, null, .{}, device);
        refs[3 + 2 * i] = try system.spacedItem(gpa, words, font, 16, &.{}, 0, &.{}, device);
    }
    for (refs) |ref| try system.shapeEllipsis(gpa, ref);
    // A text that kept its line finds it with its own font.
    try testing.expectEqual(refs[0], try system.line(gpa, refs[0], words, font, 16, null, .{}));
    return refs;
}

test "the weights that a family has one face for share what one of them shaped" {
    const gpa = testing.allocator;
    var system = try robotoSystem();
    defer system.deinit(gpa);
    var refs: [4][2 + 2 * devices.len]text.LineRef = undefined;
    for ([_]f32{ 500, 400, 900, 800 }, &refs) |weight, *found| {
        found.* = try weightLines(&system, weight);
        // Each line and its ellipsis are those of a system that was asked for this
        // weight alone.
        var alone = try robotoSystem();
        defer alone.deinit(gpa);
        for (try weightLines(&alone, weight), found) |expected_ref, ref| {
            const expected = alone.lines.at(expected_ref);
            const line = system.lines.at(ref);
            try testing.expectEqual(expected.glyphs.len, line.glyphs.len);
            for (expected.glyphs, line.glyphs) |a, b| try testing.expectEqual([2]f32{ a.x, a.advance }, .{ b.x, b.advance });
            try testing.expectEqual(expected.ellipsis_width, line.ellipsis_width);
        }
    }
    for (refs[0], refs[1], refs[2], refs[3]) |a, b, c, d| {
        try testing.expectEqual(a, b);
        try testing.expectEqual(c, d);
        try testing.expect(!std.meta.eql(a, c));
    }

    // With the face of the lighter ones closed, the next to ask shapes again.
    const heavy: text.Font = .{ .family = roboto, .weight = .of(800) };
    // The last device gives the heavy ones the face of the light ones.
    const other_devices = devices[0 .. devices.len - 1];
    var faces: text.FaceSet = .empty;
    system.noteMatched(&faces, heavy, &.{});
    for (other_devices) |*device| system.noteMatched(&faces, heavy, &device.variant);
    try system.closeFaces(gpa, &faces);
    for (refs[0]) |ref| try testing.expect(!system.lines.isLive(ref));
    const others = 2 + 2 * other_devices.len;
    try testing.expectEqualSlices(text.LineRef, refs[2][0..others], (try weightLines(&system, 900))[0..others]);
    try testing.expectEqual(try weightLines(&system, 400), try weightLines(&system, 500));
}

/// A text, a spaced one and a paragraph.
const Weighing = struct {
    pub const Props = struct {};

    pub fn render(_: *Weighing, ui: *zui.Ui, _: Props) !void {
        const column = ui.open(.{ .width = .{ .fixed = 200 }, .classes = &.{.named("weighing")} });
        defer ui.close(column);
        ui.write("A text of its own", .{});
        const spaced = ui.open(.{ .classes = &.{.named("spaced")} });
        ui.write("A spaced text", .{});
        ui.close(spaced);
        const paragraph = ui.openParagraph(.{ .width = .fill }, .{});
        defer ui.closeParagraph(paragraph);
        ui.write("A paragraph of more words than one line holds", .{ .wrap = .words });
    }
};

test "a weight that moves shapes its texts once for each face it goes through" {
    var none: void = {};
    var window: Window = try .initShared(testing.allocator, testing.io, &none, Weighing, .{}, .{ .sheet =
        \\@keyframes weigh { from { font-weight: 400 } to { font-weight: 800 } }
        \\.weighing { font-family: Roboto; animation: weigh 2s linear infinite }
        \\.spaced { letter-spacing: 2px }
    }, .{ .stack = .{
        .system_fonts = false,
        .files = &.{.{ .name = "Roboto-Subset.ttf", .bytes = @embedFile("testdata/fonts/Roboto-Subset.ttf") }},
    } });
    defer window.deinit();
    var held: usize = 0;
    var weights: std.enums.EnumSet(text.Font.Weight) = .empty;
    for (0..240) |frame| {
        try window.runTimers(.fromNanoseconds(@intCast(frame * 16_613_709)));
        try window.runFrameTimers();
        try window.frame();
        if (frame == 0) held = window.text.lines.count();
        try testing.expect(window.text.lines.count() <= 2 * held);
        weights.insert(window.core.views.items(.tape)[0].texts.items[0].font.weight);
    }
    try testing.expect(held != 0 and window.text.lines.count() == 2 * held);
    try testing.expect(weights.count() > 90);
}
