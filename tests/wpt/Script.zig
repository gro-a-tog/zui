//! Runs the scripts of a test page over a `Dom` and gives the page as it
//! stood each time a browser laid it out or drew it. It knows a fixed set of
//! statements, names and members: a page whose scripts hold one thing more is
//! unread whole, and so is one that asks what only a layout can say. Time is
//! the harness's own, a frame every 16 ms. Modelled on
//! std/debug/Dwarf/expression.zig and std/zon/parse.zig.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Document = @import("Document.zig");
const Dom = @import("Dom.zig");
const Syntax = @import("Syntax.zig");
const builtins = @import("builtins.zig");
const members = @import("members.zig");
const Checks = @import("values/Checks.zig");
const Script = @This();

/// Holds the page and every value of the scripts.
arena: Allocator,
/// Owns the documents of the stages.
gpa: Allocator,
io: Io,
root: Io.Dir,
/// The page's path from the root.
path: []const u8,
dom: Dom,
sources: std.ArrayList(Source) = .empty,
next_source: usize = 0,
stages: std.ArrayList(Stage) = .empty,
/// Whether the page may differ from the last stage.
is_changed: bool = true,
/// The page as selectors see it, until it changes.
snapshot: ?Document = null,
/// Why the scripts are unread.
why: []const u8 = "",
/// How many more steps the scripts may take.
fuel: u32 = 1_000_000,
/// How many calls are open.
depth: u32 = 0,
/// How many elements the scripts have put in the top layer.
top_count: u32 = 0,
/// The modal dialogs that are open, the innermost last.
dialogs: std.ArrayList(Dialog) = .empty,
globals: Scope = .{ .parent = null, .is_function = true },
/// What the statement that ended a function returned.
returned: Value = .undefined,
/// What the statement that ended with `error.Thrown` threw.
thrown: Value = .undefined,
/// Whether the function being run has waited for a promise, and whether one
/// that waited has returned to its caller, which JavaScript lets go on before
/// that function's end.
has_waited: bool = false,
is_overdue: bool = false,
/// The promises that open functions wait for, the innermost last.
awaited: std.ArrayList(*Promise) = .empty,
phase: enum { parsing, interactive, complete, frames } = .parsing,
microtasks: std.Deque(Microtask) = .empty,
tasks: std.Deque(Task) = .empty,
timers: std.ArrayList(Timer) = .empty,
frame_callbacks: std.ArrayList(Value) = .empty,
listeners: std.ArrayList(Listener) = .empty,
/// The handler that `onload` of the window or of the body names.
onload: ?Task = null,
/// The handlers of the elements that load something, in the page's order.
element_handlers: std.ArrayList(*const Source) = .empty,
/// The pictures that load once the page is read, or once it was, whose
/// `picture_handlers` then run.
loading: std.ArrayList(Dom.Index) = .empty,
picture_handlers: std.hash_map.Auto(Dom.Index, Value) = .empty,
fonts_ready: *Promise,
now: u32 = 0,
frames: u32 = 0,
/// How many frames were drawn since the test stopped waiting.
still_frames: u32 = 0,
/// What takes the checks of a page that asks what values mean, or null for a
/// page that draws.
checks: ?*Checks = null,

pub const Error = Allocator.Error || Io.Cancelable || error{ Unread, Finished, Thrown };

/// The page at one of the times that a browser lays it out or draws it.
pub const Stage = struct {
    document: Document,
    /// What scrolls once it is laid out, in order.
    scrolls: std.ArrayList(Scroll) = .empty,
    /// The selector of each `checkLayout` that then compares positions.
    checks: std.ArrayList([]const u8) = .empty,
    /// The time on the harness's clock, in milliseconds.
    time: u32,
};

pub const Scroll = struct {
    /// The element whose content scrolls, the root for the window, or the one
    /// that comes into view.
    node: Dom.Index,
    /// The offset on each axis, or null where it stays.
    x: ?f32 = null,
    y: ?f32 = null,
    /// Whether they add to the offset it has.
    is_relative: bool = false,
    /// Where the element goes in each box around it that scrolls, or null for a
    /// scroll of its own content.
    into_view: ?IntoView = null,
    /// The time on the harness's clock, in milliseconds.
    time: u32 = 0,
};

/// Where `scrollIntoView` puts an element (CSSOM View
/// §dictdef-scrollintoviewoptions).
pub const IntoView = struct {
    block: Place = .start,
    @"inline": Place = .nearest,

    pub const Place = enum { start, center, end, nearest };
};

pub const Result = union(enum) {
    /// The page at each stage, the finished one last, and when the last
    /// picture is due. The caller frees each document with `gpa`, and the rest
    /// is the arena's.
    finished: struct { stages: []const Stage, end_time: u32 },
    /// What in the scripts is not known.
    unread: []const u8,
};

/// A script of the page, or a handler that an attribute holds.
const Source = struct {
    syntax: Syntax,
    /// When it runs: at its place in the page, when the page has loaded, or
    /// when its element has.
    kind: enum { script, page_handler, element_handler },
    /// How many nodes the parser has read when it comes to the script.
    parsed_len: Dom.Index,
};

/// A modal dialog, and the element that had the focus before it, which takes it
/// again once the dialog closes (HTML §4.11.4).
pub const Dialog = struct { node: Dom.Index, focus_before: ?Dom.Index };

pub const Value = union(enum) {
    undefined,
    null,
    boolean: bool,
    number: f64,
    string: []const u8,
    /// A number that only a layout or a clock gives, or something of them.
    unknown,
    /// What an element computes for a property, which is as little known.
    own: *const Own,
    node: Dom.Index,
    nodes: *const members.Nodes,
    array: *std.ArrayList(Value),
    object: *std.array_hash_map.String(Value),
    closure: *const Closure,
    native: Native,
    resolver: *Promise,
    /// A function that resolves the promise a frame after its call.
    next_frame: *Promise,
    promise: *Promise,
    /// The `style` and the `classList` of an element.
    style: Dom.Index,
    classes: Dom.Index,
    /// What `getComputedStyle` returns for an element.
    computed: Dom.Index,
    document,
    window,
    fonts,
    /// The globals `Promise`, `Array`, `Error`, `Image`, `Object`, `Number`,
    /// `String` and `Math`.
    promises,
    arrays,
    errors,
    images,
    objects,
    numbers,
    strings,
    math,
    /// A function that records what a page checks.
    check: Checks.Function,

    pub const Own = struct { node: Dom.Index, property: []const u8 };

    pub fn isUnknown(value: Value) bool {
        return value == .unknown or value == .own;
    }
};

pub const Closure = struct {
    function: *const Syntax.Function,
    scope: *Scope,
};

/// The functions of a window and of the scripts that the tests share.
pub const Native = enum {
    add_event_listener,
    check_layout,
    check_layout_for_anchor_pos,
    end_test,
    get_computed_style,
    /// A method that a script takes from its object, which only a condition
    /// or a comparison may read.
    method,
    parse_float,
    parse_int,
    request_animation_frame,
    scroll_window,
    scroll_window_by,
    set_timeout,
    set_up_test,
    take_screenshot,
    take_screenshot_delayed,
    wait_for_at_least_one_frame,
    wait_for_next_frame,
};

const window_functions = std.StaticStringMap(Native).initComptime(.{
    .{ "addEventListener", .add_event_listener },
    .{ "getComputedStyle", .get_computed_style },
    .{ "parseFloat", .parse_float },
    .{ "parseInt", .parse_int },
    .{ "requestAnimationFrame", .request_animation_frame },
    .{ "scroll", .scroll_window },
    .{ "scrollBy", .scroll_window_by },
    .{ "scrollTo", .scroll_window },
    .{ "setTimeout", .set_timeout },
});

/// The scripts of the tests' own whose functions are known here, and what each
/// defines. Any other is read as the page's own are.
const shared_files = std.StaticStringMap([]const struct { []const u8, Native }).initComptime(.{
    .{ "common/reftest-wait.js", &.{ .{ "takeScreenshot", .take_screenshot }, .{ "takeScreenshotDelayed", .take_screenshot_delayed } } },
    .{ "common/rendering-utils.js", &.{.{ "waitForAtLeastOneFrame", .wait_for_at_least_one_frame }} },
    .{ "resources/testharness.js", &.{ .{ "done", .end_test }, .{ "setup", .set_up_test } } },
    .{ "resources/testharnessreport.js", &.{} },
    .{ "resources/check-layout-th.js", &.{.{ "checkLayout", .check_layout }} },
    .{ "css/css-anchor-position/support/test-common.js", &.{ .{ "checkLayoutForAnchorPos", .check_layout_for_anchor_pos }, .{ "waitUntilNextAnimationFrame", .wait_for_next_frame } } },
});

