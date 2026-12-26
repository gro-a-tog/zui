//! A modal dialog that holds whatever a body declares inside it, as HTML's
//! `<dialog>` opened with `showModal()`. A body opens one with
//! `Ui.openModal` and closes it with `Ui.close`, and it is open while
//! declared. Focus and input stay inside it, and the views under it do not
//! run. A sheet styles it as `dialog` and `:modal`, its backdrop as `::backdrop`.

const std = @import("std");
const input = @import("input.zig");
const style = @import("style.zig");
const Tape = @import("Tape.zig");
const Ui = @import("Ui.zig");
const Look = @import("css/cascade/Look.zig");
const Layer = @import("overlay/Layer.zig");

pub const Options = struct {
    /// What a tool that reads the window calls the dialog, as HTML's
    /// `aria-label` names one. Null leaves it unnamed.
    name: ?[]const u8 = null,
    /// Whether it tells of something that needs the user at once, which a
    /// tool reads as an alert dialog, as HTML's `role=alertdialog`.
    is_alert: bool = false,
};

pub const Result = struct {
    /// The dialog's element, which the body closes with `Ui.close` once it
    /// has declared what the dialog holds.
    node: Tape.Node = .root,
    /// The user asked to close it, as HTML's `cancel` says: by Escape that no
    /// binding took, the action `dismiss`, or a press on the backdrop. False in
    /// every other pass. The body closes the dialog by no longer declaring it.
    was_cancelled: bool = false,
};

/// The tag the backdrop declares, which no type selector names, so that a
/// rule of `::backdrop` reaches it and no rule of an element does.
pub const backdrop_tag: Tape.Tag = .named("::backdrop");

/// The tag the dialog declares where the body's box names none, as HTML's
/// element is a `dialog`.
pub const dialog_tag: Tape.Tag = .named("dialog");

/// How a dialog larger than the window stays inside it, which the body's
/// fields and every rule of a sheet win over. The limits of HTML §15.3.4 take
/// off its dialog's own border and padding, and zui's has neither.
pub const look: Look = .{ .css = ":modal { max-width: 100%; max-height: 100%; overflow: auto }" };

/// Where each element of the top layer that stands against the window is
/// anchored. Its node does not matter, since it stands against no anchor.
const in_window: style.Position = .{ .anchored = .{ .to = @fromBackingInt(0), .is_fixed = true } };

/// Declares the backdrop and opens the dialog with `box`, as `Ui.openModal`
/// says, and returns the dialog's element and whether the event this pass
/// runs for cancels it.
pub fn declare(ui: *Ui, box: style.Box, options: Options) Result {
    ui.close(ui.open(.{
        .tag = backdrop_tag,
        .position = in_window,
        .inset = &style.Inset.zero,
        .width = .{ .percent = 1 },
        .height = .{ .percent = 1 },
    }));
    var dialog = box;
    // The insets, margins and sizes the body and a sheet leave as they come
    // take the user agent's look, which layout gives an element that
    // stands against the window, below the sheet.
    dialog.position = in_window;
    if (dialog.tag == .none) dialog.tag = dialog_tag;
    dialog.states.insert(.modal);
    // A press outside it lands on the backdrop, which cancels.
    dialog.dismiss = .outside_press;
    if (!look.offer(ui)) {
        if (std.meta.eql(dialog.max_width, style.Length.auto)) dialog.max_width = .{ .percent = 1 };
        if (std.meta.eql(dialog.max_height, style.Length.auto)) dialog.max_height = .{ .percent = 1 };
        if (dialog.scroll == .none and !dialog.clip) dialog.scroll = .both;
    }
    // It takes the focus where nothing inside it does, which Tab passes
    // over, so that Escape reaches it.
    dialog.focusable = true;
    // A wheel over it that nothing inside it takes goes no farther, so
    // that nothing around it scrolls.
    dialog.scrollable = true;
    const node = ui.open(dialog);
    if (ui.err != null) return .{ .node = node };
    const core = ui.core;
    if (ui.mode == .render) {
        core.overlays.has_backdrop = true;
        Layer.makeModal(core, ui.current, @backingInt(node), .{});
        ui.tabIndex(node, -1);
        ui.describe(node, .{ .role = if (options.is_alert) .alert_dialog else .dialog, .name = options.name, .modal = true });
        return .{ .node = node };
    }
    const key = core.open.items[core.open.items.len - 1].key;
    return .{ .node = node, .was_cancelled = ui.wasDismissed(node) or isEscapeFor(ui, key) };
}

/// Whether the event this pass runs for is Escape, with no modifier, that
/// no binding took, while the dialog with `key` of the running body is the
/// last modal element opened, which holds the focus.
fn isEscapeFor(ui: *const Ui, key: Tape.Key) bool {
    const core = ui.core;
    const pressed = switch (core.delivery orelse return false) {
        .key => |key_event| key_event.keystroke,
        else => return false,
    };
    if (pressed.key != .escape or pressed.mods.withoutLocks() != input.Mods{}) return false;
    const innermost = Layer.modalOf(core) orelse return false;
    return innermost.view_key == ui.key and innermost.key == key;
}

/// Names the element at `node`, which the running body declared inside a
/// dialog it has open, as the one that takes the focus when the innermost
/// such dialog opens. `Ui.autofocus` calls this in a render.
pub fn nameFocus(ui: *Ui, node: Tape.Node) void {
    const core = ui.core;
    const key = ui.nodes.items(.key)[@backingInt(node)];
    const opened = core.open.items[ui.base..];
    var i = opened.len;
    while (i != 0) {
        i -= 1;
        if (Layer.nameFocus(core, ui.current, opened[i].node, key)) return;
    }
}

