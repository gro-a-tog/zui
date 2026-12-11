//! Opens one window styled by a sheet that the program reads while it runs:
//! `examples/sheet.css`, or the file named on the command line. Every
//! quarter of a second it looks at when the file last changed, and when it
//! did, it reads the file again and gives the window the new sheet, which
//! restyles every view, lays out and paints what changed, and runs no body.
//! An error in the sheet drops the declaration or the rule that CSS drops for
//! it, which is logged with its line and column, and the rest of the sheet
//! styles the window. The view declares only classes, ids and
//! texts, so everything the window shows past the texts' sizes comes from
//! the sheet.
//!
//! With `ZUI_INSPECT=1` the inspector watches the file in the program's
//! place, the file `ZUI_INSPECT_SHEET` names if it is set, and F12 opens
//! its panel, which lists each error of the sheet with its line and column.
//!
//! With `--time <rounds> <a.css> <b.css>` it opens no window. It builds a
//! window of 10,101 elements on the testing backend, a page of 100 views,
//! each a row of 100 cells, and prints for each round how long it takes to
//! style the unstyled window with the first sheet, to change to the second,
//! each with the frame after it, and to restyle every element with the
//! sheet it has. Build it in a release mode for that.
//!
//! When the window closes it logs how often the app woke, how many frames it
//! drew, how many times a view's body ran, and how many sheets it read.

const std = @import("std");
const Io = std.Io;
const zui = @import("zui");
const Native = @import("native");

const default_path = "examples/sheet.css";

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len >= 2 and std.mem.eql(u8, args[1], "--time")) {
        if (args.len != 5) std.process.fatal("usage: {s} --time <rounds> <a.css> <b.css>", .{args[0]});
        return time(init.gpa, init.io, try std.fmt.parseInt(u32, args[2], 10), args[3], args[4]);
    }
    const path = if (args.len >= 2) args[1] else default_path;

    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.sheet" });
    defer app.deinit();
    var sheets: u32 = 0;
    defer std.log.info("{d} wakeups, {d} events, {d} frames, {d} bodies rendered, {d} sheets read", .{
        app.stats.wakeups,
        app.stats.events,
        app.stats.frames,
        app.stats.views_rendered,
        sheets,
    });
    const window = try app.openWindow(Page, .{}, .{ .title = "Styled at run time" });
    // With ZUI_INSPECT set, an inspector watches the file in the program's
    // place, and its panel lists what the sheet dropped.
    const is_inspected = if (zui.inspect.requested(init.environ_map)) |requested| inspected: {
        var options = requested;
        if (options.sheet_path == null) options.sheet_path = path;
        try app.inspect(window, options);
        break :inspected true;
    } else false;
    var watched: Watched = .{ .path = path };
    while (app.windows.items.len != 0) {
        const changed = if (is_inspected) null else try watched.read(init.gpa, init.io);
        if (changed) |source| {
            defer init.gpa.free(source);
            var diagnostics: zui.css.Diagnostics = .{};
            try window.content.setSheet(source, &diagnostics);
            sheets += 1;
            std.log.info("read {s}, after {d} frames and {d} bodies rendered", .{ path, app.stats.frames, app.stats.views_rendered });
            // An error drops what CSS drops for it, and the rest of the
            // sheet styles the window.
            for (diagnostics.errors) |dropped| std.log.warn("{s}:{f}", .{ path, diagnostics.fmt(dropped) });
        }
        try app.poll(.{ .duration = .{ .raw = .fromMilliseconds(250), .clock = .awake } });
    }
}

/// A file read again each time it changes.
const Watched = struct {
    path: []const u8,
    /// When the file changed before it was last read.
    changed: ?Io.Timestamp = null,

    /// The bytes of the file when it changed since the last call, or null.
    /// A file that cannot be read is logged once and read again when it
    /// changes.
    fn read(watched: *Watched, gpa: std.mem.Allocator, io: Io) !?[]u8 {
        const cwd: Io.Dir = .cwd();
        const stat = cwd.statFile(io, watched.path, .{}) catch |err| {
            if (watched.changed != null or err != error.FileNotFound) std.log.err("cannot read {s}: {t}", .{ watched.path, err });
            watched.changed = .zero;
            return null;
        };
        if (watched.changed) |changed| {
            if (changed.nanoseconds == stat.mtime.nanoseconds) return null;
        }
        watched.changed = stat.mtime;
        return cwd.readFileAlloc(io, watched.path, gpa, .limited(1 << 20)) catch |err| {
            std.log.err("cannot read {s}: {t}", .{ watched.path, err });
            return null;
        };
    }
};

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// The window: a card with a title, a note, four swatches and two buttons.
const Page = struct {
    pub const Props = struct {};

    pub fn render(_: *Page, ui: *zui.Ui, _: Props) !void {
        const page = ui.open(.{ .classes = classes(&.{"page"}) });
        defer ui.close(page);
        const card = ui.open(.{ .classes = classes(&.{"card"}) });
        defer ui.close(card);
        {
            const title = ui.open(.{ .classes = classes(&.{"title"}) });
            defer ui.close(title);
            ui.write("Styled at run time", .{ .size = 22, .font = .{ .weight = .semibold } });
        }
        {
            const note = ui.open(.{ .classes = classes(&.{"note"}) });
            defer ui.close(note);
            ui.write("Edit the sheet and save: the window restyles itself.", .{ .size = 14 });
        }
        {
            const swatches = ui.open(.{ .classes = classes(&.{"row"}) });
            defer ui.close(swatches);
            for (0..4) |i| {
                const last = i == 3;
                ui.close(ui.open(.{ .id = if (last) .named("last") else .index(i), .classes = classes(&.{"swatch"}) }));
            }
        }
        const actions = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(actions);
        for ([_][]const u8{ "Apply", "Cancel" }, 0..) |label, i| {
            const button = ui.open(.{ .classes = if (i == 0) classes(&.{ "button", "primary" }) else classes(&.{"button"}) });
            defer ui.close(button);
            ui.write(label, .{ .size = 14 });
        }
    }
};

