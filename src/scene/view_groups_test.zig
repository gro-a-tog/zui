//! Tests that an effect group draws all that the views inside its element
//! draw, past their slots too.

const std = @import("std");
const testing = std.testing;
const classesOf = @import("../css/cascade/examples.zig").classes;
const Ui = @import("../Ui.zig");

const Software = struct {
    pub const Platform = @import("../testing/Platform.zig");
    pub const Renderer = @import("../software/root.zig").Renderer;
    pub const Text = @import("../testing/Text.zig");
};
const Window = @import("../Window.zig").Window(Software);

fn declareInside(ui: *Ui) void {
    ui.close(ui.open(.{ .classes = classesOf(&.{"inside"}) }));
}

/// A view of what `declareInside` declares, in as many others as `depth`.
fn Inside(comptime depth: usize) type {
    return struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            if (depth == 0) return declareInside(ui);
            _ = ui.mount(Inside(depth - 1), .{}, .{});
        }
    };
}

/// A box around what `declareInside` declares, with `depth` views between.
const Page = struct {
    pub const Props = struct { depth: usize };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        const around = ui.open(.{ .classes = classesOf(&.{"around"}) });
        defer ui.close(around);
        switch (props.depth) {
            0 => declareInside(ui),
            1 => _ = ui.mount(Inside(0), .{}, .{}),
            else => _ = ui.mount(Inside(1), .{}, .{}),
        }
    }
};

/// Fails unless a window that `sheet` styles shows the same picture with no
/// view, with one and with two around the box inside.
fn expectSame(sheet: []const u8) !void {
    var plain: Window = try .init(testing.allocator, testing.io, Page, .{ .depth = 0 }, .{ .size = .{ .w = 100, .h = 60 }, .sheet = sheet });
    defer plain.deinit();
    try plain.frame();
    for (1..3) |depth| {
        var window: Window = try .init(testing.allocator, testing.io, Page, .{ .depth = depth }, .{ .size = .{ .w = 100, .h = 60 }, .sheet = sheet });
        defer window.deinit();
        try window.frame();
        try testing.expectEqualSlices(u8, plain.renderer.pixels(), window.renderer.pixels());
    }
}

test "an effect shows what the views inside its element draw past their slots" {
    inline for (.{
        "width: 20px; height: 20px; box-shadow: 0 0 8px black",
        "width: 40px; height: 30px",
        "width: 20px; height: 20px; position: relative; left: 15px",
    }) |inside| inline for (.{
        "opacity: 0.5",
        "filter: brightness(50%)",
        "filter: blur(2px)",
        "clip-path: inset(-5px)",
        "clip-path: circle(20px)",
        "mask-image: linear-gradient(black, transparent)",
        "mix-blend-mode: difference",
        "overflow: hidden; opacity: 0.5",
        "transform: translate(5px, 5px); opacity: 0.5",
    }) |effect| {
        errdefer std.debug.print("{s} around {s}\n", .{ effect, inside });
        try expectSame(".around { position: absolute; left: 30px; top: 20px; width: 20px; height: 20px; display: block; " ++ effect ++ " } .inside { display: block; background: green; " ++ inside ++ " }");
    };
}

test "an effect around another shows what the views inside both draw" {
    try expectSame(
        \\.around { position: absolute; left: 30px; top: 20px; width: 20px; height: 20px; display: block; opacity: 0.5 }
        \\.inside { display: block; background: green; width: 40px; height: 20px; filter: blur(2px) }
    );
}

/// A box around another of class `cut` that holds what `declareInside` declares, the
/// last two each in a view of their own where it `is_split`.
const Cut = struct {
    pub const Props = struct { is_split: bool };

    pub fn render(_: *Cut, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        const around = ui.open(.{ .classes = classesOf(&.{"around"}) });
        defer ui.close(around);
        if (props.is_split) {
            _ = ui.mount(Split, .{}, .{});
        } else {
            const cut = ui.open(.{ .classes = classesOf(&.{"cut"}) });
            defer ui.close(cut);
            declareInside(ui);
        }
    }

    const Split = struct {
        pub const Props = struct {};

        pub fn render(_: *Split, ui: *Ui, _: Split.Props) !void {
            const cut = ui.open(.{ .classes = classesOf(&.{"cut"}) });
            defer ui.close(cut);
            _ = ui.mount(Inside(0), .{}, .{});
        }
    };
};

