//! Tests of how many faces the font stack holds open while a font moves.

const std = @import("std");
const testing = std.testing;
const zui = @import("zui");
const text = zui.text;
const Text = @import("Text.zig");

const Window = zui.Window(struct {
    pub const Platform = zui.testing.Backend.Platform;
    pub const Renderer = zui.testing.Backend.Renderer;
    pub const Text = @import("Text.zig");
});

const inter: text.Font = .{ .family = .named("Inter") };

/// The glyphs of `line` in face `id` at 16 pixels, and the width and height of
/// the bitmap of the first.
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
