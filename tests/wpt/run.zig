//! Runs one test. For a reference test zui draws the test and its references
//! at 800 by 600, as wptrunner does, and walks the pairs to compare as
//! wptrunner's `RefTestImplementation` does, under the difference the left
//! page allows. For a test of positions it lays the page out and compares
//! where the elements stand.
//! `Renderer` keeps the fonts, the user agent sheet and the last pictures
//! across the tests of one worker, since many tests share a reference.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const zui = @import("zui");
const Picture = @import("compare").Picture;
const Document = @import("Document.zig");
const Page = @import("Page.zig");
const declare = @import("declare.zig");
const namespaces = @import("namespaces.zig");
const positions = @import("positions.zig");
const fuzzy = @import("fuzzy.zig");
const scrolls = @import("scrolls.zig");

/// The size of wptrunner's window for a reference test.
pub const size: zui.geometry.Size = .{ .w = 800, .h = 600 };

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
    not_run: Page.Blocker,

    pub fn deinit(outcome: Outcome, gpa: Allocator) void {
        switch (outcome) {
            .pass => {},
            .fail => |failure| {
                gpa.free(failure.left);
                gpa.free(failure.right);
            },
            .misplaced => |misplaced| gpa.free(misplaced.differences),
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

/// What a test of positions found out of place.
pub const Misplaced = struct {
    /// How many of its numbers did not hold, and how many were compared.
    failed: usize,
    count: usize,
    /// Each that did not hold, in words, one a line.
    differences: []const u8,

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

        /// What drawing a page gave.
        pub const Drawn = union(enum) {
            picture: Picture,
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
                .picture => |picture| renderer.gpa.free(picture.pixels),
                .not_run => |blocker| renderer.gpa.free(blocker.detail),
            }
        }

        /// Runs the test at `path`, a path from the root.
        pub fn runTest(renderer: *Self, path: []const u8, report: ?*Report) !Outcome {
            var test_page = try renderer.open(path);
            defer if (test_page) |*page| page.deinit();
            const gpa = renderer.gpa;
            const page = &(test_page orelse return notRun(gpa, .resource, path));
            if (page.blocker) |blocker| return notRun(gpa, blocker.reason, blocker.detail);
            if (page.selectors) |selectors| return renderer.comparePositions(page, selectors, report);
            if (page.references.len == 0) return notRun(gpa, .malformed, "no reference");
            if (report) |r| try r.take(page);

            const Pair = struct { left: []const u8, right: []const u8, relation: Page.Relation };
            var stack: std.ArrayList(Pair) = .empty;
            defer stack.deinit(gpa);
            var paths: std.heap.ArenaAllocator = .init(gpa);
            defer paths.deinit();
            const arena = paths.allocator();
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
            var last: ?Failure = null;
            var is_first = true;
            while (stack.pop()) |pair| {
                defer is_first = false;
                const left = try renderer.draw(pair.left, if (is_first) report else null);
                if (left == .not_run) return notRun(gpa, left.not_run.reason, left.not_run.detail);
                const right = try renderer.draw(pair.right, null);
                if (right == .not_run) return notRun(gpa, right.not_run.reason, right.not_run.detail);
                const difference = fuzzy.measure(left.picture, right.picture);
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
                    if (pushed == 0) return .pass;
                    continue;
                }
                last = .{ .left = pair.left, .right = pair.right, .relation = pair.relation, .difference = difference };
            }
            const failure = last.?;
            return .{ .fail = .{
                .left = try gpa.dupe(u8, failure.left),
                .right = try gpa.dupe(u8, failure.right),
                .relation = failure.relation,
                .difference = failure.difference,
            } };
        }

        /// Runs `page`, a test of positions that picks its elements by
        /// `selectors`. It passes when every number it holds was compared and
        /// holds.
        fn comparePositions(renderer: *Self, page: *const Page, selectors: []const []const u8, report: ?*Report) !Outcome {
            const gpa = renderer.gpa;
            if (report) |r| try r.take(page);
            var shown: Shown = undefined;
            try shown.init(renderer, page, report);
            defer shown.deinit();
            if (report) |r| try r.takeSkipped(&shown.window.core, shown.sheet_start);
            const compared = try positions.compare(shown.arena.allocator(), &shown.plan, &shown.window.core, size, selectors);
            if (compared.failed != 0) return .{ .misplaced = .{ .failed = compared.failed, .count = compared.count, .differences = try gpa.dupe(u8, compared.differences.items) } };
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
            return try Page.init(gpa, renderer.io, renderer.root, path, document);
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
                break :drawn .{ .picture = try renderer.drawPage(&page, report) };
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

            /// Shows `page`, at a place that stays, since the window points
            /// into it.
            fn init(shown: *Shown, renderer: *Self, page: *const Page, report: ?*Report) !void {
                shown.arena = .init(renderer.gpa);
                errdefer shown.arena.deinit();
                const arena = shown.arena.allocator();
                shown.plan = try .init(arena, page);
                shown.context = {};
                shown.window = try .initShared(renderer.gpa, renderer.io, &shown.context, declare.Root, .{ .plan = &shown.plan }, .{
                    .size = size,
                    .background = .rgb(0xffffff),
                }, renderer.text_options);
                const window = &shown.window;
                errdefer window.deinit();
                window.core.scene.images.dir = renderer.root;
                try renderer.giveFont(window, .{ .name = "fonts/Ahem.ttf" });
                for (page.fonts) |font| try renderer.giveFont(window, font);

                // zui reads the page's sheets as they are: an error drops what
                // CSS drops for it, and the diagnostics say what.
                const own_sheet = if (page.has_namespaces) namespaces.html_ua_sheet else ua_sheet;
                shown.sheet_start = own_sheet.len + 1;
                const sheet = try std.mem.concat(arena, u8, &.{ own_sheet, "\n", page.sheet });
                var diagnostics: zui.css.Diagnostics = .{};
                try window.setSheet(sheet, &diagnostics);
                if (report) |r| try r.takeErrors(diagnostics, shown.sheet_start);
                try window.frame();
                shown.is_redrawn = false;
                for (1..max_passes) |_| {
                    if (!try shown.plan.update(arena, &window.core)) break;
                    shown.is_redrawn = true;
                    window.invalidate();
                    try window.frame();
                }
            }

            /// Scrolls the element of `scroll` as far as its content goes,
            /// and returns whether it moved.
            fn scrollTo(shown: *Shown, scroll: scrolls.Scroll) bool {
                const n = shown.plan.tape_nodes[scroll.node];
                const core = &shown.window.core;
                for (core.views.items(.tape)[0].clips.items, 0..) |clip, i| {
                    if (clip.node != n or clip.scroll == .none) continue;
                    var offset = clip.offset;
                    switch (scroll.axis) {
                        .top => offset.y = scroll.offset,
                        .left => offset.x = scroll.offset,
                    }
                    return core.scrollTo(0, @intCast(i), offset);
                }
                return false;
            }

            fn deinit(shown: *Shown) void {
                shown.window.deinit();
                shown.arena.deinit();
            }
        };

        /// Draws `page`, and returns its pixels, which the caller owns.
        pub fn drawPage(renderer: *Self, page: *const Page, report: ?*Report) !Picture {
            const gpa = renderer.gpa;
            var shown: Shown = undefined;
            try shown.init(renderer, page, report);
            defer shown.deinit();
            const window = &shown.window;
            var is_redrawn = shown.is_redrawn;
            if (try canvasOf(shown.arena.allocator(), &shown.plan, &window.core)) |ground| {
                const canvas = zui.color.over(ground.color, window.core.scene.background);
                if (!std.meta.eql(canvas, window.core.scene.background)) {
                    // The canvas shows it once.
                    if (ground.color.a != 255) shown.plan.boxes[ground.from] = shown.plan.boxes[ground.from].with(.{ .background = .transparent });
                    // A resize to the same size makes the next frame draw
                    // every pixel, where it would draw only what changed.
                    window.core.scene.background = canvas;
                    try window.resize(size, 1);
                    window.invalidate();
                    try window.frame();
                    is_redrawn = false;
                }
            }
            for (try scrolls.of(shown.arena.allocator(), &page.document)) |scroll| is_redrawn = shown.scrollTo(scroll) or is_redrawn;
            if (is_redrawn) {
                // A frame after another draws only what changed, which
                // misses the ink of a text past its line box.
                window.core.scene.damageAll();
                window.core.is_stale = true;
                try window.frame();
            }
            if (report) |r| try r.takeSkipped(&window.core, shown.sheet_start);
            return .{
                .width = window.renderer.size[0],
                .height = window.renderer.size[1],
                .pixels = try gpa.dupe(u8, window.renderer.pixels()),
            };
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
