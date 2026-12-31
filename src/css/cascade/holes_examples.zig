//! Values that read registered custom properties a motion moves, built from
//! `Holes`: that each is the value a sheet that writes it out reads, and that
//! a frame that moves one allocates nothing, keeps no class and restyles no
//! view.

const std = @import("std");
const testing = std.testing;
const examples = @import("examples.zig");
const classesOf = examples.classes;
const registered = @import("../registered.zig");
const Sheet = @import("../Sheet.zig");
const css_classes = @import("../classes.zig");
const css_values = @import("../values.zig");
const style = @import("../../style.zig");
const Ui = @import("../../Ui.zig");
const TestWindow = @import("../../testing.zig").Window;
const Customs = @import("Customs.zig");
const Holes = @import("Holes.zig");
const Resolver = @import("Resolver.zig");
const Rules = @import("Rules.zig");
const Style = @import("Style.zig");

/// A declaration that reads `--x` of `syntax`, and values of `--x` to read
/// it with.
const Case = struct {
    syntax: []const u8,
    initial: []const u8,
    property: Style.Property,
    /// The declaration, whose value reads `var(--x)`.
    declaration: []const u8,
    samples: []const registered.Typed,
};

const lengths = [_]registered.Typed{ .{ .length = 0 }, .{ .length = 1 }, .{ .length = 13.37 }, .{ .length = 0.1 }, .{ .length = 1.0 / 3.0 }, .{ .length = 250.5 }, .{ .length = 1234.567 } };
const shares = [_]registered.Typed{ .{ .percentage = 0 }, .{ .percentage = 12.5 }, .{ .percentage = 33.33 }, .{ .percentage = 0.1 }, .{ .percentage = 66.7 }, .{ .percentage = 100 } };
const numbers = [_]registered.Typed{ .{ .number = 0 }, .{ .number = 0.1 }, .{ .number = 0.25 }, .{ .number = 1.0 / 3.0 }, .{ .number = 0.7 }, .{ .number = 1 } };
const colors = [_]registered.Typed{ .{ .color = .rgba(0xff000080) }, .{ .color = .rgba(0x12345678) }, .{ .color = .rgba(0x00ff00ff) }, .{ .color = .transparent } };

const cases = [_]Case{
    .{ .syntax = "<length>", .initial = "0px", .property = .background_image, .declaration = "background-image: radial-gradient(circle var(--x) at 50% 50%, #ff0000, transparent)", .samples = &lengths },
    .{ .syntax = "<length>", .initial = "0px", .property = .width, .declaration = "width: var(--x)", .samples = &lengths },
    .{ .syntax = "<length>", .initial = "0px", .property = .transform, .declaration = "transform: translateX(var(--x))", .samples = &lengths },
    .{ .syntax = "<length>", .initial = "0px", .property = .radius, .declaration = "border-radius: calc(var(--x) * 2 + 3px)", .samples = &lengths },
    .{ .syntax = "<percentage>", .initial = "0%", .property = .background_image, .declaration = "background-image: linear-gradient(90deg, #ff0000 var(--x), #0000ff)", .samples = &shares },
    .{ .syntax = "<length-percentage>", .initial = "0px", .property = .background_image, .declaration = "background-image: radial-gradient(circle 40px at var(--x) 50%, #ff0000, #0000ff)", .samples = &mixed },
    .{ .syntax = "<number>", .initial = "1", .property = .opacity, .declaration = "opacity: var(--x)", .samples = &numbers },
    .{ .syntax = "<number>", .initial = "1", .property = .transform, .declaration = "transform: scale(var(--x))", .samples = &numbers },
    .{ .syntax = "<color>", .initial = "black", .property = .background_image, .declaration = "background-image: linear-gradient(90deg, var(--x), #0000ff 80%)", .samples = &colors },
    .{ .syntax = "<color>", .initial = "black", .property = .background, .declaration = "background-color: var(--x)", .samples = &colors },
    .{ .syntax = "<integer>", .initial = "0", .property = .z_index, .declaration = "z-index: var(--x)", .samples = &.{ .{ .integer = 0 }, .{ .integer = 7 }, .{ .integer = -3 }, .{ .integer = 1000 } } },
    .{ .syntax = "<angle>", .initial = "0deg", .property = .background_image, .declaration = "background-image: linear-gradient(var(--x), #ff0000, #0000ff)", .samples = &.{ .{ .angle = 0 }, .{ .angle = 12.5 }, .{ .angle = 45 }, .{ .angle = 90.3 }, .{ .angle = 359 } } },
};

