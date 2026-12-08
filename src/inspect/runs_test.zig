//! The record of why each view's body last ran, for each cause, as a user
//! of the harness sees it through `inspect.Runs.of`.

const std = @import("std");
const testing = std.testing;
const Runs = @import("Runs.zig");
const Harness = @import("../testing/Harness.zig");
const Ui = @import("../Ui.zig");
const view = @import("../view.zig");
const Core = @import("../Window.zig");

/// A page that mounts one view of each kind the tests need: one with a
/// button, one that watches the pointer, one that keeps a timer, one that
/// reads what its slot hands down, and one whose props the app changes.
const Page = struct {
    pub const Props = struct { state: *const State };

    pub const State = struct {
        count: u32 = 0,
        size: f32 = 14,
    };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .gap = 4 });
        defer ui.close(page);
        _ = ui.mount(Button, .{}, .{ .id = .named("button-view") });
        _ = ui.mount(Hover, .{}, .{ .id = .named("hover-view") });
        _ = ui.mount(Ticking, .{}, .{ .id = .named("ticking-view") });
        {
            const scope = ui.open(.{});
            defer ui.close(scope);
            ui.styleText(.{ .size = props.state.size });
            _ = ui.mount(Reader, .{}, .{ .id = .named("reader-view") });
        }
        _ = ui.mount(Counted, .{ .count = props.state.count }, .{ .id = .named("counted-view") });
    }
};

const Button = struct {
    pub const Props = struct {};

    pub fn render(_: *Button, ui: *Ui, _: Props) !void {
        const button = ui.open(.{ .id = .named("button"), .width = .{ .fixed = 40 }, .height = .{ .fixed = 20 }, .clickable = true });
        defer ui.close(button);
        _ = ui.wasClicked(button);
    }
};

const Hover = struct {
    pub const Props = struct {};

    pub fn render(_: *Hover, ui: *Ui, _: Props) !void {
        const area = ui.open(.{ .id = .named("hover"), .width = .{ .fixed = 40 }, .height = .{ .fixed = 20 }, .clickable = true });
        defer ui.close(area);
        _ = ui.isHovered(area);
    }
};

const Ticking = struct {
    pub const Props = struct {};

    pub fn render(_: *Ticking, ui: *Ui, _: Props) !void {
        ui.close(ui.open(.{ .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 } }));
        ui.runAfter(.named("tick"), .fromMilliseconds(100));
        _ = ui.isDue(.named("tick"));
        _ = ui.wasWoken();
    }
};

const Reader = struct {
    pub const Props = struct {};

    pub fn render(_: *Reader, ui: *Ui, _: Props) !void {
        const size = ui.inherited().size;
        ui.close(ui.open(.{ .width = .{ .fixed = size }, .height = .{ .fixed = 10 } }));
    }
};

const Counted = struct {
    pub const Props = struct { count: u32 };

    pub fn render(_: *Counted, ui: *Ui, props: Props) !void {
        ui.close(ui.open(.{ .width = .{ .fixed = @floatFromInt(props.count) }, .height = .{ .fixed = 10 } }));
    }
};

/// The row of the one view of type `V`.
fn rowOf(core: *const Core, comptime V: type) u32 {
    const views = core.views.slice();
    for (views.items(.header), views.items(.key), 0..) |header, key, index| {
        if (core.by_key.get(key) != @as(u32, @intCast(index))) continue;
        if (view.Instance(V).owns(header)) return @intCast(index);
    }
    unreachable;
}

/// What the window keeps of the last run of the view of type `V`, whose
/// root is `Page`.
fn runOf(core: *const Core, comptime V: type) Runs.Run {
    return core.runs.of(if (V == Page) Core.root else rowOf(core, V)).?;
}

fn expectCauses(run: Runs.Run, expected: []const Runs.Cause) !void {
    try testing.expectEqual(Runs.Causes.initMany(expected), run.causes);
}

const Fixture = struct {
    harness: Harness,
    state: Page.State = .{},

    fn open(fixture: *Fixture) !*Harness.Driver {
        return fixture.harness.openWindow(Page, .{ .state = &fixture.state }, .{});
    }
};

test "a view's first run is new, with the frame it ran in" {
    var fixture: Fixture = .{ .harness = .init(testing.allocator, testing.io, .{}) };
    defer fixture.harness.deinit();
    const driver = try fixture.open();
    const core = &driver.window.core;
    try expectCauses(runOf(core, Page), &.{.new});
    try expectCauses(runOf(core, Counted), &.{.new});
    try testing.expectEqual(core.frame, runOf(core, Counted).frame);
}

test "invalidating the root records it as invalidated, and a child whose props changed as props" {
    var fixture: Fixture = .{ .harness = .init(testing.allocator, testing.io, .{}) };
    defer fixture.harness.deinit();
    const driver = try fixture.open();
    const core = &driver.window.core;
    const button_frame = runOf(core, Button).frame;
    fixture.state.count = 7;
    driver.window.invalidate();
    try driver.settle();
    try expectCauses(runOf(core, Page), &.{.invalidated});
    try expectCauses(runOf(core, Counted), &.{.props});
    // A child whose props stayed did not run, and keeps its first run.
    try testing.expectEqual(button_frame, runOf(core, Button).frame);
}