test "an effect shows what a clip larger than its element leaves of a view" {
    inline for (.{ "opacity: 0.5", "filter: blur(2px)", "transform: translate(5px, 5px); opacity: 0.5" }) |effect| inline for (.{ "", "transform: translateX(0)", "position: relative; z-index: 1" }) |inside| {
        errdefer std.debug.print("{s} around {s}\n", .{ effect, inside });
        const sheet = ".around { position: absolute; left: 30px; top: 20px; width: 20px; height: 20px; display: block; " ++ effect ++ " } " ++
            ".cut { display: block; width: 40px; height: 30px; overflow: hidden } .inside { display: block; background: green; width: 60px; height: 50px; " ++ inside ++ " }";
        var plain: Window = try .init(testing.allocator, testing.io, Cut, .{ .is_split = false }, .{ .size = .{ .w = 100, .h = 60 }, .sheet = sheet });
        defer plain.deinit();
        try plain.frame();
        var split: Window = try .init(testing.allocator, testing.io, Cut, .{ .is_split = true }, .{ .size = .{ .w = 100, .h = 60 }, .sheet = sheet });
        defer split.deinit();
        try split.frame();
        try testing.expectEqualSlices(u8, plain.renderer.pixels(), split.renderer.pixels());
    };
}

/// `Inside` in a box that keeps its size, in a box of its own around it.
const Boxed = struct {
    pub const Props = struct {};

    pub fn render(_: *Boxed, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        const around = ui.open(.{ .classes = classesOf(&.{"around"}) });
        defer ui.close(around);
        _ = ui.mount(Hovered("only"), .{}, .{});
    }
};

/// A view of a box of class `name` around what `declareInside` declares.
fn Hovered(comptime name: []const u8) type {
    return struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const box = ui.open(.{ .classes = classesOf(&.{ "box", name }) });
            defer ui.close(box);
            declareInside(ui);
        }
    };
}

test "an effect shows what a view inside it draws once that alone changed" {
    const sheet =
        \\.around { position: absolute; left: 30px; top: 20px; width: 20px; height: 20px; display: block; opacity: 0.5 }
        \\.box { display: block; width: 20px; height: 20px }
        \\.inside { display: block; background: green; width: 20px; height: 20px }
        \\
    ;
    inline for (.{ "width: 40px; height: 30px", "box-shadow: 0 0 8px black", "outline: 6px solid black", "translate: 10px 5px", "position: relative; left: 15px" }) |declared| {
        errdefer std.debug.print("{s}\n", .{declared});
        const changed = " .inside { " ++ declared ++ " }";
        var window: Window = try .init(testing.allocator, testing.io, Boxed, .{}, .{ .size = .{ .w = 100, .h = 60 }, .sheet = sheet ++ ".box:hover" ++ changed });
        defer window.deinit();
        try window.frame();
        for ([_]f32{ 35, 45, 5 }, [_][]const u8{ sheet ++ ".box" ++ changed, sheet ++ ".box" ++ changed, sheet }) |x, expected| {
            try window.dispatch(.{ .pointer_move = .{ .x = x, .y = 25 } });
            try window.frame();
            var renewed: Window = try .init(testing.allocator, testing.io, Boxed, .{}, .{ .size = .{ .w = 100, .h = 60 }, .sheet = expected });
            defer renewed.deinit();
            try renewed.frame();
            try testing.expectEqualSlices(u8, renewed.renderer.pixels(), window.renderer.pixels());
        }
    }
}

