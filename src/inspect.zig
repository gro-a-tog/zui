//! What a window holds, printed as a tree: each view with its row, its key
//! and its size, and under it each element of its tape, indented by depth,
//! with its kind, its key, its rectangle in window coordinates, how it sizes,
//! and what it paints. A slot is followed by the view it mounts. The same
//! window prints the same text, so a test can compare it with a string.
//!
//! `Tree` is a formatter in the shape of `std.json.Formatter` in std/json.zig:
//! a value and its options, whose `format` writes straight to the writer and
//! allocates nothing. Indentation is two spaces for each level, as `indent`
//! in std/json/Stringify.zig writes for `.indent_2`.
//!
//! Rectangles are those of the last layout, moved by the scroll containers
//! around each element as the last paint left them, so a window prints what
//! it shows after a frame, and finds an element where the pointer reaches
//! it. A scroll container prints how far it scrolled.

const std = @import("std");
const Writer = std.Io.Writer;
const geometry = @import("geometry.zig");
const hit = @import("hit.zig");
const style = @import("style.zig");
const Tape = @import("Tape.zig");
const view = @import("view.zig");
const Core = @import("Window.zig");
const css_tree = @import("css/tree.zig");
const Rows = std.MultiArrayList(view.Record);
const Elements = std.MultiArrayList(Tape.Element);

pub const Runs = @import("inspect/Runs.zig");
pub const origins = @import("inspect/origins.zig");
pub const outlines = @import("inspect/outlines.zig");
pub const Session = @import("inspect/Session.zig");
pub const SheetFile = @import("inspect/SheetFile.zig");

test {
    _ = Runs;
    _ = origins;
    _ = Session;
    _ = SheetFile;
    _ = @import("inspect/runs_test.zig");
    _ = @import("inspect/origins_test.zig");
    _ = @import("inspect/session_test.zig");
}

/// What `ZUI_INSPECT` in `environ` asks of an inspector, or null when it is
/// unset, empty or `0`. Its value is a list of words split by commas:
/// `pick` starts with picking on and `outline` with every box outlined,
/// and any other value starts the inspector with both off, for F12 and
/// shift+F12 to turn on. `ZUI_INSPECT_SHEET` names a sheet file for the
/// inspector to read the window's sheet from, over the one the app names.
/// The options hold slices of `environ`.
pub fn requested(environ: *const std.process.Environ.Map) ?Session.Options {
    const value = environ.get("ZUI_INSPECT") orelse return null;
    if (value.len == 0 or std.mem.eql(u8, value, "0")) return null;
    var options: Session.Options = .{ .sheet_path = environ.get("ZUI_INSPECT_SHEET") };
    var words = std.mem.tokenizeScalar(u8, value, ',');
    while (words.next()) |word| {
        if (std.mem.eql(u8, word, "pick")) options.is_picking = true;
        if (std.mem.eql(u8, word, "outline")) options.is_outlined = true;
    }
    return options;
}

test requested {
    var environ: std.process.Environ.Map = .init(std.testing.allocator);
    defer environ.deinit();
    try std.testing.expectEqual(null, requested(&environ));
    try environ.put("ZUI_INSPECT", "0");
    try std.testing.expectEqual(null, requested(&environ));
    try environ.put("ZUI_INSPECT", "pick,outline");
    const both = requested(&environ).?;
    try std.testing.expect(both.is_picking and both.is_outlined);
    try environ.put("ZUI_INSPECT", "1");
    const neither = requested(&environ).?;
    try std.testing.expect(!neither.is_picking and !neither.is_outlined);
    try std.testing.expectEqual(null, neither.sheet_path);
    try environ.put("ZUI_INSPECT_SHEET", "app.css");
    try std.testing.expectEqualStrings("app.css", requested(&environ).?.sheet_path.?);
}

