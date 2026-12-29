//! Compares where zui put the elements of a page with the numbers that their
//! `data-*` attributes declare, as `resources/check-layout-th.js` of
//! web-platform-tests does for a test of positions. What a script reads of an
//! element, such as `offsetLeft`, comes from zui's layout by the rules of
//! cssom-view-1. A number that zui's layout does not give is a gap, and a
//! page with one never passes.

const std = @import("std");
const Allocator = std.mem.Allocator;
const zui = @import("zui");
const Rect = zui.geometry.Rect;
const Point = zui.geometry.Point;
const Size = zui.geometry.Size;
const Edges = zui.geometry.Edges;
const Tape = zui.Tape;
const Document = @import("Document.zig");
const declare = @import("declare.zig");
const shadow = @import("shadow.zig");
const Selector = @import("query.zig").Selector;

/// What the comparisons of a page gave, at each time its scripts asked.
pub const Compared = struct {
    /// How many numbers were compared.
    count: usize = 0,
    /// How many of them did not hold.
    failed: usize = 0,
    /// Each of them in words, one a line.
    differences: std.ArrayList(u8) = .empty,
    /// The first thing that was not compared, and why, or null when all was.
    gap: ?[]const u8 = null,
    /// Each number that a page of the test held, by the node of its scripts
    /// that declares it, with the attribute's name and whether a selector ever
    /// picked it.
    held: std.array_hash_map.Auto(struct { Document.Index, Quantity }, struct { name: []const u8, was_asked: bool }) = .empty,

    /// Notes a number that no selector has picked as a gap, once every
    /// comparison is made.
    pub fn finish(compared: *Compared, arena: Allocator) Allocator.Error!void {
        if (compared.gap != null) return;
        for (compared.held.values()) |number| if (!number.was_asked) {
            compared.gap = try arena.print("{s} that no selector picks", .{number.name});
            return;
        };
    }
};

/// The numbers that an element may declare, by the name of the attribute
/// after `data-`. Some of them name what `Measure` has no answer for.
const Quantity = enum {
    expected_width,
    expected_height,
    offset_x,
    offset_y,
    expected_client_width,
    expected_client_height,
    expected_scroll_width,
    expected_scroll_height,
    expected_bounding_client_rect_width,
    expected_bounding_client_rect_height,
    total_x,
    total_y,
    expected_display,
    expected_padding_top,
    expected_padding_bottom,
    expected_padding_left,
    expected_padding_right,
    expected_margin_top,
    expected_margin_bottom,
    expected_margin_left,
    expected_margin_right,

    /// The quantity that attribute `name` declares, or null for one that
    /// declares none, and `error.Unknown` for a name that starts with
    /// `data-` and that the script refuses.
    fn of(name: []const u8) error{Unknown}!?Quantity {
        const prefix = "data-";
        if (!std.mem.startsWith(u8, name, prefix)) return null;
        const rest = name[prefix.len..];
        if (std.mem.startsWith(u8, rest, "test") or std.mem.eql(u8, rest, "anchor-polyfill")) return null;
        var buffer: [64]u8 = undefined;
        if (rest.len > buffer.len or std.mem.findScalar(u8, rest, '_') != null) return error.Unknown;
        const field = buffer[0..rest.len];
        @memcpy(field, rest);
        std.mem.replaceScalar(u8, field, '-', '_');
        return std.meta.stringToEnum(Quantity, field) orelse error.Unknown;
    }
};