const testing = std.testing;
const geometry = @import("geometry.zig");
const Field = @import("edit/Field.zig");
const Harness = @import("testing/Harness.zig");

const gray: geometry.Color = .rgb(0x808080);
const white: geometry.Color = .rgb(0xffffff);

/// What the views of these tests report, and what they show.
const Log = struct {
    gpa: std.mem.Allocator,
    text: std.ArrayList(u8) = .empty,
    model: Field = .{},
    /// Whether the root declares the dialog, and inside it the inner one.
    shows: bool = false,
    shows_inner: bool = false,
    /// Whether a cancel closes the dialog, as the body decides.
    closes_on_cancel: bool = true,
    /// Whether the body names the button `ok` as the one that takes the
    /// focus.
    names_ok: bool = false,
    cancels: u32 = 0,
    inner_cancels: u32 = 0,
    page_clicks: u32 = 0,
    page_keys: u32 = 0,
    row_clicks: u32 = 0,
    oks: u32 = 0,
    opens: u32 = 0,
    list_runs: u32 = 0,

    fn deinit(log: *Log) void {
        log.text.deinit(log.gpa);
    }
};

/// A button of 40 by 20 with `id`, which takes clicks and the focus, and
/// which a tool that reads the window finds by `name`.
fn button(ui: *Ui, id: Tape.Id, name: []const u8) Tape.Node {
    const node = ui.open(.{ .id = id, .width = .{ .fixed = 40 }, .height = .{ .fixed = 20 }, .background = gray, .clickable = true, .focusable = true });
    ui.close(node);
    ui.describe(node, .{ .role = .button, .name = name });
    return node;
}

/// Thirty rows of 20 that take clicks, in a container 280 by 100, which
/// scrolls them by 500 at most.
const List = struct {
    pub const Props = struct { log: *Log };

    pub fn render(_: *List, ui: *Ui, props: Props) !void {
        if (ui.mode == .render) props.log.list_runs += 1;
        const list = ui.scroll(.{ .id = .named("list"), .width = .{ .fixed = 280 }, .height = .{ .fixed = 100 } });
        defer ui.close(list);
        for (0..30) |i| {
            const row = ui.open(.{ .id = .index(i), .width = .fill, .height = .{ .fixed = 20 }, .background = .rgb(0x336699), .clickable = true });
            ui.close(row);
            if (ui.wasClicked(row)) props.log.row_clicks += 1;
        }
    }
};

/// A window 300 by 200: the button `open`, the list, and a page that fills
/// the rest and takes clicks and keys. Over them, while `Log.shows`, a
/// dialog 200 wide with the field `key` and the buttons `ok` and `more`,
/// and while `Log.shows_inner`, a second dialog over it with the button
/// `back`.
const Root = struct {
    pub const Props = struct { log: *Log };

    pub fn render(_: *Root, ui: *Ui, props: Props) !void {
        const log = props.log;
        const page = ui.open(.{ .id = .named("page"), .width = .fill, .height = .fill, .gap = 4, .clickable = true, .focusable = true });
        defer ui.close(page);
        if (ui.wasClicked(page)) log.page_clicks += 1;
        if (ui.pressedKey(page) != null) log.page_keys += 1;
        if (ui.wasClicked(button(ui, .named("open"), "Open"))) {
            log.opens += 1;
            log.shows = true;
        }
        _ = ui.mount(List, .{ .log = log }, .{ .id = .named("rows") });
        if (log.shows) declareDialog(ui, log);
    }

    fn declareDialog(ui: *Ui, log: *Log) void {
        const dialog = ui.openModal(.{ .id = .named("dialog"), .width = .{ .fixed = 200 }, .padding = .all(8), .gap = 4, .background = white }, .{ .name = "Recovery key" });
        defer ui.close(dialog.node);
        if (dialog.was_cancelled) {
            log.cancels += 1;
            if (log.closes_on_cancel) log.shows = false;
        }
        _ = ui.textField(.named("key"), &log.model, .{ .text = &log.text, .gpa = log.gpa, .width = .{ .fixed = 180 } });
        const ok = button(ui, .named("ok"), "OK");
        if (log.names_ok) ui.autofocus(ok);
        if (ui.wasClicked(ok)) {
            log.oks += 1;
            log.shows = false;
        }
        if (ui.wasClicked(button(ui, .named("more"), "More"))) log.shows_inner = true;
        if (!log.shows_inner) return;
        const inner = ui.openModal(.{ .id = .named("inner"), .padding = .all(8), .background = white }, .{});
        defer ui.close(inner.node);
        if (inner.was_cancelled) {
            log.inner_cancels += 1;
            log.shows_inner = false;
        }
        if (ui.wasClicked(button(ui, .named("back"), "Back"))) log.shows_inner = false;
    }
};

const window_options: Core.Options = .{ .size = .{ .w = 300, .h = 200 } };
const Core = @import("Window.zig");

fn openRoot(harness: *Harness, log: *Log) !*Harness.Driver {
    const driver = try harness.openWindow(Root, .{ .log = log }, window_options);
    try driver.click(.{ .id = .named("open") });
    return driver;
}