/// What `Tree` prints. Fields with defaults, as `std.json.Stringify.Options`
/// has them.
pub const Options = struct {
    /// The row of the view to print, with the views it mounts. `null` prints
    /// the whole window from its root view.
    view: ?u32 = null,
    /// What each line says.
    detail: Detail = .full,
    /// The deepest level to print. The first view is level 0, and an element
    /// or a mounted view is one level below what holds it. `null` prints
    /// every level.
    max_depth: ?u32 = null,
    /// The record of why each view's body last ran, as `Session.record`
    /// gives it, to end each view's line with, or null for none.
    runs: ?*const Runs = null,
    /// What `origins` explains into: with one, each element's line is
    /// followed by a line for each value of its style that something set,
    /// with what set it. The tree frees nothing of it, so an arena suits
    /// it. Null prints none.
    origins: ?std.mem.Allocator = null,

    pub const Detail = enum {
        /// The kind, the key, the rectangle, the sizing and the paint.
        full,
        /// The kind and the rectangle.
        rects,
    };
};

/// A window's views and elements, for a `{f}` placeholder.
pub const Tree = struct {
    core: *const Core,
    options: Options = .{},

    pub fn format(tree_: Tree, writer: *Writer) Writer.Error!void {
        const core = tree_.core;
        const views = core.views.slice();
        const index = tree_.options.view orelse Core.root;
        if (!isMounted(core, views, index)) return writer.print("view {d} is not mounted\n", .{index});
        const scale = core.scene.scale;
        try writeView(core, tree_.options, writer, views, scale, index, viewOrigin(views, scale, index), 0);
    }
};

/// Returns a formatter that prints the views and elements of `core`, the
/// backend-free part of a window, which is `window.core`.
pub fn tree(core: *const Core, options: Options) Tree {
    return .{ .core = core, .options = options };
}

/// Which element `find` looks for.
pub const Query = struct {
    /// The id the element was declared with.
    id: Tape.Id,
    /// The id of an element that holds it, a slot among them, so that the
    /// search stays inside that element and the views it mounts. `none`
    /// searches the whole window.
    in: Tape.Id = .none,
};

/// The rectangle in window coordinates of the first element, in declaration
/// order, that `query` names, or `null` when no element has that id.
pub fn find(core: *const Core, query: Query) ?geometry.Rect {
    if (query.id == .none) return null;
    const views = core.views.slice();
    if (views.len == 0) return null;
    return findIn(views, core.scene.scale, Core.root, .{}, query, query.in == .none);
}

fn findIn(views: Rows.Slice, scale: f32, index: u32, origin: geometry.Point, query: Query, is_inside: bool) ?geometry.Rect {
    const tape = &views.items(.tape)[index];
    const nodes = tape.nodes.slice();
    const view_key = views.items(.key)[index];
    const len: u32 = @intCast(nodes.len);
    // Elements before this index are inside the element `query.in` names.
    var inside_end: u32 = if (is_inside) len else 0;
    for (0..len) |i| {
        const n: u32 = @intCast(i);
        const was_inside = n < inside_end;
        if (was_inside and isNamed(nodes, view_key, n, query.id)) return windowRect(nodes.items(.rect)[n], scrolled(tape, scale, n, origin));
        if (!was_inside and isNamed(nodes, view_key, n, query.in)) inside_end = nodes.items(.end)[n];
        if (nodes.items(.kind)[n] == .slot) {
            const child_origin = offset(scrolled(tape, scale, n, origin), slotOrigin(nodes, n));
            if (findIn(views, scale, nodes.items(.payload)[n], child_origin, query, n < inside_end)) |rect| return rect;
        }
    }
    return null;
}

/// An element a person picked, by the keys of its view and of itself,
/// which hold across frames for as long as the element stays.
pub const Picked = struct {
    view: Tape.Key,
    element: Tape.Key,

    /// Where the element is now, or null when it is gone.
    pub fn find(picked: Picked, core: *const Core) ?css_tree.Element {
        const index = core.by_key.get(picked.view) orelse return null;
        const keys = core.views.items(.tape)[index].nodes.items(.key);
        const n = std.mem.findScalar(Tape.Key, keys, picked.element) orelse return null;
        return .{ .view = index, .node = @intCast(n) };
    }
};