const mixed = [_]registered.Typed{
    .{ .length_percentage = .{ .px = 0, .percent = 0 } },     .{ .length_percentage = .{ .px = 13.37, .percent = 0 } },
    .{ .length_percentage = .{ .px = 250.5, .percent = 0 } }, .{ .length_percentage = .{ .px = 0, .percent = 12.5 } },
    .{ .length_percentage = .{ .px = 0, .percent = 33.33 } },
};

/// Expects that a sheet of one class reads `built` from `case.declaration`
/// with `var(--x)` written out as a live value that holds `typed`, as
/// `Resolver` reads a value that reads one.
fn expectSheetValue(case: Case, typed: registered.Typed, built: Style.Value) !void {
    var text: std.Io.Writer.Allocating = .init(testing.allocator);
    defer text.deinit();
    const at = std.mem.find(u8, case.declaration, "var(--x)").?;
    var live: [Customs.max_live]u8 = undefined;
    try text.writer.print(".d {{ {s}{s}", .{ case.declaration[0..at], Customs.liveText(typed, &live) });
    try text.writer.print("{s} }}\n\x00", .{case.declaration[at + "var(--x)".len ..]});
    const written = text.written();
    var parsed = try Sheet.parse(testing.allocator, written[0 .. written.len - 1 :0], null);
    defer parsed.deinit(testing.allocator);
    var compiled = try css_classes.compile(testing.allocator, &parsed);
    defer compiled.deinit(testing.allocator);
    const read = Resolver.valueOf(&compiled, case.property).?;
    if (!Style.eqlDeep(read, built)) {
        std.debug.print("{s} with {f}: the sheet reads {any}, the holes build {any}\n", .{ case.declaration, typed, read, built });
        return error.TestExpectedEqual;
    }
}

test "a value built from holes is the value a sheet that writes it out reads, for each typed syntax" {
    for (cases) |case| {
        var source: std.Io.Writer.Allocating = .init(testing.allocator);
        defer source.deinit();
        try source.writer.print("@property --x {{ syntax: \"{s}\"; inherits: false; initial-value: {s} }}\n.d {{ {s} }}\n", .{ case.syntax, case.initial, case.declaration });
        var rules: Rules = undefined;
        try rules.init(testing.allocator, source.written(), null);
        defer rules.deinit(testing.allocator);
        var customs: Customs = .empty;
        defer customs.deinit(testing.allocator);
        try customs.register(testing.allocator, &rules.sheet);
        const index = for (rules.contextual, 0..) |contextual, i| {
            if (contextual.property == case.property) break i;
        } else return error.TestUnexpectedResult;
        var buffer: [Holes.max_holes]Holes.Hole = undefined;
        const found = Holes.find(&buffer, &rules.sheet, &customs, rules.contextual[index]).?;
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        for (case.samples) |sample| {
            // A `<length-percentage>` of each form compiles on its own.
            var holes = (try Holes.compile(testing.allocator, &rules.sheet, rules.contextual[index], found, Holes.formsOf(&.{sample}), &.{})) orelse {
                std.debug.print("{s} compiles into no holes for {f}\n", .{ case.declaration, sample });
                return error.TestUnexpectedResult;
            };
            defer holes.deinit(testing.allocator);
            const built = (try holes.fill(arena.allocator(), &.{sample})) orelse {
                std.debug.print("{s} builds nothing with {f}\n", .{ case.declaration, sample });
                return error.TestUnexpectedResult;
            };
            try expectSheetValue(case, sample, built);
        }
    }
}