/// The names of a window that an element's id does not stand for, since the
/// window has them itself (HTML §7.2.2.3).
const window_names = std.StaticStringMap(void).initComptime(.{
    .{"blur"},   .{"close"},       .{"closed"},     .{"event"},   .{"external"},  .{"find"},   .{"focus"},     .{"frames"}, .{"history"},
    .{"length"}, .{"location"},    .{"menubar"},    .{"name"},    .{"navigator"}, .{"open"},   .{"opener"},    .{"origin"}, .{"parent"},
    .{"print"},  .{"screen"},      .{"scrollbars"}, .{"scrollX"}, .{"scrollY"},   .{"status"}, .{"statusbar"}, .{"stop"},   .{"toolbar"},
    .{"top"},    .{"performance"}, .{"caches"},     .{"crypto"},  .{"Map"},       .{"Set"},    .{"Date"},      .{"Range"},  .{"Text"},
    .{"Image"},  .{"Option"},
});

const Scope = struct {
    parent: ?*Scope,
    /// Whether a `var` is one of its variables.
    is_function: bool = false,
    variables: std.array_hash_map.String(*Value) = .empty,
};

pub const Promise = struct {
    /// What it settled with, or null before that.
    value: ?Value = null,
    /// Whether it follows another promise, after which nothing settles it.
    is_locked: bool = false,
    reactions: std.ArrayList(Reaction) = .empty,

    /// What becomes of a promise's value.
    const Reaction = union(enum) {
        /// It settles another promise.
        pass: *Promise,
        /// It is given to a function, whose value settles another promise.
        call: struct { callee: Value, has_argument: bool, next: *Promise },
        /// It is one of those that `Promise.all` gathers.
        gather: struct { gathering: *Gathering, index: usize },
    };

    const Gathering = struct { values: *std.ArrayList(Value), missing: usize, next: *Promise };
};

const Microtask = struct { reaction: Promise.Reaction, value: Value };

const Task = union(enum) {
    call: struct { callee: Value, argument: Value },
    handler: *const Source,
    /// The picture of an element has loaded.
    loaded: Dom.Index,
    draw,
};

const Timer = struct { time: u32, callee: Value };

const Listener = struct { event: Event, callee: Value };

const Event = enum { ready, load, rendered };

const events = std.StaticStringMap(Event).initComptime(.{ .{ "DOMContentLoaded", .ready }, .{ "load", .load }, .{ "TestRendered", .rendered } });

const frame_time = 16;

/// How long a test may wait on the harness's clock.
const max_time = 30_000;

/// How many times a test may lay its page out.
const max_stages = 200;

/// How deep calls may nest.
const max_depth = 60;

/// Runs the scripts of `document`, the page at `path` of `root`, or returns
/// null where it has none.
pub fn run(gpa: Allocator, arena: Allocator, io: Io, root: Io.Dir, path: []const u8, document: *const Document) (Allocator.Error || Io.Cancelable)!?Result {
    const fonts_ready = try arena.create(Promise);
    fonts_ready.* = .{};
    var script: Script = .{ .arena = arena, .gpa = gpa, .io = io, .root = root, .path = path, .dom = try .init(arena, document), .fonts_ready = fonts_ready };
    errdefer script.freeStages();
    script.runAll(document) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Canceled => return error.Canceled,
        error.Unread => {
            script.freeStages();
            return .{ .unread = script.why };
        },
        error.Finished => return .{ .finished = .{ .stages = script.stages.items, .end_time = script.now } },
        error.Thrown => unreachable, // `turn` keeps it.
    };
    return null;
}

/// Runs the scripts of `document` for what they check, which `checks` takes, and
/// returns what in them is not known, or null. All of it lives in `arena`.
pub fn runChecks(gpa: Allocator, arena: Allocator, io: Io, root: Io.Dir, path: []const u8, document: *const Document, checks: *Checks) (Allocator.Error || Io.Cancelable)!?[]const u8 {
    const fonts_ready = try arena.create(Promise);
    fonts_ready.* = .{};
    var script: Script = .{ .arena = arena, .gpa = gpa, .io = io, .root = root, .path = path, .dom = try .init(arena, document), .fonts_ready = fonts_ready, .checks = checks };
    defer script.freeStages();
    script.runAll(document) catch |err| return switch (err) {
        error.Unread => script.why,
        error.Finished => null,
        error.Thrown => unreachable, // `turn` keeps it.
        else => |e| e,
    };
    return "no script";
}

fn freeStages(script: *Script) void {
    for (script.stages.items) |*stage| stage.document.deinit(script.gpa);
}

/// Returns only where the page has no script.
fn runAll(script: *Script, document: *const Document) Error!void {
    try script.gather(document);
    if (script.sources.items.len == 0) return;
    // What a page of checks never comes to takes none of them away.
    if (script.checks == null) try script.check(document);
    script.dom.parsed_len = 0;
    while (true) try script.turn();
}

pub fn fail(script: *Script, comptime fmt: []const u8, args: anytype) Error {
    script.why = try script.arena.print(fmt, args);
    return error.Unread;
}

/// Reads every script of `document`.
fn gather(script: *Script, document: *const Document) Error!void {
    var node: Document.Index = 0;
    while (node < document.len()) : (node += 1) {
        if (document.kind(node) != .element) continue;
        if (document.isHtml(node, "template") and document.attribute(node, "shadowrootmode") == null) {
            node = document.end(node) - 1;
            continue;
        }
        for (document.attributesOf(node)) |attribute| {
            const name = attribute.name.of(document.bytes);
            if (!isHandler(name) or !runsAlone(name, document.attribute(node, "autofocus") != null)) continue;
            const text = attribute.value.of(document.bytes);
            if (!std.ascii.eqlIgnoreCase(name, "onload")) return script.fail("{s}", .{name});
            if (node == 0 or document.isHtml(node, "body")) {
                try script.addSource(text, .page_handler, node + 1);
            } else if (document.isHtml(node, "link") or document.isHtml(node, "style") or document.isHtml(node, "img")) {
                try script.addSource(text, .element_handler, node + 1);
            } else return script.fail("onload of {s}", .{document.name(node)});
        }
        if (!document.isHtml(node, "script")) continue;
        for ([_][]const u8{ "type", "language" }) |attribute| if (document.attribute(node, attribute)) |kind| {
            if (!isJavaScript(kind)) return script.fail("script of type {s}", .{kind});
        };
        var source: std.ArrayList(u8) = .empty;
        if (document.attribute(node, "src")) |src| {
            const base = Io.Dir.path.dirnamePosix(script.path) orelse "";
            const file = if (std.mem.cutPrefix(u8, src, "/")) |rooted| rooted else try Io.Dir.path.resolveAllocPosix(script.arena, &.{ base, src });
            if (shared_files.get(file)) |functions| {
                for (functions) |function| try script.declare(&script.globals, function[0], .{ .native = function[1] });
                continue;
            }
            if (script.checks != null and Checks.provides(file)) continue;
            const text = script.root.readFileAlloc(script.io, file, script.arena, .limited(1 << 20)) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Canceled => return error.Canceled,
                else => return script.fail("{s}", .{file}),
            };
            try script.addSource(text, .script, document.end(node));
            continue;
        }
        var children = document.children(node);
        while (children.next()) |child| if (document.kind(child) == .text) try source.appendSlice(script.arena, document.text(child));
        try script.addSource(source.items, .script, document.end(node));
    }
}

/// Whether an attribute named `name` holds a script (HTML §8.1.8.2).
pub fn isHandler(name: []const u8) bool {
    if (name.len < 5 or !std.ascii.startsWithIgnoreCase(name, "on")) return false;
    return for (name) |c| {
        if (!std.ascii.isAlphabetic(c)) break false;
    } else true;
}