test "an effect shows a shadow and an outline that grow step by step in a view inside it" {
    const before = .{ "box-shadow: 0 0 0 ", "box-shadow: 1px 0 0 0 blue, 0 0 0 ", "outline: solid black " };
    inline for (before, .{ " black", " black", "" }) |start, end| inline for (.{ "opacity: 0.5", "filter: brightness(50%)", "filter: blur(2px)", "mix-blend-mode: difference" }) |effect| {
        errdefer std.debug.print("{s} {s}\n", .{ effect, start });
        const sheet = ".around { position: absolute; left: 30px; top: 20px; width: 20px; height: 20px; display: block; " ++ effect ++ " } .box, .inside { display: block; width: 20px; height: 20px } .inside { background: green; " ++ start ++ "0" ++ end ++ " } ";
        var window: Window = try .init(testing.allocator, testing.io, Boxed, .{}, .{ .size = .{ .w = 100, .h = 60 }, .sheet = sheet ++ ".inside { transition: box-shadow 1s linear, outline-width 1s linear } .box:hover .inside { " ++ start ++ "8px" ++ end ++ " }" });
        defer window.deinit();
        try window.frame();
        try window.runTimers(.zero);
        try window.dispatch(.{ .pointer_move = .{ .x = 35, .y = 25 } });
        inline for (.{ 0, 250, 500, 1000 }, .{ "0px", "2px", "4px", "8px" }) |ms, spread| {
            try window.runTimers(.fromNanoseconds(ms * std.time.ns_per_ms));
            try window.runFrameTimers();
            try window.frame();
            var still: Window = try .init(testing.allocator, testing.io, Boxed, .{}, .{ .size = .{ .w = 100, .h = 60 }, .sheet = sheet ++ ".inside { " ++ start ++ spread ++ end ++ " }" });
            defer still.deinit();
            try still.frame();
            try testing.expectEqualSlices(u8, still.renderer.pixels(), window.renderer.pixels());
        }
    };
}

/// A view around a view in a box, which is of the class `on` while `is_on`.
const Toggled = struct {
    pub const Props = struct { is_on: *const bool };

    pub fn render(_: *Toggled, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        _ = ui.mount(Middle, .{ .is_on = props.is_on.* }, .{});
    }
};

const Middle = struct {
    pub const Props = struct { is_on: bool };

    pub fn render(_: *Middle, ui: *Ui, props: Props) !void {
        const block = ui.open(.{ .display = .block });
        defer ui.close(block);
        const around = ui.open(.{ .classes = if (props.is_on) classesOf(&.{ "around", "on" }) else classesOf(&.{"around"}) });
        defer ui.close(around);
        _ = ui.mount(Hovered("only"), .{}, .{});
    }
};

test "a view shows all it draws again once an effect around it is gone" {
    inline for (.{ "clip-path: inset(3px)", "clip-path: circle(5px)", "mask-image: linear-gradient(black, transparent)", "opacity: 0.5", "filter: blur(2px)" }) |effect| {
        errdefer std.debug.print("{s}\n", .{effect});
        const options: Window.Options = .{ .size = .{ .w = 100, .h = 60 }, .sheet = ".box, .around { display: block; width: 20px; height: 20px } .inside { display: block; background: green; width: 20px; height: 20px } .on { " ++ effect ++ " }" };
        var is_on = false;
        var window: Window = try .init(testing.allocator, testing.io, Toggled, .{ .is_on = &is_on }, options);
        defer window.deinit();
        try window.frame();
        for (0..4) |_| {
            is_on = !is_on;
            window.invalidate();
            try window.frame();
            try window.frame();
            var renewed: Window = try .init(testing.allocator, testing.io, Toggled, .{ .is_on = &is_on }, options);
            defer renewed.deinit();
            try renewed.frame();
            try testing.expectEqualSlices(u8, renewed.renderer.pixels(), window.renderer.pixels());
        }
    }
}

/// Two views in a box that is as large as both, each of a box of its own.
const Pair = struct {
    pub const Props = struct {};

    pub fn render(_: *Pair, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        const around = ui.open(.{ .classes = classesOf(&.{"around"}) });
        defer ui.close(around);
        _ = ui.mount(Hovered("upper"), .{}, .{});
        _ = ui.mount(Hovered("lower"), .{}, .{});
    }
};

