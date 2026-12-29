//! Tests of the effect groups inside the planes of a 3D rendering context,
//! read from the pixels of the software renderer.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const space = @import("../space.zig");
const style = @import("../style.zig");
const Ui = @import("../Ui.zig");
const Color = geometry.Color;

const Software = struct {
    pub const Platform = @import("../testing/Platform.zig");
    pub const Renderer = @import("../software/root.zig").Renderer;
    pub const Text = @import("../testing/Text.zig");
};
const Window = @import("../Window.zig").Window(Software);

const size: geometry.Size = .{ .w = 120, .h = 100 };
const white: Color = .rgb(0xffffff);
const red: Color = .rgb(0xff0000);
const blue: Color = .rgb(0x0000ff);
const green: Color = .rgb(0x00ff00);

/// Stripes, and over them a box at its place, with a child that overflows it
/// and is positioned when `is_positioned`.
const Page = struct {
    const stripes = [_]style.Inset{ .{ .left = .{ .fixed = 0 }, .top = .{ .fixed = 0 } }, .{ .left = .{ .fixed = 0 }, .top = .{ .fixed = 30 } }, .{ .left = .{ .fixed = 0 }, .top = .{ .fixed = 60 } } };

    pub const Props = struct {
        box: *const style.Box,
        /// Around the box, or null for none.
        around: ?*const style.Box = null,
        is_positioned: bool = false,
        has_child: bool = true,
    };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .background = white, .padding = .{ .left = 20, .top = 10 } });
        defer ui.close(root);
        for (&stripes) |*inset| ui.close(ui.open(.{ .position = .absolute, .inset = inset, .width = .fill, .height = .{ .fixed = 15 }, .background = .rgb(0x40a0e0) }));
        const around = if (props.around) |box| ui.open(box.*) else null;
        defer if (around) |node| ui.close(node);
        const node = ui.open(props.box.*);
        defer ui.close(node);
        if (props.has_child) ui.close(ui.open(.{ .width = .{ .fixed = 50 }, .height = .{ .fixed = 20 }, .background = .rgb(0xe08040), .position = if (props.is_positioned) .relative else .static }));
    }
};

fn open(props: Page.Props) !Window {
    var window: Window = try .init(testing.allocator, testing.io, Page, props, .{ .size = size });
    errdefer window.deinit();
    window.core.scene.background = white;
    try window.frame();
    return window;
}

fn at(window: *const Window, x: usize, y: usize) Color {
    const bytes = window.renderer.pixels()[(y * window.renderer.size[0] + x) * 4 ..][0..4];
    return .{ .r = bytes[0], .g = bytes[1], .b = bytes[2], .a = bytes[3] };
}

/// Fails unless no channel of the two windows' pixels differs by more than
/// `tolerance`.
fn expectSame(expected: *const Window, actual: *const Window, tolerance: u8) !void {
    for (expected.renderer.pixels(), actual.renderer.pixels(), 0..) |a, b, i| {
        if (@max(a, b) - @min(a, b) <= tolerance) continue;
        const x = (i / 4) % 120;
        const y = i / 4 / 120;
        std.debug.print("pixel ({d}, {d}): expected {any}, found {any}\n", .{ x, y, at(expected, x, y), at(actual, x, y) });
        return error.TestExpectedEqual;
    }
}

const circle: style.ClipPath = .{ .shape = .{ .circle = .{} } };
const mask: style.Images = .{ .mask = &.{.{ .image = .{ .linear = .{ .angle = 90, .stops = &.{ .{ .color = .rgba(0x000000ff) }, .{ .color = .rgba(0x00000000) } } } } }} };