test "a copy for a moving layer holds what the layer does and shares nothing it points to" {
    const nodes = [_]css_values.Node{ .{ .tag = .max, .first = @fromBackingInt(1) }, .{ .tag = .value, .value = .init(40, .px) } };
    const calculation: style.Calculation = .{ .nodes = &nodes };
    const stops = [_]style.Stop{ .{ .color = .rgb(0xff0000), .at = .share(0.25) }, .{ .color = .transparent } };
    const composed: style.paint.ComposedImage = .{ .filter = .{ .image = .{ .linear = .{ .stops = &stops } }, .filter = &.{.{ .blur = 2 }} } };
    const layers = [_]style.Background{
        .{ .image = .{ .radial = .{ .stops = &stops } }, .size = .{ .size = .{ .height = .{ .calculation = &calculation } } } },
        .{ .image = .{ .url = "a.png" }, .size = .cover, .position = .{ .x = .pixels(3), .y = .share(1) }, .repeat_x = .space },
        .{ .image = .{ .composed = &composed }, .size = .{ .size = .{ .width = .{ .length = .pixels(7) } } } },
        .{ .image = .none },
    };
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const copied = try Holes.copy(.moving, arena.allocator(), @as([]const style.Background, &layers));
    try testing.expectEqualDeep(@as([]const style.Background, &layers), copied);
    try testing.expect(copied.ptr != &layers);
    try testing.expect(copied[0].image.radial.stops.ptr != &stops);
    try testing.expect(copied[0].size.size.height.calculation != &calculation);
    try testing.expect(copied[0].size.size.height.calculation.nodes.ptr != &nodes);
    try testing.expect(copied[1].image.url.ptr != layers[1].image.url.ptr);
    try testing.expect(copied[2].image.composed != &composed);
    try testing.expect(copied[2].image.composed.filter.image.linear.stops.ptr != &stops);
}

test "a value whose leaves do not follow its holes as numbers do compiles into none, and is read from a sheet" {
    const source =
        \\@property --a { syntax: "<angle>"; inherits: false; initial-value: 0deg }
        \\@property --u { syntax: "*"; inherits: false }
        \\.d { transform: rotate(var(--a)); width: var(--u); height: var(--v) }
    ;
    var rules: Rules = undefined;
    try rules.init(testing.allocator, source, null);
    defer rules.deinit(testing.allocator);
    var customs: Customs = .empty;
    defer customs.deinit(testing.allocator);
    try customs.register(testing.allocator, &rules.sheet);
    // A rotation's matrix holds the sine of its angle, and the other two read
    // no number: a value of the universal syntax keeps its tokens, as one of
    // no syntax does.
    var buffer: [Holes.max_holes]Holes.Hole = undefined;
    for (rules.contextual) |contextual| {
        const found = Holes.find(&buffer, &rules.sheet, &customs, contextual) orelse continue;
        try testing.expectEqual(contextual.property, .transform);
        try testing.expectEqual(null, try Holes.compile(testing.allocator, &rules.sheet, contextual, found, Holes.formsOf(&.{.{ .angle = 0 }}), &.{}));
    }
}

/// A row of dots whose class `on` the page takes while `is_on` holds, and a
/// view inside it that counts the runs of its body.
const Dots = struct {
    pub const Props = struct { is_on: *const bool, count: usize, runs: *u32 };

    pub fn render(_: *Dots, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .id = .named("page"), .classes = if (props.is_on.*) classesOf(&.{ "page", "on" }) else classesOf(&.{"page"}) });
        defer ui.close(page);
        for (0..props.count) |_| {
            const dot = ui.open(.{ .classes = classesOf(&.{"dot"}) });
            ui.close(dot);
        }
        _ = ui.mount(Still, .{ .runs = props.runs }, .{});
    }

    const Still = struct {
        pub const Props = struct { runs: *u32 };

        pub fn render(_: *Still, ui: *Ui, props: Still.Props) !void {
            props.runs.* += 1;
            const box = ui.open(.{ .classes = classesOf(&.{"still"}) });
            defer ui.close(box);
            ui.write("b", .{});
        }
    };
};

