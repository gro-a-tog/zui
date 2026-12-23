//! How a page's document becomes zui's elements, one for each element of
//! the document, with paragraphs placed as CSS 2.2 section 9.2.1.1 makes
//! anonymous block boxes. `Plan` guesses each element's display from its
//! tag and `style` attribute, and `run.zig` declares the page again until
//! the cascade agrees. The report lists where the walk departs from CSS.

const std = @import("std");
const Allocator = std.mem.Allocator;
const zui = @import("zui");
const style = zui.style;
const Tape = zui.Tape;
const Document = @import("Document.zig");
const Page = @import("Page.zig");

const ComputedDisplay = @FieldType(zui.css.cascade.Style, "display");

/// How the walk treats an element: what it is to its parent, how its
/// children lay out, and whether it is out of flow.
pub const Display = struct {
    outer: Outer,
    inner: Inner = .flow,
    is_out_of_flow: bool = false,
    /// Whether it is positioned in flow: `relative` or `sticky`.
    is_offset: bool = false,
    /// Whether it is a part of a table, which CSS makes a table around where
    /// none holds it: an inline table in an inline box (CSS 2.2 §17.2.1).
    is_part: bool = false,

    pub const Outer = enum {
        /// No box: the element is declared, and its children are not.
        none,
        /// An inline box, whose children go on its paragraph's lines.
        inline_box,
        /// An atomic inline, laid out as a block on a line.
        atomic,
        /// A block-level box.
        block,
        /// No box of its own, its children its parent's.
        contents,
    };

    pub const Inner = enum {
        /// Its children are blocks and paragraphs.
        flow,
        /// Its children are items: a flex or grid container's.
        direct,
        /// Its children are boxes of a table: parts of one, and other boxes
        /// around which the table makes cells.
        tabular,
    };

    pub fn of(display: ComputedDisplay, float: style.Float, position: style.Position) Display {
        const is_out_of_flow = float != .none or position == .absolute or position == .fixed;
        const of_display: Display = switch (display) {
            .none => .{ .outer = .none },
            // It has no box to float or to place.
            .contents => .{ .outer = .contents },
            .@"inline" => .{ .outer = .inline_box, .is_out_of_flow = is_out_of_flow },
            .inline_block => .{ .outer = .atomic, .is_out_of_flow = is_out_of_flow },
            .inline_flex, .inline_grid, .webkit_inline_box => .{ .outer = .atomic, .inner = .direct, .is_out_of_flow = is_out_of_flow },
            .inline_table => .{ .outer = .atomic, .inner = .tabular, .is_out_of_flow = is_out_of_flow },
            .block, .flow_root, .list_item => .{ .outer = .block, .is_out_of_flow = is_out_of_flow },
            .flex, .grid, .webkit_box => .{ .outer = .block, .inner = .direct, .is_out_of_flow = is_out_of_flow },
            .table => .{ .outer = .block, .inner = .tabular, .is_out_of_flow = is_out_of_flow },
            .table_cell, .table_caption => .{ .outer = .block, .is_out_of_flow = is_out_of_flow, .is_part = !is_out_of_flow },
            .table_row_group, .table_header_group, .table_footer_group, .table_row, .table_column_group, .table_column => .{ .outer = .block, .inner = .tabular, .is_out_of_flow = is_out_of_flow, .is_part = !is_out_of_flow },
        };
        var result = of_display;
        result.is_offset = result.outer != .none and (position == .relative or position == .sticky);
        return result;
    }

    fn eql(a: Display, b: Display) bool {
        return a.outer == b.outer and a.inner == b.inner and a.is_out_of_flow == b.is_out_of_flow and a.is_part == b.is_part;
    }
};

