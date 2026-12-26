//! What a frame restyles when a body that runs changes what its elements
//! declare for selectors: the views it mounts whose bodies do not run keep
//! their rules, and the invalidation sets of what changed reach the elements
//! there that a rule can restyle. The tests hold every element's columns to
//! those of a window styled from nothing.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const random = @import("../match/random.zig");
const tree = @import("../tree.zig");
const Tape = @import("../../Tape.zig");
const Ui = @import("../../Ui.zig");
const Core = @import("../../Window.zig");
const TestWindow = @import("../../testing.zig").Window;

/// A root that declares the class `state` names, around two views of its
/// own, which declare theirs.
const Toggle = struct {
    pub const Props = struct { class: *const []const u8, runs: *u32 };

    pub fn render(_: *Toggle, ui: *Ui, props: Props) !void {
        props.runs.* += 1;
        const root = ui.open(.{ .classes = &.{Tape.Class.fromName(props.class.*)} });
        defer ui.close(root);
        _ = ui.mount(Leaf, .{ .class = "first", .runs = props.runs }, .{ .id = .named("first") });
        _ = ui.mount(Leaf, .{ .class = "second", .runs = props.runs }, .{ .id = .named("second") });
    }

    const Leaf = struct {
        pub const Props = struct { class: []const u8, runs: *u32 };

        pub fn render(_: *Leaf, ui: *Ui, props: Leaf.Props) !void {
            props.runs.* += 1;
            ui.close(ui.open(.{ .classes = &.{Tape.Class.fromName(props.class)} }));
        }
    };
};

test "a class a body changes restyles what its sets reach in the views it mounts, which do not run" {
    var class: []const u8 = "on";
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Toggle, .{ .class = &class, .runs = &runs }, .{
        .sheet = ".on .first { padding: 3px } .off > * > .second { padding: 5px }",
    });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(3, runs);
    const core = &window.core;
    const first = core.views.items(.tape)[0].nodes.items(.payload)[1];
    const second = core.views.items(.tape)[0].nodes.items(.payload)[2];
    try testing.expectEqual(3, core.views.items(.tape)[first].nodes.items(.layout)[0].padding.top);

    class = "off";
    window.invalidate();
    const styles = core.styles.?;
    styles.stats = .{};
    try window.frame();
    // The root ran, and its views did not.
    try testing.expectEqual(4, runs);
    try testing.expectEqual(0, core.views.items(.tape)[first].nodes.items(.layout)[0].padding.top);
    try testing.expectEqual(5, core.views.items(.tape)[second].nodes.items(.layout)[0].padding.top);
    // `.on` reaches `.first`, and `.off` reaches `.second`, each once.
    try testing.expectEqual(2, styles.stats.rematched);
    try testing.expectEqual(2, styles.stats.alone);
}

/// A root that declares a row for each of `rows`, with a box that has the
/// row's class around a view of its own.
const Rows = struct {
    pub const Props = struct { rows: *const []const Row, runs: *u32 };

    const Row = struct { id: u64, class: []const u8 };

    pub fn render(_: *Rows, ui: *Ui, props: Props) !void {
        const root = ui.open(.{});
        defer ui.close(root);
        for (props.rows.*) |row| {
            const outer = ui.open(.{ .id = .index(row.id) });
            defer ui.close(outer);
            const box = ui.open(.{ .classes = &.{Tape.Class.fromName(row.class)} });
            defer ui.close(box);
            _ = ui.mount(Toggle.Leaf, .{ .class = "leaf", .runs = props.runs }, .{});
        }
    }
};