/// A box of each effect.
const effects = [_]style.Box{
    .{ .filter = &.{ .{ .blur = 2 }, .{ .brightness = 0.5 } } },
    .{ .filter = &.{.{ .drop_shadow = .{ .offset = .{ .x = 5, .y = 3 }, .blur = 1 } }} },
    .{ .clip_path = &circle },
    .{ .images = &mask },
    .{ .blend = .multiply },
    .{ .backdrop_filter = &.{.{ .blur = 3 }}, .radius = .all(6), .background = .rgba(0xffffff40) },
};

fn sized(box: style.Box) style.Box {
    var result = box;
    result.width = .{ .fixed = 40 };
    result.height = .{ .fixed = 30 };
    if (result.background.a == 0) result.background = blue;
    return result;
}

const shift: style.Inset = .{ .left = .{ .fixed = 12 }, .top = .{ .fixed = 7 } };
const moved: space.Mat4 = .translation(.{ .x = 12, .y = 7, .z = 0 });
const shift_by: geometry.Point = .{ .x = 12, .y = 7 };

test "an effect of an element that a transform moves draws as at the place it moves to" {
    for (effects) |effect| for ([_]bool{ false, true }) |is_positioned| {
        const box = sized(effect);
        var placed = box;
        placed.position = .relative;
        placed.inset = &shift;
        var turned = box;
        turned.transform = moved;
        var expected = try open(.{ .box = &placed, .is_positioned = is_positioned });
        defer expected.deinit();
        var actual = try open(.{ .box = &turned, .is_positioned = is_positioned });
        defer actual.deinit();
        try expectSame(&expected, &actual, 0);
    };
}

test "an effect inside an element that a transform moves draws as in a stacking context there" {
    for (effects) |effect| for ([_]bool{ false, true }) |is_positioned| {
        const box = sized(effect);
        var expected = try open(.{ .box = &box, .around = &.{ .position = .relative, .z_index = 0, .inset = &shift }, .is_positioned = is_positioned });
        defer expected.deinit();
        var actual = try open(.{ .box = &box, .around = &.{ .transform = moved }, .is_positioned = is_positioned });
        defer actual.deinit();
        try expectSame(&expected, &actual, 0);
    };
}

test "a quarter turn turns the clip path, the mask and the shadow of an element with it" {
    // About the middle of a square, a quarter turn puts each side where the
    // next one was.
    const quarter: space.Mat4 = .rotationZ(std.math.pi / 2.0);
    const fifteen: style.Shape.CornerRadius = .{ .x = .pixels(15), .y = .pixels(15) };
    const pairs = [_][2]style.Box{
        .{ .{ .clip_path = &.{ .shape = .{ .inset = .{ .left = .pixels(10) } } } }, .{ .clip_path = &.{ .shape = .{ .inset = .{ .top = .pixels(10) } } } } },
        .{ .{ .clip_path = &.{ .shape = .{ .inset = .{ .radii = .{ fifteen, .{}, .{}, .{} } } } } }, .{ .clip_path = &.{ .shape = .{ .inset = .{ .radii = .{ .{}, fifteen, .{}, .{} } } } } } },
        .{ .{ .images = &mask }, .{ .images = &.{ .mask = &.{.{ .image = .{ .linear = .{ .angle = 180, .stops = &.{ .{ .color = .rgba(0x000000ff) }, .{ .color = .rgba(0x00000000) } } } } }} } } },
        .{ .{ .filter = &.{.{ .drop_shadow = .{ .offset = .{ .x = 6 }, .blur = 1 } }} }, .{ .filter = &.{.{ .drop_shadow = .{ .offset = .{ .y = 6 }, .blur = 1 } }} } },
    };
    for (pairs) |pair| {
        var turned = pair[0];
        var upright = pair[1];
        for ([_]*style.Box{ &turned, &upright }) |box| {
            box.width = .{ .fixed = 40 };
            box.height = .{ .fixed = 40 };
            box.background = blue;
        }
        turned.transform = quarter;
        upright.transform = .identity;
        var expected = try open(.{ .box = &upright, .has_child = false });
        defer expected.deinit();
        var actual = try open(.{ .box = &turned, .has_child = false });
        defer actual.deinit();
        try expectSame(&expected, &actual, 8);
    }
}

