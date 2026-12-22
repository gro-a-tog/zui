//! Runs the reference tests: draws each test with zui, compares the picture
//! with WebKitGTK's picture of the same page, and fails when one differs.
//!
//!     reftest <references-dir> <out-dir> [name...]
//!
//! `<references-dir>` holds `<name>.png` for each test, as `reference.sh`
//! writes them. `<out-dir>` gets `<name>.zui.png`, `<name>.webkit.png`,
//! `<name>.diff.png` and a line of `report.txt` for each. Names after the
//! two directories run those tests alone.
//!
//! A test is a directory here with `test.html` and `test.zig`, which
//! declares `pub fn declare(ui: *zui.Ui) void` with the page's elements. It
//! may also declare:
//!
//! - `files`: the font files its page names in `url()`.
//! - `filters`: the `<filter>` elements its sheet names with `url(#id)`.
//! - `system_fonts` and `stem_darkening`, which `textOptions` reads.
//! - `known_difference`: why the two sides differ. The run does not fail
//!   for it, and fails once the test passes, until the declaration goes.
//!
//! The page's `<style id="sheet">` styles zui's window too, and its other
//! `<style>` puts its resets in `@layer zui`, which stands for zui's
//! defaults. Its `<meta>` tags `sizes`, `prefers` and `input` give the sizes
//! it is drawn at, the window's preferences, and the steps done to both
//! sides before the pictures.
//!
//! Modelled on Zig's test runner, `lib/compiler/test_runner.zig`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const zui = @import("zui");
const compare = @import("compare.zig");
const NativeText = @import("text");

/// Every test, by the name of its directory, as build/reftest.zig lists
/// them.
const tests = @import("pages").tests;

/// The backward branches that reading the pages at compile time may take.
/// The reads of one `inline for` over `tests` share one quota, so each
/// raises it to cover every page.
const pages_quota = quota: {
    var total: usize = 0;
    for (0..tests.len) |i| total += @embedFile(tests[i][0] ++ "/test.html").len;
    break :quota 20 * total;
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

/// The machine's fonts are off, so every family is the Inter that the pages
/// load, and glyphs are drawn as WebKitGTK draws them, with no stem
/// darkening and no coverage correction.
const text_options: zui.text.System(Backend.Text).Options = .{ .stack = .{ .system_fonts = false, .stem_darkening = false } };

/// The text options of `Test`: `system_fonts` keeps the machine's fonts on
/// for a script Inter lacks, so both sides fall back to the same face, and
/// `stem_darkening` draws text as zui does by default.
fn textOptions(comptime Test: type) zui.text.System(Backend.Text).Options {
    var options = text_options;
    if (@hasDecl(Test, "system_fonts") and Test.system_fonts) options.stack.system_fonts = true;
    if (@hasDecl(Test, "stem_darkening") and Test.stem_darkening) options.stack.stem_darkening = true;
    if (@hasDecl(Test, "files")) options.stack.files = Test.files;
    return options;
}

/// The root view of a test's window: the page's body, a column as large as
/// the window, as every page styles its body: `display: flex;
/// flex-direction: column; align-items: flex-start`.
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
        .filters = if (@hasDecl(Test, "filters")) Test.filters else &.{},
    }, textOptions(Test));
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
        @setEvalBranchQuota(pages_quota);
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
        @setEvalBranchQuota(pages_quota);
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
/// `name`'s page asks for: `dark` for a dark color scheme and `reduce` for
/// less motion.
fn pagePreferences(comptime name: []const u8) zui.css.query.Preferences {
    comptime {
        const page = @embedFile(name ++ "/test.html");
        @setEvalBranchQuota(pages_quota);
        const open_tag = "<meta name=\"prefers\" content=\"";
        const start = (std.mem.find(u8, page, open_tag) orelse return .{}) + open_tag.len;
        const end = std.mem.findScalarPos(u8, page, start, '"') orelse @compileError(name ++ "/test.html: the preferences have no closing quote");
        var preferences: zui.css.query.Preferences = .{};
        var words = std.mem.tokenizeScalar(u8, page[start..end], ' ');
        while (words.next()) |word| {
            if (std.mem.eql(u8, word, "dark")) {
                preferences.color_scheme = .dark;
            } else if (std.mem.eql(u8, word, "reduce")) {
                preferences.is_motion_reduced = true;
            } else @compileError(name ++ "/test.html: no preference is named " ++ word);
        }
        return preferences;
    }
}

/// A step of a page's input: put the pointer at a point, put it there and
/// hold the left button down, click there, press Tab, or let a number of
/// milliseconds pass.
const Step = union(enum) {
    move: zui.geometry.Point,
    press: zui.geometry.Point,
    click: zui.geometry.Point,
    tab,
    wait: u32,
};