test "a class that changes as rows move, come and go restyles what it reaches in a view that does not run" {
    var rows: []const Rows.Row = &.{};
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Rows, .{ .rows = &rows, .runs = &runs }, .{
        .sheet = ".on .leaf { padding: 3px }",
    });
    defer window.deinit();
    // How many leaves have run after each step, once for each that is new, and
    // how many the step matched again beside them: those whose class changed,
    // and none that only moved.
    for ([_]struct { []const Rows.Row, u32, u64 }{
        .{ &.{ .{ .id = 1, .class = "off" }, .{ .id = 2, .class = "off" }, .{ .id = 3, .class = "off" } }, 3, 0 },
        .{ &.{ .{ .id = 3, .class = "on" }, .{ .id = 1, .class = "off" }, .{ .id = 2, .class = "off" } }, 3, 1 },
        .{ &.{ .{ .id = 1, .class = "off" }, .{ .id = 2, .class = "off" }, .{ .id = 3, .class = "on" } }, 3, 0 },
        .{ &.{ .{ .id = 2, .class = "on" }, .{ .id = 4, .class = "on" }, .{ .id = 3, .class = "off" } }, 4, 2 },
        .{ &.{ .{ .id = 2, .class = "off" }, .{ .id = 3, .class = "on" } }, 4, 2 },
    }, 0..) |step, i| {
        errdefer std.debug.print("in step {d}\n", .{i});
        rows, const expected_runs, const expected_rematched = step;
        window.invalidate();
        window.core.styles.?.stats = .{};
        try window.frame();
        try testing.expectEqual(expected_runs, runs);
        try testing.expectEqual(expected_rematched, window.core.styles.?.stats.rematched);
        const tapes = window.core.views.items(.tape);
        const nodes = tapes[Core.root].nodes.slice();
        var row: usize = 0;
        for (nodes.items(.kind), nodes.items(.payload)) |kind, leaf| {
            if (kind != .slot) continue;
            const is_on = std.mem.eql(u8, rows[row].class, "on");
            try testing.expectEqual(@as(f32, if (is_on) 3 else 0), tapes[leaf].nodes.items(.layout)[0].padding.top);
            row += 1;
        }
        try testing.expectEqual(rows.len, row);
    }
}

/// A root that declares a list of `rows`, each with its class around a view of
/// its own.
const List = struct {
    pub const Props = struct { rows: *const []const Rows.Row, runs: *u32 };

    pub fn render(_: *List, ui: *Ui, props: Props) !void {
        const list = ui.open(.{ .classes = &.{.fromName("list")} });
        defer ui.close(list);
        for (props.rows.*) |row| {
            const box = ui.open(.{ .id = .index(row.id), .classes = &.{ .fromName("row"), .fromName(row.class) } });
            defer ui.close(box);
            _ = ui.mount(Toggle.Leaf, .{ .class = "leaf", .runs = props.runs }, .{});
        }
    }
};

test "a class that a row loses as it moves restyles what it reached in a view that does not run" {
    var rows: []const Rows.Row = &.{ .{ .id = 1, .class = "on" }, .{ .id = 2, .class = "off" } };
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, List, .{ .rows = &rows, .runs = &runs }, .{ .sheet = ".on .leaf { padding: 3px }" });
    defer window.deinit();
    try window.frame();
    const tapes = window.core.views.items(.tape);
    const leaf = tapes[Core.root].nodes.items(.payload)[2];
    try testing.expectEqual(3, tapes[leaf].nodes.items(.layout)[0].padding.top);

    rows = &.{ .{ .id = 2, .class = "off" }, .{ .id = 1, .class = "off" } };
    window.invalidate();
    try window.frame();
    try testing.expectEqual(2, runs);
    try testing.expectEqual(0, window.core.views.items(.tape)[leaf].nodes.items(.layout)[0].padding.top);
}

