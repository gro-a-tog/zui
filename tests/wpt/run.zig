//! Runs one test. For a reference test zui draws the test and its references
//! at 800 by 600, as wptrunner does, and walks the pairs to compare as
//! wptrunner's `RefTestImplementation` does, under the difference the left
//! page allows. For a test of positions it lays the page out and compares
//! where the elements stand. A crash test passes when its page is drawn.
//! A page that its scripts change is one window that takes each change as a
//! running program's, and at its end it must show what a new window of the
//! page as it then is shows.
//! `Renderer` keeps the fonts, the user agent sheet and the last pictures
//! across the tests of one worker, since many tests share a reference.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const zui = @import("zui");
const Picture = @import("compare").Picture;
const Document = @import("Document.zig");
const manifest = @import("manifest.zig");
const Page = @import("Page.zig");
const declare = @import("declare.zig");
const namespaces = @import("namespaces.zig");
const positions = @import("positions.zig");
const cuts = @import("cuts.zig");
const live = @import("live.zig");
const fuzzy = @import("fuzzy.zig");
const Script = @import("Script.zig");
const states = @import("Dom.zig").states;

/// The size of wptrunner's window for a reference test.
pub const size: zui.geometry.Size = .{ .w = 800, .h = 600 };

/// The size that a change of the window's size gives it.
const other_size: zui.geometry.Size = .{ .w = 500, .h = 400 };

/// The window's color where the page gives its canvas none.
const background: zui.geometry.Color = .rgb(0xffffff);

/// The user agent sheet, which `ua.css` beside this file holds.
pub const ua_sheet = @embedFile("ua.css");

/// How many pictures a renderer keeps, the latest first.
const kept_pictures = 16;

/// How many times a page is declared again before what it displays as is
/// taken as it is.
const max_passes = 4;

/// What became of a test. Its slices belong to the allocator `runTest`
/// was given, and `deinit` frees them.
pub const Outcome = union(enum) {
    pass,
    fail: Failure,
    misplaced: Misplaced,
    stale: Stale,
    not_run: Page.Blocker,

    pub fn deinit(outcome: Outcome, gpa: Allocator) void {
        switch (outcome) {
            .pass => {},
            .fail => |failure| {
                gpa.free(failure.left);
                gpa.free(failure.right);
            },
            .misplaced => |misplaced| gpa.free(misplaced.differences),
            .stale => |stale| gpa.free(stale.path),
            .not_run => |blocker| gpa.free(blocker.detail),
        }
    }
};

fn notRun(gpa: Allocator, reason: Page.Reason, detail: []const u8) Allocator.Error!Outcome {
    return .{ .not_run = .{ .reason = reason, .detail = try gpa.dupe(u8, detail) } };
}

pub const Failure = struct {
    /// The pair that failed last, as paths from the root.
    left: []const u8,
    right: []const u8,
    relation: Page.Relation,
    difference: fuzzy.Difference,
};

/// A page whose window, after its scripts changed it, shows something else than
/// a new window of the same page: a fault of zui, whatever the references say.
pub const Stale = struct {
    /// The page's path from the root: the test's, or that of a reference.
    path: []const u8,
    difference: fuzzy.Difference,
    /// Whether the test holds against its references all the same.
    is_match: bool,
    /// Whether it does when new windows show its pages.
    is_new_match: bool,
};

/// What a test of positions found out of place.
pub const Misplaced = struct {
    /// How many of its numbers did not hold, and how many were compared.
    failed: usize,
    count: usize,
    /// Each that did not hold, in words, one a line.
    differences: []const u8,
    /// Whether they hold in a new window of each page that the test's scripts
    /// make, so that the fault is in how zui follows a change.
    is_stale: bool,

    /// The first of `differences`.
    pub fn first(misplaced: Misplaced) []const u8 {
        return misplaced.differences[0..std.mem.findScalar(u8, misplaced.differences, '\n').?];
    }
};

/// Reads the page at `path` of `root` into a document, by its kind, or
/// fails with `error.Unsupported` for a file zui does not read, such as
/// an SVG, and `error.Malformed` for XML its reader refuses.
/// On `error.Malformed`, `why` says what the reader refused, in bytes that
/// outlive the program, such as the name of an error code.
pub const LoadFn = *const fn (gpa: Allocator, path: []const u8, bytes: []const u8, why: *[]const u8) LoadError!Document;
pub const LoadError = Allocator.Error || error{ Unsupported, Malformed };