/// The element at `point`, in window coordinates, that paints last there,
/// which is the innermost: an element inside a box over the box, and an
/// element of a mounted view over its slot. A text counts as the box
/// around it. It reads the last layout, as `find` does, and runs no body.
/// Null when no element is there.
pub fn pick(core: *const Core, point: geometry.Point) ?Picked {
    const views = core.views.slice();
    if (!isMounted(core, views, Core.root)) return null;
    var found: ?Picked = null;
    pickIn(views, core.scene.scale, Core.root, .{}, point, &found);
    return found;
}

fn pickIn(views: Rows.Slice, scale: f32, index: u32, origin: geometry.Point, point: geometry.Point, found: *?Picked) void {
    const tape = &views.items(.tape)[index];
    const nodes = tape.nodes.slice();
    for (0..nodes.len) |i| {
        const n: u32 = @intCast(i);
        const at = scrolled(tape, scale, n, origin);
        const rect = windowRect(nodes.items(.rect)[n], at);
        if (point.x < rect.x or point.y < rect.y or point.x >= rect.x + rect.w or point.y >= rect.y + rect.h) continue;
        // A text is picked as the box around it, as a browser's tools pick
        // the element and never its text.
        if (nodes.items(.kind)[n] == .text) continue;
        found.* = .{ .view = views.items(.key)[index], .element = nodes.items(.key)[n] };
        if (nodes.items(.kind)[n] == .slot) pickIn(views, scale, nodes.items(.payload)[n], offset(at, slotOrigin(nodes, n)), point, found);
    }
}

/// Where `element` is in window coordinates, from the last layout, moved
/// by the scroll containers around it.
pub fn rectOf(core: *const Core, element: css_tree.Element) geometry.Rect {
    const views = core.views.slice();
    const scale = core.scene.scale;
    const tape = &views.items(.tape)[element.view];
    const at = scrolled(tape, scale, element.node, viewOrigin(views, scale, element.view));
    return windowRect(tape.nodes.items(.rect)[element.node], at);
}

/// Whether element `n` was declared with `id`. A named element's key ignores
/// its place among its siblings, so the place given here does not matter.
fn isNamed(nodes: Elements.Slice, view_key: Tape.Key, n: u32, id: Tape.Id) bool {
    if (id == .none) return false;
    const keys = nodes.items(.key);
    const parent_key = if (n == 0) view_key else keys[nodes.items(.parent)[n]];
    return keys[n] == Tape.hashKey(parent_key, id, 0);
}

/// Whether row `index` holds a view. A destroyed view leaves its row behind
/// with a key that no longer maps to it.
fn isMounted(core: *const Core, views: Rows.Slice, index: u32) bool {
    if (index >= views.len) return false;
    return core.by_key.get(views.items(.key)[index]) == index;
}

/// Where the view in row `index` has its origin, in window coordinates.
fn viewOrigin(views: Rows.Slice, scale: f32, index: u32) geometry.Point {
    var origin: geometry.Point = .{};
    var at = index;
    while (at != Core.root) {
        const parent = views.items(.parent)[at];
        const tape = &views.items(.tape)[parent];
        const slot = views.items(.slot)[at];
        origin = offset(scrolled(tape, scale, slot, origin), slotOrigin(tape.nodes.slice(), slot));
        at = parent;
    }
    return origin;
}

/// `origin`, the origin of a view whose tape is `tape`, moved as the scroll
/// containers around element `n` move it, at `scale`.
fn scrolled(tape: *const Tape, scale: f32, n: u32, origin: geometry.Point) geometry.Point {
    const moved = hit.shift(tape, n, scale);
    return .{ .x = origin.x - moved.x, .y = origin.y - moved.y };
}