test "rows that join a list look at each row and view beside them once, not once for each row that joins" {
    const gpa = testing.allocator;
    for ([_][:0]const u8{
        ".new ~ .row { padding: 3px }",
        ".new ~ .row .leaf { padding: 3px }",
        ".list:has(.new) .leaf { padding: 3px }",
    }, 0..) |sheet, s| for ([_]u32{ 50, 100 }) |count| {
        errdefer std.debug.print("in {s}, {d} rows\n", .{ sheet, count });
        const all = try gpa.alloc(Rows.Row, 2 * count);
        defer gpa.free(all);
        for (all, 0..) |*row, i| row.* = .{ .id = i, .class = if (i < count) "new" else "old" };
        var rows: []const Rows.Row = all[count..];
        var runs: u32 = 0;
        var window: TestWindow = try .init(gpa, testing.io, List, .{ .rows = &rows, .runs = &runs }, .{ .sheet = sheet });
        defer window.deinit();
        try window.frame();
        const styles = window.core.styles.?;
        rows = all;
        window.invalidate();
        try window.frame();
        try testing.expectEqual(2 * count, runs);
        // The list holds each element that a change reached, as often as one
        // did, and keeps its room.
        try testing.expect(styles.pending.capacity < 8 * count);

        const tapes = window.core.views.items(.tape);
        const nodes = tapes[Core.root].nodes.slice();
        const last = nodes.items(.parent)[nodes.len - 1];
        const layout = if (s == 0) nodes.items(.layout)[last] else tapes[nodes.items(.payload)[nodes.len - 1]].nodes.items(.layout)[0];
        try testing.expectEqual(3, layout.padding.top);
    };
}

test "rows of a list that change together restyle what a window styled from nothing shows" {
    const gpa = testing.allocator;
    // One rule a sheet, since the walk for one may cover what another misses.
    for ([_][:0]const u8{
        ".a ~ .row .leaf { padding: 1px }",
        ".a + .row .leaf { padding: 1px }",
        ".list:has(.a + .b) .leaf { padding: 1px }",
        ".b:has(~ .a) .leaf { padding: 1px }",
        ".b:has(~ .a) ~ .row .leaf { padding: 1px }",
    }, 0..) |sheet, seed| {
        var prng: std.Random.DefaultPrng = .init(seed);
        const pick = prng.random();
        var all: [6]Rows.Row = undefined;
        for (&all, 0..) |*row, i| row.* = .{ .id = i, .class = "a" };
        var rows: []const Rows.Row = &all;
        var runs: u32 = 0;
        var window: TestWindow = try .init(gpa, testing.io, List, .{ .rows = &rows, .runs = &runs }, .{ .sheet = sheet });
        defer window.deinit();
        for (0..100) |step| {
            errdefer std.debug.print("in {s}, step {d}\n", .{ sheet, step });
            if (pick.uintLessThan(u32, 4) == 0) {
                pick.shuffle(Rows.Row, &all);
                rows = all[0..pick.intRangeAtMost(usize, 2, all.len)];
            }
            for (&all) |*row| {
                if (pick.boolean()) row.class = ([_][]const u8{ "a", "b", "c" })[pick.uintLessThan(u32, 3)];
            }
            window.invalidate();
            try window.frame();

            var fresh: TestWindow = try .init(gpa, testing.io, List, .{ .rows = &rows, .runs = &runs }, .{ .sheet = sheet });
            defer fresh.deinit();
            try fresh.frame();
            try expectSameColumns(gpa, &window, &fresh);
        }
    }
}

/// A root that declares a field, whose text comes and goes, beside a view of
/// its own.
const Field = struct {
    pub const Props = struct { text: *const []const u8, runs: *u32 };

    pub fn render(_: *Field, ui: *Ui, props: Props) !void {
        const root = ui.open(.{});
        defer ui.close(root);
        const field = ui.open(.{ .classes = &.{Tape.Class.fromName("field")} });
        ui.write(props.text.*, .{});
        ui.close(field);
        _ = ui.mount(Toggle.Leaf, .{ .class = "hint", .runs = props.runs }, .{});
    }
};

test "a text that an element gains or loses restyles what :empty reaches in a view that does not run" {
    var text: []const u8 = "";
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Field, .{ .text = &text, .runs = &runs }, .{
        .sheet = ".field:empty ~ * > .hint { padding: 3px }",
    });
    defer window.deinit();
    for ([_][]const u8{ "", "typed", "more", "" }) |now| {
        errdefer std.debug.print("with the text \"{s}\"\n", .{now});
        text = now;
        window.invalidate();
        try window.frame();
        const tapes = window.core.views.items(.tape);
        const nodes = tapes[Core.root].nodes.slice();
        const hint = nodes.items(.payload)[nodes.items(.end)[1]];
        try testing.expectEqual(@as(f32, if (now.len == 0) 3 else 0), tapes[hint].nodes.items(.layout)[0].padding.top);
    }
    try testing.expectEqual(1, runs);
}

