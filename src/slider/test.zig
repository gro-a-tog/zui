//! Tests of a slider through the whole frame, as a person uses one: the
//! pointer, the keys, the direction it reads in, a sheet, and a tool that
//! reads the window.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const input = @import("../input.zig");
const scene = @import("../scene.zig");
const slider = @import("../slider.zig");
const Harness = @import("../testing.zig").Harness;
const Ui = @import("../Ui.zig");
const Rect = geometry.Rect;

const test_keymap = input.default_keymap ++ slider.keymap;

/// What the panel's body saw.
const Log = struct {
    runs: u32 = 0,
    value: f32 = 0,
    changes: u32 = 0,
    releases: u32 = 0,
};

/// A page with one slider, whose value the view keeps.
const Panel = struct {
    value: ?f32 = null,

    pub const Props = struct {
        log: *Log,
        options: *const slider.Options,
        is_rtl: bool = false,
    };

    pub fn render(self: *Panel, ui: *Ui, props: Props) !void {
        props.log.runs += 1;
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(20) });
        defer ui.close(page);
        if (props.is_rtl) ui.styleDirection(.right_to_left);
        var options = props.options.*;
        options.value = self.value orelse options.value;
        const result = ui.slider(.named("level"), options);
        if (result.changed) |value| {
            self.value = value;
            props.log.changes += 1;
        }
        if (result.was_released) props.log.releases += 1;
        props.log.value = self.value orelse options.value;
    }
};

const level: Harness.Target = .{ .id = .named("level") };
const track: Harness.Target = .{ .id = .named("track"), .in = .named("level") };
const fill: Harness.Target = .{ .id = .named("fill"), .in = .named("level") };
const thumb: Harness.Target = .{ .id = .named("thumb"), .in = .named("level") };

fn rectOf(driver: *const Harness.Driver, target: Harness.Target) !Rect {
    return (try driver.find(target)).rect;
}

fn middleX(rect: Rect) f32 {
    return rect.x + rect.w / 2;
}

fn middleY(rect: Rect) f32 {
    return rect.y + rect.h / 2;
}

test "a slider's fill is its value's share of the track, and its thumb's middle is on the fill's end" {
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Panel, .{ .log = &log, .options = &.{ .value = 0.25 } }, .{});
    const on = try rectOf(driver, track);
    const filled = try rectOf(driver, fill);
    const knob = try rectOf(driver, thumb);
    // The slider's 160, less its border and the room for half a thumb at
    // each end.
    try testing.expectEqual(142, on.w);
    try testing.expectEqual(on.x, filled.x);
    // Layout places on whole pixels.
    try testing.expectApproxEqAbs(on.w * 0.25, filled.w, 0.51);
    try testing.expectApproxEqAbs(filled.x + filled.w, middleX(knob), 0.01);
    try testing.expectApproxEqAbs(middleY(on), middleY(knob), 0.01);
}

test "a click on the track and a drag of the thumb put the thumb's middle under the pointer" {
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Panel, .{ .log = &log, .options = &.{ .value = 0.25 } }, .{});
    const on = try rectOf(driver, track);
    const root = try rectOf(driver, level);

    // Three quarters along the track.
    try driver.clickAt(level, .{ .x = (on.x - root.x) + on.w * 0.75, .y = root.h / 2 });
    try testing.expectApproxEqAbs(0.75, log.value, 0.001);
    try testing.expectApproxEqAbs(on.x + on.w * 0.75, middleX(try rectOf(driver, thumb)), 0.51);

    // A drag of the thumb back by half the track.
    try driver.drag(thumb, .{ .x = -on.w * 0.5, .y = 30 }, 4);
    // The press was on the whole pixel the thumb's middle is drawn at.
    try testing.expectApproxEqAbs(0.25, log.value, 0.005);
    try testing.expectEqual(1, log.releases);

    // Past either end, the value is the end.
    try driver.drag(thumb, .{ .x = -500, .y = 0 }, 2);
    try testing.expectEqual(0, log.value);
    try driver.drag(thumb, .{ .x = 900, .y = 0 }, 2);
    try testing.expectEqual(1, log.value);
}