test "a modal dialog stands in the middle of the window and takes the focus for its first focusable element" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try openRoot(&harness, &log);
    const dialog = try driver.find(.{ .id = .named("dialog") });
    try testing.expectEqual(200, dialog.rect.w);
    // Centred, and moved to a whole pixel, as every element of the top
    // layer is.
    try testing.expectApproxEqAbs((300 - dialog.rect.w) / 2, dialog.rect.x, 0.5);
    try testing.expectApproxEqAbs((200 - dialog.rect.h) / 2, dialog.rect.y, 0.5);
    try testing.expect(try driver.isFocused(.{ .id = .named("key") }));
}

test "typing goes into a field inside the dialog and runs only the view that declares it" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try openRoot(&harness, &log);
    const runs = log.list_runs;
    try driver.typeText("EsTb sF2x");
    try testing.expectEqualStrings("EsTb sF2x", log.text.items);
    try testing.expectEqual(1, driver.lastFrame().stats.views_rendered);
    try testing.expectEqual(runs, log.list_runs);
    try testing.expectEqual(0, log.page_keys);
}

test "a click, a key and a wheel outside the dialog reach nothing under it" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    log.closes_on_cancel = false;
    const driver = try openRoot(&harness, &log);
    try driver.clickAt(.{ .id = .named("page") }, .{ .x = 5, .y = 190 });
    try driver.clickAt(.{ .id = .index(0) }, .{ .x = 5, .y = 5 });
    try driver.clickAt(.{ .id = .named("open") }, .{ .x = 5, .y = 5 });
    try testing.expectEqual(0, log.page_clicks);
    try testing.expectEqual(0, log.row_clicks);
    // Each press on the backdrop asked the body, which kept the dialog.
    try testing.expectEqual(3, log.cancels);
    _ = try driver.find(.{ .id = .named("dialog") });
    try testing.expect(try driver.isFocused(.{ .id = .named("key") }));

    try driver.scroll(.{ .id = .index(0) }, .{ .y = 60 });
    try testing.expectEqual(0, (try driver.scrollOffset(.{ .id = .named("list") })).y);
    try driver.key("x");
    try testing.expectEqual(0, log.page_keys);
}

test "Tab and Shift+Tab go through the elements of the dialog alone, and wrap" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try openRoot(&harness, &log);
    try testing.expect(try driver.isFocused(.{ .id = .named("key") }));
    try driver.key("tab");
    try testing.expect(try driver.isFocused(.{ .id = .named("ok") }));
    try driver.key("tab");
    try testing.expect(try driver.isFocused(.{ .id = .named("more") }));
    try driver.key("tab");
    try testing.expect(try driver.isFocused(.{ .id = .named("key") }));
    try driver.key("shift+tab");
    try testing.expect(try driver.isFocused(.{ .id = .named("more") }));
}

test "Escape and a press on the backdrop ask the body, which decides whether the dialog closes" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    log.closes_on_cancel = false;
    const driver = try openRoot(&harness, &log);
    try driver.key("escape");
    try testing.expectEqual(1, log.cancels);
    _ = try driver.find(.{ .id = .named("dialog") });
    try driver.clickAt(.{ .id = .named("page") }, .{ .x = 5, .y = 190 });
    try testing.expectEqual(2, log.cancels);
    _ = try driver.find(.{ .id = .named("dialog") });
    try driver.clickAt(.{ .id = .named("dialog") }, .{ .x = 2, .y = 2 });
    try testing.expectEqual(2, log.cancels);

    log.closes_on_cancel = true;
    try driver.key("escape");
    try testing.expectEqual(3, log.cancels);
    try testing.expectError(error.TargetNotFound, driver.find(.{ .id = .named("dialog") }));
    try testing.expectEqual(0, log.page_clicks);
    try testing.expectEqual(0, log.page_keys);
}

test "the focus goes back where it was when the dialog closes" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try openRoot(&harness, &log);
    try driver.key("tab");
    try driver.key("enter");
    try testing.expectEqual(1, log.oks);
    try testing.expectError(error.TargetNotFound, driver.find(.{ .id = .named("dialog") }));
    try testing.expect(try driver.isFocused(.{ .id = .named("open") }));
}

test "the element the body names takes the focus when the dialog opens" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    log.names_ok = true;
    const driver = try openRoot(&harness, &log);
    try testing.expect(try driver.isFocused(.{ .id = .named("ok") }));
}

test "a list under the dialog keeps its scroll and runs no body while the dialog shows" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Root, .{ .log = &log }, window_options);
    const list: Harness.Target = .{ .id = .named("list") };
    try driver.scroll(list, .{ .y = 120 });
    try testing.expectEqual(120, (try driver.scrollOffset(list)).y);
    const runs = log.list_runs;
    try driver.click(.{ .id = .named("open") });
    try testing.expectEqual(120, (try driver.scrollOffset(list)).y);
    try testing.expectEqual(runs, log.list_runs);
    try driver.hover(.{ .id = .named("dialog") });
    try driver.moveTo(.{ .x = 5, .y = 190 });
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    try driver.typeText("abc");
    try driver.key("escape");
    try testing.expectError(error.TargetNotFound, driver.find(.{ .id = .named("dialog") }));
    try testing.expectEqual(120, (try driver.scrollOffset(list)).y);
    try testing.expectEqual(runs, log.list_runs);
}

