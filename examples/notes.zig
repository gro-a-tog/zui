//! Opens a notes app styled by `examples/notes.css`, the sheet that the web
//! pages of the benchmark link too: a sidebar with a search field and the
//! list of 200 notes, a toolbar whose buttons light under the pointer and
//! darken when pressed, a menu that the last button opens under itself, and
//! the selected note, its title and its paragraphs, with a picture in every
//! tenth note. Typing in the field filters the list by the title and the
//! text of each note, and a click on a row shows that note.
//!
//! The app owns the notes, the text of the search field and which note is
//! shown. The list is a view whose props are the query, the selection and
//! a count of the edits, each row a view keyed by its note, and the note a
//! view whose props are the note and its own count of edits. So a keystroke
//! in the field runs the root, the list and the rows that come into the
//! list, a selection the list, the two rows whose look changes and the
//! note, and an edit the list, the edited row and the note. The menu's
//! button and the rows' hover looks run no app code.
//!
//! `bench/run-web.sh` runs it with `--bench`, beside the same app in gpui,
//! Electron and Tauri:
//!
//! - `--bench startup` prints what the window shows once its first frame
//!   is up, as one line of JSON, and waits until the window closes;
//! - `--bench edits` adds a hundred characters to the first paragraph of
//!   the shown note, one a frame, after the first frame, then prints that
//!   line and waits;
//! - `--bench search|select|edit <frames> <warmup>` times `frames` changes
//!   of state after `warmup` more, each from the change to the end of the
//!   frame that shows it, renderer included, and prints their statistics
//!   as one line of JSON and ends.
//!
//! Every side makes the same notes from the same generator, `Notes.make`,
//! and makes the same changes, `Notes.search`, `Notes.select` and
//! `Notes.edit`, so the lines of all four agree.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const zui = @import("zui");
const Native = @import("native");
const Ui = zui.Ui;

const App = zui.App(Native);
const sheet = @embedFile("notes.css");
const picture: zui.image.Source = .{ .bytes = @embedFile("images.png") };

const keymap = zui.input.default_keymap ++ zui.field.keymap ++ zui.input.keymap(.{
    .{ "escape", zui.input.actions.dismiss, "menu" },
    .{ "down", zui.input.actions.focus_next, "menu" },
    .{ "up", zui.input.actions.focus_prev, "menu" },
});

/// The size of the isolated compositor's output, which every side of the
/// benchmark fills.
const window_size: zui.geometry.Size = .{ .w = 1280, .h = 720 };

pub fn main(init: std.process.Init) !void {
    zui.trace.mark("main");
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const bench: ?Bench = if (args.len >= 2) Bench.parse(args[1..]) orelse
        std.process.fatal("usage: {s} [--bench startup|edits | --bench search|select|edit <frames> <warmup>]", .{args[0]}) else null;

    var notes: Notes = try .make(init.gpa);
    defer notes.deinit(init.gpa);
    zui.trace.mark("notes-made");
    var app: App = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.notes" });
    defer app.deinit();
    zui.trace.mark("app-init");
    const window = try app.openWindow(NotesApp, .{ .notes = &notes, .gpa = init.gpa }, .{ .title = "Notes", .size = window_size, .keymap = &keymap });
    zui.trace.mark("window-open");
    var diagnostics: zui.css.Diagnostics = .{};
    try window.content.setSheet(sheet, &diagnostics);
    // An error in the sheet drops what CSS drops for it, and the rest styles
    // the window.
    for (diagnostics.errors) |dropped| std.log.warn("examples/notes.css:{f}", .{diagnostics.fmt(dropped)});
    zui.trace.mark("sheet-set");
    // With ZUI_INSPECT set, an inspector reads the sheet from its file, run
    // from the repository's root, and again whenever the file changes.
    if (zui.inspect.requested(init.environ_map)) |requested| {
        var options = requested;
        if (options.sheet_path == null) options.sheet_path = "examples/notes.css";
        try app.inspect(window, options);
    }
    if (bench) |run| {
        return run.run(&app, window, &notes, init.gpa, init.io);
    }
    defer std.log.info("{d} wakeups, {d} events, {d} frames, {d} bodies rendered, {d} bodies in event passes", .{
        app.stats.wakeups,
        app.stats.events,
        app.stats.frames,
        app.stats.views_rendered,
        app.stats.event_views,
    });
    try app.run();
}

