//! Runs the reference tests: draws each test's elements with zui, compares
//! the picture with WebKitGTK's picture of the same page, and fails when one
//! differs. `zig build reftest` renders the references and runs this.
//!
//!     reftest <references-dir> <out-dir> [name...]
//!
//! `<references-dir>` holds `<name>.png` for each test, as `reference.sh`
//! writes them. For each test, `<out-dir>` gets `<name>.zui.png`,
//! `<name>.webkit.png` and `<name>.diff.png`, and `report.txt` gets one line.
//! Names after the two directories run those tests alone.
//!
//! A test is a directory beside this file with `test.html` and `test.zig`.
//! `test.zig` declares `pub fn declare(ui: *zui.Ui) void`, the same
//! elements and styles as the page, inside the body that `Page` opens in a
//! window of `size` whose background is white. Each one is listed in
//! `tests` below, as std.zig lists the files of std, and a page with no
//! entry there fails the run.
//!
//! A page whose `<style id="sheet">` holds rules for zui to read at run
//! time styles zui's window with the same text, through `Options.sheet`,
//! as `pageSheet` finds it. The other `<style>` of such a page puts its
//! resets in a layer before the sheet's, `@layer zui`, which stands for
//! zui's defaults, so that the sheet's layers and keywords roll back to the
//! same values on both sides.
//!
//! A page whose `<meta name="sizes" content="360x300 560x300 800x300">`
//! lists sizes is drawn and compared once at each, as `pageSizes` reads
//! them, against `<name>@<width>x<height>.png`, and reported as a test of
//! that name, so that a page of media and container queries is checked on
//! each side of its breakpoints. A page whose
//! `<meta name="prefers" content="dark">` asks for a dark color scheme
//! gives zui's window that preference, as `pagePreferences` reads it.
//!
//! A page whose `<meta name="input" content="...">` holds steps has them
//! done to both sides before the pictures are taken, as `pageInput` reads
//! them, so that a test can show what hover, press and focus match.
//!
//! A test whose two sides differ for a reason zui has yet to fix declares
//! `pub const known_difference`, a sentence that says the reason. The run
//! reports it as known and does not fail for it. Once it passes, the run
//! fails until the declaration goes, so a fix cannot go unnoticed.
//!
//! Modelled on Zig's test runner, `lib/compiler/test_runner.zig`, which runs
//! each test of a list, counts what passed, and fails the process when one
//! failed.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const zui = @import("zui");
const compare = @import("compare.zig");
const NativeText = @import("text");

