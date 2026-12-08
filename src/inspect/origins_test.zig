//! Where an element's values come from, as `inspect.origins.explain` says:
//! a sheet read at run time, a class compiled at build time, the
//! element's own field, and an ancestor it inherits from.

const std = @import("std");
const testing = std.testing;
const origins = @import("origins.zig");
const inspect = @import("../inspect.zig");
const Harness = @import("../testing/Harness.zig");
const Tape = @import("../Tape.zig");
const Ui = @import("../Ui.zig");
const css_classes = @import("../css/classes.zig");
const tree = @import("../css/tree.zig");
const style = @import("../style.zig");

/// A card holding a title, and a box beside it that a compiled class
/// styles.
const Card = struct {
    pub const Props = struct {};

    pub fn render(_: *Card, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        {
            const card = ui.open(.{ .id = .named("card"), .classes = &.{.named("card")}, .width = .fill });
            defer ui.close(card);
            ui.close(ui.open(.{ .id = .named("title"), .classes = &.{.named("card")}, .width = .{ .fixed = 40 }, .height = .{ .fixed = 10 } }));
            ui.close(ui.open(.{ .id = .named("label"), .width = .{ .fixed = 40 }, .height = .{ .fixed = 10 } }));
        }
        ui.close(ui.open((style.Box{ .id = .named("own"), .classes = &.{.named("panel")} }).with(compiled.class("panel").box)));
        ui.close(ui.open(.{ .id = .named("plain"), .background = .rgb(0x0000ff) }));
    }
};

const compiled = css_classes.sheet(".panel { background-color: #123456; padding: 6px; }");

const sheet =
    \\.card {
    \\  color: #ff0000;
    \\  background-color: #ff0000;
    \\}
    \\#title { background-color: #00ff00; }
    \\#own { background-color: #abcdef; }
;

fn elementNamed(driver: *const Harness.Driver, id: Tape.Id) !tree.Element {
    const found = try driver.find(.{ .id = id });
    const core = &driver.window.core;
    const index = core.by_key.get(found.view).?;
    const keys = core.views.items(.tape)[index].nodes.items(.key);
    return .{ .view = index, .node = @intCast(std.mem.findScalar(Tape.Key, keys, found.key).?) };
}

fn find(explained: []const origins.Explained, property: @import("../css/cascade/Style.zig").Property) ?origins.Explained {
    for (explained) |one| if (one.property == property) return one;
    return null;
}

test "a value from the sheet names its declaration, line and selector, and the rule it overrode" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Card, .{}, .{ .sheet = sheet });
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const core = &driver.window.core;
    const explained = try origins.explain(arena.allocator(), core, try elementNamed(driver, .named("title")), .{});
    const background = find(explained, .background).?;
    var buffer: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buffer);
    try origins.writeOrigin(&w, core, background.origin);
    try testing.expectEqualStrings("background-color: #00ff00  line 5  #title", w.buffered());
    try testing.expectEqual(1, background.overridden.len);
    w = .fixed(&buffer);
    try origins.writeApplied(&w, core, background.overridden[0]);
    try testing.expectEqualStrings("background-color: #ff0000  line 3  .card", w.buffered());
}

test "a value from a compiled class names the class, and an element's own field names itself" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Card, .{}, .{});
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const core = &driver.window.core;
    const options: origins.Options = .{ .classes = &.{&compiled} };
    const own = try origins.explain(arena.allocator(), core, try elementNamed(driver, .named("own")), options);
    try testing.expectEqualStrings("panel", find(own, .background).?.origin.class);
    try testing.expectEqualStrings("panel", find(own, .padding_top).?.origin.class);
    const plain = try origins.explain(arena.allocator(), core, try elementNamed(driver, .named("plain")), options);
    try testing.expectEqual(.element, find(plain, .background).?.origin);
}

test "a field the element sets holds over a normal rule of the sheet, which it overrode" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Card, .{}, .{ .sheet = sheet });
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const core = &driver.window.core;
    const options: origins.Options = .{ .classes = &.{&compiled} };
    const own = try origins.explain(arena.allocator(), core, try elementNamed(driver, .named("own")), options);
    const background = find(own, .background).?;
    try testing.expectEqualStrings("panel", background.origin.class);
    try testing.expectEqual(1, background.overridden.len);
}

test "an inherited value names the ancestor it comes from, whose value names the sheet" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Card, .{}, .{ .sheet = sheet });
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const core = &driver.window.core;
    const card = try elementNamed(driver, .named("card"));
    const label = try origins.explain(arena.allocator(), core, try elementNamed(driver, .named("label")), .{});
    const color = find(label, .color).?;
    try testing.expectEqual(card, color.origin.inherited);
    const from_card = (try origins.explainProperty(arena.allocator(), core, card, .color, .{})).?;
    var buffer: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buffer);
    try origins.writeOrigin(&w, core, from_card.origin);
    try testing.expectEqualStrings("color: #ff0000  line 2  .card", w.buffered());
    // Nothing above an element outside the card sets a color.
    const plain = try origins.explain(arena.allocator(), core, try elementNamed(driver, .named("plain")), .{});
    try testing.expectEqual(null, find(plain, .color));
}

test "the tree prints why each view ran beside it, and what set each value beside each element" {
    // Only a debug build's window keeps why each view ran by itself.
    if (comptime !inspect.Runs.is_hooked) return error.SkipZigTest;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Card, .{}, .{ .sheet = sheet });
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const printed = try arena.allocator().print("{f}", .{inspect.tree(&driver.window.core, .{ .runs = &driver.window.core.runs, .origins = arena.allocator() })});
    try testing.expect(std.mem.find(u8, printed, " ran: frame 1: new\n") != null);
    try testing.expect(std.mem.find(u8, printed, "background-color from background-color: #00ff00  line 5  #title\n") != null);
    try testing.expect(std.mem.find(u8, printed, "padding-top from the element's own field (Zig)\n") != null);
}