/// The steps of the `<meta name="input" content="...">` of test `name`'s
/// page, split by `;`: `move <x> <y>`, `press <x> <y>`, `click <x> <y>` and
/// `tab`, with whole pixels, and `wait <ms>`. `reference.py` reads the same
/// line and does the same to WebKit.
fn pageInput(comptime name: []const u8) []const Step {
    comptime {
        const page = @embedFile(name ++ "/test.html");
        @setEvalBranchQuota(pages_quota);
        const open_tag = "<meta name=\"input\" content=\"";
        const start = (std.mem.find(u8, page, open_tag) orelse return &.{}) + open_tag.len;
        const end = std.mem.findScalarPos(u8, page, start, '"') orelse @compileError(name ++ "/test.html: the input has no closing quote");
        var steps: []const Step = &.{};
        var parts = std.mem.tokenizeScalar(u8, page[start..end], ';');
        while (parts.next()) |part| {
            var words = std.mem.tokenizeScalar(u8, part, ' ');
            const verb = words.next() orelse continue;
            const step: Step = if (std.mem.eql(u8, verb, "tab")) .tab else if (std.mem.eql(u8, verb, "wait")) .{
                .wait = std.fmt.parseInt(u32, words.next() orelse @compileError(name ++ ": " ++ part ++ " needs a time"), 10) catch @compileError(name ++ ": " ++ part),
            } else point: {
                const x = std.fmt.parseInt(u16, words.next() orelse @compileError(name ++ ": " ++ part ++ " needs a point"), 10) catch @compileError(name ++ ": " ++ part);
                const y = std.fmt.parseInt(u16, words.next() orelse @compileError(name ++ ": " ++ part ++ " needs a point"), 10) catch @compileError(name ++ ": " ++ part);
                const at: zui.geometry.Point = .{ .x = x, .y = y };
                if (std.mem.eql(u8, verb, "move")) break :point .{ .move = at };
                if (std.mem.eql(u8, verb, "press")) break :point .{ .press = at };
                if (std.mem.eql(u8, verb, "click")) break :point .{ .click = at };
                @compileError(name ++ "/test.html: no input step is named " ++ verb);
            };
            steps = steps ++ .{step};
        }
        const final = steps[0..steps.len].*;
        return &final;
    }
}

/// Does `steps` to `window` and draws frames until it needs none. The clock
/// starts at zero, and each `wait` draws a frame, moves the clock on, and
/// draws the frame of that time.
fn act(window: anytype, steps: []const Step) !void {
    if (steps.len == 0) return;
    var now: Io.Timestamp = .zero;
    for (steps) |step| switch (step) {
        .move => |at| try window.dispatch(.{ .pointer_move = at }),
        .press => |at| {
            try window.dispatch(.{ .pointer_move = at });
            try window.dispatch(.{ .pointer_button = .{ .position = at, .button = .left, .pressed = true } });
        },
        .click => |at| {
            try window.dispatch(.{ .pointer_move = at });
            try window.dispatch(.{ .pointer_button = .{ .position = at, .button = .left, .pressed = true } });
            try window.dispatch(.{ .pointer_button = .{ .position = at, .button = .left, .pressed = false } });
        },
        .tab => try window.dispatch(.{ .key = .{ .keystroke = .{ .key = .tab }, .pressed = true, .repeat = false } }),
        .wait => |milliseconds| {
            try window.frame();
            now = now.addDuration(.fromMilliseconds(milliseconds));
            try window.runTimers(now);
            try window.runFrameTimers();
            try window.frame();
        },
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

/// Fails the run when a page has a reference but no `test.zig`, or a
/// `test.zig` has no reference, so that a test cannot be left out by mistake.
fn checkListed(io: Io, references: Io.Dir) !void {
    var iterator = references.iterate();
    while (try iterator.next(io)) |entry| {
        if (!std.mem.endsWith(u8, entry.name, ".png")) continue;
        const picture = entry.name[0 .. entry.name.len - ".png".len];
        const name = picture[0 .. std.mem.findScalar(u8, picture, '@') orelse picture.len];
        if (!isListed(name)) std.process.fatal("tests/reftest/{s} has a test.html and no test.zig", .{name});
    }
    inline for (tests) |entry| {
        inline for (comptime pageSizes(entry[0])) |page_size| {
            references.access(io, comptime pictureName(entry[0], page_size) ++ ".png", .{}) catch
                std.process.fatal("tests/reftest/{s} has a test.zig and no test.html", .{entry[0]});
        }
    }
}