test "a group reaches as far as what a transform moves inside it" {
    const bar: style.Box = .{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .background = red, .transform = .translation(.{ .x = 50, .y = 30, .z = 0 }) };
    const dark: style.Box = .{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .filter = &.{.{ .brightness = 0.5 }} };
    var lifted = dark;
    lifted.transform = .translation(.{ .x = -10, .y = 0, .z = 0 });
    for ([_]struct { style.Box, usize }{ .{ dark, 0 }, .{ lifted, 10 } }) |pair| {
        const box, const back = pair;
        var window = try open(.{ .box = &bar, .around = &box, .has_child = false });
        defer window.deinit();
        try testing.expectEqual(Color.rgb(0x800000), at(&window, 71 - back, 41));
        try testing.expectEqual(Color.rgb(0x800000), at(&window, 88 - back, 58));
        try testing.expectEqual(white, at(&window, 91 - back, 58));
    }
}

test "a group reaches as far as the filter of a group inside it" {
    const cast: style.Box = sized(.{ .filter = &.{.{ .drop_shadow = .{ .offset = .{ .x = 6, .y = 4 }, .color = green } }} });
    for ([_]style.Box{ .{ .filter = &.{.{ .brightness = 0.5 }} }, .{ .filter = &.{.{ .brightness = 0.5 }}, .transform = moved } }, [2]geometry.Point{ .{}, shift_by }) |around, by| {
        var window = try open(.{ .box = &cast, .around = &around, .has_child = false });
        defer window.deinit();
        const x: usize = @round(by.x);
        const y: usize = @round(by.y);
        try testing.expectEqual(Color.rgb(0x008000), at(&window, 64 + x, 42 + y));
        try testing.expectEqual(Color.rgb(0x000080), at(&window, 40 + x, 20 + y));
    }
}

test "a group in a plane keeps its texture while nothing in it changes, and a steady frame allocates nothing" {
    const box = sized(.{ .filter = &.{.{ .blur = 2 }}, .transform = .rotationZ(0.3) });
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    var window: Window = try .init(failing.allocator(), testing.io, Page, .{ .box = &box }, .{ .size = size });
    defer window.deinit();
    for (0..3) |_| {
        window.invalidate();
        try window.frame();
    }
    try testing.expectEqual(1, window.renderer.groups_drawn + window.renderer.groups_kept);
    const before = failing.allocations + failing.resize_index;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(before, failing.allocations + failing.resize_index);
    window.core.scene.damageAll();
    try window.renderer.draw(&window.core.scene);
    try testing.expectEqual(0, window.renderer.groups_drawn);
    try testing.expectEqual(1, window.renderer.groups_kept);
}

/// A pane of glass, and beside it a view in a plane, which blurs once
/// `is_blurred`.
const Mounting = struct {
    pub const Props = struct { is_blurred: *const bool, is_mounted: bool };

    pub fn render(_: *Mounting, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .background = white });
        defer ui.close(root);
        const plane = ui.open(.{ .width = .{ .fixed = 60 }, .height = .{ .fixed = 40 }, .background = red, .transform = .rotationZ(0.3) });
        if (props.is_mounted) _ = ui.mount(Blurred, .{ .is_blurred = props.is_blurred.* }, .{});
        ui.close(plane);
        ui.close(ui.open(.{ .width = .{ .fixed = 30 }, .height = .{ .fixed = 20 }, .backdrop_filter = &.{.{ .blur = 3 }} }));
    }
};

const Blurred = struct {
    pub const Props = struct { is_blurred: bool };

    pub fn render(_: *Blurred, ui: *Ui, props: Props) !void {
        ui.close(ui.open(.{ .width = .{ .fixed = 30 }, .height = .{ .fixed = 20 }, .background = blue, .filter = if (props.is_blurred) &.{.{ .blur = 2 }} else &.{} }));
    }
};