test "a dialog opened inside another stacks over it, takes Escape alone, and gives the focus back to it" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try openRoot(&harness, &log);
    try driver.click(.{ .id = .named("more") });
    try testing.expect(try driver.isFocused(.{ .id = .named("back") }));
    // The inner one declares no size: as wide and high as its button and
    // padding, in the middle of the window.
    try testing.expectEqual(geometry.Rect{ .x = (300 - 56) / 2, .y = (200 - 36) / 2, .w = 56, .h = 36 }, (try driver.find(.{ .id = .named("inner") })).rect);
    // The outer dialog is under the inner one's backdrop.
    try driver.click(.{ .id = .named("ok") });
    try testing.expectEqual(0, log.oks);
    try testing.expectEqual(1, log.inner_cancels);
    try testing.expectEqual(0, log.cancels);
    try testing.expectError(error.TargetNotFound, driver.find(.{ .id = .named("inner") }));
    try testing.expect(try driver.isFocused(.{ .id = .named("more") }));

    try driver.click(.{ .id = .named("more") });
    try driver.key("escape");
    try testing.expectEqual(2, log.inner_cancels);
    try testing.expectEqual(0, log.cancels);
    _ = try driver.find(.{ .id = .named("dialog") });
    try testing.expect(try driver.isFocused(.{ .id = .named("more") }));
    try driver.key("escape");
    try testing.expectEqual(1, log.cancels);
    try testing.expectError(error.TargetNotFound, driver.find(.{ .id = .named("dialog") }));
    try testing.expect(try driver.isFocused(.{ .id = .named("open") }));
}

/// A window 300 by 200 with a view 280 wide that holds the list of `List`,
/// whose third row, clickable, declares a dialog while `Log.shows`: one
/// with a scroll container, `inside`, which scrolls its own rows by 100 at
/// most, and the button `ok`.
const Nested = struct {
    pub const Props = struct { log: *Log };

    pub fn render(_: *Nested, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .id = .named("page"), .width = .fill, .height = .fill, .padding = .all(10) });
        defer ui.close(page);
        _ = ui.mount(Rows, .{ .log = props.log }, .{ .id = .named("rows"), .width = .{ .fixed = 280 } });
    }

    const Rows = struct {
        pub const Props = struct { log: *Log };

        pub fn render(_: *Rows, ui: *Ui, props: Rows.Props) !void {
            const log = props.log;
            if (ui.mode == .render) log.list_runs += 1;
            const list = ui.scroll(.{ .id = .named("list"), .width = .{ .fixed = 280 }, .height = .{ .fixed = 100 } });
            defer ui.close(list);
            for (0..30) |i| {
                const row = ui.open(.{ .id = .index(i), .width = .fill, .height = .{ .fixed = 20 }, .background = .rgb(0x336699), .clickable = true });
                defer ui.close(row);
                if (ui.wasClicked(row)) {
                    log.row_clicks += 1;
                    if (i == 2) log.shows = true;
                }
                if (i == 2 and log.shows) declareInRow(ui, log);
            }
        }

        fn declareInRow(ui: *Ui, log: *Log) void {
            const dialog = ui.openModal(.{ .id = .named("dialog"), .width = .{ .fixed = 120 }, .padding = .all(8), .gap = 4, .background = white }, .{});
            defer ui.close(dialog.node);
            if (dialog.was_cancelled) {
                log.cancels += 1;
                log.shows = false;
            }
            const inside = ui.scroll(.{ .id = .named("inside"), .width = .fill, .height = .{ .fixed = 40 } });
            for (0..7) |i| ui.close(ui.open(.{ .id = .index(i), .width = .fill, .height = .{ .fixed = 20 } }));
            ui.close(inside);
            if (ui.wasClicked(button(ui, .named("ok"), "OK"))) {
                log.oks += 1;
                log.shows = false;
            }
        }
    };
};

test "a dialog declared inside a row of a scrolled list in a narrow view stands in the middle of the window, and nothing around it takes its presses and wheels" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Nested, .{ .log = &log }, window_options);
    const list: Harness.Target = .{ .id = .named("list") };
    try driver.scroll(list, .{ .y = 20 });
    try testing.expectEqual(20, (try driver.scrollOffset(list)).y);
    try driver.clickAt(list, .{ .x = 5, .y = 25 });
    try testing.expectEqual(1, log.row_clicks);
    const dialog = try driver.find(.{ .id = .named("dialog") });
    try testing.expectEqual(120, dialog.rect.w);
    try testing.expectApproxEqAbs((300 - dialog.rect.w) / 2, dialog.rect.x, 0.5);
    try testing.expectApproxEqAbs((200 - dialog.rect.h) / 2, dialog.rect.y, 0.5);

    try driver.clickAt(.{ .id = .named("dialog") }, .{ .x = 2, .y = 2 });
    try testing.expectEqual(1, log.row_clicks);
    try testing.expectEqual(0, log.cancels);
    // A wheel over the dialog scrolls what is inside it as far as it goes,
    // and nothing past it.
    const inside: Harness.Target = .{ .id = .named("inside") };
    try driver.scroll(inside, .{ .y = 300 });
    try testing.expectEqual(100, (try driver.scrollOffset(inside)).y);
    try driver.scroll(.{ .id = .named("dialog") }, .{ .y = 60 });
    try testing.expectEqual(20, (try driver.scrollOffset(list)).y);

    try driver.click(.{ .id = .named("ok") });
    try testing.expectEqual(1, log.oks);
    try testing.expectEqual(1, log.row_clicks);
    try testing.expectError(error.TargetNotFound, driver.find(.{ .id = .named("dialog") }));
    try testing.expectEqual(20, (try driver.scrollOffset(list)).y);
}

const sheet_page: geometry.Color = .rgb(0xf0f0f0);
const sheet_backdrop: geometry.Color = .rgb(0x0000ff);
const sheet_border: geometry.Color = .rgb(0x00ff00);

