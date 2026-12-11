//! Running one reference test: zui draws the test and its references in a
//! window of the software renderer, 800 by 600 pixels as wptrunner's are,
//! and compares the pictures as wptrunner's `RefTestImplementation` does
//! (tools/wptrunner/wptrunner/executors/base.py): a depth-first walk over
//! the pairs to compare, where a pair that holds goes on to the references
//! of its right side, and the test passes when a pair holds whose right
//! side has none. A `match` pair holds when the pictures are equal and a
//! `mismatch` pair when they are not, equal as `fuzzy.isEqual` says under
//! the difference the left page allows.
//!
//! `Renderer` keeps what one worker reuses across tests: the font files,
//! the user agent sheet and the pictures it drew last, since many tests
//! share a reference. Modelled on `tests/reftest/main.zig`, whose `run`
//! draws one test in a window and compares it, and on std/Build/Cache.zig
//! for the pictures it keeps by path.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const zui = @import("zui");
const Picture = @import("compare").Picture;
const Document = @import("Document.zig");
const Page = @import("Page.zig");
const declare = @import("declare.zig");
const fuzzy = @import("fuzzy.zig");
const recover = @import("recover.zig");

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
    not_run: Page.Blocker,

    pub fn deinit(outcome: Outcome, gpa: Allocator) void {
        switch (outcome) {
            .pass => {},
            .fail => |failure| {
                gpa.free(failure.left);
                gpa.free(failure.right);
            },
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
        /// What recovery cut out of the user agent sheet, once.
        ua: [:0]const u8 = "",
        ua_drops: std.ArrayList(recover.Drop) = .empty,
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
            var renderer: Self = .{ .gpa = gpa, .io = io, .root = root, .load = load, .text_options = text_options };
            errdefer renderer.deinit();
            renderer.ua = try recover.recover(gpa, ua_sheet, &renderer.ua_drops);
            return renderer;
        }

        pub fn deinit(renderer: *Self) void {
            const gpa = renderer.gpa;
            for (renderer.fonts.keys(), renderer.fonts.values()) |path, bytes| {
                gpa.free(path);
                gpa.free(bytes);
            }
            renderer.fonts.deinit(gpa);
            if (renderer.ua.len != 0) gpa.free(renderer.ua);
            for (renderer.ua_drops.items) |drop| gpa.free(drop.lexeme);
            renderer.ua_drops.deinit(gpa);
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

        /// Draws `page`, and returns its pixels, which the caller owns.
        pub fn drawPage(renderer: *Self, page: *const Page, report: ?*Report) !Picture {
            const gpa = renderer.gpa;
            var arena_state: std.heap.ArenaAllocator = .init(gpa);
            defer arena_state.deinit();
            const arena = arena_state.allocator();
            var plan: declare.Plan = try .init(arena, page);

            var none: void = {};
            var window: Window = try .initShared(gpa, renderer.io, &none, declare.Root, .{ .plan = &plan }, .{
                .size = size,
                .background = .rgb(0xffffff),
            }, renderer.text_options);
            defer window.deinit();
            window.core.scene.images.dir = renderer.root;
            try renderer.giveFont(&window, "fonts/Ahem.ttf");
            for (page.fonts) |path| try renderer.giveFont(&window, path);

            const sheet = try std.mem.concat(arena, u8, &.{ renderer.ua, "\n", page.sheet });
            window.setSheet(sheet, null) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                // Recovery left nothing zui refuses, so this is a gap of
                // the recovery, and the page draws with the agent sheet.
                error.ParseCss => try window.setSheet(renderer.ua, null),
            };
            try window.frame();
            for (1..max_passes) |_| {
                if (!try plan.update(arena, &window.core)) break;
                window.invalidate();
                try window.frame();
            }
            if (try canvasOf(arena, &plan, &window.core)) |canvas| {
                if (!std.meta.eql(canvas, window.core.scene.background)) {
                    // A resize to the same size makes the next frame draw
                    // every pixel, where it would draw only what changed.
                    window.core.scene.background = canvas;
                    try window.resize(size, 1);
                    window.invalidate();
                    try window.frame();
                }
            }
            if (report) |r| try r.takeSkipped(&window.core, renderer.ua.len + 1);
            return .{
                .width = window.renderer.size[0],
                .height = window.renderer.size[1],
                .pixels = try gpa.dupe(u8, window.renderer.pixels()),
            };
        }

        /// Gives `window` the font file at `path`, read once.
        fn giveFont(renderer: *Self, window: *Window, path: []const u8) !void {
            const gpa = renderer.gpa;
            const entry = try renderer.fonts.getOrPut(gpa, path);
            if (!entry.found_existing) {
                entry.key_ptr.* = try gpa.dupe(u8, path);
                entry.value_ptr.* = renderer.root.readFileAlloc(renderer.io, path, gpa, .limited(64 << 20)) catch |err| switch (err) {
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

/// The canvas's color: the root element's background, or the body's when
/// the root's is transparent, as css-backgrounds-3 §2.11.2 propagates it.
/// Null when both are transparent, and when the body has no box, as §2.11
/// leaves the canvas transparent for one of `display: none`. A root of
/// `display: none` still gives its color, which
/// `css/CSS2/box-display/root-box-003.xht` expects against §2.11:
/// `.audit/probes/backgrounds-wpt/README.md` has the patch that waits for
/// the owner's word on that test. An image or a gradient does not go to
/// the canvas, which the report lists among the departures.
fn canvasOf(arena: Allocator, plan: *const declare.Plan, core: anytype) !?zui.geometry.Color {
    const document = &plan.page.document;
    const root_node = plan.tape_nodes[0];
    if (root_node == declare.Plan.no_node) return null;
    const root = try zui.inspect.origins.computedOf(arena, core, .{ .view = 0, .node = root_node });
    if (root.background.a != 0) return root.background;
    if (!document.is_xml or document.namespace(0) == .html) {
        var children = document.children(0);
        while (children.next()) |child| {
            if (document.kind(child) != .element or !document.isHtml(child, "body")) continue;
            const body_node = plan.tape_nodes[child];
            if (body_node == declare.Plan.no_node) return null;
            const body = try zui.inspect.origins.computedOf(arena, core, .{ .view = 0, .node = body_node });
            if (body.display == .none or body.display == .contents) return null;
            if (body.background.a != 0) return body.background;
            return null;
        }
    }
    return null;
}

/// What a run learns of a page beyond its outcome, for the report.
pub const Report = struct {
    gpa: Allocator,
    /// Each name recovery or the cascade passed over, with why.
    causes: std.ArrayList([]const u8) = .empty,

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

    /// Takes what recovery cut out of `page`'s sheet.
    pub fn take(report: *Report, page: *const Page) !void {
        for (page.drops) |drop| try report.add("{t} {s}", .{ drop.tag, firstLine(drop.lexeme) });
        if (page.document.is_quirks) try report.add("quirks mode", .{});
    }

    /// Takes the declarations the cascade of `core` passed over from byte
    /// `start` of its sheet on, which leaves out the user agent sheet.
    pub fn takeSkipped(report: *Report, core: anytype, start: usize) !void {
        const styles = core.styles orelse return;
        const rules = &styles.rules;
        for (rules.skipped) |skipped| {
            switch (skipped.reason) {
                .property, .value, .condition => {},
                else => continue,
            }
            const declaration = rules.sheet.declarations[skipped.declaration];
            const loc = rules.sheet.tokens[declaration.name].loc;
            if (loc.start < start) continue;
            const name = loc.slice(rules.sheet.source);
            if (skipped.reason == .property and isReadElsewhere(name)) continue;
            try report.add("skipped {t} {s}", .{ skipped.reason, name });
        }
    }
};

/// The properties that the cascade lists as skipped, since no field of its
/// `Style` holds them, but that zui's generated content and counters read
/// from the sheet themselves (`src/css/cascade/Generated.zig` and
/// `src/css/cascade/Counters.zig`), so that a test's use of one is no
/// cause. Modelled on `Token.keywords` of std/zig/tokenizer.zig.
const read_elsewhere = std.StaticStringMap(void).initComptime(.{
    .{"content"},         .{"quotes"},            .{"list-style"},
    .{"list-style-type"}, .{"list-style-image"},  .{"list-style-position"},
    .{"counter-reset"},   .{"counter-increment"}, .{"counter-set"},
});

fn isReadElsewhere(name: []const u8) bool {
    var buffer: [32]u8 = undefined;
    if (name.len > buffer.len) return false;
    const lower = buffer[0..name.len];
    std.ascii.lowerString(lower, name);
    return read_elsewhere.has(lower);
}

/// The first line of `text`, cut to sixty bytes at the start of a UTF-8
/// sequence.
fn firstLine(text: []const u8) []const u8 {
    const line = text[0 .. std.mem.findAny(u8, text, "\r\n") orelse text.len];
    var end = @min(line.len, 60);
    while (end < line.len and end > 0 and (line[end] & 0xc0) == 0x80) end -= 1;
    return line[0..end];
}
