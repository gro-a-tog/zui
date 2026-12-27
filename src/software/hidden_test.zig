//! Tests that a draw which leaves out what an opaque record hides draws the
//! picture that one which draws every record does.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const style = @import("../style.zig");
const Renderer = @import("Renderer.zig");
const Tape = @import("../Tape.zig");
const TestWindow = @import("../testing.zig").Window;
const Ui = @import("../Ui.zig");
const video = @import("../video.zig");
const Color = geometry.Color;

/// A window of slabs one over another, each a view of its own.
const Pile = struct {
    insets: [6]style.Inset = undefined,

    pub const Props = struct { slabs: []const Slab.Props };

    pub fn render(pile: *Pile, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(0xf4f1ea) });
        defer ui.close(page);
        for (props.slabs, pile.insets[0..props.slabs.len], 0..) |slab, *inset, index| {
            const place = slab.place;
            inset.* = place.inset();
            _ = ui.mount(Slab, slab, .{
                .id = .index(@intCast(index)),
                .position = .absolute,
                .inset = inset,
                .width = .{ .fixed = half(place.w) },
                .height = .{ .fixed = half(place.h) },
            });
        }
    }
};

/// A box and three inside it, which may cut them, fade them or filter them.
const Slab = struct {
    insets: [3]style.Inset = undefined,

    pub const Props = struct {
        place: Place,
        effect: Effect,
        is_clip: bool,
        inner: [3]Place,
    };

    /// Where a box is, in halves of a pixel, and how it looks.
    const Place = struct {
        x: u16,
        y: u16,
        w: u16,
        h: u16,
        radius: u8,
        border: u8,
        color: Color,

        fn random(source: std.Random, across: u16, down: u16) Place {
            return .{
                .x = source.uintLessThan(u16, across / 2),
                .y = source.uintLessThan(u16, down / 2),
                .w = source.intRangeAtMost(u16, 20, across),
                .h = source.intRangeAtMost(u16, 20, down),
                .radius = if (source.boolean()) 0 else source.uintAtMost(u8, 24),
                .border = if (source.uintLessThan(u8, 3) == 0) source.uintAtMost(u8, 8) else 0,
                .color = .{ .r = source.int(u8), .g = source.int(u8), .b = source.int(u8), .a = if (source.uintLessThan(u8, 4) == 0) 90 else 255 },
            };
        }

        fn inset(place: Place) style.Inset {
            return .{ .left = .{ .fixed = half(place.x) }, .top = .{ .fixed = half(place.y) } };
        }

        fn box(place: Place) style.Box {
            return .{
                .width = .{ .fixed = half(place.w) },
                .height = .{ .fixed = half(place.h) },
                .radius = .all(@floatFromInt(place.radius)),
                .background = place.color,
                .border = .{ .widths = .all(half(place.border)), .color = .rgba(0x00000080) },
            };
        }
    };

    const Effect = enum { none, fade, blur, glass, multiply, group };

    fn random(source: std.Random) Slab.Props {
        var props: Slab.Props = .{
            .place = .random(source, 240, 180),
            .effect = if (source.boolean()) .none else source.enumValue(Effect),
            .is_clip = source.boolean(),
            .inner = undefined,
        };
        for (&props.inner) |*inner| inner.* = .random(source, 200, 150);
        return props;
    }

    pub fn render(slab: *Slab, ui: *Ui, props: Slab.Props) !void {
        var box = props.place.box();
        box.width = .fill;
        box.height = .fill;
        box.clip = props.is_clip;
        switch (props.effect) {
            .none => {},
            .fade => box.opacity = 0.6,
            .blur => box.filter = &.{.{ .blur = 2 }},
            .glass => box.backdrop_filter = &.{.{ .blur = 3 }},
            .multiply => box.blend = .multiply,
            // A group that changes nothing of what it holds.
            .group => box.filter = &.{.{ .brightness = 1 }},
        }
        const node = ui.open(box);
        defer ui.close(node);
        for (props.inner, &slab.insets) |place, *inset| {
            inset.* = place.inset();
            var inner = place.box();
            inner.position = .absolute;
            inner.inset = inset;
            ui.close(ui.open(inner));
        }
    }
};