/// How many quads the last frame drew over `rect` in `color`, and with a
/// border in `border` where it is not null.
fn countQuads(driver: *const Harness.Driver, rect: geometry.Rect, color: ?geometry.Color, border: ?geometry.Color) !usize {
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    var count: usize = 0;
    for (records) |record| {
        if (record.kind != .quad or !std.meta.eql(record.rect, rect)) continue;
        if (color) |wanted| if (!std.meta.eql(record.color, wanted)) continue;
        if (border) |wanted| if (!std.meta.eql(record.border_color, wanted)) continue;
        count += 1;
    }
    return count;
}

test "a sheet styles the dialog by its tag and :modal, and its backdrop by ::backdrop alone" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const window: geometry.Rect = .{ .w = 300, .h = 200 };
    const driver = try harness.openWindow(Root, .{ .log = &log }, .{
        .size = .{ .w = 300, .h = 200 },
        .sheet =
        \\* { background-color: #f0f0f0 }
        \\dialog:modal { border: 2px solid #00ff00 }
        \\dialog::backdrop { background-color: #0000ff }
        ,
    });
    try testing.expectEqual(0, try countQuads(driver, window, sheet_backdrop, null));
    try driver.click(.{ .id = .named("open") });
    const dialog = try driver.find(.{ .id = .named("dialog") });
    try testing.expectEqual(1, try countQuads(driver, dialog.rect, null, sheet_border));
    // The backdrop covers the window, and `*` does not reach it: the page
    // alone draws its color there.
    try testing.expectEqual(1, try countQuads(driver, window, sheet_backdrop, null));
    try testing.expectEqual(1, try countQuads(driver, window, sheet_page, null));

    try driver.key("escape");
    try testing.expectEqual(0, try countQuads(driver, window, sheet_backdrop, null));
}

test "with no sheet, or one that styles no backdrop, the backdrop draws nothing" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const window: geometry.Rect = .{ .w = 300, .h = 200 };
    const driver = try harness.openWindow(Root, .{ .log = &log }, .{ .size = .{ .w = 300, .h = 200 }, .sheet = "* { background-color: #0000ff }" });
    const before = try driver.records(testing.allocator);
    defer testing.allocator.free(before);
    var quads: usize = 0;
    for (before) |record| quads += @intFromBool(record.kind == .quad and std.meta.eql(record.rect, window));
    try driver.click(.{ .id = .named("open") });
    const after = try driver.records(testing.allocator);
    defer testing.allocator.free(after);
    var quads_after: usize = 0;
    for (after) |record| quads_after += @intFromBool(record.kind == .quad and std.meta.eql(record.rect, window));
    try testing.expectEqual(quads, quads_after);
}

test "a tool that reads the window finds a modal dialog by its name and reaches nothing outside it" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try openRoot(&harness, &log);
    try driver.enableAccessibility();
    try driver.expectAccessible(
        \\window '' [active] at 0,0 300x200
        \\  button 'Open' [focusable] at 0,0 40x20 actions=click,focus
        \\  generic '' [] at 0,24 280x100
        \\  dialog 'Recovery key' [focusable,modal] at 50,54 200x93 actions=focus
        \\    label '' [] at 67,69 0x15
        \\    button 'OK' [focusable] at 58,95 40x20 actions=click,focus
        \\    button 'More' [focusable] at 58,119 40x20 actions=click,focus
        \\
    );
    try driver.invoke(.{ .role = .button, .name = "Open" }, .click);
    try testing.expectEqual(1, log.opens);
    try testing.expect(try driver.isFocused(.{ .id = .named("key") }));
    try driver.invoke(.{ .role = .button, .name = "OK" }, .click);
    try testing.expectEqual(1, log.oks);
    try testing.expectError(error.TargetNotFound, driver.findAccessible(.{ .role = .dialog, .name = "Recovery key" }));
}

test "a frame of a dialog over an unchanged window runs no body, and a warm one allocates nothing" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Root, .{ .log = &log }, .{
        .size = .{ .w = 300, .h = 200 },
        .sheet = "dialog::backdrop { background-color: #0000ff } dialog:modal { border: 1px solid #00ff00 }",
    });
    try driver.click(.{ .id = .named("open") });
    // A move over the dialog and the backdrop, twice, so that the second
    // round finds every list at its size.
    for (0..2) |_| {
        try driver.hover(.{ .id = .named("dialog") });
        try driver.moveTo(.{ .x = 5, .y = 190 });
    }
    try driver.hover(.{ .id = .named("dialog") });
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    try testing.expectEqual(0, driver.lastFrame().allocated_bytes);
    try driver.moveTo(.{ .x = 5, .y = 190 });
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    try testing.expectEqual(0, driver.lastFrame().allocated_bytes);
}

test "a sheet places a dialog as CSS places a modal dialog, and one that sizes nothing fits its content" {
    var log: Log = .{ .gpa = testing.allocator };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Root, .{ .log = &log }, .{
        .size = .{ .w = 300, .h = 200 },
        .sheet = "dialog:modal { margin: 10px; inset: auto; top: 5px; left: 7px }",
    });
    try driver.click(.{ .id = .named("open") });
    const dialog = (try driver.find(.{ .id = .named("dialog") })).rect;
    // Its insets and margins from the sheet, its width from the body.
    try testing.expectEqual(17, dialog.x);
    try testing.expectEqual(15, dialog.y);
    try testing.expectEqual(200, dialog.w);

    // The inner one declares no size: as wide and high as its button and
    // padding, where the sheet puts it too.
    try driver.click(.{ .id = .named("more") });
    try testing.expectEqual(geometry.Rect{ .x = 17, .y = 15, .w = 40 + 16, .h = 20 + 16 }, (try driver.find(.{ .id = .named("inner") })).rect);
}

