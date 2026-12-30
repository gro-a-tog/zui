//! Tests of values that change in every frame for longer than the tables of a
//! window have room for them.

const std = @import("std");
const testing = std.testing;
const Ui = @import("../../Ui.zig");
const Core = @import("../../Window.zig");
const TestWindow = @import("../../testing.zig").Window;
const examples = @import("examples.zig");
const style = @import("../../style.zig");

const word_count = 50;

/// A word whose spacing the body gives, in a view that nothing restyles while the
/// words of another move.
const Still = struct {
    pub const Props = struct {};

    const spacing: style.TextSpacing = .{ .wrapping = .{ .overflow_wrap = .break_word } };

    pub fn render(_: *Still, ui: *Ui, _: Props) !void {
        const box = ui.open(.{});
        defer ui.close(box);
        ui.styleText(.{ .spacing = &spacing });
        ui.write("abcdefghij", .{});
    }
};

/// A column of a still word, words each at its own place in one animation, and one
/// word that comes last.
const Words = struct {
    pub const Props = struct { has_last: *const bool };

    pub fn render(_: *Words, ui: *Ui, props: Props) !void {
        const column = ui.open(.{ .classes = examples.classes(&.{"column"}) });
        defer ui.close(column);
        _ = ui.mount(Still, .{}, .{});
        for (0..word_count) |i| {
            const word = ui.open(.{ .id = .index(i), .classes = examples.classes(&.{"word"}) });
            defer ui.close(word);
            ui.printCustom(word, "--at", "-{d}ms", .{@as(f64, @floatFromInt(i)) * 38.8513});
            ui.write("abcdefghij", .{});
        }
        if (!props.has_last.*) return;
        const last = ui.open(.{ .id = .named("last"), .classes = examples.classes(&.{"last"}) });
        defer ui.close(last);
        ui.write("abcdefghij", .{});
    }
};

const sheet =
    \\@property --gap { syntax: "<length>"; inherits: false; initial-value: 4px }
    \\@keyframes wide { from { --gap: 4px } to { --gap: 9px } }
    \\.column { display: flex; flex-direction: column; align-items: flex-start }
    \\.word { animation: wide 7.77s linear infinite; animation-delay: var(--at); letter-spacing: var(--gap) }
    \\.last { letter-spacing: 5px }
;

test "texts whose spacing moves in every frame keep it, and the window keeps few spacings" {
    var has_last = false;
    var window: TestWindow = try .init(testing.allocator, testing.io, Words, .{ .has_last = &has_last }, .{ .sheet = sheet });
    defer window.deinit();
    const core = &window.core;
    core.groups.limit = 2 * word_count;
    try window.frame();
    const narrowest = examples.rect(&window, .index(0)).w;
    for (1..30) |frame| {
        try window.runTimers(.fromNanoseconds(@intCast(frame * 16_613_709)));
        try window.runFrameTimers();
        try window.frame();
        // No frame runs a body, nor so `Window.render`.
        try testing.expectEqual(0, core.stats.views_rendered);
        try testing.expect(core.groups.count() <= core.groups.limit + word_count);
        try testing.expect(core.groups.spacings.?.values.count() <= core.groups.limit + 2 * word_count);
        const still = core.tapeOf(core.views.items(.children)[Core.root].items[0]);
        try testing.expectEqual(Still.spacing, core.groups.spacingOf(still.texts.items[0].spacing));
    }
    for (0..word_count) |i| {
        const text = examples.inherited(&window, .index(i));
        const gap = core.groups.spacingOf(text.spacing).letter_spacing;
        try testing.expect(gap > 4 and gap < 9);
        try testing.expectApproxEqAbs(narrowest + 10 * (gap - 4), examples.rect(&window, .index(i)).w, 1);
    }
    has_last = true;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(narrowest + 10, examples.rect(&window, .named("last")).w);
}

test "a window with more groups in use than it may keep does not forget them in each frame that steps" {
    const has_last = false;
    var window: TestWindow = try .init(testing.allocator, testing.io, Words, .{ .has_last = &has_last }, .{ .sheet = sheet });
    defer window.deinit();
    const groups = &window.core.groups;
    groups.limit = word_count / 2;
    var most: usize = 0;
    for (0..10) |frame| {
        try window.runTimers(.fromNanoseconds(@intCast(frame * 16_613_709)));
        try window.runFrameTimers();
        try window.frame();
        // Each frame brings a new one for each word.
        most = @max(most, groups.count());
    }
    try testing.expect(most > 2 * word_count);
}