test "the arrows step a slider, Page Up and Page Down step ten times as far, and Home and End go to its ends" {
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const driver = try harness.openWindow(Panel, .{ .log = &log, .options = &.{ .value = 20, .min = 0, .max = 100, .step = 5 } }, .{});
    try driver.focus(level);
    try driver.key("right");
    try testing.expectEqual(25, log.value);
    try driver.key("up");
    try testing.expectEqual(30, log.value);
    try driver.key("left");
    try driver.key("down");
    try testing.expectEqual(20, log.value);
    try driver.key("page_up");
    try testing.expectEqual(70, log.value);
    try driver.key("page_up");
    try testing.expectEqual(100, log.value);
    // At an end a step changes nothing, and the body hears of no change.
    const changes = log.changes;
    try driver.key("right");
    try testing.expectEqual(100, log.value);
    try testing.expectEqual(changes, log.changes);
    try driver.key("page_down");
    try testing.expectEqual(50, log.value);
    try driver.key("home");
    try testing.expectEqual(0, log.value);
    try driver.key("left");
    try testing.expectEqual(0, log.value);
    try driver.key("end");
    try testing.expectEqual(100, log.value);
}

test "a slider with a step stops at its stops under the pointer, and one with none moves a hundredth by a key" {
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const stepped = try harness.openWindow(Panel, .{ .log = &log, .options = &.{ .value = 0, .min = 0, .max = 10, .step = 2.5 } }, .{});
    const on = try rectOf(stepped, track);
    const root = try rectOf(stepped, level);
    // 60% of the way is 6, whose nearest stop is 5.
    try stepped.clickAt(level, .{ .x = (on.x - root.x) + on.w * 0.6, .y = root.h / 2 });
    try testing.expectEqual(5, log.value);
    try stepped.clickAt(level, .{ .x = (on.x - root.x) + on.w * 0.9, .y = root.h / 2 });
    try testing.expectEqual(10, log.value);

    var free_log: Log = .{};
    const free = try harness.openWindow(Panel, .{ .log = &free_log, .options = &.{ .value = 0.5 } }, .{});
    try free.focus(level);
    try free.key("right");
    try testing.expectApproxEqAbs(0.51, free_log.value, 0.0001);
}

test "a slider that reads right to left fills from its right, and its left arrow increases it" {
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const driver = try harness.openWindow(Panel, .{ .log = &log, .options = &.{ .value = 0.25 }, .is_rtl = true }, .{});
    const on = try rectOf(driver, track);
    const filled = try rectOf(driver, fill);
    try testing.expectApproxEqAbs(on.w * 0.25, filled.w, 0.51);
    try testing.expectApproxEqAbs(on.x + on.w, filled.x + filled.w, 0.01);
    try testing.expectApproxEqAbs(filled.x, middleX(try rectOf(driver, thumb)), 0.01);

    // A click a tenth from the left end is nine tenths of the way.
    const root = try rectOf(driver, level);
    try driver.clickAt(level, .{ .x = (on.x - root.x) + on.w * 0.1, .y = root.h / 2 });
    try testing.expectApproxEqAbs(0.9, log.value, 0.005);
    try driver.key("left");
    try testing.expectApproxEqAbs(0.91, log.value, 0.005);
    try driver.key("right");
    try driver.key("right");
    try testing.expectApproxEqAbs(0.89, log.value, 0.005);
    // Up is more whichever way it reads.
    try driver.key("up");
    try testing.expectApproxEqAbs(0.9, log.value, 0.005);
    try driver.key("home");
    try testing.expectEqual(0, log.value);
    // Empty, it still knows its start is at the right.
    try driver.key("left");
    try testing.expectApproxEqAbs(0.01, log.value, 0.0001);
}

test "an upright slider fills from its foot, and the pointer sets it along its height" {
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const driver = try harness.openWindow(Panel, .{ .log = &log, .options = &.{ .value = 0.25, .orientation = .vertical } }, .{});
    const on = try rectOf(driver, track);
    const filled = try rectOf(driver, fill);
    try testing.expectEqual(142, on.h);
    try testing.expectEqual(4, on.w);
    try testing.expectApproxEqAbs(on.h * 0.25, filled.h, 0.51);
    try testing.expectApproxEqAbs(on.y + on.h, filled.y + filled.h, 0.01);
    const knob = try rectOf(driver, thumb);
    try testing.expectApproxEqAbs(filled.y, middleY(knob), 0.01);
    try testing.expectApproxEqAbs(middleX(on), middleX(knob), 0.01);

    // A fifth down from the head is four fifths of the way.
    const root = try rectOf(driver, level);
    try driver.clickAt(level, .{ .x = root.w / 2, .y = (on.y - root.y) + on.h * 0.2 });
    try testing.expectApproxEqAbs(0.8, log.value, 0.005);
    try driver.drag(thumb, .{ .x = 40, .y = on.h * 0.5 }, 3);
    try testing.expectApproxEqAbs(0.3, log.value, 0.008);
    try driver.key("up");
    try testing.expectApproxEqAbs(0.31, log.value, 0.008);
}