/// Whether the handler `name` may run in a page that no one touches, as every
/// one may but those of a pointer, a key, a drop and a form. `takes_focus`
/// says that its element does by itself.
pub fn runsAlone(name: []const u8, takes_focus: bool) bool {
    const waiting = std.StaticStringMapWithEql(void, std.static_string_map.eqlAsciiIgnoreCase).initComptime(.{
        .{"onclick"},     .{"ondblclick"}, .{"onauxclick"},   .{"oncontextmenu"}, .{"onmousedown"}, .{"onmouseup"},   .{"onmousemove"},
        .{"onmouseover"}, .{"onmouseout"}, .{"onmouseenter"}, .{"onmouseleave"},  .{"onwheel"},     .{"onkeydown"},   .{"onkeyup"},
        .{"onkeypress"},  .{"ondrag"},     .{"ondragstart"},  .{"ondragend"},     .{"ondragenter"}, .{"ondragleave"}, .{"ondragover"},
        .{"ondrop"},      .{"onchange"},   .{"oninput"},      .{"onsubmit"},      .{"onreset"},     .{"onselect"},    .{"oncopy"},
        .{"oncut"},       .{"onpaste"},
    });
    if (waiting.has(name)) return false;
    return takes_focus or !(std.ascii.eqlIgnoreCase(name, "onfocus") or std.ascii.eqlIgnoreCase(name, "onblur"));
}

fn isJavaScript(kind: []const u8) bool {
    const trimmed = std.mem.trim(u8, kind, " \t\n\r");
    for ([_][]const u8{ "", "text/javascript", "application/javascript", "text/ecmascript", "application/ecmascript", "javascript" }) |known| if (std.ascii.eqlIgnoreCase(trimmed, known)) return true;
    return false;
}

fn addSource(script: *Script, text: []const u8, kind: @FieldType(Source, "kind"), parsed_len: Dom.Index) Error!void {
    switch (try Syntax.parse(script.arena, text)) {
        .syntax => |syntax| try script.sources.append(script.arena, .{ .syntax = syntax, .kind = kind, .parsed_len = parsed_len }),
        .unread => |line| return script.fail("{s}", .{line[0..@min(line.len, 60)]}),
    }
}

/// Checks that every name and every member in the scripts is known, also where
/// the page never comes to it.
fn check(script: *Script, document: *const Document) Error!void {
    var known: std.array_hash_map.String(void) = .empty;
    var fields: std.array_hash_map.String(void) = .empty;
    for (script.globals.variables.keys()) |name| try known.put(script.arena, name, {});
    for (script.sources.items) |*source| {
        for (source.syntax.declared) |name| try known.put(script.arena, name, {});
        for (source.syntax.fields) |name| try fields.put(script.arena, name, {});
    }
    for (0..document.len()) |i| {
        const id = document.attribute(@intCast(i), "id") orelse continue;
        if (!window_names.has(id)) try known.put(script.arena, id, {});
    }
    for (script.sources.items) |*source| {
        for (source.syntax.names) |name| {
            if (!known.contains(name) and globalOf(name) == null) return script.fail("{s}", .{name});
        }
        for (source.syntax.members) |name| {
            if (!members.isKnown(name) and !builtins.isKnown(name) and !fields.contains(name) and globalOf(name) == null) return script.fail(".{s}", .{name});
        }
    }
}

/// What the window itself has under `name`, or null.
fn globalOf(name: []const u8) ?Value {
    if (window_functions.get(name)) |native| return .{ .native = native };
    const known = std.StaticStringMap(Value).initComptime(.{
        .{ "window", Value.window },                           .{ "self", Value.window },                        .{ "globalThis", Value.window },
        .{ "document", Value.document },                       .{ "Promise", Value.promises },                   .{ "Array", Value.arrays },
        .{ "Object", Value.objects },                          .{ "Number", Value.numbers },                     .{ "String", Value.strings },
        .{ "Error", Value.errors },                            .{ "Image", Value.images },                       .{ "Math", Value.math },
        .{ "Infinity", Value{ .number = std.math.inf(f64) } }, .{ "NaN", Value{ .number = std.math.nan(f64) } }, .{ "innerWidth", Value{ .number = 800 } },
        .{ "innerHeight", Value{ .number = 600 } },            .{ "devicePixelRatio", Value{ .number = 1 } },
    });
    return known.get(name);
}

/// Does the next thing the page waits for: a microtask, a task, a script that
/// the parser comes to, or a frame. Returns `error.Finished` once the test is
/// drawn.
fn turn(script: *Script) Error!void {
    script.takeTurn() catch |err| switch (err) {
        error.Thrown => return script.fail("an error that nothing catches", .{}),
        else => |e| return e,
    };
}

fn takeTurn(script: *Script) Error!void {
    if (script.microtasks.popFront()) |microtask| {
        try script.react(microtask);
    } else if (script.tasks.popFront()) |task| {
        try script.perform(task);
    } else switch (script.phase) {
        .parsing => try script.parseOn(),
        .interactive => {
            script.phase = .complete;
            try script.announce(.load);
            if (script.onload) |task| try script.tasks.pushBack(script.arena, task);
        },
        .complete => {
            script.phase = .frames;
            try script.settle(script.fonts_ready, .fonts);
        },
        .frames => return script.startFrame(),
    }
    script.is_overdue = false;
}

fn parseOn(script: *Script) Error!void {
    if (script.next_source == script.sources.items.len) {
        script.phase = .interactive;
        script.dom.parsed_len = script.dom.source_len;
        script.change();
        try script.endStage();
        try script.announce(.ready);
        for (script.element_handlers.items) |handler| try script.tasks.pushBack(script.arena, .{ .handler = handler });
        for (script.loading.items) |node| try script.tasks.pushBack(script.arena, .{ .loaded = node });
        return;
    }
    const source = &script.sources.items[script.next_source];
    script.next_source += 1;
    script.dom.parsed_len = source.parsed_len;
    script.change();
    switch (source.kind) {
        .script => _ = try script.runStatements(&script.globals, source.syntax.statements),
        .page_handler => script.onload = .{ .handler = source },
        .element_handler => try script.element_handlers.append(script.arena, source),
    }
}

fn announce(script: *Script, event: Event) Allocator.Error!void {
    for (script.listeners.items) |listener| {
        if (listener.event == event) try script.tasks.pushBack(script.arena, .{ .call = .{ .callee = listener.callee, .argument = .undefined } });
    }
}

fn perform(script: *Script, task: Task) Error!void {
    switch (task) {
        .call => |call| _ = try script.callValue(call.callee, &.{call.argument}),
        .handler => |source| {
            const scope = try script.open(&script.globals, true);
            _ = try script.runStatements(scope, source.syntax.statements);
        },
        .loaded => |node| {
            _ = script.loading.orderedRemove(std.mem.findScalar(Dom.Index, script.loading.items, node).?);
            const callee = script.picture_handlers.get(node) orelse return;
            try script.expectPicture(node);
            _ = try script.callValue(callee, &.{.undefined});
        },
        .draw => {
            try script.endStage();
            script.still_frames = if (try script.isWaiting()) 0 else script.still_frames + 1;
            // As wptrunner, which takes its picture two frames later.
            if (script.still_frames == 2) return error.Finished;
        },
    }
}

/// Starts the next frame: its timers, its callbacks and its drawing.
fn startFrame(script: *Script) Error!void {
    script.frames += 1;
    script.now += frame_time;
    if (script.frames > 2 and script.frame_callbacks.items.len == 0 and try script.isWaiting()) {
        // Nothing happens before the first timer.
        var first: u32 = std.math.maxInt(u32);
        for (script.timers.items) |timer| first = @min(first, timer.time);
        if (first == std.math.maxInt(u32)) return script.fail("nothing ends reftest-wait", .{});
        script.now = @max(script.now, first);
    }
    if (script.now > max_time) return script.fail("waits past {d} ms", .{max_time});
    if (script.frames == 2) try script.announce(.rendered);
    while (script.dueTimer()) |i| {
        const timer = script.timers.orderedRemove(i);
        try script.tasks.pushBack(script.arena, .{ .call = .{ .callee = timer.callee, .argument = .undefined } });
    }
    for (script.frame_callbacks.items) |callee| try script.tasks.pushBack(script.arena, .{ .call = .{ .callee = callee, .argument = .unknown } });
    script.frame_callbacks.clearRetainingCapacity();
    try script.tasks.pushBack(script.arena, .draw);
}