fn half(steps: u16) f32 {
    return @as(f32, @floatFromInt(steps)) / 2;
}

test "a draw that leaves out what is under an opaque record draws the picture that every record draws" {
    var covered: u64 = 0;
    var drawn: u64 = 0;
    for (0..12) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        var prng: std.Random.DefaultPrng = .init(round);
        const source = prng.random();
        var slabs: [6]Slab.Props = undefined;
        for (&slabs) |*slab| slab.* = Slab.random(source);
        const scale = ([_]f32{ 1, 1.25, 2 })[round % 3];
        var window: TestWindow = try .init(testing.allocator, testing.io, Pile, .{ .slabs = &slabs }, .{ .has_damage = true, .size = .{ .w = 120, .h = 90 }, .scale = scale });
        defer window.deinit();
        const size = window.core.scene.pixelSize();
        var renderer: Renderer = try .init(testing.allocator, testing.io, .headless, size);
        defer renderer.deinit();
        var exhaustive: Renderer = try .init(testing.allocator, testing.io, .headless, size);
        defer exhaustive.deinit();
        exhaustive.is_exhaustive = true;
        for (0..8) |step| {
            errdefer std.debug.print("step {d}\n", .{step});
            if (step != 0) {
                const slab = &slabs[source.uintLessThan(usize, slabs.len)];
                // A new color keeps the texture of a group around it.
                if (source.boolean()) slab.inner[source.uintLessThan(usize, 3)].color = .rgb(source.int(u24)) else slab.* = Slab.random(source);
            }
            window.invalidate();
            if (!try window.core.update(&window.text)) continue;
            try renderer.draw(&window.core.scene);
            exhaustive.is_kept = false;
            for (exhaustive.kept.items) |*kept| kept.is_drawn = false;
            try exhaustive.draw(&window.core.scene);
            window.core.scene.uploads.clearRetainingCapacity();
            window.core.scene.upload_bytes.clearRetainingCapacity();
            window.core.scene.damage.clear();
            try testing.expectEqualSlices(u8, exhaustive.pixels(), renderer.pixels());
            covered += renderer.pixels_covered;
            drawn += renderer.pixels_drawn;
        }
    }
    // The piles hide something in a good part of what is drawn.
    try testing.expect(covered > drawn / 4);
}

/// A faded swatch with an opaque shutter over each half of it.
const Shutters = struct {
    pub const Props = struct { look: *const Look };

    const insets = [2]style.Inset{ .{ .left = .{ .fixed = 0 }, .top = .{ .fixed = 0 } }, .{ .left = .{ .fixed = 20 }, .top = .{ .fixed = 0 } } };

    const Look = struct { swatch: Color = .rgb(0xdc2626), is_shut: [2]bool = .{ true, true } };

    pub fn render(_: *Shutters, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        _ = ui.mount(Faded, .{ .color = props.look.swatch }, .{ .id = .named("faded"), .width = .fill, .height = .fill });
        for (props.look.is_shut, &insets, [2]Tape.Id{ .named("left"), .named("right") }) |is_shut, *inset, id| {
            if (is_shut) _ = ui.mount(Fill, .{ .color = .rgb(0x000000) }, .{ .id = id, .position = .absolute, .inset = inset, .width = .{ .fixed = 20 }, .height = .fill });
        }
    }

    const Faded = struct {
        pub const Props = struct { color: Color };

        pub fn render(_: *Faded, ui: *Ui, props: Faded.Props) !void {
            const faded = ui.open(.{ .width = .fill, .height = .fill, .opacity = 0.5, .background = .rgb(0xf4f1ea) });
            defer ui.close(faded);
            _ = ui.mount(Fill, .{ .color = props.color }, .{ .id = .named("swatch"), .width = .fill, .height = .fill });
        }
    };

    const Fill = struct {
        pub const Props = struct { color: Color };

        pub fn render(_: *Fill, ui: *Ui, props: Fill.Props) !void {
            ui.close(ui.open(.{ .width = .fill, .height = .fill, .background = props.color }));
        }
    };
};