/// The notes, the text of the search field and which note shows: the app's
/// state, which every side of the benchmark makes and changes alike.
pub const Notes = struct {
    items: []Note,
    /// The text of the search field, and the field's caret.
    query: std.ArrayList(u8) = .empty,
    field: zui.edit.Field = .{},
    /// The note the main pane shows.
    selected: u32 = 0,
    /// Grows with each edit of any note, so that the list renders again.
    edits: u32 = 0,
    /// What the views declared the last time they ran, which the benchmark
    /// checks against the state.
    shown: Shown = .{},

    pub const count = 200;
    /// The paragraphs of each note.
    pub const paragraphs = 3;

    pub const Note = struct {
        title: []const u8,
        paragraphs: [Notes.paragraphs]std.ArrayList(u8),
        /// Every tenth note shows the picture over its text.
        has_picture: bool,
        /// Grows with each edit of this note, so that its view and its row
        /// render again.
        edits: u32 = 0,
    };

    pub const Shown = struct {
        rows: u32 = 0,
        note: u32 = 0,
        paragraph_bytes: usize = 0,
    };

    /// The words of every title and paragraph.
    pub const words = [_][]const u8{
        "harbor", "lantern", "quiet",  "river",   "stone",   "maple",  "orbit",  "copper",
        "meadow", "signal",  "winter", "garden",  "pocket",  "thread", "candle", "valley",
        "summit", "ember",   "willow", "compass", "marble",  "anchor", "cedar",  "drift",
        "falcon", "glacier", "hollow", "island",  "juniper", "kettle", "ledger", "mosaic",
        "north",  "oak",     "pepper", "quarry",  "raven",   "saddle", "timber", "umber",
        "velvet", "wander",  "yarrow", "zephyr",  "basil",   "cobalt", "dune",   "fable",
    };

    /// The generator every side shares: a linear congruential generator of
    /// 32 bits with the constants of Numerical Recipes. std.Random has
    /// better generators, but JavaScript and Rust must draw the same
    /// numbers, and this one is a line in each.
    pub const Lcg = struct {
        state: u32 = 0x2545f491,

        /// A number below `n`, from the high bits, which cycle slowest.
        pub fn below(lcg: *Lcg, n: u32) u32 {
            lcg.state = lcg.state *% 1664525 +% 1013904223;
            return (lcg.state >> 16) % n;
        }
    };

    /// Makes the 200 notes: a title of two to five words and three
    /// paragraphs of 18 to 47 words, each starting with a capital, and the
    /// paragraphs ending in a full stop.
    pub fn make(gpa: Allocator) Allocator.Error!Notes {
        const items = try gpa.alloc(Note, count);
        var made: usize = 0;
        errdefer {
            for (items[0..made]) |*note| freeNote(gpa, note);
            gpa.free(items);
        }
        var lcg: Lcg = .{};
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(gpa);
        for (items, 0..) |*note, i| {
            text.clearRetainingCapacity();
            try appendWords(gpa, &text, &lcg, 2 + lcg.below(4));
            const title = try gpa.dupe(u8, text.items);
            errdefer gpa.free(title);
            note.* = .{ .title = title, .paragraphs = @splat(.empty), .has_picture = i % 10 == 0 };
            errdefer for (&note.paragraphs) |*paragraph| paragraph.deinit(gpa);
            for (&note.paragraphs) |*paragraph| {
                try appendWords(gpa, paragraph, &lcg, 18 + lcg.below(30));
                try paragraph.append(gpa, '.');
            }
            made += 1;
        }
        return .{ .items = items };
    }

    fn appendWords(gpa: Allocator, text: *std.ArrayList(u8), lcg: *Lcg, n: u32) Allocator.Error!void {
        for (0..n) |i| {
            if (i != 0) try text.append(gpa, ' ');
            const word = words[lcg.below(words.len)];
            try text.appendSlice(gpa, word);
            if (i == 0) text.items[text.items.len - word.len] = std.ascii.toUpper(word[0]);
        }
    }

    fn freeNote(gpa: Allocator, note: *Note) void {
        gpa.free(note.title);
        for (&note.paragraphs) |*paragraph| paragraph.deinit(gpa);
    }

    pub fn deinit(notes: *Notes, gpa: Allocator) void {
        for (notes.items) |*note| freeNote(gpa, note);
        gpa.free(notes.items);
        notes.query.deinit(gpa);
        notes.* = undefined;
    }

    /// Whether `note` holds `query` in its title or its text, ignoring the
    /// case of ASCII letters. An empty query matches every note.
    pub fn matches(note: *const Note, query: []const u8) bool {
        if (std.ascii.findIgnoreCase(note.title, query) != null) return true;
        for (&note.paragraphs) |*paragraph| {
            if (std.ascii.findIgnoreCase(paragraph.items, query) != null) return true;
        }
        return false;
    }

    /// The notes that the list shows for the query.
    pub fn countMatches(notes: *const Notes) u32 {
        var n: u32 = 0;
        for (notes.items) |*note| n += @intFromBool(matches(note, notes.query.items));
        return n;
    }

    /// What the search keystrokes type and erase. Of the 200 notes, all
    /// hold `s`, 177 `st` and up to `stone`, 173 `stone `, 33 `stone c` and
    /// 7 `stone ca` and every longer part, so the list grows and shrinks
    /// by many rows as the keys go.
    pub const searched = "stone candle";

    /// Keystroke `frame` of the search: the field types `searched` a letter
    /// at a time and erases it again, so that every frame adds or removes
    /// one character, and the field is empty every 24th frame.
    pub fn search(notes: *Notes, gpa: Allocator, frame: usize) Allocator.Error!void {
        const step = frame % (2 * searched.len);
        if (step < searched.len) {
            try notes.field.insert(gpa, &notes.query, searched[step .. step + 1]);
        } else {
            _ = notes.field.delete(&notes.query, .backward);
        }
    }

    /// Selection `frame`: every 37th note in turn, which visits each of the
    /// 200 and shows a picture in every tenth.
    pub fn select(notes: *Notes, frame: usize) void {
        notes.selected = @intCast((frame * 37 + 1) % count);
    }

    /// The characters that the edits type, in turn.
    pub const typed = "and then ";

    /// Edit `frame`: one more character at the end of the first paragraph
    /// of the shown note, as typing there adds it.
    pub fn edit(notes: *Notes, gpa: Allocator, frame: usize) Allocator.Error!void {
        const note = &notes.items[notes.selected];
        const paragraph = &note.paragraphs[0];
        // Before the full stop.
        try paragraph.insert(gpa, paragraph.items.len - 1, typed[frame % typed.len]);
        note.edits += 1;
        notes.edits += 1;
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

/// The look of the search field, which the field takes in Zig and the web
/// pages from `.search input` in their own sheet: the colors and sizes of
/// `examples/notes.css`.
const search_look: zui.field.Look = .{
    .size = 14,
    .color = .rgb(0x1f2328),
    .placeholder = .rgb(0x6e7781),
    .background = .rgb(0xffffff),
    .border = .rgb(0xd0d7de),
    .focus_border = .rgb(0x0969da),
    .radius = 6,
    .padding = .symmetric(10, 7),
    .selection = .rgb(0xb6e3ff),
    .caret = .rgb(0x1f2328),
};

/// The slot of a view whose element scrolls, which takes the height its
/// parent leaves. The web pages have no element for a slot. The view's
/// element fills its slot by the fields its body gives it, `fill` both ways,
/// which the sheet leaves alone, since a slot is a leaf of its parent's
/// layout and the view lays out inside it.
const growing_slot: zui.style.Box = .{ .flex = .{ .grow = 1, .shrink = 1 }, .min_height = .zero };

/// The window: the sidebar with the field and the list, and the main pane
/// with the toolbar and the note.
const NotesApp = struct {
    pub const Props = struct { notes: *Notes, gpa: Allocator };

    pub fn render(_: *NotesApp, ui: *Ui, props: Props) !void {
        const notes = props.notes;
        const app = ui.open(.{ .classes = classes(&.{"app"}) });
        defer ui.close(app);
        {
            const sidebar = ui.open(.{ .classes = classes(&.{"sidebar"}) });
            defer ui.close(sidebar);
            {
                const head = ui.open(.{ .classes = classes(&.{"sidebar-head"}) });
                defer ui.close(head);
                const brand = ui.open(.{ .classes = classes(&.{"brand"}) });
                ui.write("Notes", .{});
                ui.close(brand);
                const search = ui.open(.{ .classes = classes(&.{"search"}) });
                _ = ui.textField(.named("search"), &notes.field, .{
                    .text = &notes.query,
                    .gpa = props.gpa,
                    .placeholder = "Search notes",
                    .look = search_look,
                });
                ui.close(search);
            }
            _ = ui.mount(List, .{ .notes = notes, .query = notes.query.items, .selected = notes.selected, .edits = notes.edits }, growing_slot.with(.{ .id = .named("list") }));
            // The list's body ran inside `mount` if it had to, so the count
            // is the one it shows.
            const foot = ui.open(.{ .classes = classes(&.{"sidebar-foot"}) });
            ui.print("{d} of {d} notes", .{ notes.shown.rows, Notes.count }, .{});
            ui.close(foot);
        }
        const pane = ui.open(.{ .classes = classes(&.{"main"}) });
        defer ui.close(pane);
        _ = ui.mount(Toolbar, .{}, .{ .id = .named("toolbar") });
        const note = &notes.items[notes.selected];
        _ = ui.mount(Editor, .{ .notes = notes, .note = note, .id = notes.selected, .edits = note.edits }, growing_slot.with(.{ .id = .named("editor") }));
    }
};

/// The notes that hold the query, in a virtual list: of the rows, the
/// body declares those that show and a few past each edge, each a view
/// keyed by its note.
///
/// A scroll container that declares a row for each of the 200 notes costs
/// about 1.3 milliseconds more in every frame that runs the list, though
/// the rows that did not change run no body, against 20 notes
/// (`.audit/probes/web-app/README.md`). `scrollList` is how zui shows a long
/// list, as `examples/table.zig` does, and gpui's side uses its own,
/// `uniform_list`. The web pages keep an element for every row, as a page
/// does with 200 of them.
const List = struct {
    /// The notes that held the query when the body last ran, in order. A
    /// fixed array, so that a render allocates nothing for it.
    matching: [Notes.count]u32 = undefined,

    /// `notes` hashes by address. The query hashes by its bytes, and the
    /// selection and the count of edits by value, so the list renders
    /// again when one of them changes.
    pub const Props = struct { notes: *Notes, query: []const u8, selected: u32, edits: u32 };

    pub fn render(self: *List, ui: *Ui, props: Props) !void {
        const notes = props.notes;
        var rows: usize = 0;
        for (notes.items, 0..) |*note, i| {
            if (!Notes.matches(note, props.query)) continue;
            self.matching[rows] = @intCast(i);
            rows += 1;
        }
        const list = ui.scrollList(.named("rows"), .{
            .count = rows,
            .row_height = row_height,
            .box = .{ .classes = classes(&.{"list"}), .width = .fill, .height = .fill },
        });
        defer ui.close(list.node);
        for (self.matching[list.first..list.end]) |i| {
            const note = &notes.items[i];
            _ = ui.mount(Row, .{ .notes = notes, .id = i, .title = note.title, .snippet = note.paragraphs[0].items, .selected = i == props.selected }, .{
                .id = .index(i),
                .height = .{ .fixed = row_height },
            });
        }
        notes.shown.rows = @intCast(rows);
    }

    /// The height of a row and the margin under it, as the sheet makes it
    /// on the web: a padding of 8 above and below, a title of 14 pixels and
    /// a snippet of 12 in Liberation Sans, 3 between them and 2 under the
    /// row. The web pages' rows stand 51 apart.
    const row_height = 51;
};

/// One note in the list: its title, and the start of its first paragraph
/// cut to one line. A click shows the note.
const Row = struct {
    /// The title and the snippet hash by their bytes, so a row renders again
    /// when its note's first paragraph changes or its selection does.
    pub const Props = struct { notes: *Notes, id: u32, title: []const u8, snippet: []const u8, selected: bool };

    pub fn render(_: *Row, ui: *Ui, props: Props) !void {
        const box = ui.open(.{
            .classes = if (props.selected) classes(&.{ "note-row", "selected" }) else classes(&.{"note-row"}),
            .width = .fill,
            .clickable = true,
        });
        defer ui.close(box);
        const title = ui.open(.{ .classes = classes(&.{"row-title"}) });
        ui.write(props.title, .{ .width = .fill, .overflow = .ellipsis, .wrap = .none });
        ui.close(title);
        const snippet = ui.open(.{ .classes = classes(&.{"row-snippet"}) });
        ui.write(props.snippet, .{ .width = .fill, .overflow = .ellipsis, .wrap = .none });
        ui.close(snippet);
        if (ui.wasClicked(box)) props.notes.selected = props.id;
    }
};

/// The buttons over the note, and the menu that the last one opens. Its
/// props never change, so it renders for its own clicks alone.
const Toolbar = struct {
    open: bool = false,
    /// What the menu's items did, which nothing else reads.
    chosen: u32 = 0,

    pub const Props = struct {};

    pub fn render(self: *Toolbar, ui: *Ui, _: Props) !void {
        const bar = ui.open(.{ .classes = classes(&.{"toolbar"}), .width = .fill });
        defer ui.close(bar);
        _ = tool(ui, "New note", .named("new"), true);
        _ = tool(ui, "Pin", .named("pin"), false);
        _ = tool(ui, "Share", .named("share"), false);
        ui.close(ui.open(.{ .classes = classes(&.{"spacer"}) }));
        const trigger = tool(ui, "•••", .named("more"), false);
        if (ui.wasClicked(trigger)) self.open = !self.open;
        if (!self.open) return;
        const menu = ui.open(.{
            .id = .named("menu"),
            .classes = classes(&.{"menu"}),
            .position = .{ .anchored = .{ .to = trigger, .side = .bottom, .alignment = .end, .gap = 4 } },
            .dismiss = .outside_press,
            .key_context = .named("menu"),
            .autofocus = true,
        });
        defer ui.close(menu);
        var close = ui.wasDismissed(menu) or ui.takeAction(menu) == zui.input.actions.dismiss;
        for ([_][]const u8{ "Duplicate", "Export as text", "Move to trash" }, 0..) |label, i| {
            const item = ui.open(.{ .id = .index(i), .classes = classes(&.{"menu-item"}), .clickable = true, .focusable = true });
            ui.write(label, .{});
            ui.close(item);
            if (ui.wasClicked(item)) {
                self.chosen += 1;
                close = true;
            }
        }
        if (close) self.open = false;
    }
};

/// Declares a button of the toolbar that reads `label`, and returns it.
fn tool(ui: *Ui, label: []const u8, id: zui.Tape.Id, primary: bool) Ui.Node {
    const node = ui.open(.{
        .id = id,
        .classes = if (primary) classes(&.{ "tool", "primary" }) else classes(&.{"tool"}),
        .clickable = true,
        .focusable = true,
    });
    defer ui.close(node);
    ui.write(label, .{});
    return node;
}

/// The shown note: its title, a line about it, the picture when it has
/// one, and its paragraphs, which wrap to the pane.
const Editor = struct {
    /// The note hashes by address and its count of edits by value, so the
    /// note renders again when another shows or this one changes.
    pub const Props = struct { notes: *Notes, note: *const Notes.Note, id: u32, edits: u32 };

    pub fn render(_: *Editor, ui: *Ui, props: Props) !void {
        const note = props.note;
        const pane = ui.scroll(.{ .id = .named("pane"), .classes = classes(&.{"editor"}), .width = .fill, .height = .fill });
        defer ui.close(pane);
        const title = ui.open(.{ .classes = classes(&.{"note-title"}) });
        ui.write(note.title, .{ .width = .fill, .wrap = .words });
        ui.close(title);
        const meta = ui.open(.{ .classes = classes(&.{"note-meta"}) });
        ui.print("Note {d} of {d}, {d} paragraphs", .{ props.id + 1, Notes.count, Notes.paragraphs }, .{});
        ui.close(meta);
        if (note.has_picture) _ = ui.image(picture, .{ .classes = classes(&.{"picture"}) }, .{ .fit = .cover });
        for (&note.paragraphs, 0..) |*paragraph, i| {
            const block = ui.open(.{ .id = .index(i), .classes = classes(&.{"paragraph"}) });
            ui.write(paragraph.items, .{ .width = .fill, .wrap = .words });
            ui.close(block);
        }
        props.notes.shown.note = props.id;
        props.notes.shown.paragraph_bytes = note.paragraphs[0].items.len;
    }
};

/// What `--bench` runs, and what it prints.
const Bench = union(enum) {
    startup,
    edits,
    frames: Frames,

    const Frames = struct { action: Action, frames: u32, warmup: u32 };
    const Action = enum { search, select, edit };

    /// The edits of `--bench edits`.
    const edits_count = 100;

    fn parse(args: []const []const u8) ?Bench {
        if (args.len < 2 or !std.mem.eql(u8, args[0], "--bench")) return null;
        if (args.len == 2 and std.mem.eql(u8, args[1], "startup")) return .startup;
        if (args.len == 2 and std.mem.eql(u8, args[1], "edits")) return .edits;
        if (args.len != 4) return null;
        const action = std.meta.stringToEnum(Action, args[1]) orelse return null;
        const frames = std.fmt.parseInt(u32, args[2], 10) catch return null;
        const warmup = std.fmt.parseInt(u32, args[3], 10) catch return null;
        if (frames == 0) return null;
        return .{ .frames = .{ .action = action, .frames = frames, .warmup = warmup } };
    }

    fn run(bench: Bench, app: *App, window: *App.Window, notes: *Notes, gpa: Allocator, io: Io) !void {
        while (app.stats.frames == 0) {
            if (app.windows.items.len == 0) return;
            try app.poll(.none);
        }
        switch (bench) {
            .startup => {
                try print(io, .{ .kind = "startup", .app = "notes" }, notes, null);
                try app.run();
            },
            .edits => {
                var last_ms: f64 = 0;
                for (0..edits_count) |i| {
                    try waitForFrame(app, window);
                    if (i == edits_count - 1) last_ms = epochMs(io);
                    try notes.edit(gpa, i);
                    try drawNow(app, window);
                }
                try print(io, .{ .kind = "startup", .app = "notes-edited", .edits = edits_count, .first_frame_epoch_ms = last_ms }, notes, null);
                try app.run();
            },
            .frames => |frames| {
                const samples = try gpa.alloc(u64, frames.frames);
                defer gpa.free(samples);
                for (0..frames.warmup + frames.frames) |i| {
                    try waitForFrame(app, window);
                    const start = Io.Clock.awake.now(io);
                    switch (frames.action) {
                        .search => try notes.search(gpa, i),
                        .select => notes.select(i),
                        .edit => try notes.edit(gpa, i),
                    }
                    try drawNow(app, window);
                    const end = Io.Clock.awake.now(io);
                    if (i >= frames.warmup) samples[i - frames.warmup] = @intCast(start.durationTo(end).nanoseconds);
                }
                try print(io, .{ .scene = "notes", .action = @tagName(frames.action), .frames = frames.frames, .warmup = frames.warmup, .done = true }, notes, samples);
            },
        }
    }

    /// Turns the loop until the platform takes the next frame of `window`.
    fn waitForFrame(app: *App, window: *App.Window) !void {
        while (window.pace != .ready) {
            if (app.windows.items.len == 0) return error.WindowClosed;
            try app.poll(.none);
        }
    }

    /// Draws the change at once: one turn of the loop that does not sleep,
    /// whose first step draws every window that needs a frame. It fails
    /// when no frame was drawn, since a sample must hold one.
    fn drawNow(app: *App, window: *App.Window) !void {
        const before = app.stats.frames;
        window.invalidate();
        try app.poll(.{ .duration = .{ .raw = .zero, .clock = .awake } });
        if (app.stats.frames != before + 1) return error.NoFrame;
    }

    fn epochMs(io: Io) f64 {
        const now = Io.Clock.real.now(io);
        return @as(f64, @floatFromInt(now.nanoseconds)) / std.time.ns_per_ms;
    }

    /// The fields of a line that differ between the modes.
    const Head = struct {
        kind: ?[]const u8 = null,
        app: ?[]const u8 = null,
        scene: ?[]const u8 = null,
        action: ?[]const u8 = null,
        frames: ?u32 = null,
        warmup: ?u32 = null,
        edits: ?u32 = null,
        first_frame_epoch_ms: ?f64 = null,
        done: ?bool = null,
    };

    /// One line of JSON: `head`, the statistics of `samples` when there
    /// are any, and what the views showed beside what the state says they
    /// should, so that a wrong frame fails the run.
    fn print(io: Io, head: Head, notes: *const Notes, samples: ?[]u64) !void {
        const shown = notes.shown;
        const note = &notes.items[notes.selected];
        const expected_rows = notes.countMatches();
        const line = .{
            .head = head,
            .lib = "zui",
            .notes = Notes.count,
            .query = notes.query.items,
            .rows = shown.rows,
            .shown = shown.note,
            .title = note.title,
            .paragraph_bytes = shown.paragraph_bytes,
            .output_matches = shown.rows == expected_rows and shown.note == notes.selected and
                shown.paragraph_bytes == note.paragraphs[0].items.len,
            .stats = if (samples) |s| Stats.of(s) else null,
        };
        var buffer: [1024]u8 = undefined;
        var stdout = Io.File.stdout().writer(io, &buffer);
        const w = &stdout.interface;
        try writeFlat(w, line);
        try w.writeByte('\n');
        try w.flush();
    }

    /// Writes the fields of `value` as one JSON object, with the fields of
    /// its struct fields in place of those fields, and no null field.
    fn writeFlat(w: *Io.Writer, value: anytype) !void {
        var json: std.json.Stringify = .{ .writer = w, .options = .{ .emit_null_optional_fields = false } };
        try json.beginObject();
        try writeFields(&json, value);
        try json.endObject();
    }

    fn writeFields(json: *std.json.Stringify, value: anytype) !void {
        inline for (@typeInfo(@TypeOf(value)).@"struct".field_names) |name| {
            const field = @field(value, name);
            const Field = @TypeOf(field);
            const info = @typeInfo(Field);
            if (info == .optional and @typeInfo(info.optional.child) == .@"struct") {
                if (field) |inner| try writeFields(json, inner);
            } else if (info == .@"struct" and !info.@"struct".is_tuple) {
                try writeFields(json, field);
            } else if (info == .optional) {
                if (field) |inner| {
                    try json.objectField(name);
                    try json.write(inner);
                }
            } else {
                try json.objectField(name);
                try json.write(field);
            }
        }
    }

    /// What the other sides print of their samples, in nanoseconds.
    const Stats = struct {
        median_ns: u64,
        p10_ns: u64,
        p90_ns: u64,
        min_ns: u64,
        max_ns: u64,
        mean_ns: u64,

        fn of(samples: []u64) Stats {
            std.mem.sortUnstable(u64, samples, {}, std.sort.asc(u64));
            var sum: u128 = 0;
            for (samples) |sample| sum += sample;
            return .{
                .median_ns = percentile(samples, 50),
                .p10_ns = percentile(samples, 10),
                .p90_ns = percentile(samples, 90),
                .min_ns = samples[0],
                .max_ns = samples[samples.len - 1],
                .mean_ns = @intCast(sum / samples.len),
            };
        }

        /// The sample below which `percent` of the sorted samples fall, as
        /// both other benchmarks compute it.
        fn percentile(sorted: []const u64, percent: usize) u64 {
            return sorted[@max(std.math.divCeil(usize, sorted.len * percent, 100) catch unreachable, 1) - 1];
        }
    };
};
