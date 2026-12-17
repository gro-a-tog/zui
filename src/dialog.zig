//! A question that a body asks its user in a modal dialog, and the answer
//! that comes back: HTML's `showModal()` on a dialog of a message and a row
//! of buttons, as gpui's `Window::prompt` shows one.
//!
//! A body asks in an event pass, such as that of a click, with
//! `Ui.chooseAnswer`, and the answer comes back in an event pass of the
//! asking view's own, where `Ui.answerChosen` returns it, as `Ui.chooseFile`
//! asks the desktop for a file and `Ui.fileChosen` brings it back. A
//! question asked while another shows waits behind it.
//!
//! zui declares the dialog itself, after the root view's body, as the last
//! children of the root's top element, which `Ui.runRoot` opens again for
//! it. Its outermost element is the backdrop, which is anchored, so that it
//! shows in the top layer, and which the top layer marks modal: it covers
//! the window, it takes every press, the focus stays inside it, and the
//! keymap reads only the key contexts inside it. src/overlay/Layer.zig,
//! src/focus.zig and src/Keyboard.zig hold those rules.
//!
//! The dialog is six kinds of element, each with a class that a sheet
//! styles it by:
//!
//!     .zui-dialog-backdrop        covers the window
//!       .zui-dialog               :state(info), (warning), (critical) or (destructive)
//!         .zui-dialog-message
//!         .zui-dialog-detail
//!         .zui-dialog-answers     the row of answers
//!           .zui-dialog-answer    :state(default), :state(destructive)
//!
//! `look` is zui's own plain look, rules of the user agent origin that every
//! rule of a program's sheet wins over, which the dialog offers each time it
//! declares itself, as `src/slider.zig` offers its own. A window with no
//! sheet draws the same look from fields, from the theme of its color
//! scheme.
//!
//! The store is unmanaged lists that start `empty` and free with
//! `deinit(gpa)`, as std/array_list.zig's do, and a question is copied when
//! it is asked, as `desktop.Request.clone` copies a request. `Level` is a
//! plain enum, as `std.log.Level` is, and `Answer` a tagged union, as
//! `std.process.Child.Term` says how a child ended.

const std = @import("std");
const Allocator = std.mem.Allocator;
const event_pass = @import("event_pass.zig");
const input = @import("input.zig");
const Look = @import("css/cascade/Look.zig");
const plain = @import("dialog/look.zig");
const style = @import("style.zig");
const Tape = @import("Tape.zig");
const theme = @import("theme.zig");
const Ui = @import("Ui.zig");
const Layer = @import("overlay/Layer.zig");
const Core = @import("Window.zig");

/// How grave a question is, which its look shows.
pub const Level = enum {
    /// It tells, and asks little.
    info,
    /// What the user does next may go wrong.
    warning,
    /// Something went wrong.
    critical,
    /// An answer destroys what cannot be had back.
    destructive,
};

/// One answer that a question offers, as a button of the dialog.
pub const Choice = struct {
    label: []const u8,
    /// Whether the answer destroys what cannot be had back, which takes
    /// the theme's danger button.
    is_destructive: bool = false,
};

/// What a body asks. The strings and the choices are copied when it asks,
/// so they need not outlive the call.
pub const Question = struct {
    level: Level = .info,
    /// What the dialog asks, which names it to a screen reader.
    message: []const u8,
    /// More about it, in quieter text under the message.
    detail: ?[]const u8 = null,
    /// The answers, in the order they show. A question with none is
    /// cancelled as soon as it is asked.
    choices: []const Choice,
    /// The answer that has the focus when the dialog shows, which Enter
    /// picks until the user moves the focus.
    default_choice: usize = 0,
};

/// How a question ended.
pub const Answer = union(enum) {
    /// The index of the choice the user picked.
    chosen: usize,
    /// The user pressed Escape, or the window was asked to close.
    cancelled,
};

