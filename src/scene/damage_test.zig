//! Tests that the damage of a frame holds every pixel that changed, by the
//! picture of a renderer that draws only the damage.

const std = @import("std");
const testing = std.testing;
const animation = @import("../animation.zig");
const classesOf = @import("../css/cascade/examples.zig").classes;
const geometry = @import("../geometry.zig");
const input = @import("../input.zig");
const Ui = @import("../Ui.zig");

const Software = struct {
    pub const Platform = @import("../testing/Platform.zig");
    pub const Renderer = @import("../software/root.zig").Renderer;
    pub const Text = @import("../testing/Text.zig");
};
const Window = @import("../Window.zig").Window(Software);

/// A box that a class styles after the change, around a view of `inside`.
fn Around(comptime inside: []const u8) type {
    return struct {
        pub const Props = struct { is_changed: *const bool };

        const Inner = struct {
            pub const Props = struct {};

            pub fn render(_: *@This(), ui: *Ui, _: @This().Props) !void {
                ui.close(ui.open(.{ .classes = classesOf(&.{inside}) }));
            }
        };

        pub fn render(_: *@This(), ui: *Ui, props: @This().Props) !void {
            const page = ui.open(.{ .width = .fill, .height = .fill });
            defer ui.close(page);
            const around = ui.open(.{ .classes = if (props.is_changed.*) classesOf(&.{ "around", "changed" }) else classesOf(&.{"around"}) });
            defer ui.close(around);
            _ = ui.mount(Inner, .{}, .{});
        }
    };
}

/// Fails unless a window of `Page` that `sheet` styles shows the picture of a
/// new window once its page changed, and once it changed back.
fn expectPicture(comptime Page: type, sheet: []const u8) !void {
    var is_changed = false;
    var window: Window = try .init(testing.allocator, testing.io, Page, .{ .is_changed = &is_changed }, .{ .size = .{ .w = 200, .h = 80 }, .sheet = sheet });
    defer window.deinit();
    try window.frame();
    for ([_]bool{ true, false }) |change| {
        is_changed = change;
        window.invalidate();
        try window.frame();
        var renewed: Window = try .init(testing.allocator, testing.io, Page, .{ .is_changed = &is_changed }, .{ .size = .{ .w = 200, .h = 80 }, .sheet = sheet });
        defer renewed.deinit();
        try renewed.frame();
        try testing.expectEqualSlices(u8, renewed.renderer.pixels(), window.renderer.pixels());
    }
}

test "a clip that comes, goes, grows or shrinks damages what the views inside it showed" {
    const sheet =
        \\.around { width: 50px; height: 20px }
        \\.wide { width: 100px; height: 40px; background: green }
        \\
    ;
    inline for (.{
        ".changed { background: red; overflow: hidden }",
        ".changed { overflow: hidden }",
        ".around { overflow: hidden } .changed { background: red; width: 80px }",
        ".around { overflow: hidden } .changed { background: red; width: 20px }",
        ".around { overflow: hidden } .changed { background: red; margin-left: 100px }",
    }) |change| {
        errdefer std.debug.print("{s}\n", .{change});
        try expectPicture(Around("wide"), sheet ++ change);
    }
}