/// Every test, by the name of its directory.
const tests = .{
    .{ "align-cross", @import("align-cross/test.zig") },
    .{ "align-main", @import("align-main/test.zig") },
    .{ "block-auto-margins", @import("block-auto-margins/test.zig") },
    .{ "block-collapse-empty", @import("block-collapse-empty/test.zig") },
    .{ "block-collapse-parent", @import("block-collapse-parent/test.zig") },
    .{ "block-collapse-siblings", @import("block-collapse-siblings/test.zig") },
    .{ "block-contexts", @import("block-contexts/test.zig") },
    .{ "block-flow", @import("block-flow/test.zig") },
    .{ "block-limits", @import("block-limits/test.zig") },
    .{ "block-list", @import("block-list/test.zig") },
    .{ "block-min-height", @import("block-min-height/test.zig") },
    .{ "block-percent", @import("block-percent/test.zig") },
    .{ "borders", @import("borders/test.zig") },
    .{ "card", @import("card/test.zig") },
    .{ "cascade-attached", @import("cascade-attached/test.zig") },
    .{ "cascade-important", @import("cascade-important/test.zig") },
    .{ "cascade-keywords", @import("cascade-keywords/test.zig") },
    .{ "cascade-layers", @import("cascade-layers/test.zig") },
    .{ "cascade-nesting", @import("cascade-nesting/test.zig") },
    .{ "cascade-specificity", @import("cascade-specificity/test.zig") },
    .{ "column", @import("column/test.zig") },
    .{ "display-contents", @import("display-contents/test.zig") },
    .{ "display-none", @import("display-none/test.zig") },
    .{ "fit", @import("fit/test.zig") },
    .{ "flex-align", @import("flex-align/test.zig") },
    .{ "flex-column-wrap", @import("flex-column-wrap/test.zig") },
    .{ "flex-grow", @import("flex-grow/test.zig") },
    .{ "flex-justify", @import("flex-justify/test.zig") },
    .{ "flex-sizing", @import("flex-sizing/test.zig") },
    .{ "flex-wrap", @import("flex-wrap/test.zig") },
    .{ "grid-areas", @import("grid-areas/test.zig") },
    .{ "grid-auto", @import("grid-auto/test.zig") },
    .{ "grid-auto-fill", @import("grid-auto-fill/test.zig") },
    .{ "grid-auto-fit", @import("grid-auto-fit/test.zig") },
    .{ "grid-column-flow", @import("grid-column-flow/test.zig") },
    .{ "grid-content-sized", @import("grid-content-sized/test.zig") },
    .{ "grid-content-space", @import("grid-content-space/test.zig") },
    .{ "grid-dense", @import("grid-dense/test.zig") },
    .{ "grid-fr-rows", @import("grid-fr-rows/test.zig") },
    .{ "grid-lines", @import("grid-lines/test.zig") },
    .{ "grid-minmax", @import("grid-minmax/test.zig") },
    .{ "grid-self-align", @import("grid-self-align/test.zig") },
    .{ "grid-spanning", @import("grid-spanning/test.zig") },
    .{ "grid-subgrid-cards", @import("grid-subgrid-cards/test.zig") },
    .{ "grid-subgrid-padding", @import("grid-subgrid-padding/test.zig") },
    .{ "grid-tracks", @import("grid-tracks/test.zig") },
    .{ "grow", @import("grow/test.zig") },
    .{ "image-fit", @import("image-fit/test.zig") },
    .{ "image-position", @import("image-position/test.zig") },
    .{ "inherit-depth", @import("inherit-depth/test.zig") },
    .{ "inherit-keywords", @import("inherit-keywords/test.zig") },
    .{ "inherit-type", @import("inherit-type/test.zig") },
    .{ "inherit-views", @import("inherit-views/test.zig") },
    .{ "invalidate-active", @import("invalidate-active/test.zig") },
    .{ "invalidate-focus", @import("invalidate-focus/test.zig") },
    .{ "invalidate-hover", @import("invalidate-hover/test.zig") },
    .{ "invalidate-hover-layout", @import("invalidate-hover-layout/test.zig") },
    .{ "invalidate-views", @import("invalidate-views/test.zig") },
    .{ "map-flex-order", @import("map-flex-order/test.zig") },
    .{ "map-grid-areas", @import("map-grid-areas/test.zig") },
    .{ "map-limits", @import("map-limits/test.zig") },
    .{ "map-margins", @import("map-margins/test.zig") },
    .{ "map-overflow", @import("map-overflow/test.zig") },
    .{ "map-perspective", @import("map-perspective/test.zig") },
    .{ "map-position", @import("map-position/test.zig") },
    .{ "map-transforms", @import("map-transforms/test.zig") },
    .{ "motion-keyframes-box", @import("motion-keyframes-box/test.zig") },
    .{ "motion-keyframes-colors", @import("motion-keyframes-colors/test.zig") },
    .{ "motion-keyframes-direction", @import("motion-keyframes-direction/test.zig") },
    .{ "motion-keyframes-timing", @import("motion-keyframes-timing/test.zig") },
    .{ "path-dash", @import("path-dash/test.zig") },
    .{ "path-fill", @import("path-fill/test.zig") },
    .{ "path-stroke", @import("path-stroke/test.zig") },
    .{ "path-viewbox", @import("path-viewbox/test.zig") },
    .{ "percent", @import("percent/test.zig") },
    .{ "position-absolute", @import("position-absolute/test.zig") },
    .{ "position-clip", @import("position-clip/test.zig") },
    .{ "position-fixed", @import("position-fixed/test.zig") },
    .{ "position-opacity", @import("position-opacity/test.zig") },
    .{ "position-percent", @import("position-percent/test.zig") },
    .{ "position-relative", @import("position-relative/test.zig") },
    .{ "position-static", @import("position-static/test.zig") },
    .{ "position-sticky", @import("position-sticky/test.zig") },
    .{ "position-z-negative", @import("position-z-negative/test.zig") },
    .{ "position-z-positive", @import("position-z-positive/test.zig") },
    .{ "query-breakpoints", @import("query-breakpoints/test.zig") },
    .{ "query-cascade", @import("query-cascade/test.zig") },
    .{ "query-container", @import("query-container/test.zig") },
    .{ "query-container-named", @import("query-container-named/test.zig") },
    .{ "query-dark", @import("query-dark/test.zig") },
    .{ "query-ranges", @import("query-ranges/test.zig") },
    .{ "query-supports", @import("query-supports/test.zig") },
    .{ "radii", @import("radii/test.zig") },
    .{ "row", @import("row/test.zig") },
    .{ "text", @import("text/test.zig") },
    .{ "text-width", @import("text-width/test.zig") },
    .{ "text-wrap", @import("text-wrap/test.zig") },
};