/// A root around a view of its own that holds what `inside` says, and around
/// a second that a `:has()` of the root reaches.
const Holder = struct {
    pub const Props = struct { inside: *const Inside, runs: *u32 };

    const Inside = enum { nothing, box, view, field };

    pub fn render(_: *Holder, ui: *Ui, props: Props) !void {
        props.runs.* += 1;
        const root = ui.open(.{ .classes = &.{.named("holder")} });
        defer ui.close(root);
        _ = ui.mount(Held, .{ .inside = props.inside, .runs = props.runs }, .{ .id = .named("held") });
        _ = ui.mount(Toggle.Leaf, .{ .class = "beside", .runs = props.runs }, .{ .id = .named("beside") });
    }

    const Held = struct {
        pub const Props = Holder.Props;

        pub fn render(_: *Held, ui: *Ui, props: Held.Props) !void {
            // One element takes the place of another as the box comes and goes.
            const box = ui.open(.{ .id = if (props.inside.* == .box) .named("boxed") else .none });
            defer ui.close(box);
            switch (props.inside.*) {
                .nothing => {},
                .box => ui.close(ui.open(.{ .classes = &.{.named("mark")} })),
                .view => _ = ui.mount(Toggle.Leaf, .{ .class = "mark", .runs = props.runs }, .{}),
                .field => ui.close(ui.open(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .focusable = true })),
            }
        }
    };
};

test "what comes and goes inside a view restyles what a :has() around the view reaches" {
    for ([_][]const u8{ ".holder:has(.mark) .beside { padding: 3px }", ".holder:has(:focus) .beside { padding: 3px }" }, 0..) |sheet, by_focus| {
        var inside: Holder.Inside = .nothing;
        var runs: u32 = 0;
        var window: TestWindow = try .init(testing.allocator, testing.io, Holder, .{ .inside = &inside, .runs = &runs }, .{ .sheet = sheet });
        defer window.deinit();
        try window.frame();
        const core = &window.core;
        const payloads = core.views.items(.tape)[Core.root].nodes.items(.payload);
        const held = payloads[1];
        const beside = payloads[2];
        for ([_]Holder.Inside{ .box, .nothing, .view, .nothing, .view, .box, .field, .nothing }) |now| {
            errdefer std.debug.print("under {s} with {t} inside\n", .{ sheet, now });
            inside = now;
            runs = 0;
            core.invalidate(held);
            try window.frame();
            // The root's body runs around the view's, and that beside it
            // does not.
            try testing.expectEqual(@as(u32, if (now == .view) 2 else 1), runs);
            if (now == .field) {
                try window.dispatch(.{ .key = .{ .keystroke = .{ .key = .tab }, .pressed = true, .repeat = false } });
                try window.frame();
            }
            const matches = if (by_focus == 1) now == .field else now == .box or now == .view;
            try testing.expectEqual(@as(f32, if (matches) 3 else 0), core.views.items(.tape)[beside].nodes.items(.layout)[0].padding.top);
        }
    }
}

/// `source` with a declaration in each rule's braces, which differs from
/// rule to rule, so that a rule that matches changes what it styles.
fn withDeclarations(gpa: Allocator, source: []const u8) ![:0]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    var rule: u32 = 0;
    var rest = source;
    while (std.mem.find(u8, rest, "{}")) |at| {
        try out.writer.writeAll(rest[0..at]);
        try out.writer.print("{{ padding: {d}px; background-color: #{x:0>6} }}", .{ rule % 9, (rule *% 0x9e3779) & 0xffffff });
        rest = rest[at + 2 ..];
        rule += 1;
    }
    try out.writer.writeAll(rest);
    return out.toOwnedSliceSentinel(0);
}

