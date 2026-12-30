//! Glass over glass drawn frame by frame from its damage and compared byte
//! for byte with the scene drawn whole: a menu whose backdrop filter reads a
//! pane that has one too. A change in front of both filters nothing, and a
//! change behind the pane reaches the menu as far as the pane's filter
//! carries it.

const std = @import("std");
const testing = std.testing;
const gpa = testing.allocator;
const zui = @import("zui");
const Ui = zui.Ui;
const Class = zui.Tape.Class;
const Effects = @import("Effects.zig");
const Renderer = @import("Renderer.zig");
const test_context = @import("test_context.zig");

const State = struct {
    look: Look,
    has_caret: bool = false,
    /// The color of the box behind the pane.
    swatch: Color = .red,
    /// The color of the box between the pane and the menu.
    mark: Color = .red,
    menu: Menu = .near,
    has_tip: bool = false,

    const Color = enum { red, green };
    const Menu = enum { near, far };

    const Look = enum {
        /// The pane's filter is one whose picture the renderer keeps.
        plain,
        /// It is one whose picture no texture keeps.
        unkept,
        /// The box between the two is blurred, in a view of its own.
        blurred,
        /// The menu casts more shadows than the layers have room for beside
        /// the pane's filter.
        crowded,
        /// It casts as many, and the pane fades, which takes a texture as
        /// large as the window.
        full,
        /// The page has round corners that cut the pane and not the menu.
        round,
    };
};