test "an effect shows what each of two views inside it draws while the pointer goes between them" {
    const sheet =
        \\.around { position: absolute; left: 30px; top: 10px; width: 20px; height: 40px; display: block; opacity: 0.5 }
        \\.box { display: block; width: 20px; height: 20px }
        \\.inside { display: block; background: green; width: 10px; height: 10px }
        \\
    ;
    // The first stays in the box around both views, the second passes it on
    // each side, and the last two pass it from one of the views alone.
    inline for (.{ "width: 20px; height: 20px", "box-shadow: 0 0 8px black", "box-shadow: 5px -15px black", "box-shadow: 5px 25px black" }) |declared| {
        errdefer std.debug.print("{s}\n", .{declared});
        const changed = " .inside { " ++ declared ++ " }";
        var window: Window = try .init(testing.allocator, testing.io, Pair, .{}, .{ .size = .{ .w = 100, .h = 60 }, .sheet = sheet ++ ".box:hover" ++ changed });
        defer window.deinit();
        try window.frame();
        const upper = sheet ++ ".upper" ++ changed;
        const lower = sheet ++ ".lower" ++ changed;
        for ([_]f32{ 12, 32, 12, 2, 32 }, [_][]const u8{ upper, lower, upper, sheet, lower }) |y, expected| {
            try window.dispatch(.{ .pointer_move = .{ .x = 32, .y = y } });
            try window.frame();
            var renewed: Window = try .init(testing.allocator, testing.io, Pair, .{}, .{ .size = .{ .w = 100, .h = 60 }, .sheet = expected });
            defer renewed.deinit();
            try renewed.frame();
            try testing.expectEqualSlices(u8, renewed.renderer.pixels(), window.renderer.pixels());
        }
    }
}

/// `Pair` in an element that a transform puts into a plane.
const Turned = struct {
    pub const Props = struct {};

    pub fn render(_: *Turned, ui: *Ui, _: Props) !void {
        const turned = ui.open(.{ .classes = classesOf(&.{"turned"}) });
        defer ui.close(turned);
        const around = ui.open(.{ .classes = classesOf(&.{"around"}) });
        defer ui.close(around);
        _ = ui.mount(Hovered("upper"), .{}, .{});
        _ = ui.mount(Hovered("lower"), .{}, .{});
    }
};

test "an effect in a plane shows what a view inside it draws while the pointer goes over that" {
    const sheet =
        \\.around { position: absolute; left: 30px; top: 10px; width: 20px; height: 40px; display: block; opacity: 0.5 }
        \\.box { display: block; width: 20px; height: 20px }
        \\.inside { display: block; background: green; width: 10px; height: 10px }
        \\
    ;
    const changed = " .inside { width: 30px; height: 20px }";
    inline for (.{ "will-change: transform", "transform: rotateY(20deg)", "transform: translateZ(0)" }) |declared| {
        errdefer std.debug.print("{s}\n", .{declared});
        const turned = sheet ++ ".turned { display: block; width: 100px; height: 60px; " ++ declared ++ " } ";
        var window: Window = try .init(testing.allocator, testing.io, Turned, .{}, .{ .size = .{ .w = 100, .h = 60 }, .sheet = turned ++ ".box:hover" ++ changed });
        defer window.deinit();
        try window.frame();
        for ([_]f32{ 12, 32, 2 }, [_][]const u8{ turned ++ ".upper" ++ changed, turned ++ ".lower" ++ changed, turned }) |y, expected| {
            try window.dispatch(.{ .pointer_move = .{ .x = 35, .y = y } });
            try window.frame();
            var renewed: Window = try .init(testing.allocator, testing.io, Turned, .{}, .{ .size = .{ .w = 100, .h = 60 }, .sheet = expected });
            defer renewed.deinit();
            try renewed.frame();
            try testing.expectEqualSlices(u8, renewed.renderer.pixels(), window.renderer.pixels());
        }
    }
}