/// What the user agent sheet displays each HTML element as, which `Plan`
/// guesses before the cascade says.
const tag_displays = std.StaticStringMap(ComputedDisplay).initComptime(.{
    .{ "html", .block },                  .{ "body", .block },               .{ "head", .none },
    .{ "style", .none },                  .{ "script", .none },              .{ "title", .none },
    .{ "meta", .none },                   .{ "link", .none },                .{ "base", .none },
    .{ "template", .none },               .{ "noscript", .none },            .{ "address", .block },
    .{ "blockquote", .block },            .{ "center", .block },             .{ "div", .block },
    .{ "figure", .block },                .{ "figcaption", .block },         .{ "footer", .block },
    .{ "form", .block },                  .{ "header", .block },             .{ "hr", .block },
    .{ "main", .block },                  .{ "p", .block },                  .{ "pre", .block },
    .{ "listing", .block },               .{ "plaintext", .block },          .{ "xmp", .block },
    .{ "article", .block },               .{ "aside", .block },              .{ "h1", .block },
    .{ "h2", .block },                    .{ "h3", .block },                 .{ "h4", .block },
    .{ "h5", .block },                    .{ "h6", .block },                 .{ "hgroup", .block },
    .{ "nav", .block },                   .{ "section", .block },            .{ "dir", .block },
    .{ "dd", .block },                    .{ "dl", .block },                 .{ "dt", .block },
    .{ "menu", .block },                  .{ "ol", .block },                 .{ "ul", .block },
    .{ "li", .list_item },                .{ "table", .table },              .{ "caption", .table_caption },
    .{ "colgroup", .table_column_group }, .{ "col", .table_column },         .{ "thead", .table_header_group },
    .{ "tbody", .table_row_group },       .{ "tfoot", .table_footer_group }, .{ "tr", .table_row },
    .{ "td", .table_cell },               .{ "th", .table_cell },            .{ "details", .block },
    .{ "summary", .list_item },           .{ "search", .block },
});