/// The timer that is due and was to run first, or null.
fn dueTimer(script: *const Script) ?usize {
    var found: ?usize = null;
    for (script.timers.items, 0..) |timer, i| {
        if (timer.time <= script.now and (found == null or timer.time < script.timers.items[found.?].time)) found = i;
    }
    return found;
}

fn isWaiting(script: *Script) Error!bool {
    const root = script.dom.root orelse return false;
    var classes = std.mem.tokenizeAny(u8, script.dom.attribute(root, "class") orelse return false, " \t\n\r\x0c");
    while (classes.next()) |class| if (std.mem.eql(u8, class, "reftest-wait")) return true;
    return false;
}

/// Notes that the page is no longer what the last stage or a selector saw.
pub fn change(script: *Script) void {
    script.is_changed = true;
    script.snapshot = null;
}

/// The page as it is now, which each node names by its `origin`.
pub fn current(script: *Script) Error!*const Document {
    if (script.snapshot == null) {
        const root = script.dom.root orelse return script.fail("a page with no root", .{});
        script.snapshot = script.dom.document(script.arena, root) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.NoElement => return script.fail("a page with no root", .{}),
        };
    }
    return &script.snapshot.?;
}

/// Lays the page out as it is now.
pub fn endStage(script: *Script) Error!void {
    if (!script.is_changed) return;
    script.is_changed = false;
    const now = try script.current();
    if (script.stages.items.len != 0 and script.stages.items[script.stages.items.len - 1].document.eql(now)) return;
    if (script.stages.items.len == max_stages) return script.fail("more than {d} layouts", .{max_stages});
    try script.stages.ensureUnusedCapacity(script.arena, 1);
    const root = script.dom.root.?;
    const document = script.dom.document(script.gpa, root) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.NoElement => unreachable,
    };
    script.stages.appendAssumeCapacity(.{ .document = document, .time = script.now });
}

/// Scrolls an element or the window once the page is laid out as it is now.
pub fn scroll(script: *Script, wanted: Scroll) Error!void {
    // Whether the body scrolls by itself only a layout says.
    if (wanted.into_view == null and script.dom.isHtml(wanted.node, "body")) return script.fail("scrolls the body", .{});
    if (!script.dom.isInPage(wanted.node)) return;
    if (script.dom.mentions("scroll-behavior")) return script.fail("a scroll that may take time", .{});
    try script.endStage();
    const stage = &script.stages.items[script.stages.items.len - 1];
    if (stage.checks.items.len != 0) return script.fail("scrolls what it has compared", .{});
    var timed = wanted;
    timed.time = script.now;
    try stage.scrolls.append(script.arena, timed);
}

/// Compares the positions of what `selector` picks once the page is laid out as
/// it is now.
fn checkLayout(script: *Script, arguments: []const Value) Error!void {
    const selector = argumentAt(arguments, 0);
    if (selector != .string) return script.fail("checkLayout({t})", .{selector});
    try script.endStage();
    try script.stages.items[script.stages.items.len - 1].checks.append(script.arena, try script.arena.dupe(u8, selector.string));
}

// Promises.

pub fn makePromise(script: *Script) Allocator.Error!*Promise {
    const promise = try script.arena.create(Promise);
    promise.* = .{};
    return promise;
}

/// Settles `promise` with `value`, or has it follow `value` where that is a
/// promise. A promise settles once.
pub fn resolve(script: *Script, promise: *Promise, value: Value) Error!void {
    if (promise.value != null or promise.is_locked) return;
    promise.is_locked = true;
    if (value == .promise) return script.follow(value.promise, .{ .pass = promise });
    try script.settle(promise, value);
}

fn settle(script: *Script, promise: *Promise, value: Value) Error!void {
    promise.is_locked = true;
    promise.value = value;
    for (promise.reactions.items) |reaction| try script.microtasks.pushBack(script.arena, .{ .reaction = reaction, .value = value });
    promise.reactions.clearRetainingCapacity();
}

fn follow(script: *Script, promise: *Promise, reaction: Promise.Reaction) Allocator.Error!void {
    if (promise.value) |value| return script.microtasks.pushBack(script.arena, .{ .reaction = reaction, .value = value });
    try promise.reactions.append(script.arena, reaction);
}

fn react(script: *Script, microtask: Microtask) Error!void {
    switch (microtask.reaction) {
        .pass => |next| try script.settle(next, microtask.value),
        .call => |call| {
            const arguments: []const Value = if (call.has_argument) &.{microtask.value} else &.{};
            const value = try script.callValue(call.callee, arguments);
            try script.resolve(call.next, if (call.has_argument) value else microtask.value);
        },
        .gather => |gathered| {
            const gathering = gathered.gathering;
            gathering.values.items[gathered.index] = microtask.value;
            gathering.missing -= 1;
            if (gathering.missing == 0) try script.settle(gathering.next, .{ .array = gathering.values });
        },
    }
}

/// Runs what the page waits for until `value`, a promise, settles, and
/// returns what with.
fn wait(script: *Script, value: Value) Error!Value {
    script.is_overdue = false;
    const promise = if (value == .promise) value.promise else promise: {
        const made = try script.makePromise();
        try script.settle(made, value);
        break :promise made;
    };
    // The function goes on after what was to run before it.
    const own = try script.makePromise();
    try script.follow(promise, .{ .pass = own });
    try script.awaited.append(script.arena, own);
    defer _ = script.awaited.pop();
    while (own.value == null) {
        try script.turn();
        // A function that waits inside another ends first here.
        for (script.awaited.items[0 .. script.awaited.items.len - 1]) |outer| {
            if (outer.value != null and own.value == null) return script.fail("two functions that wait at once", .{});
        }
    }
    script.has_waited = true;
    return own.value.?;
}

fn callPromise(script: *Script, promise: *Promise, name: []const u8, arguments: []const Value) Error!Value {
    const next = try script.makePromise();
    if (std.mem.eql(u8, name, "then") and arguments.len == 1) {
        try script.follow(promise, .{ .call = .{ .callee = arguments[0], .has_argument = true, .next = next } });
    } else if (std.mem.eql(u8, name, "finally") and arguments.len == 1) {
        try script.follow(promise, .{ .call = .{ .callee = arguments[0], .has_argument = false, .next = next } });
    } else if (std.mem.eql(u8, name, "catch")) {
        // Nothing here rejects a promise.
        try script.follow(promise, .{ .pass = next });
    } else return script.fail("promise.{s}", .{name});
    return .{ .promise = next };
}

fn callPromises(script: *Script, name: []const u8, arguments: []const Value) Error!Value {
    const next = try script.makePromise();
    if (std.mem.eql(u8, name, "resolve")) {
        try script.resolve(next, argumentAt(arguments, 0));
    } else if (std.mem.eql(u8, name, "all") and argumentAt(arguments, 0) == .array) {
        const values = arguments[0].array;
        const gathering = try script.arena.create(Promise.Gathering);
        gathering.* = .{ .values = try script.makeArray(values.items), .missing = values.items.len, .next = next };
        if (values.items.len == 0) try script.settle(next, .{ .array = gathering.values });
        for (values.items, 0..) |value, index| {
            const reaction: Promise.Reaction = .{ .gather = .{ .gathering = gathering, .index = index } };
            if (value == .promise) try script.follow(value.promise, reaction) else try script.microtasks.pushBack(script.arena, .{ .reaction = reaction, .value = value });
        }
    } else return script.fail("Promise.{s}", .{name});
    return .{ .promise = next };
}

// Values.

pub fn makeArray(script: *Script, values: []const Value) Allocator.Error!*std.ArrayList(Value) {
    const array = try script.arena.create(std.ArrayList(Value));
    array.* = .empty;
    try array.appendSlice(script.arena, values);
    return array;
}

pub fn argumentAt(arguments: []const Value, i: usize) Value {
    return if (i < arguments.len) arguments[i] else .undefined;
}