/// The size of the page and of the window, in pixels at scale 1. The script
/// that renders the references uses the same size.
pub const size: zui.geometry.Size = .{ .w = 400, .h = 300 };

/// The software renderer and the native text stack, under the frame
/// pipeline a real window runs.
const Backend = struct {
    pub const Renderer = zui.software.Renderer;
    pub const Text = NativeText;
};

/// The window's text stack has the machine's fonts turned off, so that every
/// family is the Inter that the pages load with `@font-face`.
const text_options: zui.text.System(Backend.Text).Options = .{ .stack = .{ .system_fonts = false } };

/// The root view of a test's window: the page's body, a column as large as
/// the window whose children start at its top left and fit their content,
/// and inside it the test's elements. Every page styles its body the same:
/// `display: flex; flex-direction: column; align-items: flex-start`.
fn Page(comptime Test: type) type {
    return struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *zui.Ui, _: Props) !void {
            const body = ui.open(.{ .width = .fill, .height = .fill });
            defer ui.close(body);
            Test.declare(ui);
        }
    };
}

const white: zui.geometry.Color = .rgb(0xffffff);

/// What became of one test.
const Verdict = enum {
    pass,
    fail,
    /// It differs, and it declares why.
    known,
    /// It declares a difference, and it passes.
    fixed,

    fn label(verdict: Verdict) []const u8 {
        return switch (verdict) {
            .pass => "pass",
            .fail => "FAIL",
            .known => "known difference",
            .fixed => "FAIL, passes but is marked known",
        };
    }
};

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 3) std.process.fatal("usage: {s} <references-dir> <out-dir> [name...]", .{args[0]});
    const names = args[3..];

    const cwd: Io.Dir = .cwd();
    var references = cwd.openDir(io, args[1], .{ .iterate = true }) catch |err|
        std.process.fatal("cannot open the references in {s}: {t}", .{ args[1], err });
    defer references.close(io);
    var out = cwd.createDirPathOpen(io, args[2], .{}) catch |err|
        std.process.fatal("cannot make {s}: {t}", .{ args[2], err });
    defer out.close(io);

    for (names) |name| {
        if (!isListed(name)) std.process.fatal("no test is named {s}", .{name});
    }
    if (names.len == 0) try checkListed(io, references);

    var report: std.Io.Writer.Allocating = .init(gpa);
    defer report.deinit();
    var counts: std.EnumArray(Verdict, u32) = .initFill(0);
    inline for (tests) |entry| {
        const name = entry[0];
        const case = entry[1];
        if (names.len == 0 or isNamed(names, name)) inline for (comptime pageSizes(name)) |page_size| {
            const picture = comptime pictureName(name, page_size);
            const result = try run(gpa, io, references, out, name, picture, page_size.size, case);
            const known: ?[]const u8 = if (@hasDecl(case, "known_difference")) case.known_difference else null;
            const verdict: Verdict = if (known == null)
                (if (result.isPass()) .pass else .fail)
            else
                (if (result.isPass()) .fixed else .known);
            counts.getPtr(verdict).* += 1;
            try report.writer.print("{s}: {s}, {f}\n", .{ picture, verdict.label(), result });
            if (known) |reason| try report.writer.print("  known difference: {s}\n", .{reason});
            if (verdict == .fixed) try report.writer.print("  it passes now: delete `known_difference` from tests/reftest/{s}/test.zig\n", .{name});
        };
    }
    try report.writer.print("{d} passed, {d} failed, {d} known to differ, {d} pass but are marked known\n", .{
        counts.get(.pass),
        counts.get(.fail),
        counts.get(.known),
        counts.get(.fixed),
    });

    try out.writeFile(io, .{ .sub_path = "report.txt", .data = report.written() });
    std.debug.print("{s}pictures in {s}\n", .{ report.written(), args[2] });
    if (counts.get(.fail) != 0 or counts.get(.fixed) != 0) std.process.exit(1);
}

