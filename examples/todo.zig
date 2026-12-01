//! Opens one window with a list of todos: a field to add one, filters for
//! the ones still to do and the ones done, a box to tick and a button to
//! delete on each row, and a count of what is left, with the list in a scroll
//! container. It is call site 2 of `.audit/arena-core/candidate-1/usage.zig`
//! made to run, and the test at the end is call site 10.
//!
//! The app owns the todos and the text being typed. The filter and the
//! field's caret are state of the root view. Each row is a view keyed by the
//! todo's id, so a tick or a delete runs that row's body in an event pass,
//! then renders the root, and only the rows whose todo changed run again.
//!
//! When the window closes it logs how often the app woke, how many frames it
//! drew, and how many times a view's body ran.

const std = @import("std");
const Allocator = std.mem.Allocator;
const zui = @import("zui");
const Native = @import("native");
const Color = zui.geometry.Color;
const Ui = zui.Ui;

/// The default bindings and those of a text field.
const keymap = zui.input.default_keymap ++ zui.field.keymap;

pub fn main(init: std.process.Init) !void {
    var todos: Todos = .{};
    defer todos.deinit(init.gpa);
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.todo" });
    defer app.deinit();
    defer std.log.info("{d} wakeups, {d} events, {d} frames, {d} bodies rendered, {d} bodies in event passes", .{
        app.stats.wakeups,
        app.stats.events,
        app.stats.frames,
        app.stats.views_rendered,
        app.stats.event_views,
    });
    const window = try app.openWindow(TodoApp, .{ .todos = &todos, .gpa = init.gpa }, .{ .title = "Todos", .size = .{ .w = 480, .h = 640 } });
    // `App.openWindow` takes no keymap, so the window gets the field's
    // bindings here, before the first event.
    window.content.core.keymap = &keymap;
    try app.run();
}

/// The todos, which the app owns, and the text of the one being typed.
const Todos = struct {
    items: std.ArrayList(Todo) = .empty,
    draft: std.ArrayList(u8) = .empty,
    next_id: u32 = 1,

    pub const Todo = struct { id: u32, done: bool, title: []const u8 };

    pub fn deinit(todos: *Todos, gpa: Allocator) void {
        for (todos.items.items) |todo| gpa.free(todo.title);
        todos.items.deinit(gpa);
        todos.draft.deinit(gpa);
        todos.* = undefined;
    }

    pub fn add(todos: *Todos, gpa: Allocator, title: []const u8) Allocator.Error!void {
        const copy = try gpa.dupe(u8, title);
        errdefer gpa.free(copy);
        try todos.items.append(gpa, .{ .id = todos.next_id, .done = false, .title = copy });
        todos.next_id += 1;
    }

    pub fn remove(todos: *Todos, gpa: Allocator, id: u32) void {
        for (todos.items.items, 0..) |todo, i| {
            if (todo.id == id) return gpa.free(todos.items.orderedRemove(i).title);
        }
    }

    pub fn toggle(todos: *Todos, id: u32) void {
        for (todos.items.items) |*todo| {
            if (todo.id == id) todo.done = !todo.done;
        }
    }

    pub fn remaining(todos: *const Todos) usize {
        var count: usize = 0;
        for (todos.items.items) |todo| count += @intFromBool(!todo.done);
        return count;
    }
};

const Filter = enum {
    all,
    active,
    done,

    fn shows(filter: Filter, todo: Todos.Todo) bool {
        return filter == .all or (filter == .done) == todo.done;
    }
};

const theme = struct {
    const page: Color = .rgb(0xf4f4f5);
    const text: Color = .rgb(0x18181b);
    const muted: Color = .rgb(0x71717a);
    const row: Color = .rgb(0xffffff);
    const row_hover: Color = .rgb(0xe4e4e7);
    const accent: Color = .rgb(0x2563eb);
    const accent_hover: Color = .rgb(0x1d4ed8);
    const accent_pressed: Color = .rgb(0x1e40af);
    const ghost_hover: Color = .rgb(0xd4d4d8);
    const edge: Color = .rgb(0xa1a1aa);
    const focus_edge: Color = .rgb(0xf59e0b);
};