test "a view under the root that is invalidated runs as invalidated, and the root as the way to it" {
    var fixture: Fixture = .{ .harness = .init(testing.allocator, testing.io, .{}) };
    defer fixture.harness.deinit();
    const driver = try fixture.open();
    const core = &driver.window.core;
    core.invalidate(rowOf(core, Counted));
    try driver.settle();
    try expectCauses(runOf(core, Counted), &.{.invalidated});
    try expectCauses(runOf(core, Page), &.{.descendant});
}

test "a click records the clicked view as an event with what it delivered" {
    var fixture: Fixture = .{ .harness = .init(testing.allocator, testing.io, .{}) };
    defer fixture.harness.deinit();
    const driver = try fixture.open();
    const core = &driver.window.core;
    try driver.click(.{ .id = .named("button") });
    const run = runOf(core, Button);
    try expectCauses(run, &.{.event});
    try testing.expectEqual(.click, run.delivery.?);
    try testing.expectEqual(core.frame, run.frame);
    try expectCauses(runOf(core, Page), &.{.descendant});
}

test "a worker's wake records the woken view as a wake" {
    var fixture: Fixture = .{ .harness = .init(testing.allocator, testing.io, .{}) };
    defer fixture.harness.deinit();
    const driver = try fixture.open();
    const core = &driver.window.core;
    const key = core.views.items(.key)[rowOf(core, Ticking)];
    try driver.window.wake(.{ .tokens = &.{@fromBackingInt(@backingInt(key))} });
    try driver.settle();
    const run = runOf(core, Ticking);
    try expectCauses(run, &.{.wake});
    try testing.expectEqual(.wake, run.delivery.?);
}

test "a timer that comes due records its view as a timer" {
    var fixture: Fixture = .{ .harness = .init(testing.allocator, testing.io, .{}) };
    defer fixture.harness.deinit();
    const driver = try fixture.open();
    const core = &driver.window.core;
    try fixture.harness.advance(.fromMilliseconds(150));
    const run = runOf(core, Ticking);
    try expectCauses(run, &.{.timer});
    try testing.expectEqual(.timer, run.delivery.?);
}

test "a hover over an element whose body asked about it records the view as watched" {
    var fixture: Fixture = .{ .harness = .init(testing.allocator, testing.io, .{}) };
    defer fixture.harness.deinit();
    const driver = try fixture.open();
    const core = &driver.window.core;
    try driver.hover(.{ .id = .named("hover") });
    try expectCauses(runOf(core, Hover), &.{.watched});
}

test "a change of what a slot hands down records the view that read it as inherited" {
    var fixture: Fixture = .{ .harness = .init(testing.allocator, testing.io, .{}) };
    defer fixture.harness.deinit();
    const driver = try fixture.open();
    const core = &driver.window.core;
    fixture.state.size = 20;
    driver.window.invalidate();
    try driver.settle();
    try expectCauses(runOf(core, Reader), &.{.inherited});
}

test "a record that observes the window finds what an event, a wake and the app marked, as a build without the window's hooks does" {
    var fixture: Fixture = .{ .harness = .init(testing.allocator, testing.io, .{}) };
    defer fixture.harness.deinit();
    const driver = try fixture.open();
    const core = &driver.window.core;
    var observed: Runs = .{};
    defer observed.deinit(testing.allocator);
    try observed.start(testing.allocator, core);

    // A click: the view the pass was for, and the root as the way to it.
    const at = (try driver.find(.{ .id = .named("button") })).center();
    try observed.observe(testing.allocator, core, .invalidated, null);
    try driver.window.dispatch(.{ .pointer_move = at });
    try driver.window.dispatch(.{ .pointer_button = .{ .position = at, .button = .left, .pressed = true } });
    try driver.window.dispatch(.{ .pointer_button = .{ .position = at, .button = .left, .pressed = false } });
    try observed.observe(testing.allocator, core, .event, .click);
    try driver.settle();
    observed.scan(core);
    try testing.expectEqual(Runs.Causes.initOne(.event), observed.of(rowOf(core, Button)).?.causes);
    try testing.expectEqual(.click, observed.of(rowOf(core, Button)).?.delivery.?);
    try testing.expectEqual(Runs.Causes.initOne(.descendant), observed.of(Core.root).?.causes);

    // A wake.
    const key = core.views.items(.key)[rowOf(core, Ticking)];
    try observed.observe(testing.allocator, core, .invalidated, null);
    try driver.window.wake(.{ .tokens = &.{@fromBackingInt(@backingInt(key))} });
    try observed.observe(testing.allocator, core, .wake, .wake);
    try driver.settle();
    observed.scan(core);
    try testing.expectEqual(Runs.Causes.initOne(.wake), observed.of(rowOf(core, Ticking)).?.causes);

    // What the app marked between the events, and a child whose props
    // changed.
    fixture.state.count = 9;
    driver.window.invalidate();
    try observed.observe(testing.allocator, core, .invalidated, null);
    try driver.settle();
    observed.scan(core);
    try testing.expectEqual(Runs.Causes.initOne(.invalidated), observed.of(Core.root).?.causes);
    try testing.expectEqual(Runs.Causes.initOne(.props), observed.of(rowOf(core, Counted)).?.causes);
}

test "a run prints its frame and causes" {
    const run: Runs.Run = .{ .frame = 12, .causes = .initMany(&.{ .event, .descendant }), .delivery = .click };
    try testing.expectFmt("frame 12: event (click), descendant", "{f}", .{run});
    try testing.expectFmt("not run", "{f}", .{Runs.Run{}});
}