pub fn Renderer(comptime Backend: type) type {
    return struct {
        const Self = @This();
        const Window = zui.Window(Backend);

        gpa: Allocator,
        io: Io,
        /// The root of the checkout.
        root: Io.Dir,
        load: LoadFn,
        text_options: zui.text.System(Backend.Text).Options,
        /// The bytes of each font file a window was given, by path, which
        /// outlive the windows.
        fonts: std.array_hash_map.String([]const u8) = .empty,
        /// The pictures drawn last, the oldest first.
        pictures: std.ArrayList(Kept) = .empty,

        const Kept = struct {
            path: []const u8,
            drawn: Drawn,
        };

        /// The picture of a page, and that of a new window where they differ.
        const Shot = struct {
            picture: Picture,
            renewed: ?Picture = null,

            fn staleness(shot: Shot) ?fuzzy.Difference {
                return fuzzy.measure(shot.picture, shot.renewed orelse return null);
            }

            fn of(shot: Shot, shows: Shows) Picture {
                return switch (shows) {
                    .living => shot.picture,
                    .new => shot.renewed orelse shot.picture,
                };
            }
        };

        /// What drawing a page gave.
        pub const Drawn = union(enum) {
            shot: Shot,
            not_run: Page.Blocker,
        };

        pub fn init(gpa: Allocator, io: Io, root: Io.Dir, load: LoadFn, text_options: zui.text.System(Backend.Text).Options) !Self {
            return .{ .gpa = gpa, .io = io, .root = root, .load = load, .text_options = text_options };
        }

        pub fn deinit(renderer: *Self) void {
            const gpa = renderer.gpa;
            for (renderer.fonts.keys(), renderer.fonts.values()) |path, bytes| {
                gpa.free(path);
                gpa.free(bytes);
            }
            renderer.fonts.deinit(gpa);
            for (renderer.pictures.items) |kept| renderer.free(kept);
            renderer.pictures.deinit(gpa);
        }

        fn free(renderer: *Self, kept: Kept) void {
            renderer.gpa.free(kept.path);
            switch (kept.drawn) {
                .shot => |shot| {
                    renderer.gpa.free(shot.picture.pixels);
                    if (shot.renewed) |picture| renderer.gpa.free(picture.pixels);
                },
                .not_run => |blocker| renderer.gpa.free(blocker.detail),
            }
        }

        /// Runs the test at `path`, a path from the root.
        pub fn runTest(renderer: *Self, path: []const u8, report: ?*Report) !Outcome {
            if (manifest.byName(path) == .crash) return switch (try renderer.draw(path, report)) {
                .shot => .pass,
                .not_run => |blocker| notRun(renderer.gpa, blocker.reason, blocker.detail),
            };
            var test_page = try renderer.open(path);
            defer if (test_page) |*page| page.deinit();
            const gpa = renderer.gpa;
            const page = &(test_page orelse return notRun(gpa, .resource, path));
            if (page.blocker) |blocker| return notRun(gpa, blocker.reason, blocker.detail);
            if (page.is_positions) return renderer.comparePositions(page, report);
            if (page.references.len == 0) return notRun(gpa, .malformed, "no reference");
            if (report) |r| try r.take(page);

            const compared = try renderer.compareReferences(page, .living, report);
            defer compared.deinit(gpa);
            const stale = compared.stale orelse return switch (compared.verdict) {
                .match => .pass,
                .failure => |failure| .{ .fail = .{
                    .left = try gpa.dupe(u8, failure.left),
                    .right = try gpa.dupe(u8, failure.right),
                    .relation = failure.relation,
                    .difference = failure.difference,
                } },
                .not_run => |blocker| notRun(gpa, blocker.reason, blocker.detail),
            };
            const renewed = try renderer.compareReferences(page, .new, null);
            defer renewed.deinit(gpa);
            return .{ .stale = .{
                .path = try gpa.dupe(u8, stale.path),
                .difference = stale.difference,
                .is_match = compared.verdict == .match,
                .is_new_match = renewed.verdict == .match,
            } };
        }

        /// Which window's picture of a page is compared: the one that lived
        /// through its changes, or a new one of what they made.
        const Shows = enum { living, new };

        /// What comparing a test with its references gave. Its slices are in
        /// its arena.
        const Compared = struct {
            arena: std.heap.ArenaAllocator.State,
            verdict: Verdict,
            /// The first page whose two windows differ, and how.
            stale: ?struct { path: []const u8, difference: fuzzy.Difference } = null,

            const Verdict = union(enum) {
                match,
                failure: Failure,
                not_run: Page.Blocker,
            };

            fn deinit(compared: Compared, gpa: Allocator) void {
                compared.arena.promote(gpa).deinit();
            }
        };

        /// Compares `page` with its references, and those with theirs.
        fn compareReferences(renderer: *Self, page: *const Page, shows: Shows, report: ?*Report) !Compared {
            const gpa = renderer.gpa;
            const Pair = struct { left: []const u8, right: []const u8, relation: Page.Relation };
            var stack: std.ArrayList(Pair) = .empty;
            defer stack.deinit(gpa);
            var paths: std.heap.ArenaAllocator = .init(gpa);
            errdefer paths.deinit();
            const arena = paths.allocator();
            var compared: Compared = .{ .arena = .init, .verdict = .match };
            var i = page.references.len;
            while (i > 0) {
                i -= 1;
                const reference = page.references[i];
                try stack.append(gpa, .{ .left = page.path, .right = try arena.dupe(u8, reference.path), .relation = reference.relation });
            }
            // The pairs compared or waiting, by relation and both paths in
            // order, so that a reference whose references lead back is a
            // leaf, as wptrunner's `RefTest.from_manifest` stops a cycle.
            var seen: std.array_hash_map.String(void) = .empty;
            defer seen.deinit(gpa);
            for (stack.items) |pair| try seen.put(gpa, try pairKey(arena, pair.left, pair.right, pair.relation), {});
            var is_first = true;
            while (stack.pop()) |pair| {
                defer is_first = false;
                const left = try renderer.draw(pair.left, if (is_first) report else null);
                const right = if (left == .shot) try renderer.draw(pair.right, null) else left;
                if (right == .not_run) {
                    compared.verdict = .{ .not_run = .{ .reason = right.not_run.reason, .detail = try arena.dupe(u8, right.not_run.detail) } };
                    break;
                }
                if (compared.stale == null) if (left.shot.staleness()) |difference| {
                    compared.stale = .{ .path = pair.left, .difference = difference };
                } else if (right.shot.staleness()) |difference| {
                    compared.stale = .{ .path = pair.right, .difference = difference };
                };
                const difference = fuzzy.measure(left.shot.of(shows), right.shot.of(shows));
                const allowance = try renderer.allowed(page, pair.left, pair.right);
                const is_equal = fuzzy.isEqual(difference, allowance);
                if (is_equal == (pair.relation == .match)) {
                    const next = try renderer.referencesOf(arena, pair.right);
                    var pushed: usize = 0;
                    var j = next.len;
                    while (j > 0) {
                        j -= 1;
                        const key = try pairKey(arena, pair.right, next[j].path, next[j].relation);
                        if ((try seen.getOrPut(gpa, key)).found_existing) continue;
                        try stack.append(gpa, .{ .left = pair.right, .right = next[j].path, .relation = next[j].relation });
                        pushed += 1;
                    }
                    if (pushed != 0) continue;
                    compared.verdict = .match;
                    break;
                }
                compared.verdict = .{ .failure = .{ .left = pair.left, .right = pair.right, .relation = pair.relation, .difference = difference } };
            }
            compared.arena = paths.state;
            return compared;
        }

        /// Runs `page`, a test of positions. It passes when every number it
        /// holds was compared, each time its scripts ask for that, and holds in
        /// the window that its changes reach.
        fn comparePositions(renderer: *Self, page: *const Page, report: ?*Report) !Outcome {
            const gpa = renderer.gpa;
            if (report) |r| try r.take(page);
            const first = if (page.earlier.len != 0) &page.earlier[0] else page;
            var shown: Shown = undefined;
            try shown.init(renderer, first, size, report);
            defer shown.deinit();
            if (report) |r| try r.takeSkipped(&shown.window.core, shown.sheet_start);
            const arena = shown.arena.allocator();
            var compared: positions.Compared = .{};
            var renewed: positions.Compared = .{};
            if (first.scrolls.len != 0) {
                try shown.scroll(first.scrolls);
                try shown.window.frame();
            }
            try positions.compare(arena, &compared, &shown.plan, &shown.window.core, size);
            renewed.failed = compared.failed;
            // The window points into the plan of each stage.
            const others = try arena.alloc(Shown, page.earlier.len);
            var made: usize = 0;
            defer for (others[0..made]) |*other| other.deinit();
            for (others, 1..) |*other, i| {
                const stage = if (i < page.earlier.len) &page.earlier[i] else page;
                try other.init(renderer, stage, size, null);
                made += 1;
                try shown.change(renderer, other);
                try positions.compare(arena, &compared, &shown.plan, &shown.window.core, size);
                if (compared.failed != 0) try positions.compare(arena, &renewed, &other.plan, &other.window.core, size);
            }
            try compared.finish(arena);
            if (compared.failed != 0) return .{ .misplaced = .{
                .failed = compared.failed,
                .count = compared.count,
                .differences = try gpa.dupe(u8, compared.differences.items),
                .is_stale = renewed.failed == 0,
            } };
            if (compared.gap) |gap| return notRun(gpa, .unmeasured, gap);
            return if (compared.count == 0) notRun(gpa, .unmeasured, "no number") else .pass;
        }

        fn pairKey(arena: Allocator, a: []const u8, b: []const u8, relation: Page.Relation) Allocator.Error![]const u8 {
            const first, const second = if (std.mem.lessThan(u8, a, b)) .{ a, b } else .{ b, a };
            return arena.print("{t} {s} {s}", .{ relation, first, second });
        }

        /// The difference that `left` allows against `right`: what the
        /// root test's page says for that reference, or for every one, as
        /// wptrunner's `get_fuzzy` reads it from the first page of the
        /// pair.
        fn allowed(renderer: *Self, root: *const Page, left: []const u8, right: []const u8) !?fuzzy.Fuzzy {
            if (std.mem.eql(u8, left, root.path)) return pick(root.fuzzy, right);
            var page = try renderer.open(left) orelse return null;
            defer page.deinit();
            return pick(page.fuzzy, right);
        }

        fn pick(list: []const fuzzy.Fuzzy, right: []const u8) ?fuzzy.Fuzzy {
            for (list) |entry| if (entry.reference) |reference| if (std.mem.eql(u8, reference, right)) return entry;
            for (list) |entry| if (entry.reference == null) return entry;
            return null;
        }

        /// The references of the page at `path`, in `arena`.
        fn referencesOf(renderer: *Self, arena: Allocator, path: []const u8) ![]const Page.Reference {
            var page = try renderer.open(path) orelse return &.{};
            defer page.deinit();
            const copy = try arena.alloc(Page.Reference, page.references.len);
            for (copy, page.references) |*out, reference| out.* = .{ .relation = reference.relation, .path = try arena.dupe(u8, reference.path) };
            return copy;
        }

        /// Reads and prepares the page at `path`, or returns null when the
        /// file cannot be read.
        pub fn open(renderer: *Self, path: []const u8) !?Page {
            const gpa = renderer.gpa;
            const bytes = renderer.root.readFileAlloc(renderer.io, path, gpa, .limited(16 << 20)) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Canceled => return error.Canceled,
                else => return null,
            };
            defer gpa.free(bytes);
            var why: []const u8 = "xml";
            const document = renderer.load(gpa, path, bytes, &why) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Unsupported => return try blockedPage(gpa, path, .element, "svg"),
                error.Malformed => return try blockedPage(gpa, path, .malformed, why),
            };
            return try renderer.make(path, document);
        }

        /// Runs the scripts of `document`, which it takes, and prepares what
        /// they make of it.
        fn make(renderer: *Self, path: []const u8, document: Document) !Page {
            const gpa = renderer.gpa;
            var given: ?Document = document;
            errdefer if (given) |*left| left.deinit(gpa);
            var arena: std.heap.ArenaAllocator = .init(gpa);
            defer arena.deinit();
            const result = Script.run(gpa, arena.allocator(), renderer.io, renderer.root, path, &document) catch |err| switch (err) {
                // The script keeps all it makes and lays out nothing, so zui
                // has no part in it.
                error.OutOfMemory => result: {
                    _ = arena.reset(.free_all);
                    break :result @as(?Script.Result, .{ .unread = "a script that runs out of memory" });
                },
                error.Canceled => return error.Canceled,
            };
            if (result) |of| if (of == .finished) {
                given.?.deinit(gpa);
                given = null;
                return Page.initStages(gpa, renderer.io, renderer.root, path, of.finished.stages, of.finished.end_time);
            };
            given = null;
            var page: Page = try .init(gpa, renderer.io, renderer.root, path, document);
            errdefer page.deinit();
            if (result) |of| {
                const why = try page.arena.allocator().dupe(u8, of.unread);
                // The report parts its lines at tabs and bars.
                for (why) |*c| if (c.* < 0x20 or c.* == '|') {
                    c.* = ' ';
                };
                page.blocker = .{ .reason = .script, .detail = why };
            }
            return page;
        }

        fn blockedPage(gpa: Allocator, path: []const u8, reason: Page.Reason, detail: []const u8) !Page {
            var builder: Document.Builder = .init(gpa);
            defer builder.deinit();
            const document = try builder.finish(false);
            var page: Page = try .init(gpa, undefined, undefined, path, document);
            page.blocker = .{ .reason = reason, .detail = detail };
            return page;
        }

        /// The picture of the page at `path`, or why it cannot be drawn.
        /// The renderer keeps it. `report` takes what the cascade passed
        /// over when the page is drawn anew.
        pub fn draw(renderer: *Self, path: []const u8, report: ?*Report) !Drawn {
            for (renderer.pictures.items, 0..) |kept, i| if (std.mem.eql(u8, kept.path, path)) {
                // The latest goes last, so the oldest goes first.
                const moved = renderer.pictures.orderedRemove(i);
                renderer.pictures.appendAssumeCapacity(moved);
                return moved.drawn;
            };
            const gpa = renderer.gpa;
            const drawn: Drawn = drawn: {
                var page = try renderer.open(path) orelse break :drawn .{ .not_run = .{ .reason = .resource, .detail = try gpa.dupe(u8, path) } };
                defer page.deinit();
                if (page.blocker) |blocker| break :drawn .{ .not_run = .{ .reason = blocker.reason, .detail = try gpa.dupe(u8, blocker.detail) } };
                const shot = try renderer.drawPage(&page, report);
                break :drawn .{ .shot = shot };
            };
            if (renderer.pictures.items.len == kept_pictures) renderer.free(renderer.pictures.orderedRemove(0));
            try renderer.pictures.ensureTotalCapacity(gpa, kept_pictures);
            renderer.pictures.appendAssumeCapacity(.{ .path = try gpa.dupe(u8, path), .drawn = drawn });
            return drawn;
        }

        /// A page in a window of its own, declared until the plan of its
        /// elements holds.
        const Shown = struct {
            arena: std.heap.ArenaAllocator,
            plan: declare.Plan,
            context: void,
            window: Window,
            /// Whether the page was declared more than once.
            is_redrawn: bool,
            /// Where the page's own sheet starts in the window's.
            sheet_start: usize,
            sheet: []const u8,
            /// The element that the page last gave the focus, by its `origin`.
            focused: ?Document.Index = null,

            /// Shows `page` in a window of `area`, at a place that stays, since
            /// the window points into it.
            fn init(shown: *Shown, renderer: *Self, page: *const Page, area: zui.geometry.Size, report: ?*Report) !void {
                shown.arena = .init(renderer.gpa);
                errdefer shown.arena.deinit();
                const arena = shown.arena.allocator();
                shown.plan = try .init(arena, page);
                // zui presses what a program made clickable and no more.
                for (shown.plan.boxes, 0..) |*box, i| {
                    if (page.document.attribute(@intCast(i), live.pressed) != null) box.* = box.with(.{ .clickable = true });
                }
                try shown.open(renderer, page, area, background);
                const window = &shown.window;
                errdefer window.deinit();

                // zui reads the page's sheets as they are: an error drops what
                // CSS drops for it, and the diagnostics say what.
                const own_sheet = if (page.has_namespaces) namespaces.html_ua_sheet else ua_sheet;
                shown.sheet_start = own_sheet.len + 1;
                shown.sheet = try std.mem.concat(arena, u8, &.{ own_sheet, "\n", page.sheet });
                var diagnostics: zui.css.Diagnostics = .{};
                try window.setSheet(shown.sheet, &diagnostics);
                if (report) |r| try r.takeErrors(diagnostics, shown.sheet_start);
                try window.frame();
                shown.is_redrawn = false;
                for (1..max_passes) |_| {
                    if (!try shown.plan.update(arena, &window.core)) break;
                    shown.is_redrawn = true;
                    window.invalidate();
                    try window.frame();
                }
                shown.focused = null;
                try shown.takeFocus();
            }

            /// Moves the focus where the page moved it, as a body does with
            /// `Ui.focus`.
            fn takeFocus(shown: *Shown) !void {
                const core = &shown.window.core;
                const document = &shown.plan.page.document;
                const holder: ?Document.Index = for (0..document.len()) |i| {
                    const node: Document.Index = @intCast(i);
                    if (document.kind(node) == .element and document.attribute(node, states.focus) != null) break node;
                } else null;
                const origin = if (holder) |node| document.origin(node) else null;
                if (origin == shown.focused) return;
                shown.focused = origin;
                core.focus_request = .blur;
                if (holder) |node| {
                    const at = shown.plan.tape_nodes[node];
                    if (at == declare.Plan.no_node) return;
                    core.focus_request = .{ .focus = .{ .view = core.views.items(.key)[0], .element = core.views.items(.tape)[0].nodes.items(.key)[at] } };
                }
                try zui.focus.settle(core);
                try shown.window.frame();
                core.scrollbars.bars.clearRetainingCapacity();
                shown.is_redrawn = true;
            }

            /// Opens the window of `page`, with its fonts and no sheet.
            fn open(shown: *Shown, renderer: *Self, page: *const Page, area: zui.geometry.Size, color: zui.geometry.Color) !void {
                shown.context = {};
                shown.window = try .initShared(renderer.gpa, renderer.io, &shown.context, declare.Root, .{ .plan = &shown.plan }, .{
                    .size = area,
                    .background = color,
                }, renderer.text_options);
                const window = &shown.window;
                errdefer window.deinit();
                window.core.scene.images.dir = renderer.root;
                try renderer.giveFont(window, .{ .name = "fonts/Ahem.ttf" });
                for (page.fonts) |font| try renderer.giveFont(window, font);
            }

            /// Shows the page of `whole`, whose plan holds, cut into views.
            fn initCut(shown: *Shown, renderer: *Self, whole: *const Shown) !void {
                shown.arena = .init(renderer.gpa);
                errdefer shown.arena.deinit();
                const arena = shown.arena.allocator();
                shown.plan = whole.plan;
                shown.plan.revisions = try cuts.revisionsOf(arena, &whole.plan);
                shown.plan.boxes = try cuts.boxesOf(arena, &whole.plan, shown.plan.revisions);
                shown.sheet = try std.mem.concat(arena, u8, &.{ cuts.sheet, whole.sheet });
                shown.sheet_start = cuts.sheet.len + whole.sheet_start;
                shown.is_redrawn = false;
                const window = &shown.window;
                try shown.open(renderer, whole.plan.page, whole.window.core.scene.viewport, whole.window.core.scene.background);
                errdefer window.deinit();
                try window.setSheet(shown.sheet, null);
                try window.frame();
            }

            /// Gives the window the color of the page's canvas.
            fn paintCanvas(shown: *Shown) !void {
                const window = &shown.window;
                const ground = try canvasOf(shown.arena.allocator(), &shown.plan, &window.core);
                const canvas = if (ground) |of| zui.color.over(of.color, background) else background;
                if (std.meta.eql(canvas, window.core.scene.background)) return;
                // The canvas shows it once.
                if (ground) |of| if (of.color.a != 255) {
                    shown.plan.boxes[of.from] = shown.plan.boxes[of.from].with(.{ .background = .transparent });
                };
                // A resize to the same size makes the next frame draw every
                // pixel, where it would draw only what changed.
                window.core.scene.background = canvas;
                try window.resize(window.core.scene.viewport, 1);
                window.invalidate();
                try window.frame();
                shown.is_redrawn = false;
            }

            /// Scrolls elements as far as their content goes, and draws a
            /// frame between two scrolls where time passed. Each is over at
            /// once, so no bar shows for it.
            fn scroll(shown: *Shown, wanted: []const Script.Scroll) !void {
                const core = &shown.window.core;
                const document = &shown.plan.page.document;
                for (wanted, 0..) |item, at| {
                    if (at != 0 and wanted[at - 1].time != item.time) {
                        zui.scroll.noteEnd(core);
                        core.scrollbars.bars.clearRetainingCapacity();
                        try shown.window.frame();
                    }
                    for (0..document.len()) |i| {
                        if (document.origin(@intCast(i)) != item.node) continue;
                        if (item.into_view) |into| {
                            if (shown.scrollIntoView(@intCast(i), into)) shown.is_redrawn = true;
                            continue;
                        }
                        // The first box that scrolls is the window's.
                        if (i == 0) {
                            var offset = core.views.items(.tape)[0].clips.items[0].offset;
                            if (item.x) |x| offset.x = if (item.is_relative) offset.x + x else x;
                            if (item.y) |y| offset.y = if (item.is_relative) offset.y + y else y;
                            if (shown.scrollClip(0, offset)) shown.is_redrawn = true;
                            continue;
                        }
                        for (core.views.items(.tape)[0].clips.items, 0..) |clip, index| {
                            if (clip.node != shown.plan.tape_nodes[i]) continue;
                            // CSSOM View counts from where the content starts, and
                            // zui from its top left corner.
                            const tape = &core.views.items(.tape)[0];
                            const start: zui.geometry.Point = zui.scroll.startOf(tape, clip.key);
                            var offset = zui.scroll.hidden.offsetOf(tape, clip.key, &clip);
                            if (item.x) |x| offset.x = if (item.is_relative) offset.x + x else start.x + x;
                            if (item.y) |y| offset.y = if (item.is_relative) offset.y + y else start.y + y;
                            if (shown.scrollClip(@intCast(index), offset)) shown.is_redrawn = true;
                        }
                    }
                }
                zui.scroll.noteEnd(core);
                core.scrollbars.bars.clearRetainingCapacity();
            }

            /// Scrolls each box around `node` that scrolls until it shows there.
            fn scrollIntoView(shown: *Shown, node: Document.Index, into: Script.IntoView) bool {
                const core = &shown.window.core;
                const tape = &core.views.items(.tape)[0];
                const at = shown.plan.tape_nodes[node];
                if (at == declare.Plan.no_node) return false;
                var rect = tape.nodes.items(.rect)[at];
                var has_moved = false;
                var clip = tape.clipAround(at);
                while (clip != zui.Tape.Clip.none) : (clip = tape.clips.items[clip].parent) {
                    const entry = tape.clips.items[clip];
                    if (entry.scroll != .none) {
                        const nearest = entry.reveal(rect);
                        const offset: zui.geometry.Point = .{
                            .x = placed(into.@"inline", nearest.x, rect.x - entry.rect.x, rect.w, entry.rect.w),
                            .y = placed(into.block, nearest.y, rect.y - entry.rect.y, rect.h, entry.rect.h),
                        };
                        if (shown.scrollClip(clip, offset)) has_moved = true;
                    }
                    rect.x -= tape.clips.items[clip].offset.x;
                    rect.y -= tape.clips.items[clip].offset.y;
                }
                return has_moved;
            }

            /// The offset that puts a length `extent` that starts at `start`
            /// where `place` says in a box of `room`.
            fn placed(place: Script.IntoView.Place, nearest: f32, start: f32, extent: f32, room: f32) f32 {
                return switch (place) {
                    .start => start,
                    .center => start + ((extent - room) / 2),
                    .end => start + (extent - room),
                    .nearest => nearest,
                };
            }

            /// Scrolls clip `index` of the page to `offset`, and returns whether
            /// that moves it. A box of `overflow: hidden` moves once the next
            /// frame has laid it out.
            fn scrollClip(shown: *Shown, index: u32, offset: zui.geometry.Point) bool {
                const core = &shown.window.core;
                if (!zui.scroll.hidden.isClosedTo(&core.views.items(.tape)[0].clips.items[index], offset)) return core.scrollTo(0, index, offset);
                _ = zui.scroll.to(core, 0, index, offset, .instant);
                return true;
            }

            /// Moves the window's clock to `time`, in milliseconds.
            fn wait(shown: *Shown, time: u32) !void {
                try shown.window.runTimers(Io.Timestamp.zero.addDuration(.fromMilliseconds(time)));
                try shown.window.runFrameTimers();
            }

            /// Takes what the pointer set in motion to its end, a frame at each
            /// quarter, which draws what moved alone. Returns the picture half
            /// way, in `arena`, and what the same window shows there when it is
            /// drawn whole, or null where nothing moves.
            fn move(shown: *Shown, arena: Allocator) !?[2]Picture {
                if (!shown.window.hasFrameTimers()) return null;
                const core = &shown.window.core;
                const start = @divTrunc(core.scene.animations.now.nanoseconds, std.time.ns_per_ms);
                var pictures: [2]Picture = undefined;
                for (1..5) |quarter| {
                    try shown.wait(@intCast(start + @as(i96, @intCast(quarter * live.transition_ms / 4))));
                    try shown.window.frame();
                    if (quarter != 2) continue;
                    pictures[0] = try copied(arena, shown.picture());
                    core.scene.damageAll();
                    core.is_stale = true;
                    try shown.window.frame();
                    pictures[1] = try copied(arena, shown.picture());
                }
                return pictures;
            }

            /// Draws the whole window again where frames drew what changed
            /// alone, so that the picture of a new window owes nothing to an
            /// earlier one.
            fn redraw(shown: *Shown) !void {
                if (!shown.is_redrawn) return;
                shown.window.core.scene.damageAll();
                shown.window.core.is_stale = true;
                try shown.window.frame();
                shown.is_redrawn = false;
            }

            /// Gives the window the color of the canvas of `next`.
            fn takeCanvas(shown: *Shown, next: *const Shown) void {
                const scene = &shown.window.core.scene;
                if (std.meta.eql(scene.background, next.window.core.scene.background)) return;
                scene.background = next.window.core.scene.background;
                scene.damageAll();
            }

            /// Makes the page of `next`, a new window whose plan holds, the page
            /// of this one, as a program's change of what it shows does.
            fn change(shown: *Shown, renderer: *Self, next: *const Shown) !void {
                const window = &shown.window;
                const page = next.plan.page;
                try shown.wait(page.time);
                for (page.fonts) |font| try renderer.giveFont(window, font);
                if (!std.mem.eql(u8, next.sheet, shown.sheet)) try window.setSheet(next.sheet, null);
                shown.sheet = next.sheet;
                shown.plan = next.plan;
                shown.takeCanvas(next);
                window.invalidate();
                try window.frame();
                try shown.takeFocus();
                try shown.scroll(page.scrolls);
                try window.frame();
            }

            /// Makes the page and the size of `next`, a window whose plan holds,
            /// those of this one, whose sheet and fonts are the same.
            fn turn(shown: *Shown, next: *const Shown) !void {
                const window = &shown.window;
                shown.plan = next.plan;
                shown.takeCanvas(next);
                if (!std.meta.eql(window.core.scene.viewport, next.window.core.scene.viewport)) try window.resize(next.window.core.scene.viewport, 1);
                window.invalidate();
                try shown.settle();
            }

            /// Moves the pointer to `place`, or out of the window for null.
            fn point(shown: *Shown, place: ?zui.geometry.Point) !void {
                try shown.window.dispatch(if (place) |at| .{ .pointer_move = at } else .pointer_leave);
            }

            /// Draws what the last events changed, and no bar that shows for
            /// them.
            fn settle(shown: *Shown) !void {
                try shown.window.frame();
                shown.window.core.scrollbars.bars.clearRetainingCapacity();
                shown.window.core.is_stale = true;
                try shown.window.frame();
                shown.is_redrawn = true;
            }

            /// Moves the pointer onto the element `number` of `marked`, and
            /// returns whether it is over it then. Where others cover it or it
            /// has no box, the pointer is out of the window.
            fn pointAt(shown: *Shown, marked: []const ?live.Marked, number: usize) !bool {
                // A window that waits for a layout finds nothing at a point.
                try shown.leave();
                try shown.settle();
                const found = marked[number] orelse return false;
                var node = found.node;
                const rect = zui.element_rect.placedRect(&shown.window.core, found.view, found.key, &node) orelse return false;
                const points = [_]zui.geometry.Point{ .{ .x = rect.x + (rect.w / 2), .y = rect.y + (rect.h / 2) }, .{ .x = rect.x + 2, .y = rect.y + 2 } };
                for (points) |at| {
                    try shown.point(at);
                    if (shown.window.core.pointer.isOver(found.key)) return true;
                    try shown.leave();
                    try shown.settle();
                }
                return false;
            }

            /// Presses the left button where the pointer is, or lets it go.
            fn press(shown: *Shown, is_pressed: bool) !void {
                try shown.window.dispatch(.{ .pointer_button = .{ .position = shown.window.core.pointer.position orelse .{}, .button = .left, .pressed = is_pressed } });
            }

            /// Lets the button go and moves the pointer out of the window.
            fn leave(shown: *Shown) !void {
                if (shown.window.core.pointer.held != null) try shown.press(false);
                try shown.point(null);
            }

            /// Which rules of `hovers`, for the elements `marks`, hold where the
            /// pointer is, in `arena`. Null where it is over a part of an element,
            /// for which a rule may hold in the window and not in CSS.
            fn rulesHeld(shown: *const Shown, arena: Allocator, marks: live.Marks, hovers: []const live.Hover) Allocator.Error!?[]const bool {
                const pointer = &shown.window.core.pointer;
                for (marks.parts) |key| if (pointer.isOver(key)) return null;
                const are_held = try arena.alloc(bool, hovers.len);
                for (are_held, marks.whole, hovers) |*is_held, of, hover| {
                    is_held.* = of != null and pointer.isOver(of.?.key) and (hover.state == .hover or pointer.held != null);
                }
                return are_held;
            }

            /// Whether CSS has the window show what follows from its past: a
            /// transition runs, or a box keeps the position among several that
            /// it last fit in (css-anchor-position-1 §fallback-apply).
            fn keepsPast(shown: *Shown) bool {
                if (shown.window.hasFrameTimers()) return true;
                for (shown.window.core.views.items(.tape)) |*tape| {
                    const anchors = tape.anchors() orelse continue;
                    for (anchors.entries.items) |*entry| if ((entry.chosen orelse 0) != 0) return true;
                }
                return false;
            }

            /// Scrolls each box as far as it is scrolled in `other`, whose page
            /// is the same.
            fn followScrolls(shown: *Shown, other: *const Shown) !void {
                const core = &shown.window.core;
                const theirs = &other.window.core.views.items(.tape)[0];
                const own = &core.views.items(.tape)[0];
                if (theirs.clips.items.len != own.clips.items.len) return;
                var has_moved = false;
                for (theirs.clips.items, 0..) |clip, i| {
                    if (clip.scroll == .none) continue;
                    // What a box that has not scrolled holds has no start yet, so
                    // each counts from its own.
                    const from = zui.scroll.startOf(theirs, clip.key);
                    const start = zui.scroll.startOf(own, own.clips.items[i].key);
                    if (shown.scrollClip(@intCast(i), .{ .x = start.x + (clip.offset.x - from.x), .y = start.y + (clip.offset.y - from.y) })) has_moved = true;
                }
                if (!has_moved) return;
                zui.scroll.noteEnd(core);
                core.scrollbars.bars.clearRetainingCapacity();
                shown.is_redrawn = true;
            }

            /// What the window shows, until its next frame.
            fn picture(shown: *Shown) Picture {
                const renderer = &shown.window.renderer;
                return .{ .width = renderer.size[0], .height = renderer.size[1], .pixels = renderer.pixels() };
            }

            fn deinit(shown: *Shown) void {
                shown.window.deinit();
                shown.arena.deinit();
            }
        };

        /// Draws `page`, and returns its pixels, which the caller owns. What
        /// its scripts change reaches the window that shows it before.
        pub fn drawPage(renderer: *Self, page: *const Page, report: ?*Report) !Shot {
            const gpa = renderer.gpa;
            const first = if (page.earlier.len != 0) &page.earlier[0] else page;
            var shown: Shown = undefined;
            try shown.init(renderer, first, size, report);
            defer shown.deinit();
            try shown.paintCanvas();
            try shown.scroll(first.scrolls);
            try shown.window.frame();
            var renewed: ?Picture = null;
            errdefer if (renewed) |picture| gpa.free(picture.pixels);
            if (page.earlier.len != 0) {
                // The window points into the plan of each stage.
                const others = try shown.arena.allocator().alloc(Shown, page.earlier.len);
                var made: usize = 0;
                defer for (others[0..made]) |*other| other.deinit();
                for (others, 1..) |*other, i| {
                    const stage = if (i < page.earlier.len) &page.earlier[i] else page;
                    try other.init(renderer, stage, size, null);
                    made += 1;
                    try other.paintCanvas();
                    try shown.change(renderer, other);
                    if (stage != page) continue;
                    if (page.end_time > page.time) {
                        try shown.wait(page.end_time);
                        try shown.window.frame();
                    }
                    // A new window starts its motions anew.
                    if (shown.keepsPast() or std.ascii.findIgnoreCase(page.sheet, "animation") != null) continue;
                    try other.followScrolls(&shown);
                    try other.redraw();
                    if (!fuzzy.measure(shown.picture(), other.picture()).isRounding()) renewed = try copied(gpa, other.picture());
                }
            }
            if (report) |r| try r.takeSkipped(&shown.window.core, shown.sheet_start);
            return .{ .picture = try copied(gpa, shown.picture()), .renewed = renewed };
        }

        /// Makes at most `limit` changes of its own to the page at `path` and
        /// moves the pointer to half as many elements, each in a window that
        /// shows the whole page as one view and in one that cuts it into
        /// views, and undoes each. Returns what a change left
        /// there that a new window does not show, in `arena`, or null for a
        /// page that zui does not run or whose scripts change it. For a person
        /// to look at, it keeps the pictures and names each change on stderr
        /// before it is made.
        pub fn findLive(renderer: *Self, arena: Allocator, path: []const u8, limit: usize, is_shown: bool) !?[]const live.Fault {
            const gpa = renderer.gpa;
            var page = try renderer.open(path) orelse return null;
            defer page.deinit();
            if (page.blocker != null or page.earlier.len != 0) return null;
            const changes = try live.changesOf(arena, &page.document, std.hash.Wyhash.hash(0, path), limit);
            const stages = try arena.alloc(Script.Stage, changes.len + 1);
            for (stages, 0..) |*stage, i| {
                errdefer for (stages[0..i]) |*made| made.document.deinit(gpa);
                const change: live.Change = if (i < changes.len) changes[i] else .{ .kind = .resize };
                stage.* = .{ .document = try live.changed(arena, gpa, &page.document, change), .time = 0 };
            }
            var last = try Page.initStages(gpa, renderer.io, renderer.root, path, stages, 0);
            defer last.deinit();
            if (last.blocker != null) return null;

            var faults: std.ArrayList(live.Fault) = .empty;
            for ([_]bool{ false, true }) |is_cut| {
                var first: Showing = undefined;
                try first.init(renderer, &last, size, is_cut);
                defer first.deinit();
                var living: ?Showing = null;
                defer if (living) |*pair| pair.deinit();
                for (changes, last.earlier) |change, *next| {
                    var what: Io.Writer.Allocating = .init(arena);
                    try change.describe(&page.document, &what.writer);
                    if (is_shown) std.debug.print("{s}{s}\n", .{ if (is_cut) "in views, " else "", what.written() });
                    if (living == null) {
                        living = @as(Showing, undefined);
                        errdefer living = null;
                        try living.?.init(renderer, &last, size, is_cut);
                    }
                    const shown = living.?.top();
                    var other: Showing = undefined;
                    try other.init(renderer, next, if (change.kind == .resize) other_size else size, is_cut);
                    defer other.deinit();
                    for ([_]bool{ false, true }) |is_undone| {
                        const pair = if (is_undone) &first else &other;
                        try shown.turn(pair.top());
                        if (shown.keepsPast()) return faults.items;
                        const difference = fuzzy.measure(shown.picture(), pair.top().picture());
                        if (difference.isRounding()) continue;
                        try faults.append(arena, .{
                            .what = what.written(),
                            .is_cut = is_cut,
                            .is_undone = is_undone,
                            .difference = difference,
                            .shown = if (is_shown) try copied(arena, shown.picture()) else null,
                            .renewed = if (is_shown) try copied(arena, pair.top().picture()) else null,
                        });
                        // The next change starts from a window with no fault.
                        living.?.deinit();
                        living = null;
                        break;
                    }
                }
            }
            try renderer.findHovers(arena, path, &page.document, try live.hoversOf(arena, &page.document, std.hash.Wyhash.hash(1, path), limit / 2), is_shown, &faults);
            return faults.items;
        }

        /// Moves the pointer onto the element of each of `hovers` and off
        /// again in windows of `document`, the page at `path`, and adds to
        /// `faults` what they show that a new window does not, where the rules
        /// hold with no pointer.
        fn findHovers(renderer: *Self, arena: Allocator, path: []const u8, document: *const Document, hovers: []const live.Hover, is_shown: bool, faults: *std.ArrayList(live.Fault)) !void {
            if (hovers.len == 0) return;
            const is_none = try arena.alloc(bool, hovers.len);
            @memset(is_none, false);
            var page = try renderer.hoverPage(arena, path, document, hovers, is_none);
            defer page.deinit();
            // A rule of the page's own holds in no window without a pointer.
            var rules: usize = 0;
            for ([_][]const u8{ ":hover", ":active", ":focus" }) |name| rules += std.mem.count(u8, page.sheet, name);
            if (page.blocker != null or rules != hovers.len) return;
            // Which rules hold while the pointer is over the element of each, or
            // null where one of them moves it away from the pointer or changes
            // what the loader declares, which only a page of one view tells.
            const helds = try arena.alloc(?[]const bool, hovers.len);
            for ([_]bool{ false, true }) |is_cut| {
                var first: Showing = undefined;
                try first.init(renderer, &page, size, is_cut);
                defer first.deinit();
                var living: ?Showing = null;
                defer if (living) |*pair| pair.deinit();
                for (hovers, helds, 0..) |_, *held, number| {
                    if (is_cut and held.* == null) continue;
                    if (living == null) {
                        living = @as(Showing, undefined);
                        errdefer living = null;
                        try living.?.init(renderer, &page, size, is_cut);
                    }
                    const shown = living.?.top();
                    const marks = try live.marksIn(arena, &shown.window.core, hovers.len);
                    const is_over = try shown.pointAt(marks.whole, number);
                    if (is_over and hovers[number].state == .active) {
                        try shown.press(true);
                        // A scrollbar over the element took the press, and may
                        // have scrolled its box.
                        if (shown.window.core.pointer.held == null) {
                            held.* = null;
                            living.?.deinit();
                            living = null;
                            continue;
                        }
                    }
                    const found = if (is_over) try shown.rulesHeld(arena, marks, hovers) else null;
                    if (!is_cut) held.* = if (found != null and !stylesPart(&shown.plan, hovers, found.?)) found else null;
                    const holds = found orelse continue;
                    if (held.* == null or !std.mem.eql(bool, holds, held.*.?)) continue;
                    try shown.settle();
                    const underway = try shown.move(arena);
                    try shown.settle();
                    const core = &shown.window.core;
                    // Of two presses in a row at one place the second selects a
                    // word.
                    const is_kept = !core.hasWork() and !(core.after_paint.is_selection_made and core.selection.isActive()) and std.mem.eql(bool, holds, try shown.rulesHeld(arena, marks, hovers) orelse &.{});
                    if (!is_kept or (!is_cut and try shown.plan.update(shown.arena.allocator(), core))) {
                        held.* = null;
                        living.?.deinit();
                        living = null;
                        continue;
                    }
                    var what: Io.Writer.Allocating = .init(arena);
                    try live.Hover.describeAll(hovers, held.*.?, document, &what.writer);
                    if (is_shown) std.debug.print("{s}{s}\n", .{ if (is_cut) "in views, " else "", what.written() });
                    var next = try renderer.hoverPage(arena, path, document, hovers, held.*.?);
                    defer next.deinit();
                    var other: Showing = undefined;
                    try other.init(renderer, &next, size, is_cut);
                    defer other.deinit();
                    // A scrollbar shows where the pointer is beside it.
                    try other.top().point(shown.window.core.pointer.position);
                    try other.top().settle();
                    for ([_]bool{ false, true }) |is_undone| {
                        const pair = if (is_undone) &first else &other;
                        if (is_undone) {
                            try shown.leave();
                            try shown.settle();
                        }
                        const moved = if (is_undone) try shown.move(arena) else underway;
                        // The canvas takes its color from the page, which the
                        // loader reads.
                        shown.takeCanvas(pair.top());
                        try shown.settle();
                        if (shown.keepsPast()) return;
                        const is_drawn = if (moved) |half| fuzzy.measure(half[0], half[1]).isRounding() else true;
                        const pictures: [2]Picture = if (is_drawn) .{ shown.picture(), pair.top().picture() } else moved.?;
                        const difference = fuzzy.measure(pictures[0], pictures[1]);
                        if (difference.isRounding()) continue;
                        try faults.append(arena, .{
                            .what = what.written(),
                            .is_cut = is_cut,
                            .is_undone = is_undone,
                            .is_underway = !is_drawn,
                            .difference = difference,
                            .shown = if (is_shown) try copied(arena, pictures[0]) else null,
                            .renewed = if (is_shown) try copied(arena, pictures[1]) else null,
                        });
                        living.?.deinit();
                        living = null;
                        break;
                    }
                }
            }
        }

        /// Whether one of `hovers` that `is_held` names styles the element around
        /// its own or the one after it, and the loader declares the one around in
        /// parts: the selector then finds the part that holds its own alone, or
        /// nothing after it where that part ends. So too where one makes a block
        /// of an element that the loader declares in parts, which make no box.
        fn stylesPart(plan: *const declare.Plan, hovers: []const live.Hover, is_held: []const bool) bool {
            for (hovers, is_held) |hover, is_one| {
                if (is_one and (hover.relation == .around or hover.relation == .after) and plan.isBroken(plan.page.document.parent(hover.node).?)) return true;
                if (is_one and hover.blockifies()) for (hover.node..plan.page.document.end(hover.node)) |node| {
                    if (plan.isBroken(@intCast(node))) return true;
                };
            }
            return false;
        }

        /// The page that `document` at `path` is with the rules of `hovers`,
        /// of which those in `is_held` hold with no pointer.
        fn hoverPage(renderer: *Self, arena: Allocator, path: []const u8, document: *const Document, hovers: []const live.Hover, is_held: []const bool) !Page {
            const gpa = renderer.gpa;
            return .init(gpa, renderer.io, renderer.root, path, try live.withHovers(arena, gpa, document, hovers, is_held));
        }

        /// A new window of a page, and where the page is cut into views, the
        /// window of those.
        const Showing = struct {
            whole: Shown,
            cut: ?Shown,

            fn init(pair: *Showing, renderer: *Self, page: *const Page, area: zui.geometry.Size, is_cut: bool) !void {
                try pair.whole.init(renderer, page, area, null);
                errdefer pair.whole.deinit();
                try pair.whole.paintCanvas();
                try pair.whole.redraw();
                pair.cut = null;
                if (!is_cut) return;
                pair.cut = @as(Shown, undefined);
                errdefer pair.cut = null;
                try pair.cut.?.initCut(renderer, &pair.whole);
            }

            fn top(pair: *Showing) *Shown {
                return if (pair.cut) |*cut| cut else &pair.whole;
            }

            fn deinit(pair: *Showing) void {
                if (pair.cut) |*cut| cut.deinit();
                pair.whole.deinit();
            }
        };

        fn copied(gpa: Allocator, picture: Picture) Allocator.Error!Picture {
            return .{ .width = picture.width, .height = picture.height, .pixels = try gpa.dupe(u8, picture.pixels) };
        }

        /// Gives `window` a font file, read once.
        fn giveFont(renderer: *Self, window: *Window, font: Page.Font) !void {
            const gpa = renderer.gpa;
            const entry = try renderer.fonts.getOrPut(gpa, font.name);
            if (!entry.found_existing) {
                entry.key_ptr.* = try gpa.dupe(u8, font.name);
                entry.value_ptr.* = if (font.bytes) |bytes| try gpa.dupe(u8, bytes) else renderer.root.readFileAlloc(renderer.io, font.name, gpa, .limited(64 << 20)) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    error.Canceled => return error.Canceled,
                    else => &.{},
                };
            }
            const bytes = entry.value_ptr.*;
            if (bytes.len == 0) return;
            // A face zui cannot read draws in a fallback, as a browser's
            // does when a download fails.
            _ = window.addFontFile(.{ .name = entry.key_ptr.*, .bytes = bytes }) catch {};
        }
    };
}