/// zui's own look of a dialog: rules of the user agent origin, which every
/// rule of a program's sheet wins over (css-cascade-5 §cascading-origins).
/// `declare` offers it, so a program names it nowhere.
pub const look: Look = .{ .css = plain.css };

/// The classes of the parts, which a sheet's selectors name.
pub const classes = struct {
    pub const backdrop: Tape.Class = .named("zui-dialog-backdrop");
    pub const dialog: Tape.Class = .named("zui-dialog");
    pub const message: Tape.Class = .named("zui-dialog-message");
    pub const detail: Tape.Class = .named("zui-dialog-detail");
    pub const answers: Tape.Class = .named("zui-dialog-answers");
    pub const answer: Tape.Class = .named("zui-dialog-answer");
};

/// The custom states of the parts, which `:state()` names: the level on the
/// dialog, and on an answer whether it is the default and whether it
/// destroys.
pub const states = struct {
    pub const info: Tape.Class = Tape.custom_state.named("info");
    pub const warning: Tape.Class = Tape.custom_state.named("warning");
    pub const critical: Tape.Class = Tape.custom_state.named("critical");
    pub const destructive: Tape.Class = Tape.custom_state.named("destructive");
    pub const default: Tape.Class = Tape.custom_state.named("default");

    fn of(level: Level) Tape.Class {
        return switch (level) {
            .info => info,
            .warning => warning,
            .critical => critical,
            .destructive => destructive,
        };
    }
};

/// The ids of the parts, by which a test or a tool finds one. The answers
/// are `.index(i)` inside `answers`: `.{ .id = .index(1), .in = ids.answers }`.
pub const ids = struct {
    pub const backdrop: Tape.Id = .named("zui-dialog-backdrop");
    pub const dialog: Tape.Id = .named("zui-dialog");
    pub const message: Tape.Id = .named("zui-dialog-message");
    pub const detail: Tape.Id = .named("zui-dialog-detail");
    pub const answers: Tape.Id = .named("zui-dialog-answers");
};

/// The key context of the dialog, in which a keymap binds keys that work
/// while one shows: `.{ "escape", actions.dismiss, "zui.dialog" }`.
pub const context: Tape.Id = .named("zui.dialog");

/// The questions of a window: those that wait, the first of which shows,
/// and the answers on their way to their askers.
pub const Store = struct {
    /// The questions asked and not answered, in the order they were asked.
    /// The first shows.
    waiting: std.ArrayList(Asked) = .empty,
    /// The answers not yet brought to their askers, in the order they came.
    answered: std.ArrayList(Answered) = .empty,
    /// The answer that the event pass under way brings, which
    /// `Ui.answerChosen` reads.
    delivering: ?Answered = null,
    /// How many questions were asked, which tells one shown question from
    /// the next.
    asked: u32 = 0,

    pub const empty: Store = .{};

    pub fn deinit(store: *Store, gpa: Allocator) void {
        for (store.waiting.items) |*asked| asked.deinit(gpa);
        store.waiting.deinit(gpa);
        store.answered.deinit(gpa);
        store.* = undefined;
    }

    /// Whether a question shows.
    pub inline fn isShowing(store: *const Store) bool {
        return store.waiting.items.len != 0;
    }
};

/// A question that waits, with its own copy of its strings and choices.
pub const Asked = struct {
    /// The view that asked, and the id it asked under.
    view: Tape.Key,
    id: Tape.Id,
    /// Which question it is, as `Store.asked` counted it.
    serial: u32,
    question: Question,
    /// The bytes that the question's strings are slices of.
    bytes: []u8,

    fn deinit(asked: *Asked, gpa: Allocator) void {
        gpa.free(asked.bytes);
        gpa.free(asked.question.choices);
        asked.* = undefined;
    }
};

/// An answer, and the view and the id it goes to.
pub const Answered = struct {
    view: Tape.Key,
    id: Tape.Id,
    answer: Answer,
};