/// The window: the field, the filters, the list and the count.
const TodoApp = struct {
    filter: Filter = .all,
    new_todo: zui.edit.Field = .{},

    pub const Props = struct { todos: *Todos, gpa: Allocator };

    pub fn render(self: *TodoApp, ui: *Ui, props: Props) !void {
        const todos = props.todos;
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(16), .gap = 8, .background = theme.page });
        defer ui.close(page);
        const input = ui.textField(.named("new-todo"), &self.new_todo, .{
            .text = &todos.draft,
            .gpa = props.gpa,
            .placeholder = "What needs doing?",
        });
        if (input.submitted and todos.draft.items.len > 0) {
            try todos.add(props.gpa, todos.draft.items);
            todos.draft.clearRetainingCapacity();
        }
        const filters = ui.open(.{ .id = .named("filters"), .direction = .row, .gap = 4 });
        for (std.meta.tags(Filter)) |filter| {
            const variant: Variant = if (self.filter == filter) .primary else .ghost;
            if (button(ui, @tagName(filter), .{ .id = .index(@backingInt(filter)), .variant = variant })) self.filter = filter;
        }
        ui.close(filters);
        const list = ui.scroll(.{ .id = .named("todo-list"), .width = .fill, .height = .fill, .gap = 2 });
        for (todos.items.items) |todo| {
            if (!self.filter.shows(todo)) continue;
            _ = ui.mount(TodoRow, .{ .todos = todos, .gpa = props.gpa, .todo = todo }, .{ .id = .index(todo.id), .width = .fill });
        }
        ui.close(list);
        ui.print("{d} items left", .{todos.remaining()}, .{ .color = theme.muted });
    }
};

/// One todo: a box to tick, its title and a button that deletes it.
const TodoRow = struct {
    /// `todos` hashes by address and `todo` by value, the title's bytes
    /// included, so a row renders again only when its own todo changed.
    pub const Props = struct { todos: *Todos, gpa: Allocator, todo: Todos.Todo };

    pub fn render(_: *TodoRow, ui: *Ui, props: Props) !void {
        const row = ui.open(.{
            .direction = .row,
            .width = .fill,
            .gap = 8,
            .padding = .symmetric(8, 4),
            .align_cross = .center,
            .background = theme.row,
            .radius = .all(4),
            .hover = .{ .background = theme.row_hover },
        });
        defer ui.close(row);
        const toggled = checkbox(ui, props.todo.done, .named("toggle"));
        ui.write(props.todo.title, .{ .width = .fill, .color = if (props.todo.done) theme.muted else theme.text });
        const deleted = button(ui, "Delete", .{ .id = .named("delete"), .variant = .ghost });
        // Change the todos after the last read of `props.todo`, since
        // `remove` frees its title.
        if (toggled) props.todos.toggle(props.todo.id);
        if (deleted) props.todos.remove(props.gpa, props.todo.id);
    }
};

const Variant = enum { primary, ghost };

const ButtonOptions = struct {
    /// Tells the button from its siblings across frames.
    id: zui.Tape.Id,
    variant: Variant = .primary,
};

/// Declares a button that reads `label`, and returns whether this run of
/// the body is for a click on it.
fn button(ui: *Ui, label: []const u8, options: ButtonOptions) bool {
    const primary = options.variant == .primary;
    const node = ui.open(.{
        .id = options.id,
        .padding = .symmetric(12, 4),
        .background = if (primary) theme.accent else .transparent,
        .border = .{ .widths = .all(2), .color = if (primary) theme.accent else .transparent },
        .radius = .all(4),
        .hover = .{ .background = if (primary) theme.accent_hover else theme.ghost_hover },
        .active = .{ .background = if (primary) theme.accent_pressed else theme.edge },
        .focus = .{ .border_color = theme.focus_edge },
        .clickable = true,
        .focusable = true,
    });
    defer ui.close(node);
    ui.write(label, .{ .color = if (primary) theme.row else theme.text });
    return ui.wasClicked(node);
}