/// The canvas's color: the root's background, or the body's when the
/// root's is transparent (css-backgrounds-3 §2.11.2), and null when both
/// are, when that element has no box, and when a clip path of the root cuts
/// the canvas too, which then shows no more than the box of the root. Images
/// and gradients do not reach the canvas, which the report lists among the
/// departures.
fn canvasOf(arena: Allocator, plan: *const declare.Plan, core: anytype) !?Ground {
    const document = &plan.page.document;
    const root_node = plan.tape_nodes[0];
    if (root_node == declare.Plan.no_node) return null;
    const root = try zui.inspect.origins.computedOf(arena, core, .{ .view = 0, .node = root_node });
    if (root.display == .none) return null;
    if (root.layers) |layers| if (layers.clip_path != null) return null;
    if (root.background.a != 0) return .{ .color = faded(root.background, root.opacity), .from = 0 };
    if (isContained(core, root_node)) return null;
    if (!document.is_xml or document.namespace(0) == .html) {
        var children = document.children(0);
        while (children.next()) |child| {
            if (document.kind(child) != .element or !document.isHtml(child, "body")) continue;
            const body_node = plan.tape_nodes[child];
            if (body_node == declare.Plan.no_node) return null;
            const body = try zui.inspect.origins.computedOf(arena, core, .{ .view = 0, .node = body_node });
            if (body.display == .none or body.display == .contents) return null;
            if (body.background.a != 0 and !isContained(core, body_node)) return .{ .color = faded(body.background, root.opacity), .from = child };
            return null;
        }
    }
    return null;
}