/// Compares what the elements that the selectors of the page of `plan` pick
/// declare with the last layout of `core`, and adds it to `result`, which lives
/// in `arena`.
pub fn compare(arena: Allocator, result: *Compared, plan: *const declare.Plan, core: anytype, viewport: Size) Allocator.Error!void {
    const document = &plan.page.document;
    var measure: Measure(@TypeOf(core)) = .{ .arena = arena, .plan = plan, .core = core, .document = document, .tape = &core.views.items(.tape)[0], .viewport = viewport };
    const is_compared = try arena.alloc(bool, document.len());
    @memset(is_compared, false);
    for (plan.page.selectors) |source| {
        const selector = Selector.parse(arena, source) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Unread => {
                result.gap = try arena.print("selector {s}", .{source});
                return;
            },
        };
        var node: Document.Index = 0;
        while (node < document.len()) : (node += 1) {
            if (document.kind(node) != .element) continue;
            // What a template holds is not in the page (HTML §4.12.3).
            if (document.isHtml(node, "template")) {
                node = document.end(node) - 1;
                continue;
            }
            if (!selector.matches(document, node)) continue;
            // The script compares the parent and the whole subtree.
            if (document.parent(node)) |parent| is_compared[parent] = true;
            @memset(is_compared[node..document.end(node)], true);
        }
    }
    for (is_compared, 0..) |is_asked, i| {
        const node: Document.Index = @intCast(i);
        if (document.kind(node) != .element) continue;
        if (document.attribute(node, shadow.host_attribute) != null) result.gap = result.gap orelse "shadow tree";
        for (document.attributesOf(node)) |attribute| {
            const name = attribute.name.of(document.bytes);
            const declared = Quantity.of(name) catch {
                if (is_asked) result.gap = result.gap orelse try arena.dupe(u8, name);
                continue;
            };
            const quantity = declared orelse continue;
            const expected = attribute.value.of(document.bytes);
            if (expected.len == 0) continue;
            const held = try result.held.getOrPutValue(arena, .{ document.origin(node) orelse node, quantity }, .{ .name = name, .was_asked = false });
            if (!is_asked) continue;
            held.value_ptr.was_asked = true;
            const actual = measure.valueOf(node, quantity) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Unmeasured => {
                    result.gap = result.gap orelse try arena.print("{s} of {s}", .{ name, measure.why });
                    continue;
                },
            };
            result.count += 1;
            // The script lets a length differ by less than one pixel.
            if (numberOf(expected)) |number| if (@abs(actual - number) < 1) continue;
            result.failed += 1;
            const class = std.mem.trim(u8, document.attribute(node, "class") orelse "", &std.ascii.whitespace);
            try result.differences.print(arena, "{s} {d} not {s} of {s}{s}{s}\n", .{ name["data-".len..], actual, expected, document.name(node), if (class.len == 0) "" else ".", class });
        }
    }
}

/// The number that JavaScript makes of `text`, or null where it makes none.
fn numberOf(text: []const u8) ?f32 {
    const trimmed = std.mem.trim(u8, text, &std.ascii.whitespace);
    if (std.mem.findNone(u8, trimmed, "+-.0123456789") != null) return null;
    return std.fmt.parseFloat(f32, trimmed) catch null;
}