/// Where `Mounting` declares its dialog: in the root view itself, in a view
/// it mounts in flow in a slot 200 by 100 that the view's root fills, or in
/// a view it mounts in an `absolute` slot that sizes nothing, whose root,
/// of no size, fits it.
const Slot = enum { none, in_flow, absolute };

/// The size of the dialog that `Declaring` declares, with nothing inside
/// it: 100 by 50, or half the window by half the window.
const Sized = enum { fixed, percent };

/// A window whose root view fills it with the page `page`, which takes
/// clicks, and declares the dialog `dialog` itself or mounts a view that
/// declares it, as `slot` says, while `Log.shows`. After the slot, the
/// list `list`, 280 by 80, scrolls ten rows of 20.
const Mounting = struct {
    pub const Props = struct { log: *Log, slot: Slot, sized: Sized };

    pub fn render(_: *Mounting, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .id = .named("page"), .width = .fill, .height = .fill, .clickable = true });
        defer ui.close(page);
        if (ui.wasClicked(page)) props.log.page_clicks += 1;
        const declaring: Declaring.Props = .{ .log = props.log, .sized = props.sized, .fills = props.slot == .in_flow };
        switch (props.slot) {
            .none => Declaring.declareDialog(ui, declaring),
            .in_flow => _ = ui.mount(Declaring, declaring, .{ .id = .named("slot"), .width = .{ .fixed = 200 }, .height = .{ .fixed = 100 } }),
            .absolute => _ = ui.mount(Declaring, declaring, .{ .id = .named("slot"), .position = .absolute }),
        }
        const list = ui.scroll(.{ .id = .named("list"), .width = .{ .fixed = 280 }, .height = .{ .fixed = 80 } });
        defer ui.close(list);
        for (0..10) |i| ui.close(ui.open(.{ .id = .index(i), .width = .fill, .height = .{ .fixed = 20 } }));
    }
};

/// A view whose root fills its slot or fits its content, and declares the
/// dialog of `Mounting` inside it.
const Declaring = struct {
    pub const Props = struct { log: *Log, sized: Sized, fills: bool };

    pub fn render(_: *Declaring, ui: *Ui, props: Props) !void {
        const root = ui.open(if (props.fills) .{ .width = .fill, .height = .fill } else .{});
        defer ui.close(root);
        declareDialog(ui, props);
    }

    fn declareDialog(ui: *Ui, props: Props) void {
        const log = props.log;
        if (!log.shows) return;
        var box: style.Box = .{ .id = .named("dialog"), .background = white };
        switch (props.sized) {
            .fixed => {
                box.width = .{ .fixed = 100 };
                box.height = .{ .fixed = 50 };
            },
            .percent => {
                box.width = .{ .percent = 0.5 };
                box.height = .{ .percent = 0.5 };
            },
        }
        const dialog = ui.openModal(box, .{});
        ui.close(dialog.node);
        if (dialog.was_cancelled) {
            log.cancels += 1;
            if (log.closes_on_cancel) log.shows = false;
        }
    }
};

/// A sheet that colors the backdrop `scrim`.
const scrim_sheet = "dialog::backdrop { background-color: rgba(200, 0, 0, 0.4) }";
const scrim: geometry.Color = .rgba(0xc8000066);

/// The rectangle of the one quad the last frame drew in `scrim`, which the
/// backdrop draws. Fails when it drew none or several.
fn scrimRect(driver: *const Harness.Driver) !geometry.Rect {
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    var found: ?geometry.Rect = null;
    for (records) |record| {
        if (record.kind != .quad or !std.meta.eql(record.color, scrim)) continue;
        if (found != null) return error.TestUnexpectedResult;
        found = record.rect;
    }
    return found orelse error.TestExpectedScrim;
}

/// Passes when the dialog of `Mounting`, declared where `slot` says and
/// sized as `sized` says, has a backdrop that covers the window, 300 by
/// 200, and stands where the same dialog stands when the root view
/// declares it, in a window of the same size.
fn expectStandsAsRoot(slot: Slot, sized: Sized) !void {
    var log: Log = .{ .gpa = testing.allocator, .shows = true };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const options: Core.Options = .{ .size = .{ .w = 300, .h = 200 }, .sheet = scrim_sheet };
    const window: geometry.Rect = .{ .w = 300, .h = 200 };
    const by_root = try harness.openWindow(Mounting, .{ .log = &log, .slot = .none, .sized = sized }, options);
    try testing.expectEqual(window, try scrimRect(by_root));
    const wanted = (try by_root.find(.{ .id = .named("dialog") })).rect;
    const mounted = try harness.openWindow(Mounting, .{ .log = &log, .slot = slot, .sized = sized }, options);
    try testing.expectEqual(window, try scrimRect(mounted));
    try testing.expectEqual(wanted, (try mounted.find(.{ .id = .named("dialog") })).rect);
}

test "the backdrop of a modal that a view mounted in flow declares covers the window, and its dialog stands where the root's does" {
    try expectStandsAsRoot(.in_flow, .fixed);
}

test "the backdrop of a modal that a view mounted in a slot of no size declares covers the window, and its dialog stands where the root's does" {
    try expectStandsAsRoot(.absolute, .fixed);
}

