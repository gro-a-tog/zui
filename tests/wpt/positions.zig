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

    /// What the difference from the declared number has to stay under. The script
    /// takes a used value from the text that a browser writes of it, and asks
    /// for the same text.
    fn tolerance(quantity: Quantity) f32 {
        return switch (quantity) {
            .expected_padding_top, .expected_padding_bottom, .expected_padding_left, .expected_padding_right => 1.0 / 64.0,
            .expected_margin_top, .expected_margin_bottom, .expected_margin_left, .expected_margin_right => 1.0 / 64.0,
            else => 1,
        };
    }
};

/// What a script reads of an element.
const Value = union(enum) {
    number: f32,
    keyword: []const u8,

    pub fn format(value: Value, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        switch (value) {
            .number => |number| try writer.print("{d}", .{number}),
            .keyword => |keyword| try writer.writeAll(keyword),
        }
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
            switch (actual) {
                .number => |number| if (numberOf(expected)) |wanted| if (@abs(number - wanted) < quantity.tolerance()) continue,
                .keyword => |keyword| if (std.mem.eql(u8, keyword, expected)) continue,
            }
            result.failed += 1;
            const class = std.mem.trim(u8, document.attribute(node, "class") orelse "", &std.ascii.whitespace);
            try result.differences.print(arena, "{s} {f} not {s} of {s}{s}{s}\n", .{ name["data-".len..], actual, expected, document.name(node), if (class.len == 0) "" else ".", class });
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
            kind: enum {
                other,
                inline_box,
                table,
                /// One that columns cut into fragments.
                broken,
            },
        };

        fn valueOf(measure: *Self, node: Document.Index, quantity: Quantity) Error!Value {
            if (quantity == .expected_display) return .{ .keyword = try measure.displayOf(node) };
            return .{ .number = try measure.numberIn(node, quantity) };
        }

        fn numberIn(measure: *Self, node: Document.Index, quantity: Quantity) Error!f32 {
            const box = try measure.boxOf(node) orelse return 0;
            const is_inline = box.kind == .inline_box;
            switch (quantity) {
                .expected_width, .expected_height => {
                    if (box.kind == .broken) return measure.fail("a box in columns");
                    return if (quantity == .expected_width) box.rect.w else box.rect.h;
                },
                .offset_x => return (try measure.offsetOf(node, box)).x,
                .offset_y => return (try measure.offsetOf(node, box)).y,
                .total_x => return (try measure.offsetOf(node, box)).x + if (is_inline) 0 else box.borders.left,
                .total_y => return (try measure.offsetOf(node, box)).y + if (is_inline) 0 else box.borders.top,
                .expected_client_width, .expected_client_height => {
                    const is_width = quantity == .expected_client_width;
                    // The root gives the size of the viewport.
                    if (node == 0) return if (is_width) measure.viewport.w else measure.viewport.h;
                    if (is_inline) return 0;
                    if (box.kind == .broken) return measure.fail("a box in columns");
                    if (box.kind == .table) {
                        const grid = measure.tape.nodes.items(.rect)[measure.plan.tape_nodes[node]];
                        if (grid.w != box.rect.w or grid.h != box.rect.h) return measure.fail("a table with a caption");
                        if (try measure.isCollapsed(node)) return measure.fail("a table of collapsed borders");
                    }
                    if (!is_width) return box.rect.h - box.borders.top - box.borders.bottom;
                    const gutter = try measure.gutterOf(node);
                    return box.rect.w - box.borders.left - box.borders.right - gutter.left - gutter.right;
                },
                .expected_scroll_width, .expected_scroll_height => {
                    const is_body = measure.document.isHtml(node, "body");
                    if (node == 0 or (is_body and measure.document.is_quirks)) return measure.fail("the page");
                    if (is_inline) return 0;
                    const size = try measure.scrollSizeOf(node, box);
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
                .expected_display => unreachable,
                .expected_padding_top => return (try measure.paddingOf(node, box)).top,
                .expected_padding_bottom => return (try measure.paddingOf(node, box)).bottom,
                .expected_padding_left => return (try measure.paddingOf(node, box)).left,
                .expected_padding_right => return (try measure.paddingOf(node, box)).right,
                .expected_margin_top => return (try measure.marginOf(node, box)).top,
                .expected_margin_bottom => return (try measure.marginOf(node, box)).bottom,
                .expected_margin_left => return (try measure.marginOf(node, box)).left,
                .expected_margin_right => return (try measure.marginOf(node, box)).right,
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

        /// The used margins of element `node`, whose box is `box`. An `auto` one is
        /// the room between the box and its containing block, which its place there
        /// tells (CSS 2.2 §10.3.3, §10.3.7).
        fn marginOf(measure: *Self, node: Document.Index, box: Box) Error!Edges {
            const position = zui.position;
            const tape = measure.tape;
            const n = measure.plan.tape_nodes[node];
            if (box.kind != .other or n == 0) return measure.fail("a used margin");
            const rects = tape.nodes.items(.rect);
            const record = position.rareLayoutOf(tape, n);
            const placed = measure.positionOf(n);
            const container = if (placed.isOutOfFlow()) position.containerAround(tape.positionScratch().?, tape, n, placed) orelse 0 else position.boxParent(tape, n);
            const block = if (placed.isOutOfFlow()) block: {
                const boxes = position.containerBoxesOf(tape, n);
                break :block inside(boxes.border, boxes.widths);
            } else inside(rects[container], tape.nodes.items(.layout)[container].padding);
            const is_down = tape.modeOf(container).isVertical();
            const areas = &tape.layout_scratch.?.grid_areas;
            for (areas.areas.items) |*area| if (area.node == n) return measure.fail("a used margin in a grid area");
            const area = areas.sizes.get(tape.nodes.items(.key)[n]);
            var result = position.marginOf(tape, &record, if (area) |size| size[0] else if (is_down) block.h else block.w);

            const margin = record.margin;
            const is_auto_across = margin.left == .auto or margin.right == .auto;
            const is_auto_down = margin.top == .auto or margin.bottom == .auto;
            if (tape.anchors()) |declared| if (declared.find(n)) |entry| if (entry.placed) |at| {
                // The layout puts back a margin that it took from an anchor or a
                // fallback, and keeps the margin box.
                if (is_auto_across or is_auto_down) return measure.fail("an auto margin of an anchored box");
                const own = rects[n];
                return .{
                    .top = own.y - at.outer.y,
                    .right = at.outer.x + at.outer.w - own.x - own.w,
                    .bottom = at.outer.y + at.outer.h - own.y - own.h,
                    .left = own.x - at.outer.x,
                };
            };
            if (!is_auto_across and !is_auto_down) return result;
            var inset: [4]?f32 = @splat(0);
            var rect = rects[n];
            if (placed.isOutOfFlow()) {
                const scratch = tape.positionScratch().?;
                const declared = scratch.records.items[scratch.index.items[n]].inset;
                for ([4]zui.style.Length{ declared.left, declared.right, declared.top, declared.bottom }, &inset, 0..) |length, *side, i| side.* = switch (length) {
                    .fixed => |value| value,
                    .percent => |share| share * if (i < 2) block.w else block.h,
                    else => null,
                };
            } else {
                if (area != null or !position.isBlockContainer(tape, container) or record.float != .none) return measure.fail("an auto margin of an item or a float");
                // Across the lines of its container alone.
                if (is_down) inset[0] = null else inset[2] = null;
                if (tape.positionScratch()) |scratch| if (scratch.records.items.len != 0) {
                    const by = position.insetShiftOf(scratch, tape, n, 1);
                    rect.x -= by.x;
                    rect.y -= by.y;
                };
            }
            if (inset[0] != null and inset[1] != null) {
                if (margin.left == .auto) result.left = rect.x - block.x - inset[0].?;
                if (margin.right == .auto) result.right = block.x + block.w - rect.x - rect.w - inset[1].?;
            }
            if (inset[2] != null and inset[3] != null) {
                if (margin.top == .auto) result.top = rect.y - block.y - inset[2].?;
                if (margin.bottom == .auto) result.bottom = block.y + block.h - rect.y - rect.h - inset[3].?;
            }
            return result;
        }

        /// Whether element `n` of the tape is an item of a flexbox or a grid, which
        /// makes a block of it (css-display-3 §2.7).
        fn isItem(measure: *const Self, n: u32) bool {
            const around = zui.position.rareLayoutOf(measure.tape, zui.position.boxParent(measure.tape, n)).display;
            return n != 0 and (around == .flex or around == .inline_flex);
        }

        /// The keyword of the computed `display` of element `node`, which is a
        /// block's where it is an item (css-display-3 §2.7).
        fn displayOf(measure: *Self, node: Document.Index) Error![]const u8 {
            const n = measure.plan.tape_nodes[node];
            if (n == declare.Plan.no_node or n == 0) return measure.fail("a display");
            const computed = try measure.computedOf(node);
            if (!measure.isItem(n)) return measure.fail("a display of no item");
            return switch (computed.display) {
                .@"inline", .inline_block, .block => "block",
                .flex, .inline_flex => "flex",
                else => measure.fail("a display"),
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
            const computed = try measure.computedOf(node);
            if (measure.plan.isBroken(node) and !measure.isItem(n)) return measure.fail("an inline box around a block");
            switch (computed.display) {
                .none, .contents => return null,
                .table_column, .table_column_group => return measure.fail("a column of a table"),
                else => {},
            }
            const position = zui.position;
            if (measure.tape.columnScratch()) |columns| {
                const fragments = columns.cut.fragmentsOf(n);
                if (fragments.len != 0) {
                    var around = fragments[0].rect;
                    for (fragments[1..]) |fragment| around = zui.scene.hull(around, fragment.rect);
                    return .{ .rect = around, .corner = .{ .x = fragments[0].rect.x, .y = fragments[0].rect.y }, .borders = computed.border_widths, .kind = .broken };
                }
            }
            const rect = measure.tape.nodes.items(.rect)[n];
            var box: Box = .{ .rect = rect, .corner = .{ .x = rect.x, .y = rect.y }, .borders = computed.border_widths, .kind = .other };
            if (computed.display == .table or computed.display == .inline_table) {
                box.kind = .table;
                box.rect = position.tableWrapperOf(measure.tape, n);
                box.corner = .{ .x = box.rect.x, .y = box.rect.y };
            }
            // The lines of a paragraph hold only the place of a box out of flow.
            if (measure.positionOf(n).isOutOfFlow()) return box;
            if (box.kind == .other) {
                const size = measure.sizeInLine(n) orelse measure.sizeOfShares(n);
                box.rect.w = size.w;
                box.rect.h = size.h;
            }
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
                around = zui.scene.hull(so_far, each);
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

        /// The size of element `n` of the tape, with each side that is a plain share
        /// of the box around it as it was before the edges moved to device pixels.
        fn sizeOfShares(measure: *const Self, n: u32) Size {
            const nodes = measure.tape.nodes.slice();
            const rect = nodes.items(.rect)[n];
            const own = nodes.items(.layout)[n];
            var size: Size = .{ .w = rect.w, .h = rect.h };
            if (n == 0 or !std.meta.eql(own.padding, Edges{})) return size;
            const parent = zui.position.boxParent(measure.tape, n);
            const around = nodes.items(.rect)[parent];
            const padding = nodes.items(.layout)[parent].padding;
            const shares = [2]zui.style.Sizing{ own.width, own.height };
            const rooms = [2]f32{ around.w - padding.left - padding.right, around.h - padding.top - padding.bottom };
            for (shares, rooms, [2]*f32{ &size.w, &size.h }) |share, room, side| {
                if (share != .percent) continue;
                const exact = share.percent * room;
                // Another one has a limit, or gave up some of it.
                if (@abs(exact - side.*) < 1) side.* = exact;
            }
            return size;
        }

        /// `offsetLeft` and `offsetTop` of element `node`, whose box is `box`
        /// (cssom-view-1 §dom-htmlelement-offsettop).
        fn offsetOf(measure: *Self, node: Document.Index, box: Box) Error!Point {
            if (measure.document.isHtml(node, "body")) return .{};
            const stuck = measure.stuckBy(node);
            const origin = try measure.offsetOrigin(node);
            return .{ .x = box.corner.x + stuck.x - origin.x, .y = box.corner.y + stuck.y - origin.y };
        }

        /// How far element `node` moves with the sticky elements around it and with
        /// itself, where it is one.
        fn stuckBy(measure: *const Self, node: Document.Index) Point {
            const scratch = measure.tape.positionScratch() orelse return .{};
            if (scratch.stickies.items.len == 0) return .{};
            var at: ?Document.Index = node;
            while (at) |around| : (at = measure.document.parent(around)) {
                const n = measure.plan.tape_nodes[around];
                if (n == declare.Plan.no_node) continue;
                if (scratch.stickyOf(n) != null) return zui.position.movedAround(measure.tape, n, 1);
            }
            return .{};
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
                if (box.kind == .broken) return measure.fail("an element in a box in columns");
                const stuck = measure.stuckBy(at);
                const corner: Point = .{ .x = box.corner.x + stuck.x, .y = box.corner.y + stuck.y };
                const start = box.borders.left + (try measure.gutterOf(at)).left;
                if (start == 0 and box.borders.top == 0) return corner;
                if (try measure.isCollapsed(at)) return measure.fail("an element in a cell of collapsed borders");
                return .{ .x = corner.x + start, .y = corner.y + box.borders.top };
            }
            return .{};
        }

        /// The size of the scrollable overflow area of element `node`, whose box is
        /// `box` (cssom-view-1 §dom-element-scrollwidth).
        fn scrollSizeOf(measure: *Self, node: Document.Index, box: Box) Error!Size {
            if (measure.clipOf(node)) |clip| {
                const gutter = try measure.gutterOf(node);
                return .{ .w = clip.content.w - gutter.left - gutter.right, .h = clip.content.h };
            }
            if (box.kind != .other or measure.tape.columnScratch() != null) return measure.fail("a table or a box in columns");
            // zui measures what a scroll container holds, so a copy of the tape
            // makes one of the element.
            const n = measure.plan.tape_nodes[node];
            const tape = measure.tape;
            const own = tape.clipOf(n);
            const is_scrollable = if (own) |index| !tape.clips.items[index].edge.is_fixed_across and !tape.clips.items[index].edge.isOpen() else false;
            const before = std.sort.lowerBound(Tape.Clip, tape.clips.items, n, orderClip);
            const after = if (own == null) before else before + 1;
            const made: Tape.Clip = .{ .node = n, .key = tape.nodes.items(.key)[n], .parent = none, .scroll = .both };
            const clips = try std.mem.concat(measure.arena, Tape.Clip, &.{ tape.clips.items[0..before], &.{made}, tape.clips.items[after..] });
            var copy = tape.*;
            copy.clips = .fromOwnedSlice(clips);
            const inner = zui.position.paddingBoxOf(tape, n);
            if (is_scrollable) return zui.scene.scrollable_overflow.contentOf(&copy, @intCast(before), inner, 1);
            // No scroll position leaves out what ends before the corner of a box
            // that has none.
            const past: Rect = .{ .x = inner.x - far, .y = inner.y - far, .w = inner.w + far, .h = inner.h + far };
            const reach = zui.scene.scrollable_overflow.contentOf(&copy, @intCast(before), past, 1);
            const size: Size = .{ .w = reach.w - far, .h = reach.h - far };
            // Only a scroll container has its padding after what it holds
            // (css-overflow-3 §scrollable).
            const padding = tape.nodes.items(.layout)[n].padding;
            if ((size.w > inner.w and padding.right > box.borders.right) or (size.h > inner.h and padding.bottom > box.borders.bottom)) return measure.fail("a box with a padding that does not scroll");
            return size;
        }
    };
}

/// Farther than any box of a page lies before the corner of another.
const far = 16384;

/// What `Tape.Clip.parent` is for a clip in no other.
const none = std.math.maxInt(u32);

fn orderClip(node: u32, clip: Tape.Clip) std.math.Order {
    return std.math.order(node, clip.node);
}

/// `rect` less `edges`, never smaller than nothing.
fn inside(rect: Rect, edges: Edges) Rect {
    return .{ .x = rect.x + edges.left, .y = rect.y + edges.top, .w = @max(rect.w - edges.left - edges.right, 0), .h = @max(rect.h - edges.top - edges.bottom, 0) };
}

const testing = std.testing;
const html = @import("html.zig");
const run = @import("run.zig");

const Backend = struct {
    pub const Renderer = zui.software.Renderer;
    pub const Text = zui.testing.Backend.Text;
};

fn load(gpa: Allocator, path: []const u8, bytes: []const u8, why: *[]const u8) run.LoadError!Document {
    _ = path;
    _ = why;
    return html.parse(gpa, bytes);
}

/// What a test of positions with `body`, which checks each `.a`, gives.
fn outcomeOf(comptime body: []const u8) !run.Outcome {
    const page = "<!DOCTYPE html><script src=/resources/testharness.js></script><script src=/resources/testharnessreport.js></script><script src=/resources/check-layout-th.js></script><body style='margin: 0' onload=\"checkLayout('.a')\">" ++ body;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "test.html", .data = page });
    var renderer: run.Renderer(Backend) = try .init(testing.allocator, testing.io, tmp.dir, load, .{});
    defer renderer.deinit();
    return renderer.runTest("test.html", null);
}

test "the used margins, the scroll sizes and the places of a page are what a script reads of them (cssom-1 §resolved-values, cssom-view-1 §6)" {
    inline for ([_][]const u8{
        // An `auto` margin is the room it takes, and a share is of the lines of
        // the containing block, which run down in the second.
        "<div style='width: 100px'><p class=a style='width: 40px; margin: 10% auto' data-expected-margin-left=30 data-expected-margin-right=30 data-expected-margin-top=10></p></div>",
        "<div style='writing-mode: vertical-rl; width: 100px; height: 200px'><p class=a style='writing-mode: horizontal-tb; width: 40px; height: 10px; margin: 10%' data-expected-margin-left=20 data-expected-margin-top=20></p></div>",
        // The containing block of an item is its area.
        "<div style='display: grid; grid-template-columns: 100px 300px'><p></p><p class=a style='margin: 10%' data-expected-margin-left=30 data-expected-margin-bottom=30></p></div>",
        "<div style='position: relative; width: 100px; height: 100px; border: 5px solid'><p class=a style='position: absolute; inset: 10px; width: 100px; height: 100px; margin: auto' data-expected-margin-left=0 data-expected-margin-right=-20 data-expected-margin-top=-10 data-expected-margin-bottom=-10></p></div>",
        // The page keeps what it scrolls to for a box that does not scroll, past
        // the edges alone that the overflow leaves by.
        "<div class=a style='width: 100px; height: 50px; border: 1px solid; position: relative' data-expected-scroll-width=100 data-expected-scroll-height=80><p style='position: absolute; left: -50px; top: 0; margin: 0; width: 10px; height: 80px'></p></div>",
        "<div class=a style='width: 100px; height: 50px; overflow: hidden; padding-right: 5px' data-expected-scroll-width=125 data-expected-scroll-height=50><p style='margin: 0; width: 120px; height: 10px'></p></div>",
        // An element sticks where its insets hold it in the port.
        "<div style='overflow: auto; height: 100px; position: relative'><div style='height: 150px'></div><p class=a style='position: sticky; bottom: 0; margin: 0; height: 10px' data-offset-y=90><b data-offset-y=0 style='display: block; height: 5px'></b></p></div>",
        "<div style='display: flex'><span class=a style='border: 1px solid' data-expected-display=block data-expected-width=42><p style='margin: 0; width: 40px; height: 10px'></p></span></div>",
        "<table class=a style='width: 60px; height: 40px; border: 5px solid; box-sizing: border-box' data-expected-client-width=50 data-expected-client-height=30><td></table>",
    }) |body| {
        const outcome = try outcomeOf(body);
        defer outcome.deinit(testing.allocator);
        errdefer std.debug.print("{s}: {any}\n", .{ body, outcome });
        try testing.expectEqual(.pass, std.meta.activeTag(outcome));
    }
}

test "a used margin has to be the number that the page declares, and a place may be off by less than a pixel" {
    const outcome = try outcomeOf("<div style='width: 100px'><p class=a style='margin: 0 10.25px' data-expected-margin-left=10 data-offset-x=10></p></div>");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.misplaced, std.meta.activeTag(outcome));
    try testing.expectEqualStrings("expected-margin-left 10.25 not 10 of p.a\n", outcome.misplaced.differences);
}