/// The elements of a page as zui declares them, and what the walk takes
/// each to display as.
pub const Plan = struct {
    page: *const Page,
    /// Each node's box, with what selectors read; a text's is unused.
    boxes: []style.Box,
    displays: []Display,
    /// The tape node each element had in the last render, or `no_node`.
    tape_nodes: []u32,
    /// Whether the cascade has said what each element displays as. Until
    /// then its display is a guess, and the walk breaks no inline box on
    /// a guess, since it declares a broken one as `contents` over its
    /// sheet, after which the cascade can say nothing else of it.
    is_known: []bool,
    /// Whether the viewport has taken the `overflow` of the root or the body,
    /// if one gives it any.
    is_viewport_known: bool = false,

    pub const no_node = std.math.maxInt(u32);

    /// Builds the boxes of `page`'s elements in `arena`, which holds them
    /// as long as the plan.
    pub fn init(arena: Allocator, page: *const Page) Allocator.Error!Plan {
        const document = &page.document;
        const n = document.len();
        const boxes = try arena.alloc(style.Box, n);
        const displays = try arena.alloc(Display, n);
        const tape_nodes = try arena.alloc(u32, n);
        @memset(tape_nodes, no_node);
        const is_known = try arena.alloc(bool, n);
        @memset(is_known, false);
        for (boxes, displays, 0..) |*box, *display, i| {
            const node: Document.Index = @intCast(i);
            box.* = .{};
            display.* = .{ .outer = .inline_box };
            if (document.kind(node) != .element) continue;
            box.* = try boxOf(arena, document, node);
            display.* = guess(document, node);
        }
        // CSS gives the root the viewport's width less its margins (CSS 2.2
        // §10.3.3), and no value of a sheet fills the window, so the root
        // declares it over a sheet's width.
        boxes[0].width = .fill;
        return .{ .page = page, .boxes = boxes, .displays = displays, .tape_nodes = tape_nodes, .is_known = is_known };
    }

    /// Reads what the cascade of `core`'s last frame computed for each
    /// element the view declared, and returns whether any displays as
    /// something other than the plan took it for, in which case the plan
    /// now holds what it computed and the page must be declared again.
    pub fn update(plan: *Plan, arena: Allocator, core: anytype) Allocator.Error!bool {
        var is_changed = false;
        for (plan.tape_nodes, plan.displays, 0..) |tape_node, *display, i| {
            if (tape_node == no_node) continue;
            if (plan.page.document.kind(@intCast(i)) != .element) continue;
            const computed = try zui.inspect.origins.computedOf(arena, core, .{ .view = 0, .node = tape_node });
            const position: style.Position = if (computed.placement) |placement| placement.position else .static;
            const now: Display = .of(computed.display, computed.float, position);
            // A box that turns out to be positioned in flow is declared
            // again only where that changes how: the pass below says so.
            if (!now.eql(display.*)) is_changed = true;
            display.* = now;
        }
        // An inline box that holds a block was declared as a box, and is
        // declared again as none now that the cascade has said it is one
        // and whether it is positioned.
        for (plan.tape_nodes, plan.is_known, 0..) |tape_node, *is_known, i| {
            if (tape_node == no_node or is_known.*) continue;
            const node: Document.Index = @intCast(i);
            if (plan.page.document.kind(node) != .element) continue;
            is_known.* = true;
            if (plan.isBroken(node)) is_changed = true;
        }
        if (!plan.is_viewport_known) {
            plan.is_viewport_known = true;
            if (try plan.overflowSource(arena, core)) |node| {
                plan.boxes[node] = plan.boxes[node].with(.{ .clip = false, .scroll = .none });
                is_changed = true;
            }
        }
        return is_changed;
    }

    /// The element whose `overflow` applies to the viewport and not to the
    /// element, by what the cascade of `core`'s last frame computed: the
    /// root, or the body of an HTML page whose root is `visible`, or null
    /// when both are (css-overflow-3 §overflow-propagation). The window cuts
    /// what the viewport would.
    fn overflowSource(plan: *const Plan, arena: Allocator, core: anytype) Allocator.Error!?Document.Index {
        const document = &plan.page.document;
        if (try plan.isClipping(arena, core, 0)) return 0;
        if (!document.isHtml(0, "html")) return null;
        var children = document.children(0);
        while (children.next()) |child| {
            if (document.kind(child) != .element or !document.isHtml(child, "body")) continue;
            // Containment of either keeps the overflow of the body its own
            // (css-contain-2 §contain-property).
            for ([_]Document.Index{ 0, child }) |node| {
                if (document.attribute(node, "style")) |declarations| if (setsContain(declarations)) return null;
            }
            if (containsRoots(plan.page.sheet)) return null;
            return if (try plan.isClipping(arena, core, child)) child else null;
        }
        return null;
    }

    /// Whether a rule of `sheet` whose selector names the root or the body
    /// gives it containment. Read from the source, since zui computes no
    /// containment but that of size.
    fn containsRoots(sheet: []const u8) bool {
        var at: usize = 0;
        while (std.mem.findScalarPos(u8, sheet, at, '{')) |open| {
            const close = std.mem.findAnyPos(u8, sheet, open + 1, "{}") orelse sheet.len;
            const start = if (std.mem.findLastAny(u8, sheet[0..open], "{}")) |i| i + 1 else 0;
            at = open + 1;
            if (!setsContain(sheet[open + 1 .. close])) continue;
            var names = std.mem.tokenizeAny(u8, sheet[start..open], " \t\n\r\x0c,>+~*/");
            while (names.next()) |name| {
                for ([_][]const u8{ "html", ":root", "body" }) |root| if (std.ascii.eqlIgnoreCase(name, root)) return true;
            }
        }
        return false;
    }

    /// Whether `declarations` sets `contain` to anything but `none`.
    fn setsContain(declarations: []const u8) bool {
        var it = std.mem.splitScalar(u8, declarations, ';');
        while (it.next()) |declaration| {
            const colon = std.mem.findScalar(u8, declaration, ':') orelse continue;
            if (!std.ascii.eqlIgnoreCase(std.mem.trim(u8, declaration[0..colon], " \t\n\r"), "contain")) continue;
            if (!std.ascii.eqlIgnoreCase(std.mem.trim(u8, declaration[colon + 1 ..], " \t\n\r"), "none")) return true;
        }
        return false;
    }

    /// Whether the cascade computed an `overflow` past `visible` for `node`.
    fn isClipping(plan: *const Plan, arena: Allocator, core: anytype, node: Document.Index) Allocator.Error!bool {
        if (plan.tape_nodes[node] == no_node) return false;
        const computed = try zui.inspect.origins.computedOf(arena, core, .{ .view = 0, .node = plan.tape_nodes[node] });
        return computed.overflow_x != .visible or computed.overflow_y != .visible;
    }

    /// Whether `node` is an inline box in flow, or an element of `display:
    /// contents`, that holds a block, by what the cascade said. A positioned
    /// one is not: it stays the containing block of the blocks inside it,
    /// which its offset moves too (CSS 2.2 §9.2.1.1).
    fn isBroken(plan: *const Plan, node: Document.Index) bool {
        const display = plan.displays[node];
        if (!plan.is_known[node] or display.is_out_of_flow or display.is_offset) return false;
        return (display.outer == .inline_box or display.outer == .contents) and plan.hasBlockInside(node);
    }

    /// Whether `node`, an inline box or an element of `display: contents`,
    /// holds a block-level box in flow. In an inline box, a part of a table is
    /// in an inline table.
    fn hasBlockInside(plan: *const Plan, node: Document.Index) bool {
        return plan.hasBlockAmong(node, plan.displays[node].outer == .inline_box);
    }

    fn hasBlockAmong(plan: *const Plan, node: Document.Index, is_inline: bool) bool {
        var children = plan.page.document.children(node);
        while (children.next()) |child| {
            if (plan.page.document.kind(child) != .element) continue;
            const display = plan.displays[child];
            if (display.outer == .none or display.is_out_of_flow) continue;
            switch (display.outer) {
                .block => if (!is_inline or !display.is_part) return true,
                .inline_box, .contents => if (plan.hasBlockAmong(child, is_inline or display.outer == .inline_box)) return true,
                .none, .atomic => {},
            }
        }
        return false;
    }
};