/// What scripts read of the elements of one page.
fn Measure(comptime Core: type) type {
    return struct {
        const Self = @This();

        arena: Allocator,
        plan: *const declare.Plan,
        core: Core,
        document: *const Document,
        tape: *const Tape,
        viewport: Size,
        /// What the last `error.Unmeasured` was about.
        why: []const u8 = "",

        const Error = Allocator.Error || error{Unmeasured};

        /// The box of an element.
        const Box = struct {
            /// The border box: of an inline box, the one around its
            /// fragments, and of a table, the one around its captions too.
            rect: Rect,
            /// The corner of its first fragment.
            corner: Point,
            borders: Edges,
            kind: enum { other, inline_box, table },
        };

        fn valueOf(measure: *Self, node: Document.Index, quantity: Quantity) Error!f32 {
            const box = try measure.boxOf(node) orelse return 0;
            const is_inline = box.kind == .inline_box;
            switch (quantity) {
                .expected_width => return box.rect.w,
                .expected_height => return box.rect.h,
                .offset_x => return (try measure.offsetOf(node, box)).x,
                .offset_y => return (try measure.offsetOf(node, box)).y,
                .total_x => return (try measure.offsetOf(node, box)).x + if (is_inline) 0 else box.borders.left,
                .total_y => return (try measure.offsetOf(node, box)).y + if (is_inline) 0 else box.borders.top,
                .expected_client_width, .expected_client_height => {
                    const is_width = quantity == .expected_client_width;
                    // The root gives the size of the viewport.
                    if (node == 0) return if (is_width) measure.viewport.w else measure.viewport.h;
                    if (is_inline) return 0;
                    if (box.kind == .table) return measure.fail("a table");
                    if (!is_width) return box.rect.h - box.borders.top - box.borders.bottom;
                    const gutter = try measure.gutterOf(node);
                    return box.rect.w - box.borders.left - box.borders.right - gutter.left - gutter.right;
                },
                .expected_scroll_width, .expected_scroll_height => {
                    if (node == 0 or measure.document.isHtml(node, "body")) return measure.fail("the page");
                    const size = try measure.scrollSizeOf(node);
                    return if (quantity == .expected_scroll_width) size.w else size.h;
                },
                .expected_bounding_client_rect_width, .expected_bounding_client_rect_height => {
                    var at: ?Document.Index = node;
                    while (at) |around| : (at = measure.document.parent(around)) {
                        const n = measure.plan.tape_nodes[around];
                        if (measure.tape.transformOf(n) != null) return measure.fail("an element in a transform");
                    }
                    return if (quantity == .expected_bounding_client_rect_width) box.rect.w else box.rect.h;
                },
                .expected_display => return measure.fail("a display"),
                .expected_padding_top => return (try measure.paddingOf(node, box)).top,
                .expected_padding_bottom => return (try measure.paddingOf(node, box)).bottom,
                .expected_padding_left => return (try measure.paddingOf(node, box)).left,
                .expected_padding_right => return (try measure.paddingOf(node, box)).right,
                .expected_margin_top, .expected_margin_bottom, .expected_margin_left, .expected_margin_right => return measure.fail("a used margin"),
            }
        }

        fn fail(measure: *Self, why: []const u8) error{Unmeasured} {
            measure.why = why;
            return error.Unmeasured;
        }

        fn computedOf(measure: *Self, node: Document.Index) Allocator.Error!zui.css.cascade.Style {
            return zui.inspect.origins.computedOf(measure.arena, measure.core, .{ .view = 0, .node = measure.plan.tape_nodes[node] });
        }

        /// How element `n` of the tape is placed, by the last layout.
        fn positionOf(measure: *const Self, n: u32) zui.style.Position {
            const scratch = measure.tape.positionScratch() orelse return .static;
            return if (scratch.records.items.len == 0) .static else scratch.positionOf(n);
        }

        /// Whether the borders of element `node`, a table or a part of one, are
        /// collapsed.
        fn isCollapsed(measure: *Self, node: Document.Index) Allocator.Error!bool {
            var at: ?Document.Index = node;
            while (at) |around| : (at = measure.document.parent(around)) {
                const computed = try measure.computedOf(around);
                const table = computed.table orelse continue;
                if (table.border_collapse) |collapse| return collapse == .collapse;
            }
            return false;
        }

        /// The room that `scrollbar-gutter` keeps for a scrollbar at the left
        /// and the right of element `node`, between its borders and its padding
        /// (css-overflow-4 §3.1). zui's bars take no other room, and its layout
        /// counts this one as padding, so only the sheet tells of it.
        fn gutterOf(measure: *Self, node: Document.Index) Error!Edges {
            if (measure.clipOf(node) == null) return .{};
            const element: zui.css.tree.Element = .{ .view = 0, .node = measure.plan.tape_nodes[node] };
            const found = try zui.inspect.origins.explainProperty(measure.arena, measure.core, element, .scrollbar_gutter, .{}) orelse return .{};
            const sheet = &measure.core.styles.?.rules.sheet;
            const value = switch (found.origin) {
                .sheet => |applied| sheet.rangeText(sheet.declarations[applied.declaration].value),
                else => return measure.fail("a box with a scrollbar gutter"),
            };
            if (std.mem.eql(u8, value, "auto")) return .{};
            const computed = try measure.computedOf(node);
            const room = zui.scrollbar.gutterOf(computed.rare(.scrollbars).scrollbar_width);
            if (std.mem.eql(u8, value, "stable")) return .{ .right = room };
            if (std.mem.eql(u8, value, "stable both-edges")) return .{ .left = room, .right = room };
            return measure.fail("a box with a scrollbar gutter");
        }

        /// The used padding of element `node`, whose box is `box`. Layout keeps
        /// it in one sum with the borders and the gutter.
        fn paddingOf(measure: *Self, node: Document.Index, box: Box) Error!Edges {
            const computed = try measure.computedOf(node);
            // `align-content` moves the lines of a text by its padding.
            if (box.kind != .other or computed.align_content != .stretch) return measure.fail("a used padding");
            const gutter = try measure.gutterOf(node);
            const sum = measure.tape.nodes.items(.layout)[measure.plan.tape_nodes[node]].padding;
            return .{
                .top = sum.top - box.borders.top,
                .right = sum.right - box.borders.right - gutter.right,
                .bottom = sum.bottom - box.borders.bottom,
                .left = sum.left - box.borders.left - gutter.left,
            };
        }

        /// The clip of element `node`, a scroll container, or null for any
        /// other element.
        fn clipOf(measure: *const Self, node: Document.Index) ?*const Tape.Clip {
            const n = measure.plan.tape_nodes[node];
            for (measure.tape.clips.items) |*clip| {
                if (clip.node == n and clip.scroll != .none) return clip;
            }
            return null;
        }

        /// The box of element `node`, or null when it has none.
        fn boxOf(measure: *Self, node: Document.Index) Error!?Box {
            const n = measure.plan.tape_nodes[node];
            // The walk declares nothing inside an element that shows nothing.
            if (n == declare.Plan.no_node) return null;
            if (measure.plan.isBroken(node)) return measure.fail("an inline box around a block");
            const computed = try measure.computedOf(node);
            switch (computed.display) {
                .none, .contents => return null,
                .table_column, .table_column_group => return measure.fail("a column of a table"),
                else => {},
            }
            if (measure.tape.columnScratch()) |columns| if (columns.cut.fragmentsOf(n).len != 0) return measure.fail("a box in columns");
            const position = zui.position;
            const rect = measure.tape.nodes.items(.rect)[n];
            var box: Box = .{ .rect = rect, .corner = .{ .x = rect.x, .y = rect.y }, .borders = computed.border_widths, .kind = .other };
            if (computed.display == .table or computed.display == .inline_table) {
                box.kind = .table;
                box.rect = position.tableWrapperOf(measure.tape, n);
                box.corner = .{ .x = box.rect.x, .y = box.rect.y };
            }
            // The lines of a paragraph hold only the place of a box out of flow.
            if (measure.positionOf(n).isOutOfFlow()) return box;
            if (box.kind == .other) if (measure.sizeInLine(n)) |size| {
                box.rect.w = size.w;
                box.rect.h = size.h;
            };
            const paragraphs = measure.tape.paragraphScratch() orelse return box;
            const fragments = paragraphs.fragmentsOf(measure.tape, n) orelse return box;
            if (measure.tape.columnScratch() != null) return measure.fail("an inline box in columns");
            box.kind = .inline_box;
            const origin = position.lineOrigin(measure.tape, fragments.paragraph, fragments.inset, n);
            var around: ?Rect = null;
            for (fragments.all) |fragment| {
                if (fragment.box != fragments.box) continue;
                const each = @TypeOf(fragments).rectOf(fragment, origin, fragments.at, 1);
                const so_far = around orelse {
                    around = each;
                    box.corner = .{ .x = each.x, .y = each.y };
                    continue;
                };
                const x = @min(so_far.x, each.x);
                const y = @min(so_far.y, each.y);
                around = .{ .x = x, .y = y, .w = @max(so_far.x + so_far.w, each.x + each.w) - x, .h = @max(so_far.y + so_far.h, each.y + each.h) - y };
            }
            box.rect = around orelse return measure.fail("an inline box on no line");
            return box;
        }

        /// The size of element `n` of the tape, an atomic inline, before its
        /// edges moved to device pixels, or null for any other element.
        /// `offsetHeight` rounds the size and not the two edges, so one of 7.5
        /// pixels is 8 high wherever it stands.
        fn sizeInLine(measure: *const Self, n: u32) ?Size {
            const paragraphs = measure.tape.paragraphScratch() orelse return null;
            for (paragraphs.declared.items, 0..) |declared, p| {
                if (declared.node >= n) return null;
                if (n >= measure.tape.nodes.items(.end)[declared.node]) continue;
                const offset = n - declared.node;
                const kept = &paragraphs.kept.items[p];
                if (std.mem.findScalar(u32, kept.atomics.items, offset) == null or offset > kept.float_rects.items.len) continue;
                const rect = kept.float_rects.items[offset - 1];
                return .{ .w = rect.w, .h = rect.h };
            }
            return null;
        }

        /// `offsetLeft` and `offsetTop` of element `node`, whose box is `box`
        /// (cssom-view-1 §dom-htmlelement-offsettop).
        fn offsetOf(measure: *Self, node: Document.Index, box: Box) Error!Point {
            if (measure.document.isHtml(node, "body")) return .{};
            var at: ?Document.Index = node;
            while (at) |around| : (at = measure.document.parent(around)) {
                const n = measure.plan.tape_nodes[around];
                if (measure.positionOf(n) == .sticky) return measure.fail("an element in a sticky one");
            }
            const origin = try measure.offsetOrigin(node);
            return .{ .x = box.corner.x - origin.x, .y = box.corner.y - origin.y };
        }

        /// The point that the offsets of element `node` count from: the
        /// padding edge of its `offsetParent`, or the corner of the page where
        /// it has none. Browsers take that corner for a `static` body too.
        fn offsetOrigin(measure: *Self, node: Document.Index) Error!Point {
            const document = measure.document;
            const tape = measure.tape;
            const own = measure.positionOf(measure.plan.tape_nodes[node]);
            var parent = document.parent(node);
            while (parent) |at| : (parent = document.parent(at)) {
                const n = measure.plan.tape_nodes[at];
                const box = try measure.boxOf(at) orelse continue;
                const is_container = zui.position.isTransformContainer(tape, n);
                if (own == .fixed and !is_container) continue;
                const is_positioned = is_container or measure.positionOf(n) != .static;
                if (!is_positioned) {
                    if (document.isHtml(at, "body")) return .{};
                    const is_table_part = document.isHtml(at, "td") or document.isHtml(at, "th") or document.isHtml(at, "table");
                    if (own != .static or !is_table_part) continue;
                }
                const start = box.borders.left + (try measure.gutterOf(at)).left;
                if (start == 0 and box.borders.top == 0) return box.corner;
                if (try measure.isCollapsed(at)) return measure.fail("an element in a cell of collapsed borders");
                return .{ .x = box.corner.x + start, .y = box.corner.y + box.borders.top };
            }
            return .{};
        }

        /// The size of the scrollable overflow area of element `node`
        /// (cssom-view-1 §dom-element-scrollwidth).
        fn scrollSizeOf(measure: *Self, node: Document.Index) Error!Size {
            const clip = measure.clipOf(node) orelse return measure.fail("a box that does not scroll");
            const gutter = try measure.gutterOf(node);
            return .{ .w = clip.content.w - gutter.left - gutter.right, .h = clip.content.h };
        }
    };
}