/// Draws one test with zui in a window of `window_size`, compares it with
/// its reference `picture`, and writes the three pictures.
fn run(gpa: Allocator, io: Io, references: Io.Dir, out: Io.Dir, comptime name: []const u8, comptime picture: []const u8, window_size: zui.geometry.Size, comptime Test: type) !compare.Result {
    var none: void = {};
    var window: zui.Window(Backend) = try .initShared(gpa, io, &none, Page(Test), .{}, .{
        .size = window_size,
        .background = white,
        .sheet = comptime pageSheet(name),
        .preferences = comptime pagePreferences(name),
    }, text_options);
    defer window.deinit();
    try window.frame();
    try act(&window, comptime pageInput(name));
    const actual: compare.Picture = .{
        .width = window.renderer.size[0],
        .height = window.renderer.size[1],
        .pixels = window.renderer.pixels(),
    };

    const bytes = references.readFileAlloc(io, picture ++ ".png", gpa, .limited(64 << 20)) catch |err|
        std.process.fatal("cannot read the reference {s}.png: {t}", .{ picture, err });
    defer gpa.free(bytes);
    var reference = try zui.image.decode(gpa, bytes);
    defer reference.deinit(gpa);
    if (reference.width != actual.width or reference.height != actual.height) {
        std.process.fatal("{s}: the reference is {d}x{d} and zui drew {d}x{d}", .{ picture, reference.width, reference.height, actual.width, actual.height });
    }
    const expected: compare.Picture = .{ .width = reference.width, .height = reference.height, .pixels = reference.pixels };

    const marks = try gpa.alloc(compare.Mark, @as(usize, actual.width) * actual.height);
    defer gpa.free(marks);
    const result = compare.compare(actual, expected, .{}, marks);

    const diff = try gpa.alloc(u8, marks.len * 4);
    defer gpa.free(diff);
    paintDifference(diff, expected, marks);

    try zui.image.writePngFile(gpa, io, out, picture ++ ".zui.png", actual.width, actual.height, actual.pixels);
    try zui.image.writePngFile(gpa, io, out, picture ++ ".webkit.png", expected.width, expected.height, expected.pixels);
    try zui.image.writePngFile(gpa, io, out, picture ++ ".diff.png", actual.width, actual.height, diff);
    return result;
}

/// The reference faded toward white, with each pixel that was excused in
/// orange and each that differs in red, so the eye finds them.
fn paintDifference(diff: []u8, expected: compare.Picture, marks: []const compare.Mark) void {
    for (marks, 0..) |mark, index| {
        const pixel = diff[index * 4 ..][0..4];
        pixel.* = switch (mark) {
            .same => faded: {
                const source = expected.pixels[index * 4 ..][0..4];
                var faded: [4]u8 = undefined;
                for (faded[0..3], source[0..3]) |*channel, value| channel.* = @intCast(191 + @as(u32, value) / 4);
                faded[3] = 255;
                break :faded faded;
            },
            .excused => .{ 0xff, 0xa5, 0x00, 0xff },
            .differing => .{ 0xff, 0x00, 0x00, 0xff },
        };
    }
}