/// Declares a box that is filled while `checked`, and returns whether this
/// run of the body is for a click on it.
fn checkbox(ui: *Ui, checked: bool, id: zui.Tape.Id) bool {
    const node = ui.open(.{
        .id = id,
        .width = .{ .fixed = 18 },
        .height = .{ .fixed = 18 },
        .background = if (checked) theme.accent else theme.row,
        .border = .{ .widths = .all(2), .color = if (checked) theme.accent else theme.edge },
        .radius = .all(4),
        .focus = .{ .border_color = theme.focus_edge },
        .clickable = true,
        .focusable = true,
    });
    defer ui.close(node);
    return ui.wasClicked(node);
}

const testing = std.testing;
const Harness = zui.testing.Harness;

/// Whether a view the window shows declares a text that reads `wanted`.
fn isShowing(window: *const Harness.Driver, wanted: []const u8) bool {
    const core = &window.window.core;
    for (core.views.items(.tape), core.views.items(.key), 0..) |*tape, key, index| {
        // A row whose view was destroyed waits on the free list.
        if (core.by_key.get(key) != @as(u32, @intCast(index))) continue;
        for (tape.texts.items) |run| {
            if (std.mem.eql(u8, tape.textBytes(run), wanted)) return true;
        }
    }
    return false;
}

test "todo list: add, complete, filter and delete" {
    const gpa = testing.allocator;
    var todos: Todos = .{};
    defer todos.deinit(gpa);

    var harness: Harness = .init(gpa, testing.io, .{ .keymap = &keymap });
    defer harness.deinit();
    const w = try harness.openWindow(TodoApp, .{ .todos = &todos, .gpa = gpa }, .{ .size = .{ .w = 480, .h = 640 } });
    try testing.expect(isShowing(w, "What needs doing?"));

    try w.click(.{ .id = .named("new-todo") });
    try w.typeText("Buy milk");
    try w.key("enter");
    try w.typeText("Walk the dog");
    try w.key("enter");
    try testing.expectEqual(2, todos.items.items.len);
    try testing.expectEqualStrings("Walk the dog", todos.items.items[1].title);
    try testing.expectEqual(0, todos.draft.items.len);
    try testing.expect(isShowing(w, "2 items left"));
    try testing.expect(isShowing(w, "Buy milk"));

    // A tick and an untick. A body in an event pass declares into one of
    // two lists that take turns, so the first two passes that reach a row
    // grow them, and the third, a tick again, finds them grown.
    const milk = todos.items.items[0].id;
    try w.click(.{ .id = .named("toggle"), .in = .index(milk) });
    try testing.expect(isShowing(w, "1 items left"));
    try w.click(.{ .id = .named("toggle"), .in = .index(milk) });
    try testing.expect(isShowing(w, "2 items left"));
    try w.click(.{ .id = .named("toggle"), .in = .index(milk) });
    try testing.expect(isShowing(w, "1 items left"));

    try w.click(.{ .id = .index(@backingInt(Filter.done)), .in = .named("filters") });
    try testing.expect(isShowing(w, "Buy milk"));
    try testing.expect(!isShowing(w, "Walk the dog"));

    try w.click(.{ .id = .named("delete"), .in = .index(milk) });
    try testing.expectEqual(1, todos.items.items.len);
    try testing.expect(!isShowing(w, "Buy milk"));

    // The delete ran the row's body in an event pass, then rendered the
    // root alone, and allocated nothing.
    const frame = w.lastFrame();
    try testing.expectEqual(1, frame.stats.views_rendered);
    try testing.expectEqual(0, frame.allocations);
}