pub fn isTrue(script: *Script, value: Value) Error!bool {
    return switch (value) {
        .undefined, .null => false,
        .boolean => |boolean| boolean,
        .number => |number| number != 0 and !std.math.isNan(number),
        .string => |string| string.len != 0,
        .unknown, .own, .computed => script.fail("a condition on a layout", .{}),
        else => true,
    };
}

/// `value` as a text, as JavaScript writes it.
pub fn textOf(script: *Script, value: Value) Error![]const u8 {
    return switch (value) {
        .string => |string| string,
        .number => |number| {
            if (!std.math.isFinite(number) or @abs(number) >= 1e21 or (number != 0 and @abs(number) < 1e-6)) return script.fail("the number {d}", .{number});
            return if (number == 0) "0" else script.arena.print("{d}", .{number});
        },
        .boolean => |boolean| if (boolean) "true" else "false",
        .null => "null",
        .undefined => "undefined",
        .array => |array| {
            // A list may hold itself.
            if (script.depth == max_depth) return script.fail("lists that nest too deep", .{});
            script.depth += 1;
            defer script.depth -= 1;
            return builtins.join(script, array.items, ",");
        },
        .unknown, .own, .computed => script.fail("a text of a layout", .{}),
        else => script.fail("a text of {t}", .{value}),
    };
}

fn typeOf(script: *Script, value: Value) Error![]const u8 {
    return switch (value) {
        .undefined => "undefined",
        .boolean => "boolean",
        .number => "number",
        .string => "string",
        .closure, .native, .resolver, .next_frame, .promises, .arrays, .errors, .images, .objects, .numbers, .strings, .check => "function",
        .null, .node, .nodes, .array, .object, .promise, .style, .classes, .computed, .document, .window, .fonts, .math => "object",
        .unknown, .own => script.fail("typeof of a layout", .{}),
    };
}

pub fn numberOf(script: *Script, value: Value) Error!f64 {
    return switch (value) {
        .number => |number| number,
        .boolean => |boolean| @intFromBool(boolean),
        .null => 0,
        .string => |string| number: {
            const trimmed = std.mem.trim(u8, string, " \t\n\r");
            // Words of Zig's, such as `inf`, are no number here.
            if (std.mem.findNone(u8, trimmed, "0123456789+-.eE") != null) return script.fail("the number {s}", .{string});
            break :number std.fmt.parseFloat(f64, trimmed) catch script.fail("the number {s}", .{string});
        },
        .unknown, .own, .computed => script.fail("a number of a layout", .{}),
        else => script.fail("a number of {t}", .{value}),
    };
}

/// Whether `a === b`, or `a == b` where that turns neither into another kind.
pub fn isSame(script: *Script, a: Value, b: Value, is_strict: bool) Error!bool {
    if (a.isUnknown() or b.isUnknown()) return script.fail("a comparison with a layout", .{});
    if (std.meta.activeTag(a) != std.meta.activeTag(b)) {
        if (is_strict) return false;
        const is_a_missing = a == .null or a == .undefined;
        const is_b_missing = b == .null or b == .undefined;
        return if (is_a_missing or is_b_missing) is_a_missing and is_b_missing else script.fail("{t} == {t}", .{ a, b });
    }
    return switch (a) {
        .boolean => |boolean| boolean == b.boolean,
        .number => |number| number == b.number,
        .string => |string| std.mem.eql(u8, string, b.string),
        .node => |node| node == b.node,
        .array => |array| array == b.array,
        .object => |object| object == b.object,
        .closure => |closure| closure == b.closure,
        .undefined, .null, .document, .window => true,
        else => script.fail("{t} == {t}", .{ a, b }),
    };
}

fn combine(script: *Script, operator: Syntax.Operator, a: Value, b: Value) Error!Value {
    if (a.isUnknown() or b.isUnknown()) return .unknown;
    switch (operator) {
        .@"and", .@"or" => unreachable, // `evaluateBinary` keeps those.
        .equal, .like => return .{ .boolean = try script.isSame(a, b, operator == .equal) },
        .unequal, .unlike => return .{ .boolean = !try script.isSame(a, b, operator == .unequal) },
        .add => if (a == .string or b == .string) {
            return .{ .string = try std.mem.concat(script.arena, u8, &.{ try script.textOf(a), try script.textOf(b) }) };
        },
        .less, .greater, .at_most, .at_least => if (a == .string and b == .string) return script.fail("two texts in order", .{}),
        .in => return if (b == .object) .{ .boolean = b.object.contains(try script.textOf(a)) } else script.fail("in {t}", .{b}),
        .subtract, .multiply, .divide, .remainder => {},
    }
    const left = try script.numberOf(a);
    const right = try script.numberOf(b);
    return switch (operator) {
        .add => .{ .number = left + right },
        .subtract => .{ .number = left - right },
        .multiply => .{ .number = left * right },
        .divide => .{ .number = left / right },
        .remainder => .{ .number = if (right == 0) std.math.nan(f64) else @rem(left, right) },
        .less => .{ .boolean = left < right },
        .greater => .{ .boolean = left > right },
        .at_most => .{ .boolean = left <= right },
        .at_least => .{ .boolean = left >= right },
        .equal, .unequal, .like, .unlike, .in, .@"and", .@"or" => unreachable,
    };
}

// Expressions.

fn evaluate(script: *Script, scope: *Scope, expression: Syntax.Expression) Error!Value {
    if (script.fuel == 0) return script.fail("a script that does not end", .{});
    script.fuel -= 1;
    switch (expression) {
        .undefined => return .undefined,
        .null => return .null,
        .boolean => |boolean| return .{ .boolean = boolean },
        .number => |number| return .{ .number = number },
        .string => |string| return .{ .string = string },
        .template => |parts| {
            var out: std.ArrayList(u8) = .empty;
            for (parts) |part| {
                const value = try script.evaluate(scope, part);
                if (value.isUnknown()) return .unknown;
                try out.appendSlice(script.arena, try script.textOf(value));
            }
            return .{ .string = out.items };
        },
        .name => |name| return script.lookup(scope, name),
        .member => |member| return script.get(try script.evaluate(scope, member.object), member.name),
        .index => |index| return script.getAt(try script.evaluate(scope, index.object), try script.evaluate(scope, index.at)),
        .call => |call| return script.evaluateCall(scope, call),
        .new => |call| {
            const maker = try script.evaluate(scope, call.callee);
            if (maker == .errors or maker == .images) {
                const arguments = try script.evaluateList(scope, call.arguments);
                return if (maker == .errors) script.makeError(arguments.items) else members.makePicture(script, arguments.items);
            }
            if (maker != .promises) return script.fail("new", .{});
            const promise = try script.makePromise();
            if (call.arguments.len != 1) return script.fail("new Promise", .{});
            _ = try script.callValue(try script.evaluate(scope, call.arguments[0]), &.{.{ .resolver = promise }});
            return .{ .promise = promise };
        },
        .assign => |assign| {
            const target = try script.targetOf(scope, assign.target);
            const before: Value = if (assign.operator == null) .undefined else try script.read(scope, target);
            var value = try script.evaluate(scope, assign.value);
            if (assign.operator) |operator| value = try script.combine(operator, before, value);
            try script.write(scope, target, value);
            return value;
        },
        .step => |step| {
            const target = try script.targetOf(scope, step.target);
            const before = try script.read(scope, target);
            const after = try script.combine(.add, if (before.isUnknown()) .unknown else .{ .number = try script.numberOf(before) }, .{ .number = step.by });
            try script.write(scope, target, after);
            return if (step.is_prefix) after else before;
        },
        .binary => |binary| {
            const left = try script.evaluate(scope, binary.left);
            switch (binary.operator) {
                .@"and" => return if (try script.isTrue(left)) script.evaluate(scope, binary.right) else left,
                .@"or" => return if (try script.isTrue(left)) left else script.evaluate(scope, binary.right),
                else => return script.combine(binary.operator, left, try script.evaluate(scope, binary.right)),
            }
        },
        .not => |operand| return .{ .boolean = !try script.isTrue(try script.evaluate(scope, operand.*)) },
        .minus => |operand| {
            const value = try script.evaluate(scope, operand.*);
            return if (value.isUnknown()) .unknown else .{ .number = -try script.numberOf(value) };
        },
        .type_of => |operand| return .{ .string = try script.typeOf(try script.evaluate(scope, operand.*)) },
        .void => |operand| {
            _ = try script.evaluate(scope, operand.*);
            return .undefined;
        },
        .spread => unreachable, // `evaluateList` keeps those.
        .await => |operand| return script.wait(try script.evaluate(scope, operand.*)),
        .condition => |condition| return script.evaluate(scope, if (try script.isTrue(try script.evaluate(scope, condition.condition))) condition.then else condition.otherwise),
        .array => |items| {
            const array = try script.makeArray(&.{});
            array.* = try script.evaluateList(scope, items);
            return .{ .array = array };
        },
        .object => |fields| {
            const object = try script.makeObject();
            for (fields) |field| switch (field) {
                .named => |named| try object.put(script.arena, try script.nameOf(scope, named.key), try script.evaluate(scope, named.value)),
                .spread => |expression_spread| try script.spreadInto(object, try script.evaluate(scope, expression_spread)),
            };
            return .{ .object = object };
        },
        .function => |function| return script.close(scope, function),
    }
}