test "an effect that comes, goes or changes damages all that it changed of the views inside it" {
    const sheet =
        \\.around { width: 50px; height: 20px }
        \\.wide { width: 100px; height: 40px; background: green }
        \\
    ;
    inline for (.{
        .{ "", "clip-path: inset(0)" },
        .{ "", "clip-path: circle(10px at 10px 10px)" },
        .{ "clip-path: inset(0)", "clip-path: polygon(0 0, 20px 0, 20px 20px)" },
        .{ "", "mask-image: linear-gradient(black, transparent)" },
        .{ "clip-path: inset(0 30px 0 0)", "mask-image: linear-gradient(transparent, black)" },
        .{ "", "filter: blur(2px)" },
        .{ "clip-path: inset(0)", "filter: brightness(50%)" },
        .{ "filter: brightness(20%)", "filter: brightness(50%)" },
        .{ "", "opacity: 0.5" },
        .{ "opacity: 0.2", "opacity: 0.5" },
        .{ "clip-path: inset(0)", "opacity: 0.5" },
        .{ "", "mix-blend-mode: difference; background: red" },
        .{ "", "border-radius: 10px; overflow: hidden" },
        .{ "", "backdrop-filter: invert(1)" },
        .{ "", "visibility: hidden" },
        .{ "", "transform: rotate(10deg)" },
        .{ "clip-path: inset(0)", "position: relative; left: 60px" },
    }) |effects| {
        errdefer std.debug.print("{s} to {s}\n", .{ effects[0], effects[1] });
        try expectPicture(Around("wide"), sheet ++ ".around { " ++ effects[0] ++ " } .changed { clip-path: none; mask-image: none; filter: none; " ++ effects[1] ++ " }");
        try expectPicture(Around("wide"), sheet ++ ".around { display: block; " ++ effects[0] ++ " } .changed { clip-path: none; mask-image: none; filter: none; " ++ effects[1] ++ " }");
    }
}

test "a view that is hidden damages what it showed" {
    const sheet =
        \\.around { width: 50px; height: 20px }
        \\.wide { width: 100px; height: 40px; background: green }
        \\
    ;
    inline for (.{ ".changed { display: none }", ".changed { visibility: hidden }", ".changed { content-visibility: hidden }" }) |change| {
        errdefer std.debug.print("{s}\n", .{change});
        try expectPicture(Around("wide"), sheet ++ change);
    }
}

/// A box with the change's class that holds a view with a view in it, whose
/// own class changes with it.
const Nested = struct {
    pub const Props = struct { is_changed: *const bool };

    pub fn render(_: *Nested, ui: *Ui, props: Props) !void {
        const around = ui.open(.{ .classes = if (props.is_changed.*) classesOf(&.{ "around", "changed" }) else classesOf(&.{"around"}) });
        defer ui.close(around);
        _ = ui.mount(Outer, .{ .is_changed = props.is_changed.* }, .{});
    }

    const Outer = struct {
        pub const Props = struct { is_changed: bool };

        pub fn render(_: *Outer, ui: *Ui, props: Outer.Props) !void {
            const outer = ui.open(.{ .classes = classesOf(&.{"outer"}) });
            defer ui.close(outer);
            _ = ui.mount(Inside, .{ .is_changed = props.is_changed }, .{});
        }
    };

    const Inside = struct {
        pub const Props = struct { is_changed: bool };

        pub fn render(_: *Inside, ui: *Ui, props: Inside.Props) !void {
            ui.close(ui.open(.{ .classes = if (props.is_changed) classesOf(&.{ "wide", "red" }) else classesOf(&.{"wide"}) }));
        }
    };
};

test "a view inside a view in a plane damages all that it draws past the plane" {
    const sheet =
        \\.around { width: 20px; height: 20px; transform: translateX(20px); will-change: transform }
        \\.outer { width: 10px; height: 10px }
        \\.wide { width: 100px; height: 40px; background: green }
        \\.red { background: red }
        \\
    ;
    try expectPicture(Nested, sheet);
    try expectPicture(Nested, sheet ++ ".outer { overflow: auto; width: 60px }");
}

test "a view inside a hidden view damages what it showed and shows what changed meanwhile" {
    const sheet =
        \\.outer { width: 10px; height: 10px }
        \\.wide { width: 100px; height: 40px; background: green }
        \\.red { background: red }
        \\
    ;
    inline for (.{
        ".changed { display: none }",
        ".around { transform: translateX(20px); will-change: transform } .changed { display: none }",
        ".outer { opacity: 0.5 } .changed { display: none }",
        ".outer { position: relative } .wide { position: relative; z-index: 1 } .changed { display: none }",
        ".around { display: none } .changed { display: block }",
    }) |change| {
        errdefer std.debug.print("{s}\n", .{change});
        try expectPicture(Nested, sheet ++ change);
    }
}