/// The box of element `node`, with the tag, id, classes, attributes and
/// states that selectors read.
fn boxOf(arena: Allocator, document: *const Document, node: Document.Index) Allocator.Error!style.Box {
    var box: style.Box = .{ .tag = .fromName(document.name(node)) };
    const attributes = document.attributesOf(node);
    const extra: usize = @intFromBool(document.attribute(node, "style") != null);
    const declared = try arena.alloc(style.Attribute, attributes.len + extra);
    for (declared[0..attributes.len], attributes) |*out, attribute| {
        out.* = .{ .name = .fromName(attribute.name.of(document.bytes)), .value = attribute.value.of(document.bytes) };
    }
    if (extra != 0) declared[attributes.len] = .{
        .name = .fromName(Page.style_attribute),
        .value = try arena.print("{d}", .{node}),
    };
    box.attributes = declared;
    if (document.attribute(node, "id")) |id| if (id.len != 0) {
        box.id = zui.css.match.Index.idFromName(id);
    };
    if (document.attribute(node, "class")) |classes| {
        var list: std.ArrayList(Tape.Class) = .empty;
        var it = std.mem.tokenizeAny(u8, classes, " \t\n\r\x0c");
        while (it.next()) |class| try list.append(arena, .fromName(class));
        box.classes = list.items;
    }
    if (document.namespace(node) == .html) {
        const name = document.name(node);
        const is_link = (std.mem.eql(u8, name, "a") or std.mem.eql(u8, name, "area")) and document.attribute(node, "href") != null;
        if (is_link) box.states.insert(.link);
        const is_open = (std.mem.eql(u8, name, "details") or std.mem.eql(u8, name, "dialog")) and document.attribute(node, "open") != null;
        if (is_open) box.states.insert(.open);
        if (std.mem.eql(u8, name, "td") or std.mem.eql(u8, name, "th")) {
            box.column_span = span(document.attribute(node, "colspan"), 1, 1000);
            // A `rowspan` of 0 reaches the last row of the group, which the
            // table cuts a longer span at.
            box.row_span = span(document.attribute(node, "rowspan"), 65534, 65534);
        }
        if (std.mem.eql(u8, name, "col") or std.mem.eql(u8, name, "colgroup")) box.column_span = span(document.attribute(node, "span"), 1, 1000);
    }
    return box;
}