fn makeError(script: *Script, arguments: []const Value) Error!Value {
    const object = try script.makeObject();
    try object.put(script.arena, "name", .{ .string = "Error" });
    try object.put(script.arena, "message", .{ .string = if (arguments.len == 0) "" else try script.textOf(arguments[0]) });
    return .{ .object = object };
}

pub fn makeObject(script: *Script) Allocator.Error!*std.array_hash_map.String(Value) {
    const object = try script.arena.create(std.array_hash_map.String(Value));
    object.* = .empty;
    return object;
}

/// The name of a field that `key` gives.
fn nameOf(script: *Script, scope: *Scope, key: Syntax.Key) Error![]const u8 {
    return switch (key) {
        .name => |name| name,
        .computed => |expression| script.textOf(try script.evaluate(scope, expression)),
    };
}

/// Puts every field of `value` into `object`.
pub fn spreadInto(script: *Script, object: *std.array_hash_map.String(Value), value: Value) Error!void {
    switch (value) {
        .undefined, .null => {},
        .object => |from| for (from.keys(), from.values()) |name, field| try object.put(script.arena, name, field),
        else => return script.fail("the fields of {t}", .{value}),
    }
}

/// What gives a value to a name: a new variable of a scope, one that its
/// function may have already, or the variable that has the name.
const Taker = union(enum) { new: *Scope, shared: *Scope, outside };

/// Gives `value` to the names in `pattern`, whose expressions `scope` holds
/// (ECMAScript §14.3.3.3).
fn give(script: *Script, scope: *Scope, taker: Taker, pattern: Syntax.Pattern, value: Value) Error!void {
    switch (pattern) {
        .name => |name| switch (taker) {
            .new => |holder| try script.declare(holder, name, value),
            .shared => |holder| if (holder.variables.get(name)) |before| {
                before.* = value;
            } else try script.declare(holder, name, value),
            .outside => try script.write(scope, .{ .name = name }, value),
        },
        .items => |parts| for (parts, 0..) |maybe_part, i| {
            const part = maybe_part orelse continue;
            if (part.is_rest) {
                const rest = try script.makeArray(&.{});
                var at = i;
                while (try script.itemAt(value, at)) |item| : (at += 1) try rest.append(script.arena, item);
                try script.give(scope, taker, part.pattern, .{ .array = rest });
            } else try script.givePart(scope, taker, part, try script.itemAt(value, i) orelse .undefined);
        },
        .fields => |fields| {
            if (value == .undefined or value == .null) return script.fail("the fields of {t}", .{value});
            var taken: std.array_hash_map.String(void) = .empty;
            for (fields) |field| {
                if (field.part.is_rest) {
                    const rest = try script.makeObject();
                    try script.spreadInto(rest, value);
                    for (taken.keys()) |name| _ = rest.orderedRemove(name);
                    try script.give(scope, taker, field.part.pattern, .{ .object = rest });
                    continue;
                }
                const name = try script.nameOf(scope, field.key);
                try taken.put(script.arena, name, {});
                try script.givePart(scope, taker, field.part, try script.get(value, name));
            }
        },
    }
}

fn givePart(script: *Script, scope: *Scope, taker: Taker, part: Syntax.Pattern.Part, value: Value) Error!void {
    const default = if (value == .undefined) part.default else null;
    try script.give(scope, taker, part.pattern, if (default) |expression| try script.evaluate(scope, expression) else value);
}

/// The values of `expressions`, with those of each list that one spreads in
/// its place.
fn evaluateList(script: *Script, scope: *Scope, expressions: []const Syntax.Expression) Error!std.ArrayList(Value) {
    var values: std.ArrayList(Value) = .empty;
    try values.ensureTotalCapacityPrecise(script.arena, expressions.len);
    for (expressions) |expression| {
        if (expression != .spread) {
            try values.append(script.arena, try script.evaluate(scope, expression));
            continue;
        }
        const list = try script.evaluate(scope, expression.spread.*);
        var i: usize = 0;
        while (try script.itemAt(list, i)) |item| : (i += 1) try values.append(script.arena, item);
    }
    return values;
}

fn close(script: *Script, scope: *Scope, function: *const Syntax.Function) Allocator.Error!Value {
    const closure = try script.arena.create(Closure);
    closure.* = .{ .function = function, .scope = scope };
    return .{ .closure = closure };
}

/// What an assignment writes to.
const Target = union(enum) {
    name: []const u8,
    member: struct { object: Value, name: []const u8 },
    index: struct { object: Value, at: Value },
};

fn targetOf(script: *Script, scope: *Scope, expression: Syntax.Expression) Error!Target {
    return switch (expression) {
        .name => |name| .{ .name = name },
        .member => |member| .{ .member = .{ .object = try script.evaluate(scope, member.object), .name = member.name } },
        .index => |index| .{ .index = .{ .object = try script.evaluate(scope, index.object), .at = try script.evaluate(scope, index.at) } },
        else => script.fail("an assignment to no variable", .{}),
    };
}

fn read(script: *Script, scope: *Scope, target: Target) Error!Value {
    return switch (target) {
        .name => |name| script.lookup(scope, name),
        .member => |member| script.get(member.object, member.name),
        .index => |index| script.getAt(index.object, index.at),
    };
}

fn write(script: *Script, scope: *Scope, target: Target, value: Value) Error!void {
    switch (target) {
        .name => |name| if (find(scope, name)) |variable| {
            variable.* = value;
        } else if (std.mem.eql(u8, name, "onload")) try script.setOnload(value) else if (globalOf(name) != null or window_names.has(name)) {
            return script.fail("{s} =", .{name});
        } else try script.declare(&script.globals, name, value),
        .member => |member| switch (member.object) {
            .window => if (std.mem.eql(u8, member.name, "onload")) try script.setOnload(value) else try script.write(&script.globals, .{ .name = member.name }, value),
            .object => |object| try object.put(script.arena, member.name, value),
            else => try members.set(script, member.object, member.name, value),
        },
        .index => |index| {
            switch (index.object) {
                .style => if (index.at == .string) return members.set(script, index.object, index.at.string, value),
                .object => |object| return object.put(script.arena, try script.textOf(index.at), value),
                .array => |array| if (index.at == .number and index.at.number >= 0 and @trunc(index.at.number) == index.at.number) {
                    const at = index.at.number;
                    const end: f64 = @floatFromInt(array.items.len);
                    if (at == end) return array.append(script.arena, value);
                    if (at < end) {
                        array.items[@intFromFloat(at)] = value;
                        return;
                    }
                },
                else => {},
            }
            return script.fail("an assignment to a place of {t}", .{index.object});
        },
    }
}

/// Notes that the picture of `node` loads, which it does once however often
/// the script names another before that.
pub fn startLoading(script: *Script, node: Dom.Index) Allocator.Error!void {
    if (std.mem.findScalar(Dom.Index, script.loading.items, node) != null) return;
    try script.loading.append(script.arena, node);
    if (script.phase != .parsing) try script.tasks.pushBack(script.arena, .{ .loaded = node });
}