test "a dialog with nothing inside it that a mounted view sizes in percents takes them of the window" {
    try expectStandsAsRoot(.in_flow, .percent);
    try expectStandsAsRoot(.absolute, .percent);
}

test "a press or a wheel anywhere outside a mounted view's dialog lands on its backdrop, and nothing under it takes it" {
    var log: Log = .{ .gpa = testing.allocator, .shows = true, .closes_on_cancel = false };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Mounting, .{ .log = &log, .slot = .in_flow, .sized = .fixed }, window_options);
    // Near the window's corners, outside the slot of 200 by 100 at the
    // window's top-left corner, and outside the dialog in its middle.
    try driver.clickAt(.{ .id = .named("page") }, .{ .x = 5, .y = 5 });
    try driver.clickAt(.{ .id = .named("page") }, .{ .x = 295, .y = 195 });
    try testing.expectEqual(2, log.cancels);
    try testing.expectEqual(0, log.page_clicks);
    // Over the list, which stands under the slot, at its bottom-left
    // corner.
    const list = try driver.find(.{ .id = .named("list") });
    try driver.act(&.{.{ .scroll = .{ .position = .{ .x = list.rect.x + 5, .y = list.rect.y + list.rect.h - 5 }, .delta = .{ .y = 60 } } }});
    try testing.expectEqual(0, (try driver.scrollOffset(.{ .id = .named("list") })).y);
}

test "the backdrop of a mounted view's modal follows the window when it is resized" {
    var log: Log = .{ .gpa = testing.allocator, .shows = true };
    defer log.deinit();
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Mounting, .{ .log = &log, .slot = .absolute, .sized = .percent }, .{ .size = .{ .w = 300, .h = 200 }, .sheet = scrim_sheet });
    try driver.act(&.{.{ .resize = .{ .size = .{ .w = 400, .h = 320 }, .scale = 1 } }});
    try testing.expectEqual(geometry.Rect{ .w = 400, .h = 320 }, try scrimRect(driver));
    try testing.expectEqual(geometry.Rect{ .x = 100, .y = 80, .w = 200, .h = 160 }, (try driver.find(.{ .id = .named("dialog") })).rect);
}

/// A dialog of two pages: the first holds the button `next`, which shows the
/// second, and the second holds nothing that takes the focus.
const Pages = struct {
    is_second: bool = false,

    pub const Props = struct { cancels: *u32 };

    pub fn render(pages: *Pages, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        const dialog = ui.openModal(.{ .id = .named("dialog"), .width = .{ .fixed = 200 }, .padding = .all(8), .background = white }, .{});
        defer ui.close(dialog.node);
        if (dialog.was_cancelled) props.cancels.* += 1;
        if (!pages.is_second and ui.wasClicked(button(ui, .named("next"), "Next"))) pages.is_second = true;
    }
};

test "a dialog takes the focus when the element inside it that had it goes, so that Escape still reaches it" {
    var cancels: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Pages, .{ .cancels = &cancels }, window_options);
    try testing.expect(try driver.isFocused(.{ .id = .named("next") }));
    try driver.key("escape");
    try testing.expectEqual(1, cancels);
    try driver.click(.{ .id = .named("next") });
    try driver.key("escape");
    try testing.expectEqual(2, cancels);
    try testing.expect(try driver.isFocused(.{ .id = .named("dialog") }));
}

/// A page `frame` around the button `open`, which opens a dialog that takes
/// the focus.
const Framed = struct {
    is_open: bool = false,

    pub const Props = struct {};

    pub fn render(framed: *Framed, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        const frame = ui.open(.{ .classes = &.{.named("frame")}, .width = .fill, .height = .fill });
        if (ui.wasClicked(button(ui, .named("open"), "Open"))) framed.is_open = true;
        ui.close(frame);
        if (!framed.is_open) return;
        const dialog = ui.openModal(.{ .id = .named("dialog"), .width = .{ .fixed = 100 }, .height = .{ .fixed = 60 } }, .{});
        defer ui.close(dialog.node);
        if (dialog.was_cancelled) framed.is_open = false;
    }
};

test "the first dialog of a window takes :focus-within from the page around the element that had the focus" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Framed, .{}, .{ .size = window_options.size, .sheet = ".frame { background-color: #0000fe } .frame:focus-within { background-color: #fe0000 }" });
    const window: geometry.Rect = .{ .w = 300, .h = 200 };
    try driver.key("tab");
    for (0..2) |_| {
        try testing.expectEqual(1, try countQuads(driver, window, .rgb(0xfe0000), null));
        try driver.click(.{ .id = .named("open") });
        try testing.expect(try driver.isFocused(.{ .id = .named("dialog") }));
        try testing.expectEqual(1, try countQuads(driver, window, .rgb(0x0000fe), null));
        try driver.key("escape");
    }
}

/// A dialog that declares `box`, over a page that fills the window. It holds
/// a block `width` by `height` and the button `end` at the block's far
/// corner.
const Large = struct {
    pub const Props = struct { box: style.Box, width: f32 = 600, height: f32 = 400 };

    pub fn render(_: *Large, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        var box = props.box;
        box.id = .named("dialog");
        box.background = white;
        const dialog = ui.openModal(box, .{});
        defer ui.close(dialog.node);
        const block = ui.open(.{ .width = .{ .fixed = props.width }, .height = .{ .fixed = props.height }, .align_main = .end, .align_cross = .end });
        defer ui.close(block);
        _ = button(ui, .named("end"), "End");
    }
};