/// Where slot `n` puts the origin of the view it mounts, in the coordinates
/// of the slot's own view: the corner of its content box, as `scene.paint`
/// places the child segment.
fn slotOrigin(nodes: Elements.Slice, n: u32) geometry.Point {
    const rect = nodes.items(.rect)[n];
    const padding = nodes.items(.layout)[n].padding;
    return .{ .x = rect.x + padding.left, .y = rect.y + padding.top };
}

fn offset(a: geometry.Point, b: geometry.Point) geometry.Point {
    return .{ .x = a.x + b.x, .y = a.y + b.y };
}

fn windowRect(rect: geometry.Rect, origin: geometry.Point) geometry.Rect {
    return .{ .x = rect.x + origin.x, .y = rect.y + origin.y, .w = rect.w, .h = rect.h };
}

/// How many elements stand above element `n` in its tape.
fn elementDepth(parents: []const u32, n: u32) u32 {
    var depth: u32 = 0;
    var at = n;
    while (at != 0) : (depth += 1) at = parents[at];
    return depth;
}

fn isTooDeep(options: Options, level: u32) bool {
    const max = options.max_depth orelse return false;
    return level > max;
}

fn writeView(core: *const Core, options: Options, w: *Writer, views: Rows.Slice, scale: f32, index: u32, origin: geometry.Point, level: u32) Writer.Error!void {
    if (isTooDeep(options, level)) return;
    try w.splatByteAll(' ', 2 * level);
    const size = views.items(.size)[index];
    switch (options.detail) {
        .full => try w.print("view {d} key={x:0>16} size={d}x{d}", .{ index, @backingInt(views.items(.key)[index]), size.w, size.h }),
        .rects => try w.print("view {d} size={d}x{d}", .{ index, size.w, size.h }),
    }
    if (options.runs) |runs| {
        if (runs.of(index)) |run| try w.print(" ran: {f}", .{run}) else try w.writeAll(" ran: not recorded");
    }
    try w.writeByte('\n');

    const tape = &views.items(.tape)[index];
    const nodes = tape.nodes.slice();
    const parents = nodes.items(.parent);
    for (0..nodes.len) |i| {
        const n: u32 = @intCast(i);
        const element_level = level + 1 + elementDepth(parents, n);
        if (isTooDeep(options, element_level)) continue;
        const element_origin = scrolled(tape, scale, n, origin);
        try writeElement(options, w, tape, n, element_origin, element_level);
        if (options.origins) |arena| try writeOrigins(arena, core, w, .{ .view = index, .node = n }, element_level + 2);
        if (nodes.items(.kind)[n] == .slot) {
            const child_origin = offset(element_origin, slotOrigin(nodes, n));
            try writeView(core, options, w, views, scale, nodes.items(.payload)[n], child_origin, element_level + 1);
        }
    }
}

fn writeElement(options: Options, w: *Writer, tape: *const Tape, n: u32, origin: geometry.Point, level: u32) Writer.Error!void {
    const nodes = tape.nodes.slice();
    try w.splatByteAll(' ', 2 * level);
    try w.print("{t}", .{nodes.items(.kind)[n]});
    if (options.detail == .full) try w.print(" key={x:0>16}", .{@backingInt(nodes.items(.key)[n])});
    const rect = windowRect(nodes.items(.rect)[n], origin);
    try w.print(" {d},{d} {d}x{d}", .{ rect.x, rect.y, rect.w, rect.h });
    if (options.detail == .full) {
        const sizes = nodes.items(.layout)[n];
        try w.writeAll(" w=");
        try writeSizing(w, sizes.width);
        try w.writeAll(" h=");
        try writeSizing(w, sizes.height);
        try writePaint(w, nodes.items(.paint)[n]);
        // A body that failed may have left a container with no clip.
        if (sizes.scroll != .none) if (tape.clipOf(n)) |clip| {
            const at = tape.clips.items[clip].offset;
            try w.print(" scrolled={d},{d}", .{ at.x, at.y });
        };
    }
    try w.writeByte('\n');
}