/// The page of the timing: 100 rows, each a slot with the class `row` and
/// an attribute `id` that mounts a view of a `.cells` box with 99 cells, as
/// the page of `.audit/probes/css-cascade/page.py` nests its `div`s.
const Grid = struct {
    pub const Props = struct {};

    pub fn render(_: *Grid, ui: *zui.Ui, _: Props) !void {
        const page = ui.open(.{ .classes = classes(&.{"page"}) });
        defer ui.close(page);
        for (0..rows) |r| {
            var name: [8]u8 = undefined;
            const id = std.mem.print(&name, "r{d}", .{r}) catch unreachable;
            _ = ui.mount(Row, .{ .index = @intCast(r) }, .{ .id = .index(r), .classes = classes(&.{"row"}), .attributes = &.{.{ .name = .named("id"), .value = id }} });
        }
    }

    const rows = 100;
    const cells = 99;

    const Row = struct {
        pub const Props = struct { index: u32 };

        pub fn render(_: *Row, ui: *zui.Ui, props: Row.Props) !void {
            const row = ui.open(.{ .classes = classes(&.{"cells"}) });
            defer ui.close(row);
            for (0..cells) |c| {
                const kinds = comptime [_][]const zui.Tape.Class{
                    classes(&.{ "cell", "c0" }), classes(&.{ "cell", "c1" }), classes(&.{ "cell", "c2" }), classes(&.{ "cell", "c3" }),
                    classes(&.{ "cell", "c4" }), classes(&.{ "cell", "c5" }), classes(&.{ "cell", "c6" }),
                };
                const hot = comptime [_][]const zui.Tape.Class{
                    classes(&.{ "cell", "c0", "hot" }), classes(&.{ "cell", "c1", "hot" }), classes(&.{ "cell", "c2", "hot" }), classes(&.{ "cell", "c3", "hot" }),
                    classes(&.{ "cell", "c4", "hot" }), classes(&.{ "cell", "c5", "hot" }), classes(&.{ "cell", "c6", "hot" }),
                };
                const is_hot = (c + props.index) % 10 == 0;
                ui.close(ui.open(.{ .classes = if (is_hot) hot[c % 7] else kinds[c % 7] }));
            }
        }
    };
};

/// Prints the time of each round on the testing backend: the first sheet
/// applied to the window with none, a change to the second, each with its
/// frame, and a restyle with the sheet the window has, which changes no
/// element and so needs no frame.
fn time(gpa: std.mem.Allocator, io: Io, rounds: u32, path_a: []const u8, path_b: []const u8) !void {
    const cwd: Io.Dir = .cwd();
    const sheet_a = try cwd.readFileAlloc(io, path_a, gpa, .limited(1 << 20));
    defer gpa.free(sheet_a);
    const sheet_b = try cwd.readFileAlloc(io, path_b, gpa, .limited(1 << 20));
    defer gpa.free(sheet_b);
    var window: zui.testing.Window = try .init(gpa, io, Grid, .{}, .{ .size = .{ .w = 800, .h = 800 } });
    defer window.deinit();
    try window.frame();
    var elements: usize = 0;
    for (window.core.views.items(.tape)) |tape| elements += tape.nodes.len;
    var out_buffer: [512]u8 = undefined;
    var out = Io.File.stdout().writer(io, &out_buffer);
    const w = &out.interface;
    try w.print("{{\"elements\":{d},\"views\":{d}}}\n", .{ elements, window.core.views.len });
    // One round to warm up, which the rounds after it do not count.
    for (0..rounds + 1) |round| {
        try window.setSheet(null, null);
        try window.frame();
        const apply_start = Io.Clock.awake.now(io);
        try window.setSheet(sheet_a, null);
        try window.frame();
        const apply_end = Io.Clock.awake.now(io);
        const change_start = Io.Clock.awake.now(io);
        try window.setSheet(sheet_b, null);
        try window.frame();
        const change_end = Io.Clock.awake.now(io);
        const restyle_start = Io.Clock.awake.now(io);
        try window.setSheet(sheet_b, null);
        const restyle_end = Io.Clock.awake.now(io);
        try window.frame();
        if (window.core.stats.views_rendered != 0) return error.BodyRan;
        if (round == 0) continue;
        try w.print("{{\"round\":{d},\"apply_us\":{d:.1},\"change_us\":{d:.1},\"restyle_us\":{d:.1}}}\n", .{
            round,
            microseconds(apply_start, apply_end),
            microseconds(change_start, change_end),
            microseconds(restyle_start, restyle_end),
        });
    }
    try w.flush();
}

fn microseconds(start: Io.Timestamp, end: Io.Timestamp) f64 {
    const ns: f64 = @floatFromInt(end.nanoseconds - start.nanoseconds);
    return ns / 1000;
}