/// Asks `question` for the view with key `view`, under `id`: it shows once
/// the questions asked before it are answered. `Ui.chooseAnswer` calls
/// this in an event pass.
pub fn ask(core: *Core, view: Tape.Key, id: Tape.Id, question: Question) Allocator.Error!void {
    const store = &core.overlays.dialogs;
    const gpa = core.gpa;
    // Room for the answer of every question that waits, so that answering
    // one never fails.
    try store.answered.ensureUnusedCapacity(gpa, store.waiting.items.len + 1);
    if (question.choices.len == 0) {
        store.answered.appendAssumeCapacity(.{ .view = view, .id = id, .answer = .cancelled });
        return;
    }
    try store.waiting.ensureUnusedCapacity(gpa, 1);
    var copy = question;
    copy.default_choice = @min(question.default_choice, question.choices.len - 1);
    const choices = try gpa.alloc(Choice, question.choices.len);
    errdefer gpa.free(choices);
    var len = question.message.len;
    if (question.detail) |detail| len += detail.len;
    for (question.choices) |choice| len += choice.label.len;
    const bytes = try gpa.alloc(u8, len);
    var rest = bytes;
    copy.message = take(&rest, question.message);
    if (question.detail) |detail| copy.detail = take(&rest, detail);
    for (choices, question.choices) |*to, from| to.* = .{ .label = take(&rest, from.label), .is_destructive = from.is_destructive };
    copy.choices = choices;
    store.asked +%= 1;
    store.waiting.appendAssumeCapacity(.{ .view = view, .id = id, .serial = store.asked, .question = copy, .bytes = bytes });
    core.invalidate(Core.root);
}

/// Copies `text` to the front of `rest`, and moves `rest` past it.
fn take(rest: *[]u8, text: []const u8) []const u8 {
    const to = rest.*[0..text.len];
    @memcpy(to, text);
    rest.* = rest.*[text.len..];
    return to;
}

/// Answers the question that shows with `given`: it stops waiting, the
/// next one shows, and the answer goes to its asker once the event pass
/// under way ends, or at `deliver`.
pub fn answer(core: *Core, given: Answer) void {
    const store = &core.overlays.dialogs;
    if (store.waiting.items.len == 0) return;
    var asked = store.waiting.orderedRemove(0);
    store.answered.appendAssumeCapacity(.{ .view = asked.view, .id = asked.id, .answer = given });
    asked.deinit(core.gpa);
    core.invalidate(Core.root);
}

/// Cancels every question that waits, as a request to close the window
/// does.
pub fn cancelAll(core: *Core) void {
    while (core.overlays.dialogs.isShowing()) answer(core, .cancelled);
}

/// Brings each answer that waits to its asker, each in an event pass on
/// the way to the asking view, where `Ui.answerChosen` returns it and
/// `Ui.wasWoken` is true, as `Window.answer` brings a desktop's answer. A
/// view that is gone hears nothing. A pass that this runs and that answers
/// again leaves its answer to this loop. src/event_pass.zig calls this
/// after a pass that left an answer.
pub fn deliver(core: *Core) Allocator.Error!void {
    const store = &core.overlays.dialogs;
    if (store.delivering != null) return;
    while (store.answered.items.len != 0) {
        const answered = store.answered.orderedRemove(0);
        const index = core.by_key.get(answered.view) orelse continue;
        store.delivering = answered;
        defer store.delivering = null;
        try event_pass.run(core, index, .{ .wake = index });
    }
}

/// Declares the dialog of the question that shows, inside the element that
/// is open, which `Ui.runRoot` opened again for it, and answers the
/// question when the event this pass runs for picks an answer or cancels.
pub fn declare(ui: *Ui) void {
    const core = ui.core;
    const picked = declareParts(ui, &core.overlays.dialogs.waiting.items[0]);
    // The parts read the question's strings, which an answer frees.
    if (picked) |given| answer(core, given);
}