/// Writes a line for each value of `element`'s style that something set,
/// as `origins.explain` explains it, `level` deep.
fn writeOrigins(arena: std.mem.Allocator, core: *const Core, w: *Writer, element: css_tree.Element, level: u32) Writer.Error!void {
    const explained = origins.explain(arena, core, element, .{}) catch return error.WriteFailed;
    for (explained) |one| {
        try w.splatByteAll(' ', 2 * level);
        try w.print("{s} from ", .{origins.nameOf(one.property)});
        try origins.writeOrigin(w, core, one.origin);
        try w.writeByte('\n');
    }
}

fn writeSizing(w: *Writer, sizing: style.Sizing) Writer.Error!void {
    switch (sizing) {
        .fit => |range| {
            try w.writeAll("fit");
            if (range.min != 0 or range.max != std.math.inf(f32)) try w.print("({d}..{d})", .{ range.min, range.max });
        },
        .grow => |weight| try w.print("grow({d})", .{weight}),
        .fixed => |length| try w.print("fixed({d})", .{length}),
        .percent => |fraction| try w.print("percent({d})", .{fraction}),
        .min_content => try w.writeAll("min-content"),
        .max_content => try w.writeAll("max-content"),
        .fit_content => |limit| try w.print("fit-content({d}px+{d}%)", .{ limit.px, limit.percent * 100 }),
    }
}

fn writePaint(w: *Writer, look: Tape.Paint) Writer.Error!void {
    if (look.background.a != 0) {
        try w.writeAll(" bg=");
        try writeColor(w, look.background);
    }
    const widths = look.border_widths;
    if (look.border_color.a != 0 and (widths.top > 0 or widths.right > 0 or widths.bottom > 0 or widths.left > 0)) {
        try w.writeAll(" border=");
        try writeFour(w, .{ widths.top, widths.right, widths.bottom, widths.left });
        try w.writeByte(' ');
        try writeColor(w, look.border_color);
    }
    const radius = look.radius;
    if (radius.top_left != 0 or radius.top_right != 0 or radius.bottom_right != 0 or radius.bottom_left != 0) {
        try w.writeAll(" radius=");
        try writeFour(w, .{ radius.top_left, radius.top_right, radius.bottom_right, radius.bottom_left });
    }
}

/// Writes one length when all four are equal, and all four otherwise.
fn writeFour(w: *Writer, lengths: [4]f32) Writer.Error!void {
    if (lengths[0] == lengths[1] and lengths[1] == lengths[2] and lengths[2] == lengths[3]) {
        return w.print("{d}", .{lengths[0]});
    }
    try w.print("{d},{d},{d},{d}", .{ lengths[0], lengths[1], lengths[2], lengths[3] });
}

/// Writes `#rrggbb`, and `#rrggbbaa` for a color that is not opaque.
fn writeColor(w: *Writer, color: geometry.Color) Writer.Error!void {
    try w.print("#{x:0>2}{x:0>2}{x:0>2}", .{ color.r, color.g, color.b });
    if (color.a != 255) try w.print("{x:0>2}", .{color.a});
}

const testing = std.testing;
const TestWindow = @import("testing.zig").Window;
const Ui = @import("Ui.zig");