/// Fails where the picture of `node` is none that the harness has, since a
/// browser then runs another handler.
fn expectPicture(script: *Script, node: Dom.Index) Error!void {
    const src = script.dom.attribute(node, "src") orelse return script.fail("onload of no picture", .{});
    if (std.ascii.startsWithIgnoreCase(src, "data:")) return;
    const end = std.mem.findAny(u8, src, "?#") orelse src.len;
    const base = Io.Dir.path.dirnamePosix(script.path) orelse "";
    const file = if (std.mem.cutPrefix(u8, src[0..end], "/")) |rooted| rooted else try Io.Dir.path.resolveAllocPosix(script.arena, &.{ base, src[0..end] });
    script.root.access(script.io, file, .{}) catch |err| switch (err) {
        error.Canceled => return error.Canceled,
        else => return script.fail("onload of {s}", .{file}),
    };
}

fn setOnload(script: *Script, value: Value) Error!void {
    script.onload = switch (value) {
        // What is no function runs nothing, such as the number of a frame that a
        // page gives it by mistake (HTML §8.1.8.1).
        .null, .undefined, .boolean, .number, .string, .unknown => null,
        else => .{ .call = .{ .callee = value, .argument = .undefined } },
    };
    // A handler set once the page has loaded never runs.
}

fn find(scope: *Scope, name: []const u8) ?*Value {
    var at: ?*Scope = scope;
    while (at) |around| : (at = around.parent) if (around.variables.get(name)) |variable| return variable;
    return null;
}

/// What `name` stands for: a variable, something of the window, or the first
/// element with that id (HTML §7.2.2.3).
fn lookup(script: *Script, scope: *Scope, name: []const u8) Error!Value {
    if (find(scope, name)) |variable| return variable.*;
    if (globalOf(name)) |value| return value;
    if (window_names.has(name)) return script.fail("{s}", .{name});
    if (members.elementById(script, name)) |node| return .{ .node = node };
    if (script.checks != null) if (Checks.functions.get(name)) |function| return .{ .check = function };
    return script.fail("{s}", .{name});
}

fn get(script: *Script, object: Value, name: []const u8) Error!Value {
    switch (object) {
        .window => return script.lookup(&script.globals, name),
        .object => |fields| return fields.get(name) orelse .undefined,
        .unknown, .own => return .unknown,
        else => return try builtins.get(script, object, name) orelse members.get(script, object, name),
    }
}

pub fn getAt(script: *Script, object: Value, at: Value) Error!Value {
    if (object == .object and (at == .string or at == .number)) return object.object.get(try script.textOf(at)) orelse .undefined;
    if (at == .string and object != .array and object != .nodes) return script.get(object, at.string);
    if (at != .number) return script.fail("{t}[{t}]", .{ object, at });
    const index = at.number;
    if (index < 0 or @floor(index) != index or index > 1e6) return script.fail("{t}[{d}]", .{ object, index });
    const i: usize = @intFromFloat(index);
    return switch (object) {
        .array => |array| argumentAt(array.items, i),
        .nodes => |nodes| if (try nodes.at(script, i)) |node| .{ .node = node } else .undefined,
        .string => try script.itemAt(object, i) orelse .undefined,
        else => script.fail("{t}[]", .{object}),
    };
}

fn evaluateCall(script: *Script, scope: *Scope, call: *const Syntax.Expression.Call) Error!Value {
    var object: ?Value = null;
    const name = if (call.callee == .member) call.callee.member.name else "";
    const callee: Value = switch (call.callee) {
        .member => |member| callee: {
            object = try script.evaluate(scope, member.object);
            break :callee switch (object.?) {
                .window, .object => try script.get(object.?, name),
                else => .undefined,
            };
        },
        else => try script.evaluate(scope, call.callee),
    };
    const evaluated = try script.evaluateList(scope, call.arguments);
    const arguments = evaluated.items;
    if (object) |of| switch (of) {
        .promise => |promise| return script.callPromise(promise, name, arguments),
        .window, .object => {},
        else => {
            try script.checkOrder();
            return switch (of) {
                .promises => script.callPromises(name, arguments),
                .unknown, .own => .unknown,
                else => try builtins.call(script, of, name, arguments) orelse members.call(script, of, name, arguments),
            };
        },
    };
    try script.checkOrder();
    return script.callValue(callee, arguments);
}

/// Fails where a function that waited has returned, since JavaScript does
/// what comes next before that function's end.
pub fn checkOrder(script: *Script) Error!void {
    if (script.is_overdue) return script.fail("a call that waits, before others", .{});
}

/// Item `i` of `list` as it is now, or null past its end.
pub fn itemAt(script: *Script, list: Value, i: usize) Error!?Value {
    return switch (list) {
        .array => |array| if (i < array.items.len) array.items[i] else null,
        .nodes => |nodes| if (try nodes.at(script, i)) |node| .{ .node = node } else null,
        .string => |text| item: {
            // A character of more bytes has a place of its own.
            for (text) |c| if (!std.ascii.isAscii(c)) return script.fail("a place in a text", .{});
            break :item if (i < text.len) .{ .string = text[i..][0..1] } else null;
        },
        else => script.fail("each of {t}", .{list}),
    };
}

/// Calls `callee`, a function, with `arguments`.
pub fn callValue(script: *Script, callee: Value, arguments: []const Value) Error!Value {
    switch (callee) {
        .closure => |closure| return script.callClosure(closure, arguments),
        .resolver => |promise| {
            try script.resolve(promise, argumentAt(arguments, 0));
            return .undefined;
        },
        .next_frame => |promise| {
            try script.frame_callbacks.append(script.arena, .{ .resolver = promise });
            return .undefined;
        },
        .native => |native| return script.callNative(native, arguments),
        .strings => return if (arguments.len == 0) .{ .string = "" } else if (arguments[0].isUnknown()) .unknown else .{ .string = try script.textOf(arguments[0]) },
        .numbers => return if (arguments.len == 0) .{ .number = 0 } else if (arguments[0].isUnknown()) .unknown else .{ .number = try script.numberOf(arguments[0]) },
        .check => |function| return script.checks.?.call(script, function, arguments),
        else => return script.fail("a call of {t}", .{callee}),
    }
}

fn callClosure(script: *Script, closure: *const Closure, arguments: []const Value) Error!Value {
    if (script.depth == max_depth) return script.fail("calls that nest too deep", .{});
    script.depth += 1;
    defer script.depth -= 1;
    const function = closure.function;
    const scope = try script.open(closure.scope, true);
    for (function.parameters, 0..) |part, i| {
        if (part.is_rest) {
            try script.give(scope, .{ .new = scope }, part.pattern, .{ .array = try script.makeArray(arguments[@min(i, arguments.len)..]) });
        } else try script.givePart(scope, .{ .new = scope }, part, argumentAt(arguments, i));
    }
    const had_waited = script.has_waited;
    defer script.has_waited = had_waited;
    script.has_waited = false;
    const flow = script.runStatements(scope, function.body) catch |err| switch (err) {
        error.Thrown => return if (function.is_async) script.fail("a promise that fails", .{}) else error.Thrown,
        else => |e| return e,
    };
    const value: Value = if (flow == .@"return") script.returned else .undefined;
    if (!function.is_async) return value;
    script.is_overdue = script.is_overdue or script.has_waited;
    const promise = try script.makePromise();
    try script.resolve(promise, value);
    return .{ .promise = promise };
}