/// A box with the change's class that holds a view, over a view that hands the
/// page a positioned element after the change.
const Handing = struct {
    pub const Props = struct { is_changed: *const bool };

    pub fn render(_: *Handing, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        const around = ui.open(.{ .classes = if (props.is_changed.*) classesOf(&.{ "around", "changed" }) else classesOf(&.{"around"}) });
        _ = ui.mount(Plain, .{}, .{});
        ui.close(around);
        _ = ui.mount(Bar, .{ .is_shown = props.is_changed.* }, .{});
    }

    const Plain = struct {
        pub const Props = struct {};

        pub fn render(_: *Plain, ui: *Ui, _: Plain.Props) !void {
            ui.close(ui.open(.{ .classes = classesOf(&.{"wide"}) }));
        }
    };

    const Bar = struct {
        pub const Props = struct { is_shown: bool };

        pub fn render(_: *Bar, ui: *Ui, props: Bar.Props) !void {
            const root = ui.open(.{});
            defer ui.close(root);
            if (props.is_shown) ui.close(ui.open(.{ .classes = classesOf(&.{"bar"}) }));
        }
    };
};

test "a view that is hidden damages what it showed where another view has the one around both paint" {
    const sheet =
        \\.around { width: 50px; height: 20px }
        \\.wide { width: 100px; height: 40px; background: green }
        \\.bar { position: absolute; width: 10px; height: 10px; background: red }
        \\.changed { display: none }
    ;
    var is_changed = false;
    const options: Window.Options = .{ .size = .{ .w = 200, .h = 80 }, .sheet = sheet };
    var window: Window = try .init(testing.allocator, testing.io, Handing, .{ .is_changed = &is_changed }, options);
    defer window.deinit();
    try window.frame();
    is_changed = true;
    // The view with the bar paints first, as one with an animation may.
    try animation.repaint(&window.core, @intCast(window.core.views.len - 1));
    window.invalidate();
    try window.frame();
    var renewed: Window = try .init(testing.allocator, testing.io, Handing, .{ .is_changed = &is_changed }, options);
    defer renewed.deinit();
    try renewed.frame();
    try testing.expectEqualSlices(u8, renewed.renderer.pixels(), window.renderer.pixels());
}

/// A box that a class clamps after the change, with lines in it and a view
/// after them.
const Clamped = struct {
    pub const Props = struct { is_changed: *const bool };

    pub fn render(_: *Clamped, ui: *Ui, props: Props) !void {
        const block = ui.open(.{ .classes = if (props.is_changed.*) classesOf(&.{ "block", "changed" }) else classesOf(&.{"block"}) });
        defer ui.close(block);
        for (0..3) |_| {
            const line = ui.openParagraph(.{ .classes = classesOf(&.{"block"}) }, .{});
            defer ui.closeParagraph(line);
            ui.write("a", .{});
        }
        _ = ui.mount(Inner, .{}, .{ .classes = classesOf(&.{"block"}) });
    }

    const Inner = struct {
        pub const Props = struct {};

        pub fn render(_: *Inner, ui: *Ui, _: Inner.Props) !void {
            ui.close(ui.open(.{ .classes = classesOf(&.{ "block", "inside" }) }));
        }
    };
};

test "a view after the point where a block is clamped damages what it showed (css-overflow-4 §5.3)" {
    try expectPicture(Clamped,
        \\.block { display: block; font-size: 10px; line-height: 12px }
        \\.changed { line-clamp: auto; max-height: 24px }
        \\.inside { width: 50px; height: 20px; background: green }
    );
}

/// An element around a view that holds a box on a ground, both of which take the
/// pointer.
const Pointed = struct {
    pub const Props = struct {};

    pub fn render(_: *Pointed, ui: *Ui, _: Props) !void {
        const around = ui.open(.{ .width = .fill, .height = .fill, .clickable = true, .classes = classesOf(&.{"around"}) });
        defer ui.close(around);
        _ = ui.mount(Inner, .{}, .{});
    }

    const Inner = struct {
        pub const Props = struct {};

        pub fn render(_: *Inner, ui: *Ui, _: Inner.Props) !void {
            const ground = ui.open(.{ .width = .fill, .height = .fill, .classes = classesOf(&.{"ground"}) });
            defer ui.close(ground);
            ui.close(ui.open(.{ .clickable = true, .classes = classesOf(&.{"box"}) }));
        }
    };
};