/// A header over a row of two cards, each a mounted view with a swatch in
/// it. The right card goes away when `show_right` is false.
const Board = struct {
    pub const Props = struct { show_right: *const bool };

    pub fn render(_: *Board, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10), .gap = 5 });
        defer ui.close(page);
        ui.close(ui.open(.{ .id = .named("header"), .width = .fill, .height = .{ .fixed = 20 }, .background = .rgb(0x111111) }));
        const row = ui.open(.{ .direction = .row, .width = .fill, .gap = 4 });
        defer ui.close(row);
        _ = ui.mount(Card, .{ .shade = 0x222222 }, .{
            .id = .named("left"),
            .width = .fill,
            .padding = .all(2),
            .border = .{ .widths = .all(1), .color = .rgb(0xffffff) },
        });
        if (props.show_right.*) _ = ui.mount(Card, .{ .shade = 0x333333 }, .{
            .id = .named("right"),
            .width = .{ .fixed = 60 },
            .background = .rgba(0x44444480),
            .radius = .all(4),
        });
    }

    const Card = struct {
        pub const Props = struct { shade: u24 };

        pub fn render(_: *Card, ui: *Ui, props: Card.Props) !void {
            const body = ui.open(.{ .width = .fill, .padding = .all(2), .gap = 1, .background = .rgb(props.shade) });
            defer ui.close(body);
            ui.close(ui.open(.{ .id = .named("swatch"), .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 }, .background = .rgb(0xee0000) }));
            ui.close(ui.open(.{ .width = .fill, .height = .{ .fit = .{ .min = 6 } } }));
        }
    };
};

/// The keys the elements of a `Board` take, by the rule in `Tape.hashKey`.
fn boardKeys(core: *const Core) struct {
    root: u64,
    page: u64,
    header: u64,
    row: u64,
    left: u64,
    left_body: u64,
    left_swatch: u64,
    left_filler: u64,
    right: u64,
    right_body: u64,
    right_swatch: u64,
    right_filler: u64,
} {
    const root = core.views.items(.key)[Core.root];
    const page = Tape.hashKey(root, .none, 0);
    const row = Tape.hashKey(page, .none, 1);
    const left = Tape.hashKey(row, .named("left"), 0);
    const right = Tape.hashKey(row, .named("right"), 1);
    const left_body = Tape.hashKey(left, .none, 0);
    const right_body = Tape.hashKey(right, .none, 0);
    return .{
        .root = @backingInt(root),
        .page = @backingInt(page),
        .header = @backingInt(Tape.hashKey(page, .named("header"), 0)),
        .row = @backingInt(row),
        .left = @backingInt(left),
        .left_body = @backingInt(left_body),
        .left_swatch = @backingInt(Tape.hashKey(left_body, .named("swatch"), 0)),
        .left_filler = @backingInt(Tape.hashKey(left_body, .none, 1)),
        .right = @backingInt(right),
        .right_body = @backingInt(right_body),
        .right_swatch = @backingInt(Tape.hashKey(right_body, .named("swatch"), 0)),
        .right_filler = @backingInt(Tape.hashKey(right_body, .none, 1)),
    };
}

test "a window prints each view and element, and a mounted view's tree inside its slot" {
    const gpa = testing.allocator;
    const show_right = true;
    var window: TestWindow = try .init(gpa, testing.io, Board, .{ .show_right = &show_right }, .{ .size = .{ .w = 200, .h = 100 } });
    defer window.deinit();
    try window.frame();

    const expected = try gpa.print(
        \\view 0 key={[root]x:0>16} size=200x100
        \\  box key={[page]x:0>16} 0,0 200x100 w=grow(1) h=grow(1)
        \\    box key={[header]x:0>16} 10,10 180x20 w=grow(1) h=fixed(20) bg=#111111
        \\    box key={[row]x:0>16} 10,35 180x27 w=grow(1) h=fit
        \\      slot key={[left]x:0>16} 10,35 116x27 w=grow(1) h=fit border=1 #ffffff
        \\        view 1 key={[left]x:0>16} size=110x21
        \\          box key={[left_body]x:0>16} 13,38 110x21 w=grow(1) h=fit bg=#222222
        \\            box key={[left_swatch]x:0>16} 15,40 10x10 w=fixed(10) h=fixed(10) bg=#ee0000
        \\            box key={[left_filler]x:0>16} 15,51 106x6 w=grow(1) h=fit(6..inf)
        \\      slot key={[right]x:0>16} 130,35 60x21 w=fixed(60) h=fit bg=#44444480 radius=4
        \\        view 2 key={[right]x:0>16} size=60x21
        \\          box key={[right_body]x:0>16} 130,35 60x21 w=grow(1) h=fit bg=#333333
        \\            box key={[right_swatch]x:0>16} 132,37 10x10 w=fixed(10) h=fixed(10) bg=#ee0000
        \\            box key={[right_filler]x:0>16} 132,48 56x6 w=grow(1) h=fit(6..inf)
        \\
    , boardKeys(&window.core));
    defer gpa.free(expected);
    try testing.expectFmt(expected, "{f}", .{tree(&window.core, .{})});
}