/// The elements of the window in the order of the plan, texts aside.
fn collectPlan(gpa: Allocator, core: *const Core, index: u32, out: *std.ArrayList(tree.Element)) !void {
    const nodes = core.views.items(.tape)[index].nodes.slice();
    for (0..nodes.len) |i| {
        const node: u32 = @intCast(i);
        switch (nodes.items(.kind)[node]) {
            .text => continue,
            .slot => {
                try out.append(gpa, .{ .view = index, .node = node });
                try collectPlan(gpa, core, nodes.items(.payload)[node], out);
            },
            .box, .icon => try out.append(gpa, .{ .view = index, .node = node }),
        }
    }
}

/// Fails unless each element of `window` has the columns and the decor of
/// the element in its place in `fresh`.
fn expectSameColumns(gpa: Allocator, window: *const TestWindow, fresh: *const TestWindow) !void {
    var mine: std.ArrayList(tree.Element) = .empty;
    defer mine.deinit(gpa);
    var theirs: std.ArrayList(tree.Element) = .empty;
    defer theirs.deinit(gpa);
    try collectPlan(gpa, &window.core, Core.root, &mine);
    try collectPlan(gpa, &fresh.core, Core.root, &theirs);
    try testing.expectEqual(theirs.items.len, mine.items.len);
    for (mine.items, theirs.items, 0..) |a, b, e| {
        const tape_a = &window.core.views.items(.tape)[a.view];
        const tape_b = &fresh.core.views.items(.tape)[b.view];
        const same = std.meta.eql(tape_a.nodes.items(.layout)[a.node], tape_b.nodes.items(.layout)[b.node]) and
            std.meta.eql(tape_a.nodes.items(.paint)[a.node], tape_b.nodes.items(.paint)[b.node]);
        if (!same) {
            std.debug.print("plan element {d} differs from a window styled from nothing\n", .{e});
            return error.TestUnexpectedResult;
        }
    }
}

test "class changes on a random window restyle it as a window styled from nothing" {
    const gpa = testing.allocator;
    var plan: random.Plan = try .init(gpa, .{ .elements = 1200, .seed = 31 });
    defer plan.deinit(gpa);
    const mixed = try random.mixedSheet(gpa, &plan, 300);
    defer gpa.free(mixed);
    const rules = try random.plainRules(gpa, 37, 200, .full);
    defer gpa.free(rules);
    const plain = try random.writeRules(gpa, rules);
    defer gpa.free(plain);
    const selectors = try random.selectorSheet(gpa, 41, 200, .full);
    defer gpa.free(selectors);
    for ([_][:0]const u8{ mixed, plain, selectors }, 0..) |bare, round| {
        const source = try withDeclarations(gpa, bare);
        defer gpa.free(source);
        var window: TestWindow = try .init(gpa, testing.io, random.View, .{ .plan = &plan, .root = 0 }, .{ .sheet = source });
        defer window.deinit();
        try window.frame();
        var elements: std.ArrayList(tree.Element) = .empty;
        defer elements.deinit(gpa);
        var prng: std.Random.DefaultPrng = .init(43 + round);
        const pick = prng.random();
        var changes: u32 = 0;
        while (changes < 12) {
            const e = pick.uintLessThan(u32, @intCast(plan.elements.len));
            const element = &plan.elements[e];
            if (element.end - e < 10 or element.is_slot) continue;
            changes += 1;
            elements.clearRetainingCapacity();
            try collectPlan(gpa, &window.core, Core.root, &elements);
            const class: u16 = @intFromFloat(@as(f32, random.class_count) * pick.float(f32) * pick.float(f32));
            if (element.class_len == 0) element.class_len = 1;
            element.classes[0] = class;
            plan.element_classes[e * 3] = plan.classes[class];
            window.core.invalidate(elements.items[e].view);
            try window.frame();

            var fresh: TestWindow = try .init(gpa, testing.io, random.View, .{ .plan = &plan, .root = 0 }, .{ .sheet = source });
            defer fresh.deinit();
            try fresh.frame();
            expectSameColumns(gpa, &window, &fresh) catch |err| {
                std.debug.print("sheet {d}, change {d}, on plan element {d}\n", .{ round, changes, e });
                return err;
            };
        }
    }
}