/// The text of the `<style id="sheet">` of test `name`'s page, or null for a
/// page with none.
fn pageSheet(comptime name: []const u8) ?[]const u8 {
    comptime {
        const page = @embedFile(name ++ "/test.html");
        @setEvalBranchQuota(10 * page.len);
        const open_tag = "<style id=\"sheet\">";
        const start = (std.mem.find(u8, page, open_tag) orelse return null) + open_tag.len;
        const end = std.mem.findPos(u8, page, start, "</style>") orelse @compileError(name ++ "/test.html: the sheet has no </style>");
        return page[start..end];
    }
}

/// A size a page is drawn at, and whether the page named it, which gives
/// its picture the size in its name.
const PageSize = struct {
    size: zui.geometry.Size,
    is_named: bool,
};

/// The sizes of the `<meta name="sizes" content="...">` of test `name`'s
/// page, split by spaces, each `<width>x<height>` in whole pixels, or
/// `size` alone for a page with none. `reference.py` reads the same line.
fn pageSizes(comptime name: []const u8) []const PageSize {
    comptime {
        const page = @embedFile(name ++ "/test.html");
        @setEvalBranchQuota(20 * page.len);
        const open_tag = "<meta name=\"sizes\" content=\"";
        const start = (std.mem.find(u8, page, open_tag) orelse return &.{.{ .size = size, .is_named = false }}) + open_tag.len;
        const end = std.mem.findScalarPos(u8, page, start, '"') orelse @compileError(name ++ "/test.html: the sizes have no closing quote");
        var sizes: []const PageSize = &.{};
        var parts = std.mem.tokenizeScalar(u8, page[start..end], ' ');
        while (parts.next()) |part| {
            const x = std.mem.findScalar(u8, part, 'x') orelse @compileError(name ++ ": " ++ part ++ " is no size");
            const width = std.fmt.parseInt(u16, part[0..x], 10) catch @compileError(name ++ ": " ++ part);
            const height = std.fmt.parseInt(u16, part[x + 1 ..], 10) catch @compileError(name ++ ": " ++ part);
            sizes = sizes ++ .{PageSize{ .size = .{ .w = width, .h = height }, .is_named = true }};
        }
        const final = sizes[0..sizes.len].*;
        return &final;
    }
}

/// The name of the picture of test `name` at `page_size`.
fn pictureName(comptime name: []const u8, comptime page_size: PageSize) []const u8 {
    if (!page_size.is_named) return name;
    return std.fmt.comptimePrint("{s}@{d}x{d}", .{ name, page_size.size.w, page_size.size.h });
}

/// The preferences the `<meta name="prefers" content="...">` of test
/// `name`'s page asks for: `dark` for a dark color scheme.
fn pagePreferences(comptime name: []const u8) zui.css.query.Preferences {
    comptime {
        const page = @embedFile(name ++ "/test.html");
        @setEvalBranchQuota(20 * page.len);
        const open_tag = "<meta name=\"prefers\" content=\"";
        const start = (std.mem.find(u8, page, open_tag) orelse return .{}) + open_tag.len;
        const end = std.mem.findScalarPos(u8, page, start, '"') orelse @compileError(name ++ "/test.html: the preferences have no closing quote");
        var preferences: zui.css.query.Preferences = .{};
        var words = std.mem.tokenizeScalar(u8, page[start..end], ' ');
        while (words.next()) |word| {
            if (std.mem.eql(u8, word, "dark")) {
                preferences.color_scheme = .dark;
            } else @compileError(name ++ "/test.html: no preference is named " ++ word);
        }
        return preferences;
    }
}

/// A step of a page's input: put the pointer at a point, put it there and
/// hold the left button down, or press Tab.
const Step = union(enum) {
    move: zui.geometry.Point,
    press: zui.geometry.Point,
    tab,
};