fn declareParts(ui: *Ui, asked: *const Asked) ?Answer {
    const core = ui.core;
    const question = asked.question;
    const is_plain = !look.offer(ui);
    const scheme: theme.Theme = if (is_plain) theme.Schemes.default.pick(ui.preferences()) else undefined;

    var backdrop_box: style.Box = if (is_plain) plain.backdrop(scheme) else .{};
    backdrop_box.id = ids.backdrop;
    backdrop_box.classes = &.{classes.backdrop};
    // The top layer places a modal element over the window, at its size,
    // whatever it is anchored to.
    backdrop_box.position = .{ .anchored = .{ .to = @fromBackingInt(0) } };
    backdrop_box.width = .{ .percent = 1 };
    backdrop_box.height = .{ .percent = 1 };
    // It takes every press, so that none starts a selection of the text
    // under it.
    backdrop_box.clickable = true;
    const backdrop = ui.open(backdrop_box);
    defer ui.close(backdrop);
    if (ui.err != null) return null;

    var dialog_box: style.Box = if (is_plain) plain.dialog(scheme) else .{};
    dialog_box.id = ids.dialog;
    dialog_box.classes = &.{ classes.dialog, states.of(question.level) };
    dialog_box.key_context = context;
    const dialog = ui.open(dialog_box);
    defer ui.close(dialog);
    if (is_plain) ui.styleText(plain.text(scheme));
    ui.describe(dialog, .{ .role = .alert_dialog, .name = question.message, .modal = true });

    var message_box: style.Box = if (is_plain) plain.message() else .{};
    message_box.id = ids.message;
    message_box.classes = &.{classes.message};
    const message = ui.open(message_box);
    // The look goes on the element and not on the text, so that each text
    // of the dialog is written with a look the compiler knows: a look known
    // only at run time takes a path that a body's own texts share, which
    // then costs them a call in every program.
    if (is_plain) ui.styleText(plain.messageText(scheme));
    ui.write(question.message, .{});
    ui.close(message);

    if (question.detail) |text| {
        var detail_box: style.Box = if (is_plain) plain.message() else .{};
        detail_box.id = ids.detail;
        detail_box.classes = &.{classes.detail};
        const detail = ui.open(detail_box);
        if (is_plain) ui.styleText(plain.detailText(scheme));
        ui.write(text, .{});
        ui.close(detail);
    }

    var answers_box: style.Box = if (is_plain) plain.answers(scheme) else .{};
    answers_box.id = ids.answers;
    answers_box.classes = &.{classes.answers};
    const answers = ui.open(answers_box);
    defer ui.close(answers);
    var picked: ?Answer = null;
    var default_key: Tape.Key = undefined;
    for (question.choices, 0..) |choice, i| {
        const is_default = i == question.default_choice;
        const kind: plain.Kind = if (choice.is_destructive) .destructive else if (is_default) .default else .other;
        var class_buffer: [3]Tape.Class = undefined;
        var class_list: std.ArrayList(Tape.Class) = .initBuffer(&class_buffer);
        class_list.appendAssumeCapacity(classes.answer);
        if (is_default) class_list.appendAssumeCapacity(states.default);
        if (choice.is_destructive) class_list.appendAssumeCapacity(states.destructive);
        var answer_box: style.Box = if (is_plain) plain.answer(scheme, kind) else .{};
        answer_box.id = .index(i);
        answer_box.classes = class_list.items;
        answer_box.clickable = true;
        answer_box.focusable = true;
        const node = ui.open(answer_box);
        if (ui.err != null) return null;
        if (is_default) default_key = core.open.items[core.open.items.len - 1].key;
        if (is_plain) ui.styleText(plain.answerText(scheme, kind));
        ui.write(choice.label, .{});
        ui.close(node);
        if (ui.mode == .event) {
            if (ui.wasClicked(node)) picked = .{ .chosen = i };
            // Escape cancels where no binding took it, as it closes an HTML
            // dialog whatever the page binds.
            if (ui.pressedKey(node)) |pressed| if (pressed.key == .escape and pressed.mods.withoutLocks() == input.Mods{}) {
                picked = .cancelled;
            };
        } else {
            ui.describe(node, .{ .role = .button });
        }
    }
    if (ui.mode == .render and ui.err == null) {
        Layer.makeModal(core, ui.current, @backingInt(backdrop), .{ .focus = default_key, .serial = asked.serial, .is_question = true });
    }
    return picked;
}