/// The value of a `span`, `colspan` or `rowspan` attribute, as HTML §4.9 reads it,
/// where 0 stands for `zero`.
fn span(value: ?[]const u8, zero: u16, max: u16) u16 {
    const text = std.mem.trim(u8, value orelse return 1, " \t\n\r\x0c");
    const parsed = std.fmt.parseInt(u16, text, 10) catch return 1;
    return if (parsed == 0) zero else @min(parsed, max);
}

/// What `node` displays as by its tag and its `style` attribute, before the
/// cascade says.
fn guess(document: *const Document, node: Document.Index) Display {
    var display: ComputedDisplay = if (document.namespace(node) == .html) tag_displays.get(document.name(node)) orelse .@"inline" else .@"inline";
    var float: style.Float = .none;
    var position: style.Position = .static;
    if (document.attribute(node, "style")) |declarations| {
        var it = std.mem.splitScalar(u8, declarations, ';');
        while (it.next()) |declaration| {
            const colon = std.mem.findScalar(u8, declaration, ':') orelse continue;
            const property = std.mem.trim(u8, declaration[0..colon], " \t\n\r");
            const value = std.mem.trim(u8, declaration[colon + 1 ..], " \t\n\r");
            if (std.ascii.eqlIgnoreCase(property, "display")) {
                display = display_names.get(value) orelse display;
            } else if (std.ascii.eqlIgnoreCase(property, "float")) {
                float = if (std.ascii.eqlIgnoreCase(value, "left")) .left else if (std.ascii.eqlIgnoreCase(value, "right")) .right else .none;
            } else if (std.ascii.eqlIgnoreCase(property, "position")) {
                if (std.ascii.eqlIgnoreCase(value, "absolute")) position = .absolute;
                if (std.ascii.eqlIgnoreCase(value, "fixed")) position = .fixed;
            }
        }
    }
    return .of(display, float, position);
}

const display_names = std.StaticStringMap(ComputedDisplay).initComptime(.{
    .{ "none", .none },                   .{ "block", .block },                     .{ "inline", .@"inline" },
    .{ "inline-block", .inline_block },   .{ "flex", .flex },                       .{ "inline-flex", .inline_flex },
    .{ "grid", .grid },                   .{ "inline-grid", .inline_grid },         .{ "table", .table },
    .{ "inline-table", .inline_table },   .{ "table-cell", .table_cell },           .{ "table-row", .table_row },
    .{ "list-item", .list_item },         .{ "flow-root", .flow_root },             .{ "contents", .contents },
    .{ "table-caption", .table_caption }, .{ "table-row-group", .table_row_group },
});

/// The box of an anonymous paragraph: a block whose box properties are
/// their initial values, set so that they beat a sheet's `*` rule.
const anonymous: style.Box = (style.Box{}).with(.{
    .display = .block,
    .margin = .{},
    .padding = .{},
    .border = .{ .widths = .{} },
    .background = .transparent,
    .float = .none,
    .position = .static,
});

/// The root view of a test's window: the page's root element and all
/// inside it.
pub const Root = struct {
    pub const Props = struct { plan: *Plan };

    pub fn render(_: *Root, ui: *zui.Ui, props: Props) !void {
        @memset(props.plan.tape_nodes, Plan.no_node);
        var walk: Walk = .{ .ui = ui, .plan = props.plan, .document = &props.plan.page.document };
        walk.block(0);
    }
};

const Class = enum { space, inline_level, block_level, neutral };