test "a group outside every plane has no plane looked through, and a view in a plane that gains a group draws it" {
    var is_blurred = true;
    var expected: Window = try .init(testing.allocator, testing.io, Mounting, .{ .is_blurred = &is_blurred, .is_mounted = true }, .{ .size = size });
    defer expected.deinit();
    try expected.frame();

    var is_blurred_later = false;
    var actual: Window = try .init(testing.allocator, testing.io, Mounting, .{ .is_blurred = &is_blurred_later, .is_mounted = true }, .{ .size = size });
    defer actual.deinit();
    try actual.frame();
    try testing.expectEqual(0, actual.core.scene.inserted.plane_groups.parts.items.len);
    is_blurred_later = true;
    actual.invalidate();
    try actual.frame();
    try testing.expect(actual.core.scene.inserted.plane_groups.parts.items.len != 0);
    try expectSame(&expected, &actual, 0);

    var bare: Window = try .init(testing.allocator, testing.io, Mounting, .{ .is_blurred = &is_blurred, .is_mounted = false }, .{ .size = size });
    defer bare.deinit();
    try bare.frame();
    try testing.expect(bare.core.scene.effects.items.len != 0 and bare.core.scene.spatial.items.len != 0);
    try testing.expect(!bare.core.scene.extras.plane_groups);
}

test "the drop shadow of an element that a perspective bends falls where the element would at its offset" {
    const tilted: space.Mat4 = space.Mat4.perspective(60).times(.rotationY(0.6));
    const offset: geometry.Point = .{ .x = 9, .y = 6 };
    const box = sized(.{ .filter = &.{.{ .drop_shadow = .{ .offset = offset, .color = green } }}, .transform = tilted });
    var shadowed = try open(.{ .box = &box, .has_child = false });
    defer shadowed.deinit();
    // The same plane without the shadow, and the shadow as a box in it.
    const plain = sized(.{ .transform = tilted });
    var element = try open(.{ .box = &plain, .has_child = false });
    defer element.deinit();
    const moved_box = sized(.{ .background = green, .transform = tilted.times(.translation(.{ .x = offset.x, .y = offset.y, .z = 0 })) });
    var shadow = try open(.{ .box = &moved_box, .has_child = false });
    defer shadow.deinit();
    var compared: usize = 0;
    for (1..99) |y| for (1..119) |x| {
        // An edge mixes in another order in the two.
        if (!isFlat(&element, x, y) or !isFlat(&shadow, x, y)) continue;
        const above = at(&element, x, y);
        const wanted = if (std.meta.eql(above, blue)) blue else at(&shadow, x, y);
        try testing.expectEqual(wanted, at(&shadowed, x, y));
        compared += @intFromBool(std.meta.eql(wanted, green));
    };
    try testing.expect(compared > 50);
}

/// Whether the pixel and the eight around it are of one color.
fn isFlat(window: *const Window, x: usize, y: usize) bool {
    for (y - 1..y + 2) |row| for (x - 1..x + 2) |column| {
        if (!std.meta.eql(at(window, column, row), at(window, x, y))) return false;
    };
    return true;
}

/// A group around a plane that holds a box with a look for the pointer, and
/// with `has_view` a view.
const Held = struct {
    pub const Props = struct { color: *const Color, has_view: bool };

    pub fn render(_: *Held, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .background = white });
        defer ui.close(root);
        const group = ui.open(.{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 80 }, .filter = &.{.{ .brightness = 0.5 }} });
        defer ui.close(group);
        const plane = ui.open(.{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 60 }, .transform = moved });
        defer ui.close(plane);
        ui.close(ui.open(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .background = red, .hover = .{ .background = green } }));
        if (props.has_view) _ = ui.mount(Filled, .{ .color = props.color.* }, .{});
    }
};