const testing = std.testing;
const geometry = @import("geometry.zig");
const Harness = @import("testing/Harness.zig");
const windowing = @import("windowing.zig");

const gray: geometry.Color = .rgb(0x808080);
const page_color: geometry.Color = .rgb(0xf0f0f0);

const save: input.Action = .named("test.save");
const nobody: input.Action = .named("test.nobody");

const GoToLine = struct {
    pub const action_name = "test.go_to_line";
    line: u32 = 1,
};

const test_keymap = input.default_keymap ++ input.keymap(.{
    .{ "ctrl+s", save },
    .{ "f5", save, "app" },
});

const window_options: Core.Options = .{ .size = .{ .w = 300, .h = 200 }, .keymap = &test_keymap };

/// What one asking view heard.
const Heard = struct {
    count: u32 = 0,
    last: ?Answer = null,
    was_woken: bool = false,
    /// The answer to its second question, under another id.
    second: ?Answer = null,
};

/// What the views of these tests report, and what they ask.
const Log = struct {
    heard: [2]Heard = .{ .{}, .{} },
    page_clicks: u32 = 0,
    page_keys: u32 = 0,
    /// How many event passes ran the root's body.
    root_passes: u32 = 0,
    /// How many answers the root heard under the askers' id `q`.
    root_heard: u32 = 0,
    saves: u32 = 0,
    line: ?u32 = null,
    question: Question = .{
        .level = .destructive,
        .message = "Delete the file?",
        .detail = "It cannot be had back.",
        .choices = &.{ .{ .label = "Keep" }, .{ .label = "Delete", .is_destructive = true } },
    },
    /// Whether the asker asks again in the pass that brings its answer.
    asks_again: bool = false,
    /// Whether the asker asks a second question, under another id, in the
    /// pass of its first.
    asks_twice: bool = false,
};

const sure: Question = .{ .message = "Sure?", .choices = &.{ .{ .label = "No" }, .{ .label = "Yes" } }, .default_choice = 1 };

/// A row of two buttons 40 by 20: `ask` asks `Log.question` under the id
/// `q`, and `go` starts three actions from code.
const Asker = struct {
    pub const Props = struct { log: *Log, which: u1 };

    pub fn render(_: *Asker, ui: *Ui, props: Props) !void {
        const heard = &props.log.heard[props.which];
        const row = ui.open(.{ .direction = .row, .gap = 4 });
        defer ui.close(row);
        const ask_node = ui.open(.{ .id = .named("ask"), .width = .{ .fixed = 40 }, .height = .{ .fixed = 20 }, .background = gray, .clickable = true, .focusable = true });
        ui.close(ask_node);
        ui.describe(ask_node, .{ .role = .button, .name = if (props.which == 0) "Ask a" else "Ask b" });
        if (ui.wasClicked(ask_node)) {
            ui.chooseAnswer(.named("q"), props.log.question);
            if (props.log.asks_twice) ui.chooseAnswer(.named("r"), sure);
        }
        const go = ui.open(.{ .id = .named("go"), .width = .{ .fixed = 40 }, .height = .{ .fixed = 20 }, .background = gray, .clickable = true });
        ui.close(go);
        if (ui.wasClicked(go)) {
            ui.dispatchAction(GoToLine{ .line = 7 });
            ui.dispatchAction(nobody);
            ui.dispatchAction(input.actions.focus_next);
        }
        if (ui.answerChosen(.named("r"))) |answered| heard.second = answered;
        const answered = ui.answerChosen(.named("q")) orelse return;
        heard.count += 1;
        heard.last = answered;
        heard.was_woken = ui.wasWoken();
        if (props.log.asks_again) {
            props.log.asks_again = false;
            ui.chooseAnswer(.named("q"), sure);
        }
    }
};