/// The color that an element gives the canvas.
const Ground = struct {
    color: zui.geometry.Color,
    from: Document.Index,
};

fn faded(color: zui.geometry.Color, opacity: f32) zui.geometry.Color {
    return zui.color.withAlpha(color, @as(f32, @floatFromInt(color.a)) / 255 * opacity);
}

/// Whether the element at `node` of the root's tape has containment, which
/// keeps the body's background its own (css-contain-2 §contain-property).
fn isContained(core: anytype, node: u32) bool {
    for (core.views.items(.tape)[0].rare_layouts.items) |record| {
        if (record.node == node) return record.contain != zui.Tape.RareLayout.Contain.none;
    }
    return false;
}

/// What a run learns of a page beyond its outcome, for the report.
pub const Report = struct {
    gpa: Allocator,
    /// Each name zui dropped from the page's sheet or passed over, with
    /// why.
    causes: std.ArrayList([]const u8) = .empty,
    /// How many errors zui reported in the page's sheet that dropped a
    /// declaration or a rule, and how many of those are for a property zui
    /// does not draw or a value it cannot read.
    drops: u32 = 0,
    unmapped: u32 = 0,

    pub fn deinit(report: *Report) void {
        for (report.causes.items) |cause| report.gpa.free(cause);
        report.causes.deinit(report.gpa);
    }

    fn add(report: *Report, comptime fmt: []const u8, args: anytype) !void {
        const cause = try report.gpa.print(fmt, args);
        for (report.causes.items) |seen| if (std.mem.eql(u8, seen, cause)) {
            report.gpa.free(cause);
            return;
        };
        try report.causes.append(report.gpa, cause);
    }

    /// Takes what the loader had to say of `page`.
    pub fn take(report: *Report, page: *const Page) !void {
        if (page.closed != 0) try report.add("the end of a sheet closed what it cut off", .{});
        if (page.document.is_quirks) try report.add("quirks mode", .{});
    }

    /// Takes the errors zui reported in the page's sheet from byte `start`
    /// of it on, which leaves out the user agent sheet: what its parser
    /// dropped, and each declaration whose property zui does not draw or
    /// whose value it cannot read.
    pub fn takeErrors(report: *Report, diagnostics: zui.css.Diagnostics, start: usize) !void {
        for (diagnostics.errors) |err| {
            if (err.loc.start < start) continue;
            const found = firstLine(err.loc.slice(diagnostics.source));
            if (err.dropped != .nothing) report.drops += 1;
            switch (err.tag) {
                .unmapped_property => {
                    report.unmapped += 1;
                    try report.add("skipped property {s}", .{found});
                },
                .unmapped_value => {
                    report.unmapped += 1;
                    try report.add("skipped value {s}", .{found});
                },
                else => try report.add("{t} {s}", .{ err.tag, found }),
            }
        }
    }

    /// Takes the declarations the cascade of `core` passed over, from byte
    /// `start` of its sheet on, because they stand inside a group rule
    /// whose condition zui does not decide yet.
    pub fn takeSkipped(report: *Report, core: anytype, start: usize) !void {
        const styles = core.styles orelse return;
        const rules = &styles.rules;
        for (rules.skipped) |skipped| {
            if (skipped.reason != .condition) continue;
            const declaration = rules.sheet.declarations[skipped.declaration];
            const loc = rules.sheet.tokens[declaration.name].loc;
            if (loc.start < start) continue;
            try report.add("skipped {t} {s}", .{ skipped.reason, loc.slice(rules.sheet.source) });
        }
    }
};

/// The first line of `text`, cut to sixty bytes at the start of a UTF-8
/// sequence.
fn firstLine(text: []const u8) []const u8 {
    const line = text[0 .. std.mem.findAny(u8, text, "\r\n") orelse text.len];
    var end = @min(line.len, 60);
    while (end < line.len and end > 0 and (line[end] & 0xc0) == 0x80) end -= 1;
    return line[0..end];
}