test "an element inside a mounted view prints and is found where the renderer draws it" {
    const gpa = testing.allocator;
    const show_right = true;
    var window: TestWindow = try .init(gpa, testing.io, Board, .{ .show_right = &show_right }, .{ .size = .{ .w = 200, .h = 100 } });
    defer window.deinit();
    try window.frame();

    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    // The swatches are the only red records, the left card's first.
    var swatches: [2]geometry.Rect = undefined;
    var count: usize = 0;
    for (records) |record| {
        if (record.color.r != 0xee) continue;
        swatches[count] = record.rect;
        count += 1;
    }
    try testing.expectEqual(2, count);

    try testing.expectEqual(swatches[0], find(&window.core, .{ .id = .named("swatch") }).?);
    try testing.expectEqual(swatches[0], find(&window.core, .{ .id = .named("swatch"), .in = .named("left") }).?);
    try testing.expectEqual(swatches[1], find(&window.core, .{ .id = .named("swatch"), .in = .named("right") }).?);
    try testing.expectEqual(geometry.Rect{ .x = 10, .y = 10, .w = 180, .h = 20 }, find(&window.core, .{ .id = .named("header") }).?);
    try testing.expectEqual(geometry.Rect{ .x = 130, .y = 35, .w = 60, .h = 21 }, find(&window.core, .{ .id = .named("right") }).?);
    try testing.expectEqual(null, find(&window.core, .{ .id = .named("header"), .in = .named("left") }));
    try testing.expectEqual(null, find(&window.core, .{ .id = .named("missing") }));
}

test "a window whose view was destroyed prints without it" {
    const gpa = testing.allocator;
    var show_right = true;
    var window: TestWindow = try .init(gpa, testing.io, Board, .{ .show_right = &show_right }, .{ .size = .{ .w = 200, .h = 100 } });
    defer window.deinit();
    try window.frame();

    show_right = false;
    window.invalidate();
    try window.frame();
    try testing.expectFmt(
        \\view 0 size=200x100
        \\  box 0,0 200x100
        \\    box 10,10 180x20
        \\    box 10,35 180x27
        \\      slot 10,35 180x27
        \\        view 1 size=174x21
        \\          box 13,38 174x21
        \\            box 15,40 10x10
        \\            box 15,51 170x6
        \\
    , "{f}", .{tree(&window.core, .{ .detail = .rects })});
    try testing.expectFmt("view 2 is not mounted\n", "{f}", .{tree(&window.core, .{ .view = 2 })});
    try testing.expectEqual(null, find(&window.core, .{ .id = .named("swatch"), .in = .named("right") }));
}