/// Dots whose radial gradient a registered `--r` sizes, which moves by a
/// pixel a second for 2000 seconds once the page is on.
const dots_sheet =
    \\@property --r { syntax: "<length>"; inherits: false; initial-value: 4px }
    \\.page { width: 400px; height: 100px; flex-direction: row }
    \\.dot { width: 40px; height: 40px; --r: 4px; transition: --r 2000s linear; background-image: radial-gradient(circle var(--r) at 50% 50%, #ff0000, transparent) }
    \\.on .dot { --r: 2004px }
    \\.still { width: 10px; height: 10px }
;

/// Moves the window's clock to `seconds` and takes the frame there.
fn frameAt(window: *TestWindow, seconds: f64) !void {
    try window.runTimers(.fromNanoseconds(@intFromFloat(seconds * std.time.ns_per_s)));
    try window.runFrameTimers();
    try window.frame();
}

/// The radius the gradient of the `n`th dot of `window` draws.
fn radiusOf(window: *const TestWindow, n: u32) f32 {
    const tape = &window.core.views.items(.tape)[0];
    // The page is node 0 and its dots follow it.
    const decor = tape.decors.items[tape.decorOf(1 + n).?];
    return decor.effect.backgrounds[0].image.radial.extent.radii.x.px;
}

test "a warm frame in which a registered custom property moves an image allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var is_on = false;
    var runs: u32 = 0;
    var window: TestWindow = try .init(failing.allocator(), testing.io, Dots, .{ .is_on = &is_on, .count = 3, .runs = &runs }, .{ .sheet = dots_sheet });
    defer window.deinit();
    try window.frame();
    is_on = true;
    window.invalidate();
    try window.frame();
    // A few frames to warm up.
    for (1..5) |second| try frameAt(&window, @floatFromInt(second));
    const styles = window.core.styles.?;
    const followed = styles.stats.followed;
    for (5..13) |second| {
        const before = failing;
        try frameAt(&window, @floatFromInt(second));
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.deallocations, failing.deallocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    }
    // Each frame built each dot's images from their holes and wrote its
    // layers, with no restyle (`LiveReaders`).
    try testing.expectEqual(followed + 3 * 8, styles.stats.followed);
    try testing.expectEqual(4 + 12, radiusOf(&window, 2));
}

test "a thousand frames of a moving registered custom property forget nothing and restyle no view" {
    var is_on = false;
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Dots, .{ .is_on = &is_on, .count = 4, .runs = &runs }, .{ .sheet = dots_sheet });
    defer window.deinit();
    try window.frame();
    is_on = true;
    window.invalidate();
    try window.frame();
    try frameAt(&window, 1);
    const styles = window.core.styles.?;
    const views = styles.stats.views;
    const alone = styles.stats.alone;
    const maps = styles.customs.maps.items.len;
    const painted = styles.rules.painted.items.len;
    const moving = styles.rules.moving.count();
    const kept = styles.resolver.kept.items.len;
    const followed = styles.stats.followed;
    for (2..1002) |second| {
        try frameAt(&window, @floatFromInt(second));
        try testing.expectEqual(0, window.core.stats.views_rendered);
        try testing.expectEqual(0, styles.resolver.forgotten.items.len);
        try testing.expectEqual(kept, styles.resolver.kept.items.len);
    }
    // Each frame followed the four dots with no restyle of them or of any
    // view (`LiveReaders`), and the maps, the lists of layers and their
    // pairs stayed as many as before.
    try testing.expectEqual(views, styles.stats.views);
    try testing.expectEqual(alone, styles.stats.alone);
    try testing.expectEqual(followed + 4 * 1000, styles.stats.followed);
    try testing.expectEqual(maps, styles.customs.maps.items.len);
    try testing.expectEqual(painted, styles.rules.painted.items.len);
    try testing.expectEqual(moving, styles.rules.moving.count());
    try testing.expectEqual(4, moving);
    try testing.expectEqual(1, runs);
    // The transition moves the radius in `f32`.
    for (0..4) |n| try testing.expectApproxEqAbs(4 + 1001, radiusOf(&window, @intCast(n)), 0.001);
}