test "a disabled slider takes no click, no drag, no key and not the focus" {
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const driver = try harness.openWindow(Panel, .{ .log = &log, .options = &.{ .value = 0.25, .disabled = true } }, .{});
    try driver.click(level);
    try driver.drag(thumb, .{ .x = 50, .y = 0 }, 2);
    try testing.expectError(error.NotFocusable, driver.focus(level));
    try driver.key("right");
    try testing.expectEqual(0.25, log.value);
    try testing.expectEqual(0, log.changes);
}

test "a tool that reads the window is told a slider's role, its name and, in the name, its value" {
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const driver = try harness.openWindow(Panel, .{ .log = &log, .options = &.{ .value = 0.25, .name = "Level" } }, .{ .size = .{ .w = 300, .h = 200 } });
    try driver.enableAccessibility();
    try driver.expectAccessible(
        \\window '' [active] at 0,0 300x200
        \\  slider 'Level, 25 percent' [focusable] at 20,20 160x22 actions=click,focus
        \\
    );
    try driver.focus(level);
    try driver.key("end");
    _ = try driver.findAccessible(.{ .role = .slider, .name = "Level, 100 percent" });

    // What the author says the value reads as takes the place of the share.
    var named_log: Log = .{};
    const named = try harness.openWindow(Panel, .{ .log = &named_log, .options = &.{ .value = 30, .max = 120, .name = "Seek", .value_text = "0:30 of 2:00", .disabled = true } }, .{ .size = .{ .w = 300, .h = 200 } });
    try named.enableAccessibility();
    try named.expectAccessible(
        \\window '' [active] at 0,0 300x200
        \\  slider 'Seek, 0:30 of 2:00' [disabled] at 20,20 160x22
        \\
    );
}