test "options print one view and what is under it, or stop at a depth" {
    const gpa = testing.allocator;
    const show_right = true;
    var window: TestWindow = try .init(gpa, testing.io, Board, .{ .show_right = &show_right }, .{ .size = .{ .w = 200, .h = 100 } });
    defer window.deinit();
    try window.frame();

    try testing.expectFmt(
        \\view 2 size=60x21
        \\  box 130,35 60x21
        \\    box 132,37 10x10
        \\    box 132,48 56x6
        \\
    , "{f}", .{tree(&window.core, .{ .view = 2, .detail = .rects })});
    try testing.expectFmt(
        \\view 0 size=200x100
        \\  box 0,0 200x100
        \\    box 10,10 180x20
        \\    box 10,35 180x27
        \\
    , "{f}", .{tree(&window.core, .{ .detail = .rects, .max_depth = 2 })});
    try testing.expectFmt(
        \\view 0 size=200x100
        \\  box 0,0 200x100
        \\    box 10,10 180x20
        \\    box 10,35 180x27
        \\      slot 10,35 116x27
        \\        view 1 size=110x21
        \\      slot 130,35 60x21
        \\        view 2 size=60x21
        \\
    , "{f}", .{tree(&window.core, .{ .detail = .rects, .max_depth = 4 })});
}

/// A list 50 high that scrolls, of a box 30 high and two cards, each a
/// mounted view 40 high.
const Shelf = struct {
    pub const Props = struct {};

    pub fn render(_: *Shelf, ui: *Ui, _: Props) !void {
        const list = ui.scroll(.{ .id = .named("list"), .width = .fill, .height = .{ .fixed = 50 } });
        defer ui.close(list);
        ui.close(ui.open(.{ .id = .named("top"), .width = .fill, .height = .{ .fixed = 30 } }));
        _ = ui.mount(Item, .{}, .{ .id = .named("first"), .width = .fill });
        _ = ui.mount(Item, .{}, .{ .id = .named("second"), .width = .fill });
    }

    const Item = struct {
        pub const Props = struct {};

        pub fn render(_: *Item, ui: *Ui, _: Item.Props) !void {
            ui.close(ui.open(.{ .id = .named("swatch"), .width = .fill, .height = .{ .fixed = 40 } }));
        }
    };
};

test "an element inside a scroll container prints and is found where the offset puts it" {
    const gpa = testing.allocator;
    var window: TestWindow = try .init(gpa, testing.io, Shelf, .{}, .{ .size = .{ .w = 100, .h = 100 } });
    defer window.deinit();
    try window.frame();
    try window.dispatch(.{ .scroll = .{ .position = .{ .x = 50, .y = 25 }, .delta = .{ .y = 45 } } });
    try window.frame();

    var buffer: [512]u8 = undefined;
    const printed = try std.mem.print(&buffer, "{f}", .{tree(&window.core, .{ .detail = .rects })});
    try testing.expectEqualStrings(
        \\view 0 size=100x50
        \\  box 0,0 100x50
        \\    box 0,-45 100x30
        \\    slot 0,-15 100x40
        \\      view 1 size=100x40
        \\        box 0,-15 100x40
        \\    slot 0,25 100x40
        \\      view 2 size=100x40
        \\        box 0,25 100x40
        \\
    , printed);
    const full = try std.mem.print(&buffer, "{f}", .{tree(&window.core, .{ .max_depth = 1 })});
    try testing.expectStringEndsWith(full, " scrolled=0,45\n");

    try testing.expectEqual(geometry.Rect{ .y = -45, .w = 100, .h = 30 }, find(&window.core, .{ .id = .named("top") }).?);
    try testing.expectEqual(geometry.Rect{ .y = 25, .w = 100, .h = 40 }, find(&window.core, .{ .id = .named("swatch"), .in = .named("second") }).?);
    try testing.expectEqual(geometry.Rect{ .w = 100, .h = 50 }, find(&window.core, .{ .id = .named("list") }).?);
}

test "printing needs no allocator and fails only when the writer does" {
    const show_right = true;
    var window: TestWindow = try .init(testing.allocator, testing.io, Board, .{ .show_right = &show_right }, .{ .size = .{ .w = 200, .h = 100 } });
    defer window.deinit();
    try window.frame();

    var buffer: [64]u8 = undefined;
    var writer: Writer = .fixed(&buffer);
    try testing.expectError(error.WriteFailed, writer.print("{f}", .{tree(&window.core, .{})}));
}