test "an element that a preference leaves no layers paints none and hands its pair back" {
    // `background` gives a clip too, so `none` is a list of no layers. The
    // first dots paint a list that the rules keep, and the second ones a list
    // of a pair, since their radius moves.
    const sheets = [_]struct { [:0]const u8, usize }{
        .{
            \\.page { width: 400px; height: 100px; flex-direction: row }
            \\.dot { width: 40px; height: 40px; background: radial-gradient(circle 4px at 50% 50%, #ff0000, transparent) }
            \\@media (prefers-color-scheme: dark) { .dot { background-image: none; opacity: 0.5 } }
            ,
            0,
        },
        .{
            \\@property --r { syntax: "<length>"; inherits: false; initial-value: 4px }
            \\.page { width: 400px; height: 100px; flex-direction: row }
            \\.dot { width: 40px; height: 40px; --r: 4px; transition: --r 2000s linear; background: radial-gradient(circle var(--r) at 50% 50%, #ff0000, transparent) }
            \\.on .dot { --r: 2004px }
            \\@media (prefers-color-scheme: dark) { .dot { background-image: none; opacity: 0.5 } }
            ,
            3,
        },
    };
    for (sheets) |entry| {
        const sheet, const moving = entry;
        var is_on = false;
        var runs: u32 = 0;
        var window: TestWindow = try .init(testing.allocator, testing.io, Dots, .{ .is_on = &is_on, .count = 3, .runs = &runs }, .{ .sheet = sheet });
        defer window.deinit();
        window.setPreferences(.{ .color_scheme = .light });
        try window.frame();
        is_on = true;
        window.invalidate();
        try window.frame();
        for (1..4) |second| try frameAt(&window, @floatFromInt(second));
        const pairs = &window.core.styles.?.rules.moving;
        try testing.expectEqual(moving, pairs.count());
        window.setPreferences(.{ .color_scheme = .dark });
        for (4..7) |second| try frameAt(&window, @floatFromInt(second));
        const tape = &window.core.views.items(.tape)[0];
        for (0..3) |n| {
            const decor = tape.decors.items[tape.decorOf(@intCast(1 + n)).?];
            try testing.expectEqual(0, decor.effect.backgrounds.len);
        }
        try testing.expectEqual(0, pairs.count());
    }
}

/// Dots that breathe while they are there: a keyframed `--r` sizes the
/// gradient of each. The first has a key of its own each time the body runs,
/// so that it is another element.
const Passing = struct {
    pub const Props = struct { count: usize, epoch: *const u32 };

    pub fn render(_: *Passing, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .classes = classesOf(&.{"page"}) });
        defer ui.close(page);
        for (0..props.count) |i| ui.close(ui.open(.{ .id = .index(if (i == 0) 1000 + props.epoch.* else i), .classes = classesOf(&.{"dot"}) }));
    }

    /// A sheet whose dots paint the gradient with `property`.
    fn sheet(comptime property: []const u8) [:0]const u8 {
        return "@property --r { syntax: \"<length>\"; inherits: false; initial-value: 4px }" ++
            "@keyframes breathe { to { --r: 2004px } }" ++
            ".page { width: 400px; height: 100px; flex-direction: row }" ++
            ".dot { width: 40px; height: 40px; background-color: #00ff00; --r: 4px; animation: breathe 2000s linear; " ++ property ++ ": radial-gradient(circle var(--r) at 50% 50%, #ff0000, transparent) }";
    }
};

test "elements that come and go while their layers move leave none of them behind" {
    inline for (.{ "background-image", "mask-image" }) |property| {
        errdefer std.debug.print("{s}\n", .{property});
        var counting: testing.FailingAllocator = .init(testing.allocator, .{});
        var epoch: u32 = 0;
        var window: TestWindow = try .init(counting.allocator(), testing.io, Passing, .{ .count = 3, .epoch = &epoch }, .{ .sheet = Passing.sheet(property) });
        defer window.deinit();
        const rules = &window.core.styles.?.rules;
        var pairs: examples.Sweeps = .{};
        var lists: examples.Sweeps = .{};
        var groups: examples.Sweeps = .{};
        var held: usize = 0;
        // A sweep comes every 85 rounds or so, and each 254 rounds end as the
        // 254 before them did. The rooms of the lists are at their largest
        // after three times that. The rounds that follow are enough for an
        // array list to grow that keeps an entry of each.
        const warm = 768;
        for (0..warm + 448) |round| {
            epoch += 1;
            window.invalidate();
            try frameAt(&window, @as(f64, @floatFromInt(round)) / 4);
            try testing.expect(rules.moving.count() <= rules.moving.limits.pairs);
            try testing.expect(rules.painted.items.len <= rules.moving.limits.painted);
            try pairs.see(rules.moving.count());
            try lists.see(rules.painted.items.len);
            try groups.see(rules.images.items.len);
            const now = counting.allocated_bytes - counting.freed_bytes;
            if (round < warm) held = @max(held, now) else try testing.expect(now <= held);
        }
        // The group of a mask's images fills up before the lists do.
        try testing.expect(pairs.count >= 2 and @max(lists.count, groups.count) >= 2);
    }
}

test "a warm frame of more moving elements than a sweep waits for allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var is_on = false;
    var runs: u32 = 0;
    var window: TestWindow = try .init(failing.allocator(), testing.io, Dots, .{ .is_on = &is_on, .count = 300, .runs = &runs }, .{ .sheet = dots_sheet });
    defer window.deinit();
    try window.frame();
    is_on = true;
    window.invalidate();
    try window.frame();
    // The first sweep makes room for a pair each, and two frames more fill
    // both lists of the last pairs.
    for (1..8) |second| try frameAt(&window, @floatFromInt(second));
    try testing.expectEqual(300, window.core.styles.?.rules.moving.count());
    for (8..12) |second| {
        const before = failing;
        try frameAt(&window, @floatFromInt(second));
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.deallocations, failing.deallocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    }
}
