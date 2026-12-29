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

/// `Inside` in a box that keeps its size, in a box of its own around it.
const Boxed = struct {
    pub const Props = struct {};

    pub fn render(_: *Boxed, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        const around = ui.open(.{ .classes = classesOf(&.{"around"}) });
        defer ui.close(around);
        _ = ui.mount(Hovered, .{}, .{});
    }

    const Hovered = struct {
        pub const Props = struct {};

        pub fn render(_: *Hovered, ui: *Ui, _: Hovered.Props) !void {
            const box = ui.open(.{ .classes = classesOf(&.{"box"}) });
            defer ui.close(box);
            declareInside(ui);
        }
    };
};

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