fn callNative(script: *Script, native: Native, arguments: []const Value) Error!Value {
    const first = argumentAt(arguments, 0);
    switch (native) {
        .request_animation_frame => {
            try script.expectFunction(first);
            try script.frame_callbacks.append(script.arena, first);
            return .unknown;
        },
        .set_timeout => {
            try script.expectFunction(first);
            if (arguments.len > 2) return script.fail("setTimeout with arguments", .{});
            try script.startTimer(first, argumentAt(arguments, 1));
            return .unknown;
        },
        .take_screenshot_delayed => {
            try script.startTimer(.{ .native = .take_screenshot }, first);
            return .undefined;
        },
        .take_screenshot => {
            if (script.dom.root) |root| try members.removeClass(script, root, "reftest-wait");
            return .undefined;
        },
        .wait_for_at_least_one_frame => {
            const promise = try script.makePromise();
            try script.frame_callbacks.append(script.arena, .{ .next_frame = promise });
            return .{ .promise = promise };
        },
        .parse_float => return (try builtins.call(script, .numbers, "parseFloat", arguments)).?,
        .parse_int => return (try builtins.call(script, .numbers, "parseInt", arguments)).?,
        .get_computed_style => return if (first == .node) .{ .computed = first.node } else script.fail("getComputedStyle({t})", .{first}),
        .add_event_listener => return script.listen(arguments),
        .check_layout => {
            try script.checkLayout(arguments);
            return .undefined;
        },
        .check_layout_for_anchor_pos => {
            try script.checkLayout(arguments);
            const promise = try script.makePromise();
            try script.settle(promise, .undefined);
            return .{ .promise = promise };
        },
        // The harness looks at every comparison, also at one after this.
        .end_test => return .undefined,
        .set_up_test => {
            const is_known = first == .object and for (first.object.keys()) |name| {
                if (!std.mem.eql(u8, name, "explicit_done")) break false;
            } else true;
            return if (is_known) .undefined else script.fail("setup", .{});
        },
        .wait_for_next_frame => {
            const promise = try script.makePromise();
            try script.frame_callbacks.append(script.arena, .{ .resolver = promise });
            return .{ .promise = promise };
        },
        .method => return script.fail("a method without its object", .{}),
        .scroll_window, .scroll_window_by => {
            try members.scroll(script, script.dom.root orelse return script.fail("a page with no root", .{}), arguments, native == .scroll_window_by);
            return .undefined;
        },
    }
}

pub fn expectFunction(script: *Script, value: Value) Error!void {
    switch (value) {
        .closure, .native, .resolver, .next_frame, .strings, .numbers => {},
        else => return script.fail("a callback of {t}", .{value}),
    }
}

fn startTimer(script: *Script, callee: Value, delay: Value) Error!void {
    const wait_time = if (delay == .undefined) 0 else try script.numberOf(delay);
    if (!(wait_time <= max_time)) return script.fail("a timer of {d} ms", .{wait_time});
    try script.timers.append(script.arena, .{ .time = script.now + @as(u32, @intFromFloat(@max(wait_time, 0))), .callee = callee });
}

/// Keeps a listener for an event that the harness brings about.
pub fn listen(script: *Script, arguments: []const Value) Error!Value {
    const name = argumentAt(arguments, 0);
    if (name != .string) return script.fail("addEventListener({t})", .{name});
    const event = events.get(name.string) orelse return script.fail("addEventListener {s}", .{name.string});
    try script.expectFunction(argumentAt(arguments, 1));
    try script.listeners.append(script.arena, .{ .event = event, .callee = arguments[1] });
    return .undefined;
}

// Statements.

const Flow = enum { next, @"break", @"continue", @"return" };

fn open(script: *Script, parent: *Scope, is_function: bool) Allocator.Error!*Scope {
    const scope = try script.arena.create(Scope);
    scope.* = .{ .parent = parent, .is_function = is_function };
    return scope;
}

fn declare(script: *Script, scope: *Scope, name: []const u8, value: Value) Allocator.Error!void {
    const variable = try script.arena.create(Value);
    variable.* = value;
    try scope.variables.put(script.arena, name, variable);
}

fn runStatements(script: *Script, scope: *Scope, statements: []const Syntax.Statement) Error!Flow {
    // A function is there before the statements above it.
    for (statements) |statement| if (statement == .function) if (statement.function.name) |name| {
        try script.declare(scope, name, try script.close(scope, statement.function));
    };
    for (statements) |statement| {
        const flow = try script.runStatement(scope, statement);
        if (flow != .next) return flow;
    }
    return .next;
}

fn runStatement(script: *Script, scope: *Scope, statement: Syntax.Statement) Error!Flow {
    if (statement == .function) return .next;
    try script.checkOrder();
    switch (statement) {
        .expression => |expression| _ = try script.evaluate(scope, expression),
        .function => unreachable,
        .declare => |declared| for (declared.variables) |variable| {
            const taker: Taker = if (declared.is_var) .{ .shared = functionOf(scope) } else .{ .new = scope };
            if (variable.value) |value| {
                try script.give(scope, taker, variable.pattern, try script.evaluate(scope, value));
                continue;
            }
            // Only a name stands without a value, and a `var` keeps what it has.
            const name = variable.pattern.name;
            if (taker == .new or !taker.shared.variables.contains(name)) try script.give(scope, taker, variable.pattern, .undefined);
        },
        .throw => |value| {
            script.thrown = try script.evaluate(scope, value);
            return error.Thrown;
        },
        .@"try" => |attempt| return script.runAttempt(scope, attempt),
        .@"return" => |maybe_value| {
            script.returned = if (maybe_value) |value| try script.evaluate(scope, value) else .undefined;
            return .@"return";
        },
        .@"if" => |chosen| {
            if (try script.isTrue(try script.evaluate(scope, chosen.condition))) return script.runStatement(scope, chosen.then);
            if (chosen.otherwise) |otherwise| return script.runStatement(scope, otherwise);
        },
        .@"for" => |loop| {
            var around = try script.open(scope, false);
            if (loop.start) |start| _ = try script.runStatement(around, start);
            while (loop.condition == null or try script.isTrue(try script.evaluate(around, loop.condition.?))) {
                switch (try script.runStatement(around, loop.body)) {
                    .next, .@"continue" => {},
                    .@"break" => break,
                    .@"return" => return .@"return",
                }
                // Each round has variables of its own, which its functions
                // keep (ECMAScript §14.7.4.4).
                const round = try script.open(scope, false);
                for (around.variables.keys(), around.variables.values()) |name, value| try script.declare(round, name, value.*);
                around = round;
                try script.checkOrder();
                if (loop.step) |step| _ = try script.evaluate(around, step);
            }
        },
        .each => |each| {
            const over = try script.evaluate(scope, each.list);
            const list: Value = if (each.is_names) .{ .array = try script.namesOf(over) } else over;
            var i: usize = 0;
            while (try script.itemAt(list, i)) |item| : (i += 1) {
                const around = try script.open(scope, false);
                try script.give(around, switch (each.holder) {
                    .round => .{ .new = around },
                    .function => .{ .shared = functionOf(scope) },
                    .outside => .outside,
                }, each.pattern, item);
                switch (try script.runStatement(around, each.body)) {
                    .next, .@"continue" => {},
                    .@"break" => break,
                    .@"return" => return .@"return",
                }
                try script.checkOrder();
            }
        },
        .block => |statements| return script.runStatements(try script.open(scope, false), statements),
        .@"break" => return .@"break",
        .@"continue" => return .@"continue",
    }
    return .next;
}

/// Runs a `try` (ECMAScript §14.15.3).
fn runAttempt(script: *Script, scope: *Scope, attempt: *const Syntax.Statement.Try) Error!Flow {
    var end = script.runStatements(try script.open(scope, false), attempt.statements);
    if (end == error.Thrown) if (attempt.handler) |handler| {
        const around = try script.open(scope, false);
        if (attempt.caught) |pattern| try script.give(around, .{ .new = around }, pattern, script.thrown);
        end = script.runStatements(around, handler);
    };
    const last = attempt.last orelse return end;
    if (end) |_| {} else |err| if (err != error.Thrown) return err;
    const returned, const thrown = .{ script.returned, script.thrown };
    const flow = try script.runStatements(try script.open(scope, false), last);
    if (flow != .next) return flow;
    script.returned = returned;
    script.thrown = thrown;
    return end;
}

/// The names of what `value` holds, an object of the script's own or a list, as
/// a loop comes to them (ECMAScript §14.7.5.9).
pub fn namesOf(script: *Script, value: Value) Error!*std.ArrayList(Value) {
    const names = try script.makeArray(&.{});
    if (value == .array) {
        for (0..value.array.items.len) |i| try names.append(script.arena, .{ .string = try script.arena.print("{d}", .{i}) });
        return names;
    }
    if (value != .object) return script.fail("the names in {t}", .{value});
    for (value.object.keys()) |name| {
        // Those that are numbers come first, in their order.
        if (name.len != 0 and std.ascii.isDigit(name[0])) return script.fail("the order of {s}", .{name});
        try names.append(script.arena, .{ .string = name });
    }
    return names;
}

fn functionOf(scope: *Scope) *Scope {
    var at = scope;
    while (!at.is_function) at = at.parent.?;
    return at;
}