/// A window 300 by 200: the rows of askers `a` and `b`, over a page that
/// fills the rest and takes clicks, keys and the actions.
const Root = struct {
    pub const Props = struct { log: *Log };

    pub fn render(_: *Root, ui: *Ui, props: Props) !void {
        if (ui.mode == .event) props.log.root_passes += 1;
        const column = ui.open(.{ .width = .fill, .height = .fill, .gap = 4, .key_context = .named("app") });
        defer ui.close(column);
        _ = ui.mount(Asker, .{ .log = props.log, .which = 0 }, .{ .id = .named("a") });
        _ = ui.mount(Asker, .{ .log = props.log, .which = 1 }, .{ .id = .named("b") });
        const page = ui.open(.{ .id = .named("page"), .width = .fill, .height = .fill, .background = page_color, .clickable = true, .focusable = true });
        ui.close(page);
        if (ui.wasClicked(page)) props.log.page_clicks += 1;
        if (ui.pressedKey(page) != null) props.log.page_keys += 1;
        if (ui.wasAction(save)) props.log.saves += 1;
        if (ui.actionData(GoToLine)) |go| props.log.line = go.line;
        if (ui.answerChosen(.named("q")) != null) props.log.root_heard += 1;
    }
};

const ask_a: Harness.Target = .{ .id = .named("ask"), .in = .named("a") };

fn answerAt(i: u64) Harness.Target {
    return .{ .id = .index(i), .in = ids.answers };
}

test "a click on an answer brings its index to the asker alone, in its own pass, and the focus comes back" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Log = .{};
    const driver = try harness.openWindow(Root, .{ .log = &log }, window_options);
    try driver.click(ask_a);
    _ = try driver.find(.{ .id = ids.dialog });
    try driver.expectText("Delete the file?");
    try driver.expectText("It cannot be had back.");
    // The default answer has the focus.
    try testing.expect(try driver.isFocused(answerAt(0)));

    try driver.click(answerAt(1));
    try testing.expectEqual(1, log.heard[0].count);
    try testing.expectEqual(@as(?Answer, .{ .chosen = 1 }), log.heard[0].last);
    try testing.expect(log.heard[0].was_woken);
    // The other view asks under the same id, and hears nothing, nor does
    // the root, whose body runs on the way to the asker.
    try testing.expectEqual(0, log.heard[1].count);
    try testing.expectEqual(0, log.root_heard);
    try testing.expectError(error.TargetNotFound, driver.find(.{ .id = ids.dialog }));
    try testing.expect(try driver.isFocused(ask_a));
}

test "Enter picks the focused answer, the default until the focus moves, and Escape cancels" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Log = .{};
    const driver = try harness.openWindow(Root, .{ .log = &log }, window_options);

    try driver.click(ask_a);
    try driver.key("enter");
    try testing.expectEqual(@as(?Answer, .{ .chosen = 0 }), log.heard[0].last);
    try testing.expectError(error.TargetNotFound, driver.find(.{ .id = ids.dialog }));

    try driver.click(ask_a);
    try driver.key("tab");
    try driver.key("enter");
    try testing.expectEqual(@as(?Answer, .{ .chosen = 1 }), log.heard[0].last);

    try driver.click(ask_a);
    try driver.key("escape");
    try testing.expectEqual(@as(?Answer, .cancelled), log.heard[0].last);
    try testing.expectEqual(3, log.heard[0].count);
    try testing.expectError(error.TargetNotFound, driver.find(.{ .id = ids.dialog }));
    try testing.expect(try driver.isFocused(ask_a));
    // Neither key reached the page.
    try testing.expectEqual(0, log.page_keys);
}