/// Stripes and a swatch, the pane over all of them, a mark over the pane,
/// and the menu, with the box that a caret would blink in.
const Page = struct {
    pub const Props = struct { state: *const State };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const state = props.state;
        const root = ui.open(.{ .classes = &.{ .named("page"), named(state.look) } });
        defer ui.close(root);
        ui.close(ui.open(.{ .classes = &.{ .named("swatch"), named(state.swatch) } }));
        ui.close(ui.open(.{ .classes = &.{ .named("pane"), named(state.look) } }));
        const around = ui.open(.{ .classes = &.{ .named("mark"), named(state.look) } });
        _ = ui.mount(Mark, .{ .color = state.mark }, .{});
        ui.close(around);
        const menu = ui.open(.{ .classes = &.{ .named("menu"), named(state.menu), named(state.look) } });
        ui.close(ui.open(.{ .classes = &.{ .named("line"), if (state.has_caret) .named("lit") else .named("dark") } }));
        ui.close(menu);
        if (state.has_tip) ui.close(ui.open(.{ .classes = &.{.named("tip")} }));
    }

    fn named(value: anytype) Class {
        return switch (value) {
            inline else => |tag| .named(@tagName(tag)),
        };
    }

    const sheet =
        \\.page { width: 100%; height: 100%; background-image: repeating-linear-gradient(60deg, #1d4ed8 0 14px, #f59e0b 14px 28px) }
        \\.page.round { border-radius: 30px; overflow: hidden }
        \\.swatch { position: absolute; top: 60px; left: 120px; width: 40px; height: 40px }
        \\.red { background-color: #dc2626 }
        \\.green { background-color: #16a34a }
        \\.pane { position: absolute; inset: 0; background-color: #ffffff40; backdrop-filter: blur(9px) saturate(1.25) }
        \\.pane.unkept { backdrop-filter: blur(9px) drop-shadow(0 0 0 #ff000001) }
        \\.pane.full { opacity: 0.9 }
        \\.mark { position: absolute; top: 120px; left: 250px }
        \\.mark.blurred { filter: blur(5px); left: 134px }
        \\.dot { width: 40px; height: 30px }
        \\.menu { position: absolute; width: 120px; height: 150px; background-color: #ffffff60; backdrop-filter: blur(6px); box-shadow: 0 6px 12px #11182780, 0 2px 6px #dc262680; border-shape: polygon(0 10%, 40% 10%, 50% 0, 60% 10%, 100% 10%, 100% 100%, 0 100%) }
        \\.menu.crowded, .menu.full { box-shadow: 0 6px 22px #11182780, 0 2px 20px #dc262680, 0 0 21px #2563eb40, 0 4px 18px #11182740 }
        \\.near { top: 40px; left: 180px }
        \\.far { top: 50px; left: 200px }
        \\.line { position: absolute; top: 40px; left: 20px; width: 2px; height: 17px }
        \\.lit { background-color: #111827 }
        \\.dark { background-color: #11182710 }
        \\.tip { position: absolute; top: 150px; left: 230px; width: 100px; height: 60px; background-color: #ffffff60; backdrop-filter: blur(4px) }
    ;
};

/// A box in a view of its own.
const Mark = struct {
    pub const Props = struct { color: State.Color };

    pub fn render(_: *Mark, ui: *Ui, props: Props) !void {
        ui.close(ui.open(.{ .classes = &.{ .named("dot"), Page.named(props.color) } }));
    }
};

const Step = struct {
    name: []const u8,
    has_caret: ?bool = null,
    swatch: ?State.Color = null,
    mark: ?State.Color = null,
    menu: ?State.Menu = null,
    has_tip: ?bool = null,
    /// Whether it changes only the caret, before both panes.
    is_in_front: bool = false,
};

const steps = [_]Step{
    .{ .name = "blink", .has_caret = true, .is_in_front = true },
    .{ .name = "blink off", .has_caret = false, .is_in_front = true },
    .{ .name = "recolor the box behind the pane, beside the menu", .swatch = .green },
    .{ .name = "recolor the box between the two", .mark = .green },
    .{ .name = "blink after both", .has_caret = true, .is_in_front = true },
    .{ .name = "blink off as the box behind changes", .has_caret = false, .swatch = .red },
    .{ .name = "move the menu", .menu = .far },
    .{ .name = "blink after the move", .has_caret = true, .is_in_front = true },
    .{ .name = "open a tip over the menu", .has_tip = true },
    .{ .name = "recolor under all three", .mark = .red },
    .{ .name = "blink under the tip", .has_caret = false, .is_in_front = true },
    .{ .name = "blink again under the tip", .has_caret = true, .is_in_front = true },
    .{ .name = "close the tip", .has_tip = false },
    .{ .name = "blink after the tip", .has_caret = false, .is_in_front = true },
};

const window_size: zui.geometry.Size = .{ .w = 400, .h = 240 };

/// The caret's box with the half pixel of its edge's smoothing.
fn caretPixels(scale: f32) u64 {
    const width: u64 = @ceil(4 * scale);
    const height: u64 = @ceil(19 * scale);
    return width * height;
}

fn expectSteps(look: State.Look, scale: f32) !void {
    const io = testing.io;
    var state: State = .{ .look = look };
    var window: zui.testing.Window = try .init(gpa, io, Page, .{ .state = &state }, .{ .size = window_size, .scale = scale, .background = .rgb(0xffffff), .has_damage = true, .sheet = Page.sheet });
    defer window.deinit();
    try window.frame();
    const drawn = &window.core.scene;
    var renderer: Renderer = try .init(gpa, io, try test_context.get(), .headless, drawn.pixelSize());
    defer renderer.deinit();
    try renderer.draw(drawn);
    drawn.damage.clear();
    var was_in_front = false;
    for (steps) |step| {
        inline for (.{ "has_caret", "swatch", "mark", "menu", "has_tip" }) |name| {
            if (@field(step, name)) |value| @field(state, name) = value;
        }
        window.invalidate();
        try window.frame();
        try renderer.draw(drawn);
        const pixels = try renderer.readPixels(gpa);
        defer gpa.free(pixels);
        var whole: Renderer = try .init(gpa, io, try test_context.get(), .headless, drawn.pixelSize());
        defer whole.deinit();
        try whole.draw(drawn);
        const expected = try whole.readPixels(gpa);
        defer gpa.free(expected);
        const differs_at = std.mem.findDiff(u8, expected, pixels);
        const drew = try renderer.pixelsDrawn();
        const filtered = try renderer.pixelsFiltered();
        const filtered_whole = try whole.pixelsFiltered();
        const layered = try renderer.pixelsLayered();
        // A shadow with no room beside the filters lies where they draw, and
        // the texture of the pane takes the caret's part of the frame.
        const is_redrawn = (look == .crowded or look == .full or look == .round) and !was_in_front;
        const patched: u64 = if (look == .full or look == .round) caretPixels(scale) else 0;
        const is_wasteful = if (step.is_in_front) look != .unkept and (filtered != 0 or (layered > patched and !is_redrawn) or drew > caretPixels(scale)) else look != .unkept and filtered >= filtered_whole;
        if (differs_at != null or is_wasteful) {
            std.debug.print("{t} at scale {d}, {s}: drew {d} pixels and {d} of the layers, filtered {d} of {d}, and differs from the frame drawn whole at byte {?d}\n", .{ look, scale, step.name, drew, layered, filtered, filtered_whole, differs_at });
            return error.TestUnexpectedResult;
        }
        drawn.damage.clear();
        was_in_front = step.is_in_front;
    }
}

test "a change in front of glass that lies over glass draws where it shows and filters nothing, and one behind reaches both" {
    for ([_]f32{ 1, 1.5, 2 }) |scale| try expectSteps(.plain, scale);
}

test "glass over glass that no texture keeps shows what changes behind that one" {
    for ([_]f32{ 1, 2 }) |scale| try expectSteps(.unkept, scale);
}

test "glass over a blurred view shows a change of the view that only the blur carries there" {
    for ([_]f32{ 1, 2 }) |scale| try expectSteps(.blurred, scale);
}

test "glass over glass with more shadows than the layers have room for keeps them until a filter draws there" {
    for ([_]f32{ 1, 2 }) |scale| for ([_]State.Look{ .crowded, .full }) |look| try expectSteps(look, scale);
}

test "round corners of the page that do not reach glass leave it and its shadows as they are" {
    for ([_]f32{ 1, 1.5 }) |scale| try expectSteps(.round, scale);
}

test "the texture of the backdrops is taller than the window by what lies over another" {
    var state: State = .{ .look = .plain };
    var window: zui.testing.Window = try .init(gpa, testing.io, Page, .{ .state = &state }, .{ .size = window_size, .background = .rgb(0xffffff), .has_damage = true, .sheet = Page.sheet });
    defer window.deinit();
    try window.frame();
    var renderer: Renderer = try .init(gpa, testing.io, try test_context.get(), .headless, window.core.scene.pixelSize());
    defer renderer.deinit();
    try renderer.draw(&window.core.scene);
    try renderer.waitIdle();
    try testing.expectEqual([2]u32{ 400, 240 + 150 }, renderer.effects.sizeOf(Effects.Layer.kept));
}

/// Glass over all of a window and a card of glass with round corners over it,
/// both with boxes that let what is behind them through, one on a corner.
const Card = struct {
    pub const Props = struct { is_textured: bool, is_round: bool };

    /// A clip path that cuts nothing has the records of its element drawn into a
    /// texture.
    const sheet =
        \\.page { width: 100%; height: 100%; background-image: repeating-linear-gradient(60deg, #1d4ed8 0 14px, #f59e0b 14px 28px) }
        \\.round { border-radius: 9px; overflow: hidden }
        \\.glass { position: absolute; backdrop-filter: blur(6px) saturate(1.25); padding: 9px; gap: 7px }
        \\.textured { clip-path: inset(-200px) }
        \\.pane { inset: 0; background-color: #ffffff40 }
        \\.card { top: 31px; left: 47px; width: 150px; height: 104px; border: 1px solid #ffffff66; border-radius: 17px; background-color: #11182766; box-shadow: 0 6px 18px #11182780 }
        \\.box { width: 91px; height: 22px; border-radius: 7px; background-color: #16a34a55; border: 1.5px solid #dc262680 }
        \\.thin { height: 5.5px; background-color: #ffffff22 }
        \\.corner { position: absolute; top: -6px; left: -8px; width: 40px; height: 26px; background-image: linear-gradient(90deg, #dc262690, #2563eb30) }
        \\.faded { opacity: 0.6 }
    ;

    pub fn render(_: *Card, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .classes = &.{ .named("page"), if (props.is_round) .named("round") else .named("square") } });
        defer ui.close(root);
        const how: Class = if (props.is_textured) .named("textured") else .named("straight");
        const pane = ui.open(.{ .classes = &.{ .named("glass"), .named("pane"), how } });
        boxes(ui);
        ui.close(pane);
        const card = ui.open(.{ .classes = &.{ .named("glass"), .named("card"), how } });
        boxes(ui);
        ui.close(card);
    }

    fn boxes(ui: *Ui) void {
        for ([_]Class{ .named("box"), .named("thin"), .named("corner"), .named("faded") }) |class| ui.close(ui.open(.{ .classes = &.{ .named("box"), class } }));
    }
};

/// The pixels of a frame of `Card`, and how many textures of groups it keeps.
fn drawCard(props: Card.Props, scale: f32) !struct { []u8, usize } {
    var window: zui.testing.Window = try .init(gpa, testing.io, Card, props, .{ .size = .{ .w = 240, .h = 160 }, .scale = scale, .background = .rgb(0xffffff), .sheet = Card.sheet });
    defer window.deinit();
    try window.frame();
    var renderer: Renderer = try .init(gpa, testing.io, try test_context.get(), .headless, window.core.scene.pixelSize());
    defer renderer.deinit();
    try renderer.draw(&window.core.scene);
    const pixels = try renderer.readPixels(gpa);
    return .{ pixels, renderer.effects.kept.items.len };
}

test "glass whose records draw straight onto it shows what a texture of them shows, to within two steps" {
    for ([_]bool{ false, true }) |is_round| for ([_]f32{ 1, 1.25, 1.5, 2 }) |scale| {
        const straight, const kept = try drawCard(.{ .is_textured = false, .is_round = is_round }, scale);
        defer gpa.free(straight);
        const textured, const kept_textured = try drawCard(.{ .is_textured = true, .is_round = is_round }, scale);
        defer gpa.free(textured);
        // The faded box of each glass has a texture, inside that of the glass
        // or alone, and the round corners cut the pane's texture once.
        try testing.expectEqual(kept_textured, kept + @as(usize, if (is_round) 1 else 2));
        // A texture rounds a second time. So does Chromium, which gives every
        // element with a backdrop filter a render surface of its own.
        var largest: u8 = 0;
        for (straight, textured) |a, b| largest = @max(largest, @max(a, b) - @min(a, b));
        try testing.expect(largest <= 2);
    };
}