test "a group that changed while opaque records hid it shows the change, whatever shows of it first" {
    var look: Shutters.Look = .{};
    var window: TestWindow = try .init(testing.allocator, testing.io, Shutters, .{ .look = &look }, .{ .has_damage = true, .size = .{ .w = 40, .h = 20 } });
    defer window.deinit();
    var renderer: Renderer = try .init(testing.allocator, testing.io, .headless, window.core.scene.pixelSize());
    defer renderer.deinit();
    const at = struct {
        fn pixel(from: *const Renderer, x: usize) [4]u8 {
            return from.pixels()[(10 * 40 + x) * 4 ..][0..4].*;
        }
    }.pixel;
    var shown: [5][2][4]u8 = undefined;
    for ([_]Shutters.Look{
        .{ .is_shut = .{ false, false } },
        .{},
        .{ .swatch = .rgb(0x2563eb) },
        .{ .swatch = .rgb(0x2563eb), .is_shut = .{ false, true } },
        .{ .swatch = .rgb(0x2563eb), .is_shut = .{ false, false } },
    }, &shown) |next, *halves| {
        look = next;
        window.invalidate();
        try testing.expect(try window.core.update(&window.text));
        try renderer.draw(&window.core.scene);
        window.core.scene.damage.clear();
        halves.* = .{ at(&renderer, 10), at(&renderer, 30) };
    }
    const black: [4]u8 = .{ 0, 0, 0, 255 };
    try testing.expectEqual([2][4]u8{ black, black }, shown[2]);
    try testing.expect(!std.meta.eql(shown[0][0], shown[3][0]));
    try testing.expectEqual(black, shown[3][1]);
    try testing.expectEqual(shown[3][0], shown[4][0]);
    try testing.expectEqual(shown[3][0], shown[4][1]);
}

/// A video with round corners on a sheet of glass, over a card with a shadow.
const Film = struct {
    pub const Props = struct { player: *video.Player };

    pub fn render(_: *Film, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(20), .background = .rgba(0xffffff60), .backdrop_filter = &.{.{ .blur = 4 }} });
        defer ui.close(page);
        const card = ui.open(.{ .position = .relative, .width = .fill, .height = .fill, .background = .rgba(0xf4f1eac0), .shadow = .{ .offset = .{ .x = 0, .y = 2 }, .blur = 12, .color = .rgba(0x00000060) } });
        defer ui.close(card);
        ui.write("Behind the video", .{});
        ui.video(props.player, .{ .position = .absolute, .inset = &.{ .left = .{ .fixed = 0 }, .top = .{ .fixed = 0 } }, .width = .fill, .height = .fill, .radius = .all(6) }, .{});
    }
};

test "a new picture of a video draws nothing of what the video hides but at its round corners" {
    const gpa = testing.allocator;
    const player = try video.Player.createMade(gpa, testing.io, .{ .width = 40, .height = 20, .count = 10 });
    defer player.destroy();
    var window: TestWindow = try .init(gpa, testing.io, Film, .{ .player = player }, .{ .has_damage = true, .size = .{ .w = 200, .h = 120 } });
    defer window.deinit();
    const core = &window.core;
    var renderer: Renderer = try .init(gpa, testing.io, .headless, core.scene.pixelSize());
    defer renderer.deinit();
    player.play();
    var hidden: u64 = 0;
    for (0..5) |index| {
        // The first draw starts the decoder.
        if (index != 0) player.waitQueued(1);
        const now: std.Io.Timestamp = .{ .nanoseconds = @as(i96, @intCast(index)) * 40 * std.time.ns_per_ms };
        try window.runTimers(now);
        try window.runFrameTimers();
        _ = try core.update(&window.text);
        try renderer.draw(&core.scene);
        core.scene.uploads.clearRetainingCapacity();
        core.scene.upload_bytes.clearRetainingCapacity();
        core.scene.damage.clear();
        hidden = renderer.pixels_covered;
    }
    try testing.expectEqual(160 * 80, renderer.pixels_drawn);
    // All but the four corners of six pixels.
    try testing.expectEqual(160 * 80 - 4 * 6 * 6, hidden);
}