test "Escape that a binding sends as dismiss cancels in the asker's pass alone" {
    const bound = input.default_keymap ++ input.keymap(.{.{ "escape", input.actions.dismiss }});
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Log = .{};
    const driver = try harness.openWindow(Root, .{ .log = &log }, .{ .size = .{ .w = 300, .h = 200 }, .keymap = &bound });
    try driver.click(ask_a);
    const passes = log.root_passes;
    try driver.key("escape");
    try testing.expectEqual(@as(?Answer, .cancelled), log.heard[0].last);
    // One pass, on the way to the asker.
    try testing.expectEqual(passes + 1, log.root_passes);
    try testing.expectError(error.TargetNotFound, driver.find(.{ .id = ids.dialog }));
}

test "while a dialog shows, a click and a key outside it reach nothing" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Log = .{};
    const driver = try harness.openWindow(Root, .{ .log = &log }, window_options);
    try driver.click(.{ .id = .named("page") });
    try testing.expectEqual(1, log.page_clicks);
    try driver.click(ask_a);

    // The page, and the other asker, are under the backdrop.
    try driver.clickAt(.{ .id = .named("page") }, .{ .x = 5, .y = 140 });
    try driver.clickAt(.{ .id = .named("ask"), .in = .named("b") }, .{ .x = 5, .y = 5 });
    try testing.expectEqual(1, log.page_clicks);
    try testing.expectEqual(1, driver.window.core.overlays.dialogs.waiting.items.len);
    // A press on the backdrop keeps the focus in the dialog.
    try testing.expect(try driver.isFocused(answerAt(0)));

    // A binding everywhere, one of the page's context, and a key no
    // binding takes reach neither the page nor the root.
    try driver.key("ctrl+s");
    try driver.key("f5");
    try driver.key("x");
    try testing.expectEqual(0, log.saves);
    try testing.expectEqual(0, log.page_keys);
    _ = try driver.find(.{ .id = ids.dialog });

    try driver.key("escape");
    try driver.key("ctrl+s");
    try testing.expectEqual(1, log.saves);
}

test "Tab and Shift+Tab go through the answers alone, and wrap" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Log = .{};
    const driver = try harness.openWindow(Root, .{ .log = &log }, window_options);
    try driver.click(ask_a);
    try testing.expect(try driver.isFocused(answerAt(0)));
    try driver.key("tab");
    try testing.expect(try driver.isFocused(answerAt(1)));
    try driver.key("tab");
    try testing.expect(try driver.isFocused(answerAt(0)));
    try driver.key("shift+tab");
    try testing.expect(try driver.isFocused(answerAt(1)));
}

test "a question asked in the pass of an answer shows next, and one asked while another shows waits behind it" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Log = .{};
    const driver = try harness.openWindow(Root, .{ .log = &log }, window_options);

    log.asks_again = true;
    try driver.click(ask_a);
    try driver.click(answerAt(1));
    try testing.expectEqual(@as(?Answer, .{ .chosen = 1 }), log.heard[0].last);
    try driver.expectText("Sure?");
    // The second question's default answer has the focus.
    try testing.expect(try driver.isFocused(answerAt(1)));
    try driver.key("tab");
    try driver.key("enter");
    try testing.expectEqual(2, log.heard[0].count);
    try testing.expectEqual(@as(?Answer, .{ .chosen = 0 }), log.heard[0].last);
    try testing.expectError(error.TargetNotFound, driver.find(.{ .id = ids.dialog }));
    try testing.expect(try driver.isFocused(ask_a));

    log.asks_twice = true;
    try driver.click(ask_a);
    try driver.expectText("Delete the file?");
    try driver.key("escape");
    try testing.expectEqual(@as(?Answer, .cancelled), log.heard[0].last);
    try testing.expectEqual(@as(?Answer, null), log.heard[0].second);
    try driver.expectText("Sure?");
    try driver.key("enter");
    try testing.expectEqual(@as(?Answer, .{ .chosen = 1 }), log.heard[0].second);
    try testing.expectEqual(3, log.heard[0].count);
    try testing.expect(try driver.isFocused(ask_a));
}