/// The steps of the `<meta name="input" content="...">` of test `name`'s
/// page, split by `;`: `move <x> <y>`, `press <x> <y>` and `tab`, with whole
/// pixels. `reference.py` reads the same line and does the same to WebKit.
fn pageInput(comptime name: []const u8) []const Step {
    comptime {
        const page = @embedFile(name ++ "/test.html");
        @setEvalBranchQuota(20 * page.len);
        const open_tag = "<meta name=\"input\" content=\"";
        const start = (std.mem.find(u8, page, open_tag) orelse return &.{}) + open_tag.len;
        const end = std.mem.findScalarPos(u8, page, start, '"') orelse @compileError(name ++ "/test.html: the input has no closing quote");
        var steps: []const Step = &.{};
        var parts = std.mem.tokenizeScalar(u8, page[start..end], ';');
        while (parts.next()) |part| {
            var words = std.mem.tokenizeScalar(u8, part, ' ');
            const verb = words.next() orelse continue;
            const step: Step = if (std.mem.eql(u8, verb, "tab")) .tab else point: {
                const x = std.fmt.parseInt(u16, words.next() orelse @compileError(name ++ ": " ++ part ++ " needs a point"), 10) catch @compileError(name ++ ": " ++ part);
                const y = std.fmt.parseInt(u16, words.next() orelse @compileError(name ++ ": " ++ part ++ " needs a point"), 10) catch @compileError(name ++ ": " ++ part);
                const at: zui.geometry.Point = .{ .x = x, .y = y };
                if (std.mem.eql(u8, verb, "move")) break :point .{ .move = at };
                if (std.mem.eql(u8, verb, "press")) break :point .{ .press = at };
                @compileError(name ++ "/test.html: no input step is named " ++ verb);
            };
            steps = steps ++ .{step};
        }
        const final = steps[0..steps.len].*;
        return &final;
    }
}

/// Does `steps` to `window`, and draws frames until it needs none, as an
/// app draws one for each that a change asks for.
fn act(window: anytype, steps: []const Step) !void {
    if (steps.len == 0) return;
    for (steps) |step| switch (step) {
        .move => |at| try window.dispatch(.{ .pointer_move = at }),
        .press => |at| {
            try window.dispatch(.{ .pointer_move = at });
            try window.dispatch(.{ .pointer_button = .{ .position = at, .button = .left, .pressed = true } });
        },
        .tab => try window.dispatch(.{ .key = .{ .keystroke = .{ .key = .tab }, .pressed = true, .repeat = false } }),
    };
    for (0..4) |_| {
        try window.frame();
        if (!window.needsFrame()) return;
    }
}

fn isListed(name: []const u8) bool {
    inline for (tests) |entry| {
        if (std.mem.eql(u8, entry[0], name)) return true;
    }
    return false;
}

fn isNamed(names: []const []const u8, name: []const u8) bool {
    for (names) |candidate| {
        if (std.mem.eql(u8, candidate, name)) return true;
    }
    return false;
}

/// Fails the run when a page has a reference but no entry in `tests`, or an
/// entry has no reference, so that a test cannot be left out by mistake.
fn checkListed(io: Io, references: Io.Dir) !void {
    var iterator = references.iterate();
    while (try iterator.next(io)) |entry| {
        if (!std.mem.endsWith(u8, entry.name, ".png")) continue;
        const picture = entry.name[0 .. entry.name.len - ".png".len];
        const name = picture[0 .. std.mem.findScalar(u8, picture, '@') orelse picture.len];
        if (!isListed(name)) std.process.fatal("tests/reftest/{s}/test.html has no entry in `tests` in tests/reftest/main.zig", .{name});
    }
    inline for (tests) |entry| {
        inline for (comptime pageSizes(entry[0])) |page_size| {
            references.access(io, comptime pictureName(entry[0], page_size) ++ ".png", .{}) catch
                std.process.fatal("tests/reftest/{s} is listed in tests/reftest/main.zig but has no test.html", .{entry[0]});
        }
    }
}