fn press(at: geometry.Point, pressed: bool) input.Event {
    return .{ .pointer_button = .{ .position = at, .button = .left, .pressed = pressed } };
}

/// Fails unless a window that `sheet` styles shows the picture of a new one with
/// the sheet `held` once `events` came, and that of a new one with `sheet` once
/// `undone` came after them.
fn expectPointed(sheet: []const u8, held: []const u8, events: []const input.Event, undone: []const input.Event) !void {
    const options: Window.Options = .{ .size = .{ .w = 80, .h = 60 }, .sheet = sheet };
    var window: Window = try .init(testing.allocator, testing.io, Pointed, .{}, options);
    defer window.deinit();
    try window.frame();
    for ([_][]const input.Event{ events, undone }, [_][]const u8{ held, sheet }) |came, shown| {
        for (came) |event| try window.dispatch(event);
        try window.frame();
        var renewed: Window = try .init(testing.allocator, testing.io, Pointed, .{}, .{ .size = options.size, .sheet = shown });
        defer renewed.deinit();
        try renewed.frame();
        try testing.expectEqualSlices(u8, renewed.renderer.pixels(), window.renderer.pixels());
    }
}

test "a shadow that a sheet changes under the pointer damages where it was" {
    const base =
        \\.ground { background: white; padding: 15px }
        \\.box { width: 30px; height: 20px; background: blue }
        \\
    ;
    const at: geometry.Point = .{ .x = 30, .y = 30 };
    const over: input.Event = .{ .pointer_move = at };
    const hover = .{ ":hover", &[_]input.Event{over}, &[_]input.Event{.pointer_leave} };
    const active = .{ ":active", &[_]input.Event{ over, press(at, true) }, &[_]input.Event{press(at, false)} };
    inline for (.{
        .{ hover, "" },
        .{ hover, ".box { position: relative; z-index: 1 }" },
        .{ hover, ".box { transform: translateX(5px); will-change: transform }" },
        .{ active, "" },
    }) |placed| inline for (.{
        .{ "box-shadow: 0 0 10px teal", "box-shadow: 0 0 2px teal" },
        .{ "box-shadow: 0 0 2px teal", "box-shadow: 0 0 10px teal" },
        .{ "box-shadow: 4px 4px teal", "box-shadow: -4px -4px teal" },
        .{ "box-shadow: 4px 4px teal", "box-shadow: none" },
        .{ "", "box-shadow: 2px 2px 3px teal" },
        .{ "box-shadow: inset 4px 4px teal", "box-shadow: 4px 4px teal" },
        .{ "box-shadow: 4px 4px teal, 8px 8px red", "box-shadow: 2px 2px teal" },
        .{ "box-shadow: 4px 4px teal; transition: background-color 1s", "box-shadow: none" },
        .{ "box-shadow: 0 0 2px teal, 1px 1px red", "box-shadow: 0 0 10px teal, 2px 2px red" },
    }) |shadows| {
        const state, const place = placed;
        errdefer std.debug.print("{s} to {s} {s} {s}\n", .{ shadows[0], shadows[1], state[0], place });
        const rest = base ++ place ++ ".box { " ++ shadows[0] ++ " } ";
        try expectPointed(rest ++ ".box" ++ state[0] ++ " { " ++ shadows[1] ++ " }", rest ++ ".box { " ++ shadows[1] ++ " }", state[1], state[2]);
    };
    // The element around the view hands it another value, which restyles the
    // view whole.
    inline for (.{ hover, active }) |state| {
        const rest = base ++ ".around { --reach: 10px } .box { box-shadow: 0 0 var(--reach) teal } .box" ++ state[0] ++ " { border-color: red } .around";
        try expectPointed(rest ++ state[0] ++ " { --reach: 2px }", rest ++ " { --reach: 2px }", state[1], state[2]);
    }
}