test "a request to close the window cancels each question that waits, in its asker's pass" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Log = .{};
    const driver = try harness.openWindow(Root, .{ .log = &log }, window_options);
    log.asks_twice = true;
    try driver.click(ask_a);
    try testing.expect(try windowing.runCloseRequest(&driver.window.core));
    try testing.expectEqual(@as(?Answer, .cancelled), log.heard[0].last);
    try testing.expectEqual(@as(?Answer, .cancelled), log.heard[0].second);
    try driver.settle();
    try testing.expectError(error.TargetNotFound, driver.find(.{ .id = ids.dialog }));
}

test "an action started from code reaches the focused path with its data, and one no element takes does nothing" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Log = .{};
    const driver = try harness.openWindow(Root, .{ .log = &log }, window_options);
    try driver.click(.{ .id = .named("go"), .in = .named("a") });
    try testing.expectEqual(@as(?u32, 7), log.line);
    try testing.expectEqual(0, log.saves);
    // `focus_next` did what its binding does: with nothing focused, the
    // first focusable element takes the focus.
    try testing.expect(try driver.isFocused(ask_a));
    try testing.expectEqual(0, driver.window.core.keyboard.dispatched.items.len);
}

test "the screen reader reads an alert dialog named by its message, with its answers as buttons, and reaches nothing outside it" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Log = .{};
    const driver = try harness.openWindow(Root, .{ .log = &log }, window_options);
    try driver.enableAccessibility();
    try driver.click(ask_a);
    const box = try driver.findAccessible(.{ .role = .alert_dialog, .name = "Delete the file?" });
    try testing.expect(driver.window.accessibility.tree.get(box).?.states.contains(.modal));
    _ = try driver.findAccessible(.{ .role = .button, .name = "Keep" });
    _ = try driver.findAccessible(.{ .role = .button, .name = "Delete" });

    try driver.invoke(.{ .role = .button, .name = "Ask b" }, .click);
    try testing.expectEqual(1, driver.window.core.overlays.dialogs.waiting.items.len);
    try driver.invoke(.{ .role = .button, .name = "Delete" }, .click);
    try testing.expectEqual(@as(?Answer, .{ .chosen = 1 }), log.heard[0].last);
    try testing.expectError(error.TargetNotFound, driver.findAccessible(.{ .role = .alert_dialog, .name = "Delete the file?" }));
}

test "a warm frame with a dialog showing allocates nothing" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Log = .{};
    const driver = try harness.openWindow(Root, .{ .log = &log }, window_options);
    try driver.click(ask_a);
    for (0..2) |_| {
        driver.window.invalidate();
        try driver.settle();
    }
    try testing.expect(driver.lastFrame().frames >= 1);
    try testing.expectEqual(0, driver.lastFrame().allocations);
    try driver.hover(answerAt(1));
    try testing.expectEqual(0, driver.lastFrame().allocations);
}

test "the dialog covers the window and centers its box, from fields with no sheet and from its look under one" {
    for ([_]?[]const u8{ null, ".unrelated { color: red; }" }) |sheet| {
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var log: Log = .{};
        const driver = try harness.openWindow(Root, .{ .log = &log }, .{ .size = .{ .w = 300, .h = 200 }, .keymap = &test_keymap, .sheet = sheet });
        try driver.click(ask_a);
        const backdrop = (try driver.find(.{ .id = ids.backdrop })).rect;
        try testing.expectEqual(geometry.Rect{ .w = 300, .h = 200 }, backdrop);
        const box = (try driver.find(.{ .id = ids.dialog })).rect;
        // The backdrop's padding of 16 leaves the box 268 wide, in the
        // middle of the window.
        try testing.expectEqual(268, box.w);
        try testing.expectEqual(16, box.x);
        try testing.expectApproxEqAbs(@as(f32, 100), box.y + box.h / 2, 1);
        // The answers stand at the end of their row.
        const last = (try driver.find(answerAt(1))).rect;
        try testing.expectApproxEqAbs(box.x + box.w - 24 - 1, last.x + last.w, 1);
    }
}