const Walk = struct {
    ui: *zui.Ui,
    plan: *Plan,
    document: *const Document,

    fn open(walk: *Walk, node: Document.Index) Tape.Node {
        const opened = walk.ui.open(walk.plan.boxes[node]);
        walk.plan.tape_nodes[node] = @backingInt(opened);
        return opened;
    }

    /// Opens inline box `node`, which holds a block, as an element with no
    /// box of its own, whose children are its parent's, over what a sheet
    /// displays it as.
    fn openBroken(walk: *Walk, node: Document.Index) Tape.Node {
        const opened = walk.ui.open(walk.plan.boxes[node].with(.{ .display = .contents }));
        walk.plan.tape_nodes[node] = @backingInt(opened);
        return opened;
    }

    fn openParagraph(walk: *Walk, node: Document.Index) Tape.Node {
        const opened = walk.ui.openParagraph(walk.plan.boxes[node], .{});
        walk.plan.tape_nodes[node] = @backingInt(opened);
        return opened;
    }

    /// Declares element `node` as a block-level box, or as an item of a
    /// flex or grid container.
    fn block(walk: *Walk, node: Document.Index) void {
        const display = walk.plan.displays[node];
        if (display.outer == .none or walk.isHidden(node)) {
            walk.ui.close(walk.open(node));
            return;
        }
        if (display.inner == .flow) return walk.flow(node);
        const opened = walk.open(node);
        defer walk.ui.close(opened);
        if (display.inner == .direct) walk.items(node) else walk.blocks(node);
    }

    /// Whether the walk declares `node` with no children: the head and
    /// what lives in it, whose texts are not content.
    fn isHidden(walk: *const Walk, node: Document.Index) bool {
        if (walk.document.namespace(node) != .html) return false;
        const name = walk.document.name(node);
        return std.mem.eql(u8, name, "head") or std.mem.eql(u8, name, "style") or std.mem.eql(u8, name, "script") or std.mem.eql(u8, name, "title");
    }

    /// Declares block container `node`: a paragraph when all its content is
    /// inline, and otherwise its blocks with a paragraph around each run of
    /// inline content.
    fn flow(walk: *Walk, node: Document.Index) void {
        var has_inline = false;
        var has_block = false;
        var children = walk.document.children(node);
        while (children.next()) |child| switch (walk.classOf(child)) {
            .inline_level => has_inline = true,
            .block_level => has_block = true,
            .space, .neutral => {},
        };
        if (has_inline and !has_block) {
            const opened = walk.openParagraph(node);
            defer walk.ui.closeParagraph(opened);
            var all = walk.document.children(node);
            while (all.next()) |child| walk.inlineItem(child);
            return;
        }
        const opened = walk.open(node);
        defer walk.ui.close(opened);
        walk.blocks(node);
    }

    /// Declares the children of `node`, one of which is block-level or which
    /// is of a table: each block, and a paragraph around each run of inline
    /// content. A table has no line for a box out of flow to stand on, which
    /// so ends a run.
    fn blocks(walk: *Walk, node: Document.Index) void {
        const is_tabular = walk.plan.displays[node].inner == .tabular;
        var run_start: ?Document.Index = null;
        var run_has_inline = false;
        var it = walk.document.children(node);
        while (it.next()) |child| {
            const class = walk.classOf(child);
            if (class == .block_level or (class == .neutral and is_tabular)) {
                if (run_start) |start| walk.run(start, child, run_has_inline);
                run_start = null;
                run_has_inline = false;
                // A flex or grid item and a box out of flow are blocks
                // whatever a sheet displays them as (css-display-3 §2.7),
                // and none of them is a child here.
                if (walk.plan.isBroken(child) and !walk.isHidden(child)) walk.broken(child) else walk.block(child);
                continue;
            }
            if (run_start == null) run_start = child;
            if (class == .inline_level) run_has_inline = true;
        }
        if (run_start) |start| walk.run(start, walk.document.end(node), run_has_inline);
    }

    /// Declares inline box `node`, which holds a block, as no box of its
    /// own: the lines around the block are anonymous blocks beside it (CSS
    /// 2.2 §9.2.1.1).
    fn broken(walk: *Walk, node: Document.Index) void {
        const opened = walk.openBroken(node);
        defer walk.ui.close(opened);
        walk.blocks(node);
    }

    /// Declares the siblings from `start` up to `stop`, none of them
    /// block-level: in an anonymous paragraph when one is inline, and
    /// otherwise each out-of-flow element alone.
    fn run(walk: *Walk, start: Document.Index, stop: Document.Index, has_inline: bool) void {
        if (has_inline) {
            const opened = walk.ui.openParagraph(anonymous, .{});
            defer walk.ui.closeParagraph(opened);
            var child = start;
            while (child < stop) : (child = walk.document.end(child)) walk.inlineItem(child);
            return;
        }
        var child = start;
        while (child < stop) : (child = walk.document.end(child)) {
            if (walk.document.kind(child) == .element) walk.block(child);
        }
    }

    /// Declares the children of flex or grid container `node`: each
    /// element an item, and each text that is not white space an anonymous
    /// paragraph.
    fn items(walk: *Walk, node: Document.Index) void {
        var children = walk.document.children(node);
        while (children.next()) |child| {
            if (walk.document.kind(child) == .element) {
                if (walk.plan.displays[child].outer == .contents) {
                    // Its children are items of `node` too.
                    const opened = walk.open(child);
                    defer walk.ui.close(opened);
                    walk.items(child);
                } else walk.block(child);
                continue;
            }
            const text = walk.document.text(child);
            if (isSpace(text)) continue;
            const opened = walk.ui.openParagraph(anonymous, .{});
            defer walk.ui.closeParagraph(opened);
            walk.ui.write(text, .{});
        }
    }

    /// Declares `node` inside a paragraph.
    fn inlineItem(walk: *Walk, node: Document.Index) void {
        const document = walk.document;
        if (document.kind(node) == .text) {
            walk.ui.write(document.text(node), .{});
            return;
        }
        const display = walk.plan.displays[node];
        if (display.outer == .none or walk.isHidden(node)) {
            walk.ui.close(walk.open(node));
            return;
        }
        if (display.is_out_of_flow or display.outer == .atomic or display.outer == .block) {
            walk.block(node);
            return;
        }
        // An inline box, or an element with no box of its own.
        const opened = walk.open(node);
        defer walk.ui.close(opened);
        if (document.namespace(node) == .html and std.mem.eql(u8, document.name(node), "br")) {
            walk.ui.write("\n", .{});
            return;
        }
        var child = node + 1;
        const stop = document.end(node);
        while (child < stop) {
            if (walk.isPart(child)) {
                child = walk.inlineTable(child, stop);
            } else {
                walk.inlineItem(child);
                child = document.end(child);
            }
        }
    }

    /// Declares an inline table around the parts of one from `start` up to the
    /// first sibling that is none, or up to `stop`, without the white space
    /// between them, and returns where they end.
    fn inlineTable(walk: *Walk, start: Document.Index, stop: Document.Index) Document.Index {
        const document = walk.document;
        const opened = walk.ui.open(anonymous.with(.{ .display = .inline_table }));
        defer walk.ui.close(opened);
        var end = start;
        var child = start;
        while (child < stop) : (child = document.end(child)) {
            if (document.kind(child) == .text and isSpace(document.text(child))) continue;
            if (!walk.isPart(child)) break;
            walk.block(child);
            end = document.end(child);
        }
        return end;
    }

    fn isPart(walk: *const Walk, node: Document.Index) bool {
        return walk.document.kind(node) == .element and walk.plan.displays[node].is_part;
    }

    fn classOf(walk: *const Walk, node: Document.Index) Class {
        const document = walk.document;
        if (document.kind(node) == .text) return if (isSpace(document.text(node))) .space else .inline_level;
        const display = walk.plan.displays[node];
        if (display.outer == .none or display.is_out_of_flow) return .neutral;
        return switch (display.outer) {
            .none => .neutral,
            .block => .block_level,
            .atomic => .inline_level,
            .inline_box, .contents => if (walk.plan.hasBlockInside(node)) .block_level else .inline_level,
        };
    }
};

fn isSpace(text: []const u8) bool {
    for (text) |c| switch (c) {
        ' ', '\t', '\n', '\r', 0x0c => {},
        else => return false,
    };
    return true;
}