/// A sheet that makes every part another size and color than zui's own
/// look, with the thumb inside the track as HTML's range input has it.
const custom_sheet =
    \\.page { width: 100%; height: 100%; padding: 20px; }
    \\.slider { display: flex; flex-direction: row; align-items: center; width: 240px; height: 30px; padding: 0; border: 0; }
    \\.slider-track { align-items: center; width: 100%; height: 10px; padding-inline-end: 20px; background-color: #101010; border-radius: 5px; }
    \\.slider-fill { height: 100%; background-color: #00ff00; }
    \\.slider-thumb { flex-shrink: 0; width: 20px; height: 20px; margin: -5px 0; background-color: #ff0000; }
    \\.slider-thumb:hover { background-color: #ff00ff; }
    \\.slider:state(dragging) .slider-thumb { background-color: #0000ff; }
    \\.slider:disabled .slider-fill { background-color: #808080; }
    \\.slider.loud .slider-fill { background-color: #ffff00; }
    \\
;

fn colorOf(driver: *const Harness.Driver, rect: Rect) !?geometry.Color {
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    var found: ?geometry.Color = null;
    for (records) |record| {
        if (record.kind != .quad) continue;
        if (record.rect.x == rect.x and record.rect.y == rect.y and record.rect.w == rect.w and record.rect.h == rect.h) found = record.color;
    }
    return found;
}

test "a sheet styles each part of a slider by its class, its states among them, and the pointer follows what the sheet made of it" {
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const driver = try harness.openWindow(Panel, .{ .log = &log, .options = &.{ .value = 0.5 } }, .{ .sheet = custom_sheet });

    // The page's padding of 20 is a field in Zig, which the sheet leaves.
    const on = try rectOf(driver, track);
    const filled = try rectOf(driver, fill);
    const knob = try rectOf(driver, thumb);
    try testing.expectEqual(Rect{ .x = 20, .y = 30, .w = 240, .h = 10 }, on);
    // Half of the track's content box, which is its width less its padding.
    try testing.expectEqual(Rect{ .x = 20, .y = 30, .w = 110, .h = 10 }, filled);
    try testing.expectEqual(Rect{ .x = 130, .y = 25, .w = 20, .h = 20 }, knob);
    try testing.expectEqual(geometry.Color.rgb(0x101010), (try colorOf(driver, on)).?);
    try testing.expectEqual(geometry.Color.rgb(0x00ff00), (try colorOf(driver, filled)).?);
    try testing.expectEqual(geometry.Color.rgb(0xff0000), (try colorOf(driver, knob)).?);

    // The thumb's middle comes under the pointer, though the fill ends at
    // the thumb's edge here: 165 is 10 past the end of a fill of 155.
    try driver.clickAt(level, .{ .x = 165, .y = 15 });
    try testing.expectApproxEqAbs(155.0 / 220.0, log.value, 0.003);
    try testing.expectApproxEqAbs(185, middleX(try rectOf(driver, thumb)), 0.51);

    // The pointer is over the thumb, which shows the sheet's hover look.
    try testing.expectEqual(geometry.Color.rgb(0xff00ff), (try colorOf(driver, try rectOf(driver, thumb))).?);

    // While the thumb is dragged the slider has the state `dragging`.
    const at = (try driver.find(thumb)).center();
    try driver.act(&.{
        .{ .pointer_move = at },
        .{ .pointer_button = .{ .position = at, .button = .left, .pressed = true } },
    });
    try driver.moveTo(.{ .x = at.x - 55, .y = at.y });
    try testing.expectEqual(geometry.Color.rgb(0x0000ff), (try colorOf(driver, try rectOf(driver, thumb))).?);
    try driver.release();
    try testing.expectApproxEqAbs(100.0 / 220.0, log.value, 0.003);
    try driver.moveTo(.{ .x = 5, .y = 150 });
    try testing.expectEqual(geometry.Color.rgb(0xff0000), (try colorOf(driver, try rectOf(driver, thumb))).?);
}

test "a sheet styles a disabled slider and one with a class of the author's" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Log = .{};
    const disabled = try harness.openWindow(Panel, .{ .log = &log, .options = &.{ .value = 0.5, .disabled = true } }, .{ .sheet = custom_sheet });
    try testing.expectEqual(geometry.Color.rgb(0x808080), (try colorOf(disabled, try rectOf(disabled, fill))).?);

    const loud = try harness.openWindow(Panel, .{ .log = &log, .options = &.{ .value = 0.5, .classes = &.{.named("loud")} } }, .{ .sheet = custom_sheet });
    try testing.expectEqual(geometry.Color.rgb(0xffff00), (try colorOf(loud, try rectOf(loud, fill))).?);
}

/// The records a window draws that show: a slider with no sheet keeps one
/// for its border, which is clear until it has the focus.
fn visibleRecords(driver: *const Harness.Driver) ![]scene.Record {
    const records = try driver.records(testing.allocator);
    var kept: usize = 0;
    for (records) |record| {
        if (record.color.a == 0 and record.border_color.a == 0) continue;
        records[kept] = record;
        kept += 1;
    }
    return testing.allocator.realloc(records, kept);
}

test "a slider in a window with no sheet looks as zui's sheet draws it" {
    const cases = [_]slider.Options{
        .{ .value = 0.25 },
        .{ .value = 0 },
        .{ .value = 1 },
        .{ .value = 0.6, .disabled = true },
        .{ .value = 0.4, .orientation = .vertical },
        .{ .value = 0.4, .orientation = .vertical, .disabled = true },
    };
    for (&cases) |*options| {
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var log: Log = .{};
        const plain = try harness.openWindow(Panel, .{ .log = &log, .options = options }, .{});
        // The page's padding is a field in Zig, which the sheet leaves. A
        // sheet that says nothing leaves the slider to its look, which
        // the slider gives the window as rules.
        const sheeted = try harness.openWindow(Panel, .{ .log = &log, .options = options }, .{ .sheet = "" });
        const drawn = try visibleRecords(plain);
        defer testing.allocator.free(drawn);
        const styled = try visibleRecords(sheeted);
        defer testing.allocator.free(styled);
        try testing.expectEqualSlices(scene.Record, drawn, styled);
        // The track, the fill and the thumb.
        try testing.expectEqual(3, drawn.len);
    }
}

test "a slider whose window gets its sheet after its first frame, then another and then none, is drawn as one whose window started so" {
    // Each is what a program might give: every part restyled, one rule
    // over zui's look, no sheet, and zui's old name in front of a rule.
    const sheets = [_]?[]const u8{
        custom_sheet,
        ".slider-fill { background-color: #00ff00; }",
        null,
        slider.sheet ++ ".slider-thumb { width: 30px; }",
        custom_sheet,
        "",
    };
    const options: slider.Options = .{ .value = 0.25 };
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Log = .{};
    const late = try harness.openWindow(Panel, .{ .log = &log, .options = &options }, .{});
    for (sheets) |sheet| {
        try late.window.core.setSheet(sheet, null);
        try late.window.frame();
        try late.settle();
        const fresh = try harness.openWindow(Panel, .{ .log = &log, .options = &options }, .{ .sheet = sheet });
        const drawn = try late.records(testing.allocator);
        defer testing.allocator.free(drawn);
        const wanted = try fresh.records(testing.allocator);
        defer testing.allocator.free(wanted);
        try testing.expectEqualSlices(scene.Record, wanted, drawn);
    }
}

test "a slider that moves runs its fill and its thumb to the value it is given, over the time, with no body run" {
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const moving: slider.Options = .{ .value = 0.25, .motion = .{ .to = 1, .duration = .fromSeconds(10) } };
    const driver = try harness.openWindow(Panel, .{ .log = &log, .options = &moving }, .{});
    const on = try rectOf(driver, track);
    try testing.expectApproxEqAbs(on.w * 0.25, (try rectOf(driver, fill)).w, 0.51);
    const runs = log.runs;

    try harness.advance(.fromSeconds(4));
    try testing.expectApproxEqAbs(on.w * 0.55, (try rectOf(driver, fill)).w, 0.51);
    const filled = try rectOf(driver, fill);
    try testing.expectApproxEqAbs(filled.x + filled.w, middleX(try rectOf(driver, thumb)), 0.01);
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    try testing.expect(driver.window.hasFrameTimers());

    try harness.advance(.fromSeconds(4));
    try testing.expectApproxEqAbs(on.w * 0.85, (try rectOf(driver, fill)).w, 0.51);
    try harness.advance(.fromSeconds(2));
    try testing.expectEqual(on.w, (try rectOf(driver, fill)).w);
    // At its end it stays, and asks for no frame.
    try harness.advance(.fromSeconds(1));
    try testing.expectEqual(on.w, (try rectOf(driver, fill)).w);
    try testing.expect(!driver.window.hasFrameTimers());
    try testing.expectEqual(runs, log.runs);
}

test "a slider that moves starts again from the value each render hands it, and one that never moved keeps nothing" {
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    var options: slider.Options = .{ .value = 0, .motion = .{ .to = 1, .duration = .fromSeconds(10) } };
    const driver = try harness.openWindow(Panel, .{ .log = &log, .options = &options }, .{});
    const on = try rectOf(driver, track);
    try testing.expectEqual(1, driver.window.core.element_states.entries.count());
    try harness.advance(.fromSeconds(5));
    try testing.expectApproxEqAbs(on.w * 0.5, (try rectOf(driver, fill)).w, 0.51);

    // A key sets the value, and the body that renders for it hands the
    // slider that value: the fill runs on from there, at the pace of the
    // whole way in ten seconds.
    try driver.focus(level);
    try driver.key("home");
    try driver.key("page_up");
    try testing.expectApproxEqAbs(0.1, log.value, 0.0001);
    options.motion = .{ .to = 1, .duration = .fromSeconds(9) };
    driver.window.invalidate();
    try harness.advance(.zero);
    try testing.expectApproxEqAbs(on.w * 0.1, (try rectOf(driver, fill)).w, 0.51);
    try harness.advance(.fromSeconds(3));
    try testing.expectApproxEqAbs(on.w * 0.4, (try rectOf(driver, fill)).w, 0.51);

    // At rest it stands at its value and asks for no frame.
    options.motion = null;
    driver.window.invalidate();
    try harness.advance(.fromSeconds(1));
    try testing.expectApproxEqAbs(on.w * 0.1, (try rectOf(driver, fill)).w, 0.51);
    try testing.expect(!driver.window.hasFrameTimers());
    try harness.advance(.fromSeconds(1));
    try testing.expectEqual(0, driver.lastFrame().frames);

    var still_log: Log = .{};
    const still = try harness.openWindow(Panel, .{ .log = &still_log, .options = &.{ .value = 0.5 } }, .{});
    try still.click(level);
    try testing.expectEqual(0, still.window.core.element_states.entries.count());
}

test "a slider's warm frame allocates nothing, at rest and while it moves" {
    for ([_]?slider.Motion{ null, .{ .to = 1, .duration = .fromSeconds(100) } }) |motion| {
        var log: Log = .{};
        var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
        defer harness.deinit();
        const options: slider.Options = .{ .value = 0.5, .name = "Level", .motion = motion };
        const driver = try harness.openWindow(Panel, .{ .log = &log, .options = &options }, .{});
        try driver.focus(level);
        // Warm: each key renders the body, and each advance steps the fill.
        for (0..3) |_| {
            try driver.key("right");
            try driver.key("left");
            try harness.advance(.fromMilliseconds(16));
        }
        const before = harness.counter.allocations;
        try driver.key("right");
        try driver.key("left");
        try harness.advance(.fromMilliseconds(16));
        try harness.advance(.fromMilliseconds(16));
        try testing.expectEqual(before, harness.counter.allocations);
    }
}