const Filled = struct {
    pub const Props = struct { color: Color };

    pub fn render(_: *Filled, ui: *Ui, props: Props) !void {
        ui.close(ui.open(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .background = props.color }));
    }
};

test "a group draws again when a look or a view changes in a plane inside it" {
    for ([_]bool{ false, true }) |has_view| {
        var color = red;
        var window: Window = try .init(testing.allocator, testing.io, Held, .{ .color = &color, .has_view = has_view }, .{ .size = size });
        defer window.deinit();
        try window.frame();
        try testing.expectEqual(Color.rgb(0x800000), at(&window, 15, 10));
        try window.dispatch(.{ .pointer_move = .{ .x = 15, .y = 10 } });
        try window.frame();
        try testing.expectEqual(Color.rgb(0x008000), at(&window, 15, 10));
        if (!has_view) continue;
        try testing.expectEqual(Color.rgb(0x800000), at(&window, 15, 30));
        color = blue;
        window.invalidate();
        try window.frame();
        try testing.expectEqual(Color.rgb(0x000080), at(&window, 15, 30));
    }
}

/// A box around one that clips, which holds a faded one with a box in flow
/// and an absolute one that the clip does not cut, then a red box.
const Escaping = struct {
    pub const Props = struct { around: *const style.Box, held: *const style.Box, after: *const style.Box };

    pub fn render(_: *Escaping, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .background = white });
        defer ui.close(root);
        {
            const around = ui.open(props.around.*);
            defer ui.close(around);
            const clipped = ui.open(.{ .width = .{ .fixed = 50 }, .height = .{ .fixed = 50 }, .clip = true });
            defer ui.close(clipped);
            const faded = ui.open(.{ .width = .fill, .height = .fill, .opacity = 0.5 });
            defer ui.close(faded);
            ui.close(ui.open(sized(props.held.*)));
            const inset: style.Inset = .{ .left = .{ .fixed = 30 }, .top = .{ .fixed = 20 } };
            ui.close(ui.open(.{ .position = .absolute, .inset = &inset, .width = .{ .fixed = 50 }, .height = .{ .fixed = 40 }, .background = green }));
        }
        var after = sized(props.after.*);
        after.background = red;
        ui.close(ui.open(after));
    }
};

test "a box out of flow leaves the clip around the faded one that holds it beside, inside and around a plane (css-overflow-3 §3, css-color-4 §3.2)" {
    const placed: style.Box = .{ .position = .relative, .z_index = 0, .inset = &shift };
    const turned: style.Box = .{ .transform = moved };
    var expected: Window = try .init(testing.allocator, testing.io, Escaping, .{ .around = &placed, .held = &placed, .after = &placed }, .{ .size = size });
    defer expected.deinit();
    expected.core.scene.background = white;
    try expected.frame();
    try testing.expectEqual(null, expected.core.tapeOf(0).columnScratch());
    // The green box shows past the clip, which ends 62 pixels from the left,
    // and over the blue one it covers, each faded once.
    for ([_][2]usize{ .{ 80, 50 }, .{ 50, 35 } }) |spot| {
        const found = at(&expected, spot[0], spot[1]);
        try testing.expectEqual(255, found.g);
        try testing.expectApproxEqAbs(128, @as(f32, @floatFromInt(found.r)), 1);
        try testing.expectEqual(found.r, found.b);
    }
    for ([_][3]*const style.Box{ .{ &turned, &placed, &placed }, .{ &placed, &turned, &placed }, .{ &placed, &placed, &turned }, .{ &turned, &turned, &turned } }) |boxes| {
        var actual: Window = try .init(testing.allocator, testing.io, Escaping, .{ .around = boxes[0], .held = boxes[1], .after = boxes[2] }, .{ .size = size });
        defer actual.deinit();
        actual.core.scene.background = white;
        try actual.frame();
        try expectSame(&expected, &actual, 1);
    }
}