/// The rectangles of the dialog that `Large` declares with `props`, and of
/// its button `end`, in a window 300 by 200 with `sheet`, or none, once a wheel over
/// the dialog has moved it as far as it goes both ways.
fn largeRects(props: Large.Props, sheet: ?[]const u8) ![2]geometry.Rect {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Large, props, .{ .size = window_options.size, .sheet = sheet });
    try driver.act(&.{.{ .scroll = .{ .position = .{ .x = 150, .y = 100 }, .delta = .{ .x = 1000, .y = 1000 } } }});
    return .{ (try driver.find(.{ .id = .named("dialog") })).rect, (try driver.find(.{ .id = .named("end") })).rect };
}

/// A sheet with a rule of no dialog, under which the limits are rules of
/// the user agent origin and no fields of the box.
const other_sheet = "button { color: #ff0000 }";

test "a dialog larger than the window takes no more than the window and scrolls to its end" {
    const window: geometry.Rect = .{ .w = 300, .h = 200 };
    const end: geometry.Rect = .{ .x = 260, .y = 180, .w = 40, .h = 20 };
    for ([_]?[]const u8{ null, other_sheet }) |sheet| {
        // By a size of its own, by its content, and with a padding, which
        // the window holds too.
        try testing.expectEqual([_]geometry.Rect{ window, end }, try largeRects(.{ .box = .{ .width = .{ .fixed = 600 }, .height = .{ .fixed = 400 } } }, sheet));
        try testing.expectEqual([_]geometry.Rect{ window, end }, try largeRects(.{ .box = .{} }, sheet));
        const padded = try largeRects(.{ .box = .{ .padding = .all(10) } }, sheet);
        try testing.expectEqual(window, padded[0]);
        try testing.expectEqual(geometry.Rect{ .x = 250, .y = 170, .w = 40, .h = 20 }, padded[1]);
        // One larger than the window along one axis is bounded along that
        // axis alone.
        const wide = try largeRects(.{ .box = .{}, .height = 100 }, sheet);
        try testing.expectEqual(geometry.Rect{ .y = 50, .w = 300, .h = 100 }, wide[0]);
    }
}

test "a dialog that fills the window fills it whole" {
    const window: geometry.Rect = .{ .w = 300, .h = 200 };
    for ([_]?[]const u8{ null, other_sheet }) |sheet| {
        try testing.expectEqual(window, (try largeRects(.{ .box = .{ .width = .fill, .height = .fill } }, sheet))[0]);
        try testing.expectEqual(window, (try largeRects(.{ .box = .{ .width = .{ .percent = 1 }, .height = .{ .percent = 1 } } }, sheet))[0]);
    }
}

test "a body and a sheet bound a dialog and clip it their own way" {
    for ([_]?[]const u8{ null, other_sheet }) |sheet| {
        const bounded = try largeRects(.{ .box = .{ .max_width = .{ .fixed = 200 }, .max_height = .{ .fixed = 120 } } }, sheet);
        try testing.expectEqual(geometry.Rect{ .x = 50, .y = 40, .w = 200, .h = 120 }, bounded[0]);
        // One that clips its content does not scroll it.
        const clipped = try largeRects(.{ .box = .{ .clip = true } }, sheet);
        try testing.expectEqual(geometry.Rect{ .w = 300, .h = 200 }, clipped[0]);
        try testing.expectEqual(geometry.Rect{ .x = 560, .y = 380, .w = 40, .h = 20 }, clipped[1]);
    }
    const inset = try largeRects(.{ .box = .{} }, "dialog:modal { max-width: calc(100% - 32px); max-height: calc(100% - 40px); overflow-y: auto }");
    try testing.expectEqual(geometry.Rect{ .x = 16, .y = 20, .w = 268, .h = 160 }, inset[0]);
    // `none` lifts the limits, as it lifts the user agent's in a browser.
    const free = try largeRects(.{ .box = .{} }, "dialog:modal { max-width: none; max-height: none; overflow: visible }");
    try testing.expectEqual(600, free[0].w);
    try testing.expectEqual(400, free[0].h);
}

/// A dialog whose button `add` adds the button `new` under it and asks for
/// the focus to go there, or, while `is_outside` holds, adds it to the page.
const Growing = struct {
    has_new: bool = false,

    pub const Props = struct { is_outside: bool };

    pub fn render(growing: *Growing, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        const was_added = added: {
            const dialog = ui.openModal(.{ .id = .named("dialog"), .width = .{ .fixed = 200 }, .background = white }, .{});
            defer ui.close(dialog.node);
            const was_added = ui.wasClicked(button(ui, .named("add"), "Add"));
            if (was_added) growing.has_new = true;
            if (growing.has_new and !props.is_outside) {
                const new = button(ui, .named("new"), "New");
                if (was_added) ui.focus(new);
            }
            break :added was_added;
        };
        if (growing.has_new and props.is_outside) {
            const new = button(ui, .named("new"), "New");
            if (was_added) ui.focus(new);
        }
    }
};

test "an element that a body adds takes the focus inside an open dialog, and none outside it" {
    for ([_]bool{ false, true }) |is_outside| {
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const driver = try harness.openWindow(Growing, .{ .is_outside = is_outside }, window_options);
        try driver.click(.{ .id = .named("add") });
        try testing.expectEqual(!is_outside, try driver.isFocused(.{ .id = .named("new") }));
        try testing.expectEqual(is_outside, try driver.isFocused(.{ .id = .named("add") }));
    }
}
