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
const states = @import("Dom.zig").states;
const Page = @import("Page.zig");
const namespaces = @import("namespaces.zig");
const run = @import("run.zig");

const Computed = zui.css.cascade.Style;
const ComputedDisplay = @FieldType(Computed, "display");

/// How the walk treats an element: what it is to its parent, how its
/// children lay out, and whether it is out of flow.
pub const Display = struct {
    outer: Outer,
    inner: Inner = .flow,
    is_out_of_flow: bool = false,
    /// Whether it floats.
    is_floating: bool = false,
    /// Whether it is positioned in flow, `relative` or `sticky`, or an inline
    /// box whose filter makes it a containing block as such a position does.
    is_offset: bool = false,
    /// Whether it has a name for others to stand against (css-anchor-position-1
    /// §2.1).
    is_anchor: bool = false,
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
        /// Its children are parts of a table, and other boxes and runs of
        /// inline content around which layout makes cells.
        table,
    };

    pub fn of(display: ComputedDisplay, float: style.Float, position: style.Position) Display {
        const is_out_of_flow = float != .none or position == .absolute or position == .fixed or position == .anchored;
        const of_display: Display = switch (display) {
            .none => .{ .outer = .none },
            // It has no box to float or to place.
            .contents => return .{ .outer = .contents },
            .@"inline", .inline_list_item, .ruby, .ruby_base, .ruby_base_container, .ruby_text_container => .{ .outer = .inline_box, .is_out_of_flow = is_out_of_flow },
            .inline_block, .inline_block_list_item, .ruby_text => .{ .outer = .atomic, .is_out_of_flow = is_out_of_flow },
            .inline_flex, .inline_grid, .inline_grid_lanes, .webkit_inline_box => .{ .outer = .atomic, .inner = .direct, .is_out_of_flow = is_out_of_flow },
            .inline_table => .{ .outer = .atomic, .inner = .table, .is_out_of_flow = is_out_of_flow },
            .block, .flow_root, .list_item, .flow_root_list_item => .{ .outer = .block, .is_out_of_flow = is_out_of_flow },
            .flex, .grid, .grid_lanes, .webkit_box => .{ .outer = .block, .inner = .direct, .is_out_of_flow = is_out_of_flow },
            .table => .{ .outer = .block, .inner = .table, .is_out_of_flow = is_out_of_flow },
            .table_cell, .table_caption => .{ .outer = .block, .is_out_of_flow = is_out_of_flow, .is_part = !is_out_of_flow },
            .table_row_group, .table_header_group, .table_footer_group, .table_row, .table_column_group, .table_column => .{ .outer = .block, .inner = if (is_out_of_flow) .flow else .table, .is_out_of_flow = is_out_of_flow, .is_part = !is_out_of_flow },
        };
        var result = of_display;
        result.is_floating = result.outer != .none and float != .none and position != .absolute and position != .fixed and position != .anchored;
        result.is_offset = result.outer != .none and (position == .relative or position == .sticky);
        return result;
    }

    /// Whether it is positioned out of flow and would stand on a line in it.
    fn isPlacedOnLine(display: Display) bool {
        return display.is_out_of_flow and !display.is_floating and (display.outer == .inline_box or display.outer == .atomic);
    }

    fn eql(a: Display, b: Display) bool {
        return a.outer == b.outer and a.inner == b.inner and a.is_out_of_flow == b.is_out_of_flow and a.is_floating == b.is_floating and a.is_anchor == b.is_anchor and a.is_part == b.is_part;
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
    .{ "summary", .list_item },           .{ "search", .block },             .{ "img", .inline_block },
    .{ "ruby", .ruby },                   .{ "rb", .ruby_base },             .{ "rt", .ruby_text },
    .{ "rtc", .ruby_text_container },     .{ "rp", .none },                  .{ "slot", .contents },
});

/// The elements of a page as zui declares them, and what the walk takes
/// each to display as.
pub const Plan = struct {
    page: *const Page,
    /// The page's, with those that `update` turned as the file has them.
    pictures: @FieldType(Page, "pictures"),
    /// Each node's box, with what selectors read; a text's is unused.
    boxes: []style.Box,
    displays: []Display,
    /// Which kind of ruby box each element makes, or `none`, as the cascade
    /// said.
    rubies: []Ruby,
    /// The tape node each element had in the last render, or `no_node`.
    tape_nodes: []u32,
    /// Whether the cascade has said what each element displays as. Until
    /// then its display is a guess, and the walk breaks no inline box on
    /// a guess, since it declares a broken one as `contents` over its
    /// sheet, after which the cascade can say nothing else of it.
    is_known: []bool,
    /// What each element does with the white space of its texts, as the
    /// cascade said, and `collapse` until then.
    collapses: []style.text_wrap.Collapse,
    /// Whether its `::before` or its `::after` is a block in its flow, as the
    /// cascade said.
    has_block_part: []bool,
    /// Whether one of them is on a line, which makes a paragraph of an
    /// element that holds nothing else.
    has_inline_part: []bool,
    /// Whether its `::before` or its `::after` is on a line, beside the text it
    /// holds.
    joins_text: []bool,
    /// Whether its `::before` is the block.
    starts_with_block: []bool,
    /// Whether its `text-indent` indents each line after a forced break too,
    /// as the cascade said, and with it each line after a block.
    indents_each_line: []bool,
    /// Whether its `text-indent` or its `text-align` moves its first line, and
    /// with it a box out of flow that would be alone on it, as the cascade said.
    moves_line: []bool,
    /// The floats that the line after a `br` goes below, as the cascade said.
    clears: []style.Clear,
    /// Which elements span the columns around them.
    is_spanner: []bool,
    /// Whether it has a margin, a border or padding on its left or its right,
    /// as the cascade said when it first styled it.
    has_edges: []bool,
    /// Whether each fragment repeats its edges, as the cascade said when it
    /// first styled it.
    is_cloned: []bool,
    /// Whether it draws the lines of `text-decoration`, as the cascade said
    /// when it first styled it.
    is_decorating: []bool,
    /// Whether its children share its 3D space, as the cascade said when it
    /// first styled it.
    is_space: []bool,
    /// Whether it is an inline box, as the cascade said when it first
    /// styled it: one that holds a block is declared as none.
    is_inline_box: []bool,
    /// The height that a page in quirks mode measures a share of a height
    /// in each element by, as the cascade said when it first styled it.
    bases: []Base,
    /// The line height of each element of a page in quirks mode, as the
    /// cascade said when it first styled it, or null where it keeps it
    /// whatever it holds.
    line_heights: []?f32,
    /// What the font size and the font of each element are, as the cascade said
    /// when it first styled it, where the page has text in `monospace`.
    font_bases: []FontBase,
    /// The font size of each element that browsers size by the font, or null.
    font_sizes: []?f32,
    /// Which elements that start a line the walk has declared as children of
    /// their block, where a selector that names the block sees them, to learn
    /// from the cascade whether they float.
    trials: []Trial,
    /// Whether the viewport has taken the `overflow` of the root or the body,
    /// if one gives it any, and the plan knows whether the root is placed.
    is_viewport_known: bool = false,
    /// What the window's root takes from a page's root that has a width or a
    /// place of its own and stands inside it, and null where the page's root is
    /// the window's.
    placed_root: ?PlacedRoot = null,
    /// Whether the text of the root runs from right to left by the direction
    /// of the body, or null where that is the root's own.
    is_reversed: ?bool = null,
    /// Whether the page's source may give its root a width, which the first
    /// cascade then reads.
    may_have_width: bool,
    /// Whether the page's sheet names `:empty`, which white space that no
    /// line shows keeps from matching.
    asks_empty: bool,
    /// Whether a sheet of the page names `:has()`, which matches elements
    /// that make no box as well.
    asks_has: bool,
    /// Whether the page's source may give an element the font `monospace`.
    has_monospace: bool,
    /// The revision of the view of its own that each node starts, or 0 where it
    /// starts none, as `cuts.zig` cuts the page, and empty for a whole page.
    revisions: []const u64 = &.{},
    /// What the lists of a declaration live in.
    arena: Allocator,

    pub const no_node = std.math.maxInt(u32);

    const Trial = enum { untried, tried, settled };

    const Base = union(enum) {
        /// That of the block around it.
        outer,
        /// Its own, which the cascade alone does not say.
        unknown,
        px: f32,
    };

    /// What the font size of an element rests on.
    const FontBase = struct {
        /// Whether its `font-family` is `monospace` and nothing else.
        is_monospace: bool = false,
        /// Whether its size is a keyword or a share of one.
        is_from_keyword: bool = true,
        /// Whether its size is that of its parent or a share of it.
        is_share: bool = false,

        /// What browsers give `medium` in `monospace` alone, as a share of what
        /// they give it in any other font.
        const monospace_scale = 13.0 / 16.0;

        const keywords = [_][]const u8{ "xx-small", "x-small", "small", "medium", "large", "x-large", "xx-large", "xxx-large", "initial" };

        /// Whether `page` names the font, or holds an element that the user agent
        /// sheet gives it.
        fn mayApply(page: *const Page) bool {
            if (std.ascii.findIgnoreCase(page.sheet, "monospace") != null) return true;
            const document = &page.document;
            for (0..document.len()) |i| {
                const node: Document.Index = @intCast(i);
                if (document.kind(node) != .element) continue;
                for ([_][]const u8{ "pre", "code", "kbd", "samp", "tt", "listing", "plaintext", "xmp" }) |name| if (document.isHtml(node, name)) return true;
            }
            return false;
        }

        /// That of tape node `node`, whose parent has `above`, by the declarations
        /// that `core`'s cascade took for it.
        fn of(arena: Allocator, core: anytype, node: u32, above: FontBase) Allocator.Error!FontBase {
            const sheet = &core.styles.?.rules.sheet;
            var base = above;
            base.is_share = true;
            const element: zui.css.tree.Element = .{ .view = 0, .node = node };
            if (try zui.inspect.origins.explainProperty(arena, core, element, .font_family, .{})) |found| {
                base.is_monospace = isMonospace(sheet, found) orelse above.is_monospace;
            }
            const found = try zui.inspect.origins.explainProperty(arena, core, element, .font_size, .{}) orelse return base;
            const value = valueOf(sheet, found) orelse return .{ .is_monospace = base.is_monospace, .is_from_keyword = false };
            for (value) |token| {
                const word = token.loc.slice(sheet.source);
                switch (token.tag) {
                    .ident => for (keywords) |keyword| {
                        if (std.ascii.eqlIgnoreCase(word, keyword)) return .{ .is_monospace = base.is_monospace };
                    },
                    .percentage => return base,
                    .dimension => {
                        const is_share = std.ascii.endsWithIgnoreCase(word, "em") and !std.ascii.endsWithIgnoreCase(word, "rem");
                        return if (is_share) base else .{ .is_monospace = base.is_monospace, .is_from_keyword = false };
                    },
                    .function => return .{ .is_monospace = base.is_monospace, .is_from_keyword = false },
                    else => {},
                }
            }
            return base;
        }

        /// Whether browsers give a size to an element whose parent has `above` that
        /// the cascade of zui does not.
        fn isSized(base: FontBase, above: FontBase) bool {
            return base.is_from_keyword and (base.is_monospace or above.is_monospace);
        }

        /// The size that browsers give tape node `node`, whose parent had its own
        /// in `core`'s last frame where `is_scaled`.
        fn sizeOf(base: FontBase, arena: Allocator, core: anytype, node: u32, is_scaled: bool) Allocator.Error!f32 {
            const computed = try zui.inspect.origins.computedOf(arena, core, .{ .view = 0, .node = node });
            const natural = if (is_scaled) computed.font_size.? / monospace_scale else computed.font_size.?;
            return if (base.is_monospace) natural * monospace_scale else natural;
        }

        /// Whether the font that `by` gives is `monospace` alone, or null where it
        /// is the parent's.
        fn isMonospace(sheet: *const zui.css.Sheet, by: zui.inspect.origins.Explained) ?bool {
            const value = valueOf(sheet, by) orelse return false;
            for (value) |token| if (token.tag == .comma) return false;
            const last = value[value.len - 1].loc.slice(sheet.source);
            for ([_][]const u8{ "inherit", "unset" }) |name| if (std.ascii.eqlIgnoreCase(last, name)) return null;
            return std.ascii.eqlIgnoreCase(last, "monospace");
        }

        /// The value of the declaration of `sheet` that set the property, or null
        /// where none did.
        fn valueOf(sheet: *const zui.css.Sheet, by: zui.inspect.origins.Explained) ?[]const zui.css.tokenizer.Token {
            const applied = switch (by.origin) {
                .sheet => |applied| applied,
                else => return null,
            };
            const range = sheet.declarations[applied.declaration].value;
            return if (range.len() == 0) null else sheet.tokens[range.start..range.end];
        }
    };

    const Ruby = enum {
        none,
        annotation,
        /// A ruby, a base or a container of bases.
        bases,
        /// One whose inline content is an annotation too.
        annotations,

        fn of(display: ComputedDisplay) Ruby {
            return switch (display) {
                .ruby, .ruby_base, .ruby_base_container => .bases,
                .ruby_text_container => .annotations,
                .ruby_text => .annotation,
                else => .none,
            };
        }
    };

    /// Builds the boxes of `page`'s elements in `arena`, which holds them
    /// as long as the plan.
    pub fn init(arena: Allocator, page: *const Page) Allocator.Error!Plan {
        const document = &page.document;
        const n = document.len();
        const boxes = try arena.alloc(style.Box, n);
        const displays = try arena.alloc(Display, n);
        const rubies = try arena.alloc(Ruby, n);
        @memset(rubies, .none);
        const tape_nodes = try arena.alloc(u32, n);
        @memset(tape_nodes, no_node);
        const is_known = try arena.alloc(bool, n);
        @memset(is_known, false);
        const collapses = try arena.alloc(style.text_wrap.Collapse, n);
        @memset(collapses, .collapse);
        const has_block_part = try arena.alloc(bool, n);
        @memset(has_block_part, false);
        const has_inline_part = try arena.alloc(bool, n);
        @memset(has_inline_part, false);
        const joins_text = try arena.alloc(bool, n);
        @memset(joins_text, false);
        const starts_with_block = try arena.alloc(bool, n);
        @memset(starts_with_block, false);
        const indents_each_line = try arena.alloc(bool, n);
        @memset(indents_each_line, false);
        const moves_line = try arena.alloc(bool, n);
        @memset(moves_line, false);
        const clears = try arena.alloc(style.Clear, n);
        @memset(clears, .none);
        const is_spanner = try arena.alloc(bool, n);
        @memset(is_spanner, false);
        const has_edges = try arena.alloc(bool, n);
        @memset(has_edges, false);
        const is_cloned = try arena.alloc(bool, n);
        @memset(is_cloned, false);
        const is_decorating = try arena.alloc(bool, n);
        @memset(is_decorating, false);
        const is_space = try arena.alloc(bool, n);
        @memset(is_space, false);
        const is_inline_box = try arena.alloc(bool, n);
        @memset(is_inline_box, false);
        const bases = try arena.alloc(Base, n);
        @memset(bases, .unknown);
        const line_heights = try arena.alloc(?f32, n);
        @memset(line_heights, null);
        const font_bases = try arena.alloc(FontBase, n);
        @memset(font_bases, .{});
        const font_sizes = try arena.alloc(?f32, n);
        @memset(font_sizes, null);
        const trials = try arena.alloc(Trial, n);
        @memset(trials, .untried);
        for (boxes, displays, 0..) |*box, *display, i| {
            const node: Document.Index = @intCast(i);
            box.* = .{};
            display.* = .{ .outer = .inline_box };
            if (document.kind(node) != .element) continue;
            box.* = try boxOf(arena, page, node);
            if (page.has_namespaces) try namespaces.declare(arena, document, node, box);
            display.* = guess(document, node);
        }
        // What an element holds shows only where its picture does not.
        for (page.pictures.keys()) |node| @memset(displays[node + 1 .. document.end(node)], .{ .outer = .none });
        if (page.language) |language| if (document.attribute(0, "lang") == null) {
            boxes[0].attributes = try std.mem.concat(arena, style.Attribute, &.{ boxes[0].attributes, &.{.{ .name = .fromName("lang"), .value = language }} });
        };
        if (document.is_quirks) boxes[0] = try withAttribute(arena, boxes[0], .{ .name = .named(quirks_attribute), .value = "" });
        // CSS gives the root the viewport's width less its margins (CSS 2.2
        // §10.3.3), and no value of a sheet fills the window, so the root
        // declares it, over a sheet's width.
        const may_have_width = mayDeclareWidth(page);
        if (!may_have_width) boxes[0].width = .fill;
        return .{ .page = page, .pictures = try page.pictures.clone(arena), .boxes = boxes, .displays = displays, .rubies = rubies, .tape_nodes = tape_nodes, .is_known = is_known, .collapses = collapses, .has_block_part = has_block_part, .has_inline_part = has_inline_part, .joins_text = joins_text, .starts_with_block = starts_with_block, .indents_each_line = indents_each_line, .moves_line = moves_line, .clears = clears, .is_spanner = is_spanner, .has_edges = has_edges, .is_cloned = is_cloned, .is_decorating = is_decorating, .is_space = is_space, .is_inline_box = is_inline_box, .bases = bases, .line_heights = line_heights, .font_bases = font_bases, .font_sizes = font_sizes, .has_monospace = FontBase.mayApply(page), .trials = trials, .may_have_width = may_have_width, .arena = arena, .asks_empty = std.ascii.findIgnoreCase(page.sheet, ":empty") != null, .asks_has = std.ascii.findIgnoreCase(page.sheet, ":has(") != null };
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
            var now: Display = .of(computed.display, computed.float, position);
            if (now.outer == .inline_box and isFiltered(&computed)) now.is_offset = true;
            // An inline box that was declared in parts around its blocks, as an
            // element of `display: contents`, stays whole once it is positioned.
            if (now.outer == .contents and plan.is_inline_box[i] and plan.isBroken(@intCast(i)) and (position == .relative or position == .sticky or isFiltered(&computed)) and plan.hasPlainBlocks(@intCast(i)))
                now = .{ .outer = .inline_box, .is_offset = true };
            now.is_anchor = isAnchor(&core.views.items(.tape)[0], tape_node);
            const kind: Ruby = .of(computed.display);
            if (kind != plan.rubies[i]) is_changed = true;
            plan.rubies[i] = kind;
            if (now.outer == .block and !now.is_part and !now.is_out_of_flow and plan.isInRuby(@intCast(i))) {
                plan.boxes[i] = plan.boxes[i].with(.{ .display = @as(style.Display, switch (now.inner) {
                    .flow => .inline_block,
                    .direct => .inline_flex,
                    .table => .inline_table,
                }) });
                now.outer = .atomic;
            }
            // The root always makes a box (css-display-3 §2.8).
            if (i == 0 and now.outer == .contents) {
                plan.boxes[0] = plan.boxes[0].with(.{ .display = .block });
                now = .of(.block, .none, position);
                is_changed = true;
            }
            // An element whose content is no child box of its own shows
            // nothing without its box (css-display-3 §unbox-html).
            if (now.outer == .contents and isUnboxedWhole(&plan.page.document, @intCast(i))) now = .{ .outer = .none };
            if (isBreak(&plan.page.document, @intCast(i)) and plan.isInRuby(@intCast(i))) {
                plan.boxes[i] = plan.boxes[i].with(.{ .display = .none });
                now = .{ .outer = .none };
            }
            // A `br` ends the line and makes no box, whatever a sheet displays
            // it as, as browsers have it.
            if (now.outer == .atomic and !now.is_out_of_flow and plan.page.document.isHtml(@intCast(i), "br")) {
                plan.boxes[i] = plan.boxes[i].with(.{ .display = .@"inline" });
                now = .of(.@"inline", .none, position);
                is_changed = true;
            }
            // A replaced element that a sheet displays as a part of a table is
            // `inline` (css-display-3 §2.4).
            if (now.is_part and isUnboxedWhole(&plan.page.document, @intCast(i))) {
                plan.boxes[i] = plan.boxes[i].with(.{ .display = .@"inline" });
                now = .of(.@"inline", .none, position);
                is_changed = true;
            }
            // A line holds a replaced element whole (css-display-3
            // §inner-model). Only one that shows a picture is so by itself.
            if (now.outer == .inline_box and !now.is_out_of_flow and plan.showsNothing(@intCast(i))) {
                plan.boxes[i] = plan.boxes[i].with(.{ .display = .inline_block });
                now.outer = .atomic;
                is_changed = true;
            }
            // A box that turns out to be positioned in flow is declared
            // again only where that changes how: the pass below says so of one
            // not known yet.
            if (!now.eql(display.*)) is_changed = true;
            if (plan.is_known[i] and now.is_offset != display.is_offset and plan.hasBlockInside(@intCast(i))) is_changed = true;
            display.* = now;
            if (plan.isBroken(@intCast(i)) and hasEdges(&computed) != plan.has_edges[i]) {
                plan.has_edges[i] = !plan.has_edges[i];
                is_changed = true;
            }
            if (plan.trials[i] == .tried) {
                plan.trials[i] = .settled;
                if (!now.is_floating) is_changed = true;
            }
            if (isLineBreak(&plan.page.document, @intCast(i)) and computed.clear != plan.clears[i]) {
                plan.clears[i] = computed.clear;
                is_changed = true;
            }
            const columns = if (computed.table) |table| table.columns else null;
            const is_spanner = columns != null and columns.?.column_span == .all;
            if (is_spanner != plan.is_spanner[i]) is_changed = true;
            plan.is_spanner[i] = is_spanner;
            const spacing = spacingOf(core, tape_node);
            if (spacing.text_indent.each_line != plan.indents_each_line[i]) is_changed = true;
            plan.indents_each_line[i] = spacing.text_indent.each_line;
            const moves_line = !spacing.text_indent.isZero() or isAligned(core, tape_node);
            if (moves_line and !plan.moves_line[i] and plan.holdsPlacedLine(@intCast(i))) is_changed = true;
            plan.moves_line[i] = moves_line;
            const collapse = spacing.wrapping.collapse;
            if (collapse != plan.collapses[i] and holdsSpace(&plan.page.document, @intCast(i))) is_changed = true;
            plan.collapses[i] = collapse;
            var parts = try partsOf(arena, core, tape_node);
            // The marker of an item that holds nothing makes the item's line
            // (css-lists-3 §3.4).
            if (parts.has_marker and !plan.hasContent(@intCast(i))) parts.has_inline = true;
            // The library lays a block in a ruby out as an inline block.
            if (parts.has_block and (kind != .none or (now.outer == .inline_box and plan.isInRuby(@intCast(i))))) parts = .{ .has_inline = true };
            if (parts.has_block != plan.has_block_part[i] or parts.has_inline != plan.has_inline_part[i]) is_changed = true;
            plan.has_block_part[i] = parts.has_block;
            plan.has_inline_part[i] = parts.has_inline;
            // What stands for a broken box has no generated content of its own.
            if (!plan.isBroken(@intCast(i))) {
                if (parts.joins_text != plan.joins_text[i]) is_changed = true;
                plan.joins_text[i] = parts.joins_text;
            }
            if (parts.starts_with_block != plan.starts_with_block[i]) is_changed = true;
            plan.starts_with_block[i] = parts.starts_with_block;
        }
        if (plan.has_monospace and try plan.takeFontSizes(arena, core)) is_changed = true;
        // An inline box that holds a block was declared as a box, and is
        // declared again now that the cascade has said it is one, as none or,
        // where it is positioned, in a paragraph that its blocks break.
        for (plan.tape_nodes, plan.is_known, 0..) |tape_node, *is_known, i| {
            if (tape_node == no_node or is_known.*) continue;
            const node: Document.Index = @intCast(i);
            if (plan.page.document.kind(node) != .element) continue;
            is_known.* = true;
            if (std.mem.eql(u8, plan.page.document.name(node), "th") and isAligned(core, plan.tape_nodes[plan.page.document.parent(node).?])) {
                plan.boxes[i] = try withAttribute(plan.arena, plan.boxes[i], .{ .name = .named(aligned_attribute), .value = "" });
                is_changed = true;
            }
            plan.is_inline_box[i] = plan.displays[i].outer == .inline_box;
            const computed = try zui.inspect.origins.computedOf(arena, core, .{ .view = 0, .node = tape_node });
            if (plan.page.document.is_quirks) {
                if (plan.takeHeight(node, &computed)) is_changed = true;
                if (computed.display != .list_item) plan.line_heights[i] = computed.line_height;
                is_changed = true;
            }
            if (plan.pictures.getPtr(node)) |bytes| if (isStored(&core.views.items(.tape)[0], tape_node)) {
                bytes.* = try storedPicture(plan.arena, bytes.*);
                is_changed = true;
            };
            // An element of `display: contents` has no box to have either.
            if (plan.displays[i].outer != .contents) {
                plan.has_edges[i] = hasEdges(&computed);
                plan.is_cloned[i] = isCloned(&core.views.items(.tape)[0], tape_node);
                plan.is_decorating[i] = isDecorating(&core.views.items(.tape)[0], tape_node);
                plan.is_space[i] = computed.rare(.transforms).transform_style == .preserve_3d;
            }
            if (plan.isBroken(node) or (plan.isUnbroken(node) and plan.hasBlockInside(node))) is_changed = true;
        }
        if (!plan.is_viewport_known) {
            plan.is_viewport_known = true;
            if (try plan.moveBackground(arena, core)) is_changed = true;
            if (try plan.takeDirection(arena, core)) is_changed = true;
            if (try plan.placeRoot(arena, core)) is_changed = true;
            if (try plan.fillLines(arena, core)) is_changed = true;
            if (try plan.overflowSource(arena, core)) |node| {
                plan.boxes[node] = plan.boxes[node].with(.{ .clip = false, .scroll = .none });
                is_changed = true;
            }
        }
        // The next declaration gives some elements the keys that others have
        // now, and with them the positions that those tried.
        if (is_changed) if (core.views.items(.tape)[0].anchors()) |declared| declared.forgetChoice(null);
        return is_changed;
    }

    /// The picture that `file` holds as a file that turns it nowhere, or `file`
    /// where it does not decode.
    fn storedPicture(arena: Allocator, file: []const u8) Allocator.Error![]const u8 {
        const picture = zui.image.decodeStored(arena, file) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else file;
        return zui.image.encodePng(arena, picture.width, picture.height, picture.pixels);
    }

    /// Has the root use the direction of the body of an HTML page, which what
    /// is in the root does not inherit from it (css-writing-modes-4 §8).
    /// Returns whether the page must be declared again.
    fn takeDirection(plan: *Plan, arena: Allocator, core: anytype) Allocator.Error!bool {
        const body = plan.bodyOf() orelse return false;
        if (plan.mayContain(body) or plan.tape_nodes[0] == no_node or plan.tape_nodes[body] == no_node) return false;
        const computed = try zui.inspect.origins.computedOf(arena, core, .{ .view = 0, .node = plan.tape_nodes[body] });
        const tape = &core.views.items(.tape)[0];
        const is_reversed = tape.isRightToLeft(plan.tape_nodes[body]);
        if (computed.display == .none or is_reversed == tape.isRightToLeft(plan.tape_nodes[0])) return false;
        plan.is_reversed = is_reversed;
        plan.boxes[0] = try withAttribute(plan.arena, plan.boxes[0], .{
            .name = .named(body_direction_attribute),
            .value = if (is_reversed) "rtl" else "ltr",
        });
        return true;
    }

    /// Puts the page's root inside the window's, by what the cascade of
    /// `core`'s last frame computed, where it has a width or a place of its own
    /// in the initial containing block, which the window's root always fills.
    /// Returns whether the page must be declared again.
    fn placeRoot(plan: *Plan, arena: Allocator, core: anytype) Allocator.Error!bool {
        const root = plan.tape_nodes[0];
        if (root == no_node) return false;
        const computed = try zui.inspect.origins.computedOf(arena, core, .{ .view = 0, .node = root });
        const position: style.Position = if (computed.placement) |placement| placement.position else .static;
        const has_width = plan.may_have_width and computed.width != .fit;
        const is_table = computed.display == .table or computed.display == .inline_table;
        // A root that inherits its font takes the window's, which is not `serif`,
        // the initial font here.
        const inherits_font = core.groups.get(core.styles.?.groupAt(0, root).?).font.family == .sans and std.ascii.findIgnoreCase(plan.page.sheet, "inherit") != null;
        const has_place = plan.page.scrolls_window or has_width or is_table or position != .static or computed.float != .none or inherits_font;
        // The images of a root belong to the canvas (css-backgrounds-3
        // §2.11.1), and zui paints them in its box, so such a root stays the
        // window's. One whose images hang from its top has the window's height
        // too.
        if (computed.display == .none or computed.display == .contents or !has_place or hasImages(computed) or plan.boxes[0].gradient != null or plan.boxes[0].backgrounds.len != 0) {
            plan.boxes[0].width = .fill;
            const layers = if (plan.boxes[0].backgrounds.len != 0) plan.boxes[0].backgrounds else if (computed.layers) |own| own.backgrounds else &.{};
            const is_from_top = plan.boxes[0].gradient == null and computed.gradient == null and areFromTop(layers);
            if (computed.height != .fit or computed.min_height != .auto or !is_from_top) return plan.may_have_width;
            plan.boxes[0] = plan.boxes[0].with(.{ .min_height = .{ .fixed = core.scene.viewport.h } });
            return true;
        }
        plan.placed_root = .{ .size = plan.font_sizes[0] orelse computed.font_size.?, .is_reversed = plan.is_reversed orelse (computed.text_direction == .right_to_left) };
        plan.boxes[0].width = .auto;
        // The root makes a stacking context (CSS 2.2 §9.9.1) and a block
        // formatting context (css-display-3 §root).
        plan.boxes[0] = plan.boxes[0].with(.{ .blend = .isolate });
        if (computed.display == .block) plan.boxes[0] = plan.boxes[0].with(.{ .display = .flow_root });
        return true;
    }

    /// Has the root of an HTML page paint the background of its body where it has
    /// none of its own, as if it declared it (css-backgrounds-3
    /// §body-background). Returns whether the page must be declared again.
    fn moveBackground(plan: *Plan, arena: Allocator, core: anytype) Allocator.Error!bool {
        const body = plan.bodyOf() orelse return false;
        if (plan.tape_nodes[0] == no_node or plan.tape_nodes[body] == no_node or plan.mayContain(body)) return false;
        const root = try zui.inspect.origins.computedOf(arena, core, .{ .view = 0, .node = plan.tape_nodes[0] });
        if (root.background.a != 0 or hasImages(root)) return false;
        const computed = try zui.inspect.origins.computedOf(arena, core, .{ .view = 0, .node = plan.tape_nodes[body] });
        if (computed.display == .none or computed.display == .contents or (computed.background.a == 0 and !hasImages(computed))) return false;
        const layers: []const style.Background = if (computed.layers) |layers| layers.backgrounds else &.{};
        plan.boxes[0] = plan.boxes[0].with(.{
            .background = computed.background,
            .gradient = try copied(plan.arena, computed.gradient),
            .backgrounds = try copied(plan.arena, layers),
        });
        plan.boxes[body] = plan.boxes[body].with(.{ .background = .transparent, .backgrounds = &.{} });
        return true;
    }

    /// Has a root that stands in for the window's fill the height of the window
    /// and not its width where its lines run down, by the writing mode that
    /// `core`'s last frame laid it out in (css-writing-modes-4 §8). Returns
    /// whether the page must be declared again.
    fn fillLines(plan: *Plan, arena: Allocator, core: anytype) Allocator.Error!bool {
        const root = plan.tape_nodes[0];
        if (root == no_node or plan.placed_root != null) return false;
        if (!core.views.items(.tape)[0].modeOf(root).isVertical()) return false;
        const computed = try zui.inspect.origins.computedOf(arena, core, .{ .view = 0, .node = root });
        if (computed.height != .fit) return false;
        plan.boxes[0].width = .auto;
        plan.boxes[0].height = .fill;
        return true;
    }

    /// Notes the font size of each element that `core`'s last frame was the
    /// first to style, and of its generated content, where it comes from a
    /// keyword and the font is `monospace` alone, or another inside one:
    /// browsers give such a size a base of 13 pixels and not of 16. Returns
    /// whether the page must be declared again.
    fn takeFontSizes(plan: *Plan, arena: Allocator, core: anytype) Allocator.Error!bool {
        const document = &plan.page.document;
        const nodes = core.views.items(.tape)[0].nodes.slice();
        var is_changed = false;
        for (plan.tape_nodes, plan.is_known, plan.font_bases, plan.font_sizes, 0..) |tape_node, is_known, *base, *size, i| {
            if (tape_node == no_node or is_known or document.kind(@intCast(i)) != .element) continue;
            const parent = document.parent(@intCast(i));
            const above: FontBase = if (parent) |up| plan.font_bases[up] else .{};
            base.* = try .of(arena, core, tape_node, above);
            // A parent that an earlier frame styled had its own size in this one.
            const is_scaled = base.is_share and above.is_monospace and plan.is_known[parent.?] and plan.font_sizes[parent.?] != null;
            if (base.isSized(above)) {
                size.* = try base.sizeOf(arena, core, tape_node, is_scaled);
                is_changed = true;
            }
            for (Tape.generatedBoxes(nodes, tape_node), 0..) |made, kind| {
                const node = made orelse continue;
                const own: FontBase = try .of(arena, core, node, base.*);
                if (!own.isSized(base.*)) continue;
                const pixels = try own.sizeOf(arena, core, node, is_scaled and own.is_share);
                plan.boxes[i] = try withAttribute(plan.arena, plan.boxes[i], .{
                    .name = .fromName(generated_size_attributes[kind]),
                    .value = try plan.arena.print("{d}", .{pixels}),
                });
                is_changed = true;
            }
        }
        return is_changed;
    }

    /// Gives element `node`, whose style is `computed`, the pixels of its
    /// share of a height past the blocks around it that have none of their own
    /// (Quirks Mode Standard, the percentage height calculation quirk).
    /// Returns whether the page must be declared again.
    fn takeHeight(plan: *Plan, node: Document.Index, computed: *const Computed) bool {
        const position: style.Position = if (computed.placement) |placement| placement.position else .static;
        const is_placed = position == .absolute or position == .fixed;
        const display = plan.displays[node];
        const has_quirk = !is_placed and !display.is_part;
        var is_changed = false;
        const height: ?f32 = switch (computed.height) {
            .fixed => |px| px,
            .percent => |share| height: {
                if (!has_quirk) break :height null;
                var is_past = false;
                var at = node;
                const base = while (plan.page.document.parent(at)) |parent| : (at = parent) switch (plan.bases[parent]) {
                    .outer => is_past = is_past or !plan.isInlineBox(parent),
                    .unknown => break :height null,
                    .px => |px| break px,
                } else run.size.h;
                if (is_past) {
                    plan.boxes[node] = plan.boxes[node].with(.{ .height = .{ .fixed = share * base } });
                    is_changed = true;
                }
                break :height share * base;
            },
            .fit => {
                // The height of an item is its container's to say.
                const is_item = if (plan.page.document.parent(node)) |parent| plan.displays[parent].inner == .direct else false;
                if (has_quirk and display.inner == .flow and !is_item) plan.bases[node] = .outer;
                return false;
            },
            else => null,
        };
        const edges = if (computed.box_sizing == .content_box) 0 else computed.padding.top + computed.padding.bottom + computed.border_widths.top + computed.border_widths.bottom;
        if (display.is_part) return is_changed;
        if (height) |px| plan.bases[node] = .{ .px = @max(px - edges, 0) };
        return is_changed;
    }

    /// Whether `page` may give its root a width, by its source.
    fn mayDeclareWidth(page: *const Page) bool {
        if (page.document.attribute(0, "style")) |declarations| if (setsWidth(declarations)) return true;
        return hasRuleOfRoots(page.sheet, setsWidth);
    }

    /// Whether `declarations` sets the width of a box.
    fn setsWidth(declarations: []const u8) bool {
        return std.ascii.findIgnoreCase(declarations, "width") != null or std.ascii.findIgnoreCase(declarations, "inline-size") != null;
    }

    /// The element whose `overflow` applies to the viewport and not to the
    /// element, by what the cascade of `core`'s last frame computed: the
    /// root, or the body of an HTML page whose root is `visible`, or null
    /// when both are (css-overflow-3 §overflow-propagation). The window cuts
    /// what the viewport would.
    fn overflowSource(plan: *const Plan, arena: Allocator, core: anytype) Allocator.Error!?Document.Index {
        if (try plan.isClipping(arena, core, 0)) return 0;
        const body = plan.bodyOf() orelse return null;
        return if (!plan.mayContain(body) and try plan.isClipping(arena, core, body)) body else null;
    }

    /// The body of an HTML page, or null.
    fn bodyOf(plan: *const Plan) ?Document.Index {
        const document = &plan.page.document;
        if (!document.isHtml(0, "html")) return null;
        var children = document.children(0);
        while (children.next()) |child| {
            if (document.kind(child) == .element and document.isHtml(child, "body")) return child;
        }
        return null;
    }

    /// Whether the root or `body` may be contained, which keeps what the body
    /// declares its own (css-contain-2 §contain-property).
    fn mayContain(plan: *const Plan, body: Document.Index) bool {
        for ([_]Document.Index{ 0, body }) |node| {
            if (plan.page.document.attribute(node, "style")) |declarations| if (setsContain(declarations)) return true;
        }
        return hasRuleOfRoots(plan.page.sheet, setsContain);
    }

    /// Whether `sets` holds for the declarations of a rule of `sheet` whose
    /// selector names the root or the body. Read from the source, since zui
    /// computes no containment but that of size.
    fn hasRuleOfRoots(sheet: []const u8, comptime sets: fn ([]const u8) bool) bool {
        var at: usize = 0;
        while (std.mem.findScalarPos(u8, sheet, at, '{')) |open| {
            const close = std.mem.findAnyPos(u8, sheet, open + 1, "{}") orelse sheet.len;
            const start = if (std.mem.findLastAny(u8, sheet[0..open], "{}")) |i| i + 1 else 0;
            at = open + 1;
            if (!sets(sheet[open + 1 .. close])) continue;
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

    /// Whether `node` is content of a ruby, whose blocks are inline-level and
    /// where no `br` or `wbr` ends a line.
    fn isInRuby(plan: *const Plan, node: Document.Index) bool {
        var at = node;
        while (plan.page.document.parent(at)) |parent| : (at = parent) {
            if (plan.rubies[parent] != .none) return true;
            const display = plan.displays[parent];
            if (display.outer != .contents and (display.outer != .inline_box or display.is_out_of_flow)) return false;
        }
        return false;
    }

    fn isAnnotation(plan: *const Plan, node: Document.Index) bool {
        return plan.rubies[node] == .annotation;
    }

    /// Whether `node` is an image that names no picture.
    fn showsNothing(plan: *const Plan, node: Document.Index) bool {
        const bytes = plan.pictures.get(node) orelse return false;
        return bytes.len == 0;
    }

    /// Whether `node` is an inline box in flow, or an element of `display:
    /// contents`, that holds a block, by what the cascade said.
    pub fn isBroken(plan: *const Plan, node: Document.Index) bool {
        const display = plan.displays[node];
        if (!plan.is_known[node] or display.is_out_of_flow) return false;
        return (display.outer == .inline_box or display.outer == .contents) and plan.hasBlockInside(node) and !plan.isUnbroken(node);
    }

    /// Whether `node` is an inline box whose blocks the library breaks the
    /// lines of its paragraph around: one that others stand against, which stays
    /// one box for them, or one with a generated block, which no part of it
    /// could hold.
    fn isUnbroken(plan: *const Plan, node: Document.Index) bool {
        const display = plan.displays[node];
        const is_whole = display.is_offset or display.is_anchor or plan.has_block_part[node];
        return is_whole and display.outer == .inline_box and plan.hasPlainBlocks(node);
    }

    /// Whether every block in the inline boxes from `node` in is a block
    /// container or a table, which clears no float and holds nothing that spans
    /// the columns around it.
    fn hasPlainBlocks(plan: *const Plan, node: Document.Index) bool {
        var children = plan.page.document.children(node);
        while (children.next()) |child| {
            if (plan.page.document.kind(child) != .element) continue;
            const display = plan.displays[child];
            if (display.outer == .none or display.is_out_of_flow) continue;
            if (display.is_part or plan.clears[child] != .none or plan.holdsSpanner(child)) return false;
            switch (display.outer) {
                .block => if (display.inner == .direct) return false,
                .inline_box, .contents => if (!plan.hasPlainBlocks(child)) return false,
                .none, .atomic => {},
            }
        }
        return true;
    }

    /// Whether `node` or an element in it spans the columns around it.
    fn holdsSpanner(plan: *const Plan, node: Document.Index) bool {
        if (plan.is_spanner[node]) return true;
        var children = plan.page.document.children(node);
        while (children.next()) |child| {
            if (plan.page.document.kind(child) == .element and plan.holdsSpanner(child)) return true;
        }
        return false;
    }

    /// Whether `node` is an inline box, also where it holds a block and so is
    /// declared as no box.
    fn isInlineBox(plan: *const Plan, node: Document.Index) bool {
        return plan.is_inline_box[node] or plan.displays[node].outer == .inline_box;
    }

    /// Whether `node`, an inline box or an element of `display: contents`,
    /// holds a block-level box in flow. In an inline box, a part of a table is
    /// in an inline table.
    fn hasBlockInside(plan: *const Plan, node: Document.Index) bool {
        return plan.hasBlockAmong(node, plan.isInlineBox(node));
    }

    fn hasBlockAmong(plan: *const Plan, node: Document.Index, is_inline: bool) bool {
        if (plan.has_block_part[node]) return true;
        var children = plan.page.document.children(node);
        while (children.next()) |child| {
            if (plan.page.document.kind(child) != .element) continue;
            const display = plan.displays[child];
            if (display.outer == .none or display.is_out_of_flow) continue;
            switch (display.outer) {
                .block => if (!is_inline or !display.is_part) return true,
                .inline_box, .contents => if (plan.hasBlockAmong(child, is_inline or plan.isInlineBox(child)) and !plan.isUnbroken(child)) return true,
                .none, .atomic => {},
            }
        }
        return false;
    }

    /// Whether a box out of flow that would stand on a line is a child of `node`.
    fn holdsPlacedLine(plan: *const Plan, node: Document.Index) bool {
        var children = plan.page.document.children(node);
        while (children.next()) |child| {
            if (plan.page.document.kind(child) == .element and plan.displays[child].isPlacedOnLine()) return true;
        }
        return false;
    }

    /// Whether an element in flow or a text that is not white space alone is a
    /// child of `node`.
    fn hasContent(plan: *const Plan, node: Document.Index) bool {
        const document = &plan.page.document;
        var children = document.children(node);
        while (children.next()) |child| {
            if (document.kind(child) == .text) {
                if (!isSpace(document.text(child))) return true;
                continue;
            }
            const display = plan.displays[child];
            if (display.outer != .none and !display.is_out_of_flow) return true;
        }
        return false;
    }
};

/// The boxes of `::before` and `::after` in the flow of one element.
const Parts = struct {
    has_block: bool = false,
    has_inline: bool = false,
    joins_text: bool = false,
    starts_with_block: bool = false,
    /// Whether it has an outside marker.
    has_marker: bool = false,
};

/// Which boxes of `::before` and of `::after` the cascade of `core`'s last
/// frame made for the element at `tape_node`.
fn partsOf(arena: Allocator, core: anytype, tape_node: u32) Allocator.Error!Parts {
    var parts: Parts = .{};
    const tape = &core.views.items(.tape)[0];
    for (Tape.generatedBoxes(tape.nodes.slice(), tape_node), 0..) |made, kind| {
        const node = made orelse continue;
        const computed = try zui.inspect.origins.computedOf(arena, core, .{ .view = 0, .node = node });
        const position: style.Position = if (computed.placement) |placement| placement.position else .static;
        const display: Display = .of(computed.display, computed.float, position);
        // An outside marker needs no line of its own beside content.
        if (kind == @backingInt(Tape.Generated.marker) and display.outer != .inline_box) {
            parts.has_marker = display.outer != .none;
            continue;
        }
        if (display.is_out_of_flow) continue;
        switch (display.outer) {
            .block => {
                parts.has_block = true;
                if (kind == @backingInt(Tape.Generated.before)) parts.starts_with_block = true;
            },
            .inline_box, .atomic => {
                parts.has_inline = true;
                if (kind != @backingInt(Tape.Generated.marker)) parts.joins_text = true;
            },
            .none, .contents => {},
        }
    }
    return parts;
}

/// Whether a box of the style `computed` keeps a line that holds nothing else
/// of it, for what it has on its left or its right (css-inline-3 §2.1).
fn hasEdges(computed: anytype) bool {
    const lengths = [_]f32{ computed.border_widths.left, computed.border_widths.right, computed.padding.left, computed.padding.right };
    for (lengths) |length| if (length != 0) return true;
    return !std.meta.eql(computed.margin_left, .zero) or !std.meta.eql(computed.margin_right, .zero);
}

/// Whether the element at `node` of `tape` draws lines across the text inside
/// it.
fn isDecorating(tape: *const Tape, node: u32) bool {
    const decor = tape.decorOf(node) orelse return false;
    const index = tape.decors.items[decor].effect.text_decoration;
    return index != 0 and !std.meta.eql(tape.decorations.?.entries.items[index - 1].declared.line, .none);
}

/// Whether an element of `computed` has a filter, which makes it the containing
/// block of what is out of flow in it (filter-effects-1 §5), or a mask, which
/// covers all of it at once.
fn isFiltered(computed: anytype) bool {
    const layers = computed.layers orelse return false;
    if (layers.images) |images| if (images.hasMask()) return true;
    return layers.filter.len != 0 or layers.backdrop_filter.len != 0;
}

/// Whether the element at `node` of `tape` draws its picture as the file
/// stores it, whatever way up the file says it is.
fn isStored(tape: *const Tape, node: u32) bool {
    const decor = tape.decorOf(node) orelse return false;
    const images = tape.decors.items[decor].effect.images orelse return false;
    return images.turn == .none;
}

/// Whether each fragment of the element at `node` of `tape` repeats its edges.
fn isCloned(tape: *const Tape, node: u32) bool {
    const paragraphs = tape.paragraphScratch() orelse return false;
    return paragraphs.isCloned(node);
}

/// The spacing that the cascade of `core`'s last frame gave the element at
/// `tape_node`.
fn spacingOf(core: anytype, tape_node: u32) style.TextSpacing {
    const styles = core.styles orelse return .{};
    const group = styles.groupAt(0, tape_node) orelse return .{};
    return core.groups.spacingOf(core.groups.get(group).spacing);
}

/// Whether `node` is a place where a line ends or may end.
fn isBreak(document: *const Document, node: Document.Index) bool {
    return isLineBreak(document, node) or (document.namespace(node) == .html and std.mem.eql(u8, document.name(node), "wbr"));
}

/// Whether the cascade computed a `text-align` other than `start` for the
/// element at `tape_node`.
fn isAligned(core: anytype, tape_node: u32) bool {
    const styles = core.styles orelse return false;
    const aligns = styles.views.items[0].aligns.items;
    return tape_node < aligns.len and aligns[tape_node] != .start;
}

/// Whether a sheet gives the element at `tape_node` an `anchor-name`.
fn isAnchor(tape: *const Tape, tape_node: u32) bool {
    const anchors = tape.anchors() orelse return false;
    const entry = anchors.find(tape_node) orelse return false;
    return entry.properties.anchor_name.len != 0;
}

/// Whether `node` is one of the elements of HTML that `display: contents`
/// takes away whole, as `none` does (css-display-3 §unbox-html).
fn isUnboxedWhole(document: *const Document, node: Document.Index) bool {
    if (document.namespace(node) != .html) return false;
    const names = [_][]const u8{ "br", "wbr", "meter", "progress", "canvas", "embed", "object", "audio", "iframe", "img", "video", "frame", "frameset", "input", "textarea", "select" };
    for (names) |name| {
        if (std.mem.eql(u8, document.name(node), name)) return true;
    }
    return false;
}

/// Whether `node` is one of the lists of HTML, which the user agent sheet starts
/// a counter for.
fn isList(document: *const Document, node: Document.Index) bool {
    if (document.namespace(node) != .html) return false;
    const name = document.name(node);
    return std.mem.eql(u8, name, "ol") or std.mem.eql(u8, name, "ul") or std.mem.eql(u8, name, "menu");
}

fn isLineBreak(document: *const Document, node: Document.Index) bool {
    return document.namespace(node) == .html and std.mem.eql(u8, document.name(node), "br");
}

/// Whether a text right inside `node` is white space alone.
fn holdsSpace(document: *const Document, node: Document.Index) bool {
    var children = document.children(node);
    while (children.next()) |child| {
        if (document.kind(child) == .text and isSpace(document.text(child))) return true;
    }
    return false;
}

/// Where a popover stands that no anchor of the program places: against the
/// window, as the sheets say (css-position-4 §2).
const in_top_layer: style.Position = .{ .anchored = .{ .to = @fromBackingInt(0), .is_fixed = true } };

/// The box of element `node`, with the tag, id, classes, attributes and
/// states that selectors read.
fn boxOf(arena: Allocator, page: *const Page, node: Document.Index) Allocator.Error!style.Box {
    const document = &page.document;
    var box: style.Box = .{ .tag = .fromName(document.name(node)) };
    const attributes = document.attributesOf(node);
    const style_number = page.styles.get(node);
    const auto_direction = autoDirection(document, node);
    const extra = @as(usize, @intFromBool(style_number != null)) + @intFromBool(auto_direction != null);
    const declared = try arena.alloc(style.Attribute, attributes.len + extra);
    for (declared[0..attributes.len], attributes) |*out, attribute| {
        out.* = .{ .name = .fromName(attribute.name.of(document.bytes)), .value = attribute.value.of(document.bytes) };
    }
    if (style_number) |number| declared[attributes.len] = .{
        .name = .fromName(Page.style_attribute),
        .value = try arena.print("{d}", .{number}),
    };
    if (auto_direction) |direction| declared[declared.len - 1] = .{
        .name = .fromName(direction_attribute),
        .value = switch (direction) {
            .left_to_right => "ltr",
            .right_to_left => "rtl",
        },
    };
    box.attributes = declared;
    // An element that a script moves or puts others beside stays itself.
    if (document.origin(node)) |from| box.id = .index(from);
    if (document.attribute(node, "id")) |id| if (id.len != 0) {
        box.id = zui.css.match.Index.idFromName(id);
    };
    // What the page can focus takes the focus in zui too.
    const has_place = if (document.attribute(node, "tabindex")) |index| index.len != 0 else false;
    const is_link = document.attribute(node, "href") != null and (document.isHtml(node, "a") or document.isHtml(node, "area"));
    box.focusable = has_place or is_link;
    if (document.attribute(node, states.popover) != null) {
        box.position = in_top_layer;
        box.states.insert(.popover_open);
    }
    // It keeps its place in the top layer when elements before it come or go.
    if (box.id == .none and (box.states.contains(.popover_open) or document.attribute(node, states.modal) != null)) box.id = .index(document.origin(node).?);
    if (document.attribute(node, "class")) |classes| {
        var list: std.ArrayList(Tape.Class) = .empty;
        var it = std.mem.tokenizeAny(u8, classes, " \t\n\r\x0c");
        while (it.next()) |class| try list.append(arena, .fromName(class));
        box.classes = list.items;
    }
    if (document.namespace(node) == .html) {
        const name = document.name(node);
        if (std.mem.eql(u8, name, "a") or std.mem.eql(u8, name, "area")) if (document.attribute(node, "href")) |href| {
            // The page itself is the one place that has been visited.
            box.states.insert(if (href.len == 0) .visited else .link);
        };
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

/// The attribute that the user agent sheet reads the direction of an
/// element with `dir=auto` from.
const direction_attribute = "zui-wpt-dir";

/// The attribute of a root that uses the direction of the body.
const body_direction_attribute = "zui-wpt-body-dir";

/// The attribute of a `th` whose parent has a `text-align` for it to inherit,
/// without which the user agent sheet centers it (HTML §15.3.8).
const aligned_attribute = "zui-wpt-aligned";

/// The attributes that the user agent sheet reads the font size of an element's
/// generated content from, in pixels, in the order of `Tape.Generated`.
const generated_size_attributes = [_][]const u8{ "zui-wpt-before-size", "zui-wpt-after-size", "zui-wpt-marker-size" };

/// `box` with `attribute` after its own.
fn withAttribute(arena: Allocator, box: style.Box, attribute: style.Attribute) Allocator.Error!style.Box {
    return box.with(.{ .attributes = try std.mem.concat(arena, style.Attribute, &.{ box.attributes, &.{attribute} }) });
}

/// The direction HTML §3.2.6.4 gives element `node` where its `dir` is
/// `auto`, or where it is a `bdi` with no `dir`: that of the first strong
/// character inside it, and left to right with none. Null for any other
/// element.
fn autoDirection(document: *const Document, node: Document.Index) ?zui.text.bidi.Direction {
    if (document.namespace(node) != .html) return null;
    if (document.attribute(node, "dir")) |value| {
        if (!std.ascii.eqlIgnoreCase(value, "auto")) return null;
    } else if (!std.mem.eql(u8, document.name(node), "bdi")) return null;
    return firstStrong(document, node) orelse .left_to_right;
}

/// The direction of the first strong character inside `node`, passing over
/// the elements that HTML §3.2.6.4 passes over.
fn firstStrong(document: *const Document, node: Document.Index) ?zui.text.bidi.Direction {
    var children = document.children(node);
    while (children.next()) |child| {
        if (document.kind(child) == .text) {
            var code_points = (std.unicode.Utf8View.init(document.text(child)) catch continue).iterator();
            while (code_points.nextCodepoint()) |code_point| switch (zui.text.bidi.classOf(code_point)) {
                .left_to_right => return .left_to_right,
                .right_to_left, .right_to_left_arabic => return .right_to_left,
                else => {},
            };
            continue;
        }
        if (document.kind(child) != .element or document.attribute(child, "dir") != null) continue;
        const skipped = [_][]const u8{ "bdi", "script", "style", "textarea" };
        const is_skipped = for (skipped) |name| {
            if (std.mem.eql(u8, document.name(child), name)) break true;
        } else false;
        if (is_skipped) continue;
        if (firstStrong(document, child)) |direction| return direction;
    }
    return null;
}

/// The value of a `span`, `colspan` or `rowspan` attribute, as HTML §4.9 reads it,
/// where 0 stands for `zero`.
fn span(value: ?[]const u8, zero: u16, max: u16) u16 {
    const text = std.mem.trim(u8, value orelse return 1, " \t\n\r\x0c");
    const parsed = std.fmt.parseInt(u16, text, 10) catch return 1;
    return if (parsed == 0) zero else @min(parsed, max);
}

/// What `node` displays as by its tag and its `style` attribute, before the
/// cascade says. An element that is not HTML's is guessed a block, which
/// stands in no anonymous paragraph, so that a sheet's `>` and `+` see it
/// where the document has it when they first say what it displays as.
fn guess(document: *const Document, node: Document.Index) Display {
    var display: ComputedDisplay = if (document.namespace(node) == .html) tag_displays.get(document.name(node)) orelse .@"inline" else .block;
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
    .{ "none", .none },                               .{ "block", .block },                     .{ "inline", .@"inline" },
    .{ "inline-block", .inline_block },               .{ "flex", .flex },                       .{ "inline-flex", .inline_flex },
    .{ "grid", .grid },                               .{ "inline-grid", .inline_grid },         .{ "table", .table },
    .{ "inline-table", .inline_table },               .{ "table-cell", .table_cell },           .{ "table-row", .table_row },
    .{ "list-item", .list_item },                     .{ "flow-root", .flow_root },             .{ "contents", .contents },
    .{ "table-caption", .table_caption },             .{ "table-row-group", .table_row_group }, .{ "ruby", .ruby },
    .{ "ruby-base", .ruby_base },                     .{ "ruby-text", .ruby_text },             .{ "ruby-base-container", .ruby_base_container },
    .{ "ruby-text-container", .ruby_text_container }, .{ "grid-lanes", .grid_lanes },           .{ "inline-grid-lanes", .inline_grid_lanes },
});

/// Whether an element of the style `computed` has an image behind it.
fn hasImages(computed: Computed) bool {
    if (computed.gradient != null) return true;
    const layers = computed.layers orelse return false;
    for (layers.backgrounds) |layer| if (layer.image != .none) return true;
    return false;
}

/// Whether `layers` have images, each of which has its place and its size
/// whatever the height of the element.
fn areFromTop(layers: []const style.Background) bool {
    var has_image = false;
    for (layers) |layer| {
        if (layer.image != .none) has_image = true;
        const is_picture = switch (layer.image) {
            .none => continue,
            .url, .picture => true,
            else => false,
        };
        const height = switch (layer.size) {
            .contain, .cover => return false,
            .size => |size| size.height,
        };
        const has_height = switch (height) {
            .auto => is_picture,
            .length => |length| length.percent == 0,
            .calculation => false,
        };
        const is_tiled = layer.repeat_y == .repeat or layer.repeat_y == .no_repeat;
        if (!has_height or !is_tiled or layer.position.y.percent != 0 or layer.attachment != .scroll) return false;
    }
    return has_image;
}

/// `value` with all that it points at in `arena`.
fn copied(arena: Allocator, value: anytype) Allocator.Error!@TypeOf(value) {
    const T = @TypeOf(value);
    switch (@typeInfo(T)) {
        .optional => return if (value) |one| try copied(arena, one) else null,
        .pointer => |pointer| switch (pointer.size) {
            .one => {
                const made = try arena.create(pointer.child);
                made.* = try copied(arena, value.*);
                return made;
            },
            .slice => {
                const made = try arena.dupe(pointer.child, value);
                for (made) |*one| one.* = try copied(arena, one.*);
                return made;
            },
            .many, .c => comptime unreachable,
        },
        .@"struct" => |container| {
            var made = value;
            if (container.layout != .auto) return made;
            inline for (container.field_names) |name| @field(made, name) = try copied(arena, @field(value, name));
            return made;
        },
        .@"union" => switch (value) {
            inline else => |payload, tag| return @unionInit(T, @tagName(tag), try copied(arena, payload)),
        },
        else => return value,
    }
}

/// The box of an anonymous paragraph, which no selector counts: a block
/// whose box properties are their initial values, set so that they beat a
/// sheet's `*` rule.
const anonymous: style.Box = (style.Box{}).with(.{
    .tag = zui.css.tree.anonymous,
    .display = .block,
    .margin = .{},
    .padding = .{},
    .border = .{ .widths = .{} },
    .background = .transparent,
    .float = .none,
    .clear = .none,
    .position = .static,
    .justify_self = .normal,
});

/// `anonymous` for a paragraph after another block, which the sheet of the
/// loader gives no indent.
const later_anonymous: style.Box = anonymous.with(.{
    .attributes = &.{.{ .name = .named(part_attribute), .value = "later" }},
});

/// The window's root around a page's root that has a width or a place of its
/// own (CSS 2.2 §10.1).
const initial_containing_block: style.Box = anonymous.with(.{
    .display = .flow_root,
    .width = .fill,
    .height = .fill,
    .attributes = &.{.{ .name = .named(window_attribute), .value = "" }},
});

/// The attribute by which the user agent sheet gives the window's root the
/// initial font, which the page's root may inherit.
const window_attribute = "zui-wpt-window";

/// `initial_containing_block` around a root whose text runs from right to
/// left, which it takes over (css-writing-modes-4 §8).
const reversed_containing_block: style.Box = initial_containing_block.with(.{
    .attributes = &.{ .{ .name = .named(window_attribute), .value = "" }, .{ .name = .named(direction_attribute), .value = "rtl" } },
});

/// What the window's root takes from the page's root that stands inside it.
const PlacedRoot = struct {
    size: f32,
    /// Whether its text runs from right to left.
    is_reversed: bool,
};

/// Has the layout note the area of each item of a grid in the tape of `ui`,
/// which the used margins of the item are shares of.
fn noteAreas(ui: *zui.Ui) !void {
    const gpa = ui.core.gpa;
    if (ui.tape.layout_scratch == null) {
        const scratch = try gpa.create(zui.Tape.LayoutScratch);
        scratch.* = .{ .gpa = gpa };
        ui.tape.layout_scratch = scratch;
    }
    ui.tape.layout_scratch.?.grid_areas.has_every_item = true;
}

/// The root view of a test's window: the page's root element and all
/// inside it.
pub const Root = struct {
    pub const Props = struct { plan: *Plan };

    pub fn render(_: *Root, ui: *zui.Ui, props: Props) !void {
        @memset(props.plan.tape_nodes, Plan.no_node);
        if (props.plan.page.selectors.len != 0) try noteAreas(ui);
        var walk: Walk = .{ .ui = ui, .plan = props.plan, .document = &props.plan.page.document };
        if (!props.plan.page.scrolls_window) return walk.page();
        // The window scrolls inside a column of its size, since what scrolls
        // the first element of a view moves what is fixed in it.
        const column = ui.open(anonymous.with(.{ .display = .flex, .direction = .column, .width = .fill, .height = .fill }));
        defer ui.close(column);
        const viewport = ui.open(anonymous.with(.{ .display = .flow_root, .position = .relative, .width = .fill, .height = .fill, .scroll = .both }));
        defer ui.close(viewport);
        walk.page();
    }
};

/// The view of one element of a page that is cut into views, and of all inside
/// it that no other view declares.
const Cut = struct {
    pub const Props = struct { plan: *Plan, node: Document.Index, revision: u64 };

    pub fn render(_: *Cut, ui: *zui.Ui, props: Props) !void {
        if (props.plan.page.selectors.len != 0) try noteAreas(ui);
        var walk: Walk = .{ .ui = ui, .plan = props.plan, .document = &props.plan.page.document, .top = props.node };
        walk.block(props.node);
    }
};

const Class = enum { space, inline_level, block_level, neutral };

/// One child of a block container, or one of the ends of an inline box that
/// breaks around a block.
const Step = union(enum) {
    /// An inline-level child, a text or a box out of flow.
    item: Document.Index,
    /// The first of the parts of a table that an inline table holds.
    parts: Document.Index,
    block: Document.Index,
    enter: Document.Index,
    leave: Document.Index,
};

/// The inline boxes that break around the block being declared, outermost
/// first.
const Around = struct {
    nodes: [max]Document.Index = undefined,
    len: usize = 0,

    const max = 32;

    fn push(around: *Around, node: Document.Index) void {
        around.nodes[around.len] = node;
        around.len += 1;
    }

    fn slice(around: *const Around) []const Document.Index {
        return around.nodes[0..around.len];
    }
};

/// Which part of a broken inline box an element stands for, or that it holds
/// the blocks between two of them, whose parent box is an inline box or, for
/// an element of `display: contents` in none, the box around it.
const Part = enum { start, middle, end, blocks, contents };

/// The attribute that the user agent sheet reads a `Part` from.
const part_attribute = "zui-wpt-part";

/// The attribute of the root of a page in quirks mode.
const quirks_attribute = "zui-wpt-quirks";

/// The attribute of a part that keeps both edges of its box.
const cloned_attribute = "zui-wpt-cloned";

/// The least line height, which is not `normal` as 0 is.
const no_line_height = std.math.floatMin(f32);

const Walk = struct {
    ui: *zui.Ui,
    plan: *Plan,
    document: *const Document,
    /// The element that the view being declared starts with, or null in the
    /// window's root view.
    top: ?Document.Index = null,

    /// Declares the page's root, inside the initial containing block where it
    /// has a width or a place of its own.
    fn page(walk: *Walk) void {
        const ui = walk.ui;
        const placed = walk.plan.placed_root orelse return walk.block(0);
        const around = ui.open(if (placed.is_reversed) reversed_containing_block else initial_containing_block);
        defer ui.close(around);
        // `rem` measures the first element of the window.
        ui.styleText(.{ .size = placed.size });
        walk.block(0);
    }

    fn open(walk: *Walk, node: Document.Index) Tape.Node {
        walk.backdrop(node);
        const is_modal = walk.document.attribute(node, states.modal) != null;
        const opened = if (is_modal) walk.ui.openModal(walk.plan.boxes[node], .{}).node else walk.ui.open(walk.plan.boxes[node]);
        walk.styleLine(node);
        walk.plan.tape_nodes[node] = @backingInt(opened);
        return opened;
    }

    /// Opens inline box `node`, which holds a block, as an element with no
    /// box of its own, whose children are its parent's, over what a sheet
    /// displays it as.
    fn openBroken(walk: *Walk, node: Document.Index, part: ?Part) Tape.Node {
        // A positioned one stays the containing block of its blocks, which its
        // offset moves too, and one that draws lines draws them across the
        // text of its blocks (css-text-decor-4 §2), as no element without a
        // box does. One in a 3D space keeps its blocks out of the space, since
        // it is their parent (css-transforms-2 §3d-rendering-contexts). A list
        // counts its items, as no element without a box does.
        const own = walk.plan.boxes[node];
        const has_box = walk.plan.displays[node].is_offset or walk.plan.is_decorating[node] or isList(walk.document, node) or
            (walk.plan.isInlineBox(node) and walk.plan.is_space[walk.document.parent(node).?]);
        const box = if (!has_box) own.with(.{ .display = .contents }) else own.with(.{
            // Outside a paragraph it lays out as a block, and its blocks
            // take a percent height from the block around it.
            .display = .@"inline",
            .margin = .{},
            .padding = .{},
            .border = .{ .widths = .{} },
            .background = .transparent,
        });
        const opened = walk.ui.open(if (part) |which| walk.partOf(node, box, which) else box);
        walk.styleFont(node);
        walk.plan.tape_nodes[node] = @backingInt(opened);
        return opened;
    }

    /// Declares what stands behind `node` where that is a popover that is open,
    /// as `Ui.openModal` does for a dialog.
    fn backdrop(walk: *Walk, node: Document.Index) void {
        if (walk.document.attribute(node, states.popover) == null) return;
        walk.ui.close(walk.ui.open(.{
            .id = .index(~@as(u64, walk.document.origin(node).?)),
            .tag = zui.modal.backdrop_tag,
            .position = in_top_layer,
            .inset = &style.Inset.zero,
            .width = .{ .percent = 1 },
            .height = .{ .percent = 1 },
        }));
        walk.ui.core.overlays.has_backdrop = true;
    }

    fn openParagraph(walk: *Walk, node: Document.Index) Tape.Node {
        walk.backdrop(node);
        const opened = walk.ui.openParagraph(walk.plan.boxes[node], .{});
        walk.styleLine(node);
        walk.plan.tape_nodes[node] = @backingInt(opened);
        return opened;
    }

    /// Gives element `node`, which was just opened, its font size, and its line
    /// height in a page in quirks mode: none where it holds no text of its own (Quirks Mode
    /// Standard, the line height calculation quirk).
    fn styleLine(walk: *Walk, node: Document.Index) void {
        walk.styleFont(node);
        const own = walk.plan.line_heights[node] orelse return;
        const counts = if (isLineBreak(walk.document, node)) walk.startsLine(node) else walk.plan.has_inline_part[node] or walk.holdsText(node);
        walk.ui.styleText(.{ .line_height = if (counts) own else no_line_height });
    }

    /// Gives element `node`, which was just opened, the size that browsers give
    /// its font where the cascade gave another.
    fn styleFont(walk: *Walk, node: Document.Index) void {
        if (walk.plan.font_sizes[node]) |size| walk.ui.styleText(.{ .size = size });
    }

    /// Whether `node` holds a text of its own that a line shows.
    fn holdsText(walk: *const Walk, node: Document.Index) bool {
        var children = walk.document.children(node);
        while (children.next()) |child| {
            if (walk.document.kind(child) == .text and walk.classOf(child) == .inline_level) return true;
        }
        return false;
    }

    /// Whether nothing stands before `node` on its line.
    fn startsLine(walk: *const Walk, node: Document.Index) bool {
        const parent = walk.document.parent(node) orelse return true;
        var is_first = true;
        var siblings = walk.document.children(parent);
        while (siblings.next()) |sibling| {
            if (sibling == node) break;
            switch (walk.classOf(sibling)) {
                .inline_level => is_first = walk.document.kind(sibling) == .element and isLineBreak(walk.document, sibling),
                .block_level => is_first = true,
                .space, .neutral => {},
            }
        }
        return is_first and (!walk.plan.isInlineBox(parent) or walk.startsLine(parent));
    }

    /// Declares element `node` as a block-level box, or as an item of a
    /// flex, grid or table container.
    fn block(walk: *Walk, node: Document.Index) void {
        if (walk.plan.revisions.len != 0 and walk.plan.revisions[node] != 0 and walk.top != node) {
            const props: Cut.Props = .{ .plan = walk.plan, .node = node, .revision = walk.plan.revisions[node] };
            _ = walk.ui.mount(Cut, props, anonymous.with(.{ .id = .index(node) }));
            return;
        }
        const display = walk.plan.displays[node];
        if (display.outer == .none or walk.isHidden(node)) return walk.unboxed(node);
        if (walk.plan.pictures.get(node)) |bytes| return walk.picture(node, bytes);
        switch (display.inner) {
            .flow => walk.flow(node),
            .direct, .table => {
                const opened = walk.open(node);
                defer walk.ui.close(opened);
                if (display.inner == .direct) walk.items(node) else walk.tableParts(node);
            },
        }
    }

    /// Declares element `node` as the picture that `bytes` hold, and nothing
    /// when they do not decode.
    fn picture(walk: *Walk, node: Document.Index, bytes: []const u8) void {
        const tape_node = walk.ui.nodes.len;
        // One that names no picture has no natural size (HTML §15.4.2).
        if (bytes.len == 0) {
            walk.ui.is_replaced = true;
            const opened = walk.open(node);
            walk.ui.is_replaced = false;
            return walk.ui.close(opened);
        }
        const shown = walk.ui.image(.{ .bytes = bytes }, walk.plan.boxes[node], .{});
        if (shown == .shown) walk.plan.tape_nodes[node] = @intCast(tape_node);
    }

    /// Declares element `node`, which makes no box, and the elements inside
    /// it where a selector may ask for them.
    fn unboxed(walk: *Walk, node: Document.Index) void {
        const opened = walk.open(node);
        defer walk.ui.close(opened);
        if (!walk.plan.asks_has or walk.isHidden(node)) return;
        var children = walk.document.children(node);
        while (children.next()) |child| if (walk.document.kind(child) != .text) walk.unboxed(child);
    }

    /// Whether the walk declares `node` with no children: the head and
    /// what lives in it, whose texts are not content unless the page's sheet
    /// gives them a box.
    fn isHidden(walk: *const Walk, node: Document.Index) bool {
        if (walk.document.namespace(node) != .html or walk.plan.displays[node].outer != .none) return false;
        const name = walk.document.name(node);
        return std.mem.eql(u8, name, "head") or std.mem.eql(u8, name, "style") or std.mem.eql(u8, name, "script") or std.mem.eql(u8, name, "title");
    }

    /// Declares block container `node`: a paragraph when all its content is
    /// inline, and otherwise its blocks with a paragraph around each run of
    /// inline content.
    fn flow(walk: *Walk, node: Document.Index) void {
        var has_inline = walk.plan.has_inline_part[node];
        var has_block = walk.plan.has_block_part[node];
        var children = walk.document.children(node);
        while (children.next()) |child| switch (walk.classOf(child)) {
            .inline_level => {
                has_inline = true;
                if (walk.plan.clears[child] != .none) has_block = true;
            },
            .block_level => has_block = true,
            .space => if (walk.plan.asks_empty) {
                has_inline = true;
            },
            .neutral => {},
        };
        // A generated box on a line joins the text beside it only in one
        // paragraph with the blocks.
        const is_modal = walk.document.attribute(node, states.modal) != null;
        if (has_inline and !is_modal and (!has_block or (walk.plan.joins_text[node] and walk.plan.hasPlainBlocks(node)))) {
            const opened = walk.openParagraph(node);
            defer walk.ui.closeParagraph(opened);
            walk.inlineItems(node + 1, walk.document.end(node));
            return;
        }
        const opened = walk.open(node);
        defer walk.ui.close(opened);
        walk.blocks(node);
    }

    /// Declares the children of `node`, one of which is block-level or a `br`
    /// that clears floats, which an empty block after its line does: each
    /// block, and a paragraph around each run of inline content. An inline
    /// box that holds a block breaks around it (CSS 2.2 §9.2.1.1): what
    /// stands in each run is a part of it, and an element with no box holds
    /// the blocks between two runs, for what they inherit.
    fn blocks(walk: *Walk, node: Document.Index) void {
        const steps = walk.stepsOf(node) catch @panic("OOM");
        var around: Around = .{};
        var holders: Holders = .{};
        var start: usize = 0;
        const indents_all = walk.plan.indents_each_line[node];
        var is_first = indents_all or !walk.plan.starts_with_block[node];
        for (steps, 0..) |step, i| switch (step) {
            .item => |child| if (walk.plan.clears[child] != .none) {
                walk.run(steps[start .. i + 1], &around, &holders, is_first);
                start = i + 1;
                is_first = indents_all;
                holders.keep(walk, 0);
                walk.ui.close(walk.ui.open(anonymous.with(.{ .clear = walk.plan.clears[child] })));
            },
            .parts, .enter, .leave => {},
            .block => |child| {
                walk.run(steps[start..i], &around, &holders, is_first);
                start = i + 1;
                is_first = indents_all;
                walk.blockAround(child, around, &holders);
            },
        };
        walk.run(steps[start..], &around, &holders, is_first);
        holders.keep(walk, 0);
    }

    /// Declares element `node`, which starts no line, inside the broken inline
    /// boxes of `around`, each of which stays open in `holders`.
    fn blockAround(walk: *Walk, node: Document.Index, around: Around, holders: *Holders) void {
        const nodes = around.slice();
        holders.keep(walk, std.mem.findDiff(Document.Index, holders.nodes[0..holders.len], nodes) orelse nodes.len);
        for (nodes[holders.len..]) |holder| holders.open(walk, holder);
        if (walk.classOf(node) == .block_level and walk.plan.isBroken(node) and !walk.isHidden(node)) walk.broken(node) else walk.block(node);
    }

    /// The elements open around blocks for the broken inline boxes that hold
    /// them, outermost first.
    const Holders = struct {
        nodes: [Around.max]Document.Index = undefined,
        opened: [Around.max]Tape.Node = undefined,
        len: usize = 0,

        fn open(holders: *Holders, walk: *Walk, node: Document.Index) void {
            holders.nodes[holders.len] = node;
            const is_inline = for (holders.nodes[0 .. holders.len + 1]) |holder| {
                if (walk.plan.isInlineBox(holder)) break true;
            } else false;
            holders.opened[holders.len] = walk.openBroken(node, if (is_inline) .blocks else .contents);
            holders.len += 1;
        }

        /// Closes each past the first `count`.
        fn keep(holders: *Holders, walk: *Walk, count: usize) void {
            while (holders.len > count) {
                holders.len -= 1;
                walk.ui.close(holders.opened[holders.len]);
            }
        }
    };

    /// The children of `node` in order, with what each inline box that
    /// breaks around a block holds between its two ends.
    fn stepsOf(walk: *Walk, node: Document.Index) Allocator.Error![]const Step {
        var steps: std.ArrayList(Step) = .empty;
        try walk.gatherSteps(node, 0, walk.plan.isInlineBox(node) or walk.plan.isAnnotation(node), &steps);
        return steps.items;
    }

    fn gatherSteps(walk: *Walk, node: Document.Index, depth: usize, is_inline: bool, steps: *std.ArrayList(Step)) Allocator.Error!void {
        const arena = walk.plan.arena;
        const stop = walk.document.end(node);
        var next = node + 1;
        while (next < stop) {
            const child = next;
            if (is_inline and walk.isPart(child)) {
                try steps.append(arena, .{ .parts = child });
                next = walk.partsEnd(child, stop);
                continue;
            }
            next = walk.document.end(child);
            // One whose generated box is the block keeps both in one element.
            const is_broken = walk.plan.isBroken(child) and !walk.isHidden(child) and !walk.plan.has_block_part[child] and depth < Around.max;
            if (walk.classOf(child) != .block_level) {
                try steps.append(arena, .{ .item = child });
            } else if (is_broken) {
                try steps.append(arena, .{ .enter = child });
                try walk.gatherSteps(child, depth + 1, is_inline or walk.plan.isInlineBox(child), steps);
                try steps.append(arena, .{ .leave = child });
            } else {
                // A flex or grid item and a box out of flow are blocks
                // whatever a sheet displays them as (css-display-3 §2.7),
                // and none of them is a child here.
                try steps.append(arena, .{ .block = child });
            }
        }
    }

    /// Declares inline box `node`, one of whose generated boxes is a block, as
    /// no box of its own.
    fn broken(walk: *Walk, node: Document.Index) void {
        const opened = walk.openBroken(node, null);
        defer walk.ui.close(opened);
        walk.blocks(node);
    }

    /// Declares `steps`, none of them a block, inside the broken boxes of
    /// `around`: in an anonymous paragraph when one is inline or an end of a
    /// broken box, and otherwise each out-of-flow element alone. A paragraph
    /// takes the `text-indent` of the element around them where it
    /// `is_first` among the blocks, and so holds that element's first line,
    /// or where the indent moves each line after a break (css-text-3 §7.1).
    fn run(walk: *Walk, steps: []const Step, around: *Around, holders: *Holders, is_first: bool) void {
        const has_inline = for (steps) |step| switch (step) {
            .item => |node| if (walk.classOf(node) == .inline_level or (is_first and walk.isMovedWithLine(node))) break true,
            .parts => break true,
            .enter, .leave => |node| if (walk.plan.has_edges[node] or walk.plan.joins_text[node]) break true,
            .block => unreachable,
        } else false;
        if (!has_inline) {
            for (steps) |step| switch (step) {
                .item => |node| if (walk.document.kind(node) == .element) walk.blockAround(node, around.*, holders),
                .enter => |node| around.push(node),
                .leave => around.len -= 1,
                .parts, .block => unreachable,
            };
            return;
        }
        // A float before the line stands where it would in the block, and is
        // the block's child to a selector there.
        const leading = for (steps, 0..) |step, i| {
            if (step != .item) break i;
            if (walk.classOf(step.item) == .space) continue;
            if (!walk.mayFloat(step.item)) break i;
            walk.blockAround(step.item, around.*, holders);
        } else steps.len;
        holders.keep(walk, 0);
        const paragraph = walk.ui.openParagraph(if (is_first) anonymous else later_anonymous, .{ .is_anonymous = true });
        defer walk.ui.closeParagraph(paragraph);
        var opened: [Around.max]Tape.Node = undefined;
        for (around.slice(), 0..) |node, depth| opened[depth] = walk.openPart(node, if (leavesIn(steps, node)) .end else .middle);
        for (steps[leading..]) |step| switch (step) {
            .item => |node| walk.inlineItem(node),
            .parts => |node| walk.inlineTable(node, walk.partsEnd(node, walk.document.end(walk.document.parent(node).?))),
            .enter => |node| {
                opened[around.len] = walk.openPart(node, .start);
                around.push(node);
            },
            .leave => {
                around.len -= 1;
                walk.ui.close(opened[around.len]);
            },
            .block => unreachable,
        };
        for (0..around.len) |depth| walk.ui.close(opened[around.len - 1 - depth]);
    }

    /// Whether `node` is out of flow where its block moves the line that it
    /// would start (CSS 2.2 §10.3.7).
    fn isMovedWithLine(walk: *const Walk, node: Document.Index) bool {
        return walk.document.kind(node) == .element and walk.plan.displays[node].isPlacedOnLine() and walk.plan.moves_line[walk.document.parent(node).?];
    }

    /// Whether `node`, which starts a line, floats as a child of its block.
    /// Declared as one for the first time, it is on trial.
    fn mayFloat(walk: *Walk, node: Document.Index) bool {
        if (walk.document.kind(node) != .element) return false;
        if (walk.plan.displays[node].is_floating) return true;
        if (walk.plan.trials[node] != .untried or walk.classOf(node) != .inline_level or isLineBreak(walk.document, node)) return false;
        walk.plan.trials[node] = .tried;
        return true;
    }

    fn leavesIn(steps: []const Step, node: Document.Index) bool {
        for (steps) |step| {
            if (step == .leave and step.leave == node) return true;
        }
        return false;
    }

    /// Opens the part of inline box `node` that stands before, between or
    /// after its blocks.
    fn openPart(walk: *Walk, node: Document.Index, part: Part) Tape.Node {
        const box = walk.partOf(node, walk.plan.boxes[node], part);
        const opened = walk.ui.open(if (walk.plan.is_cloned[node]) walk.marked(box, cloned_attribute, "") else box);
        walk.styleFont(node);
        // An empty text carries the font of a part that holds none of its own.
        walk.ui.write("", .{});
        return opened;
    }

    /// `box` with the attribute by which the user agent sheet takes from a
    /// part of a broken inline box the edges and the generated content that
    /// another part has.
    fn partOf(walk: *Walk, node: Document.Index, box: style.Box, part: Part) style.Box {
        var own = walk.marked(box, part_attribute, @tagName(part));
        // The parts stand beside each other, and only one can have the key that
        // the element's place in the `Dom` gives.
        if (walk.document.attribute(node, "id") == null) own.id = .none;
        return own;
    }

    /// `box` with one attribute more, `name` of `value`.
    fn marked(walk: *Walk, box: style.Box, name: []const u8, value: []const u8) style.Box {
        return withAttribute(walk.plan.arena, box, .{ .name = .fromName(name), .value = value }) catch @panic("OOM");
    }

    /// Declares the children of table or part of a table `node`: each block a
    /// part, and each run of inline content an anonymous paragraph, which layout
    /// puts in a cell. White space between two parts makes no cell, even where
    /// it is preserved (CSS 2.2 §17.2.1).
    fn tableParts(walk: *Walk, node: Document.Index) void {
        const document = walk.document;
        const stop = document.end(node);
        var children = document.children(node);
        var next = children.next();
        while (next) |child| {
            const is_text = document.kind(child) == .text;
            const after = document.end(child);
            const is_between = is_text and isSpace(document.text(child)) and (after == stop or walk.classOf(after) != .inline_level);
            if (walk.classOf(child) != .inline_level or is_between) {
                if (walk.classOf(child) == .block_level and walk.plan.isBroken(child) and !walk.isHidden(child)) walk.broken(child) else if (!is_text) walk.block(child);
                next = children.next();
                continue;
            }
            const opened = walk.ui.openParagraph(anonymous, .{ .is_anonymous = true });
            defer walk.ui.closeParagraph(opened);
            while (next) |part| : (next = children.next()) switch (walk.classOf(part)) {
                .inline_level, .space => walk.inlineItem(part),
                .block_level, .neutral => break,
            };
        }
    }

    /// Declares the children of flex or grid container `node`: each element an
    /// item, and an anonymous paragraph around each run of texts that is not
    /// white space alone, which an element that makes no box does not end
    /// (css-flexbox-1 §4), nor one of `display: contents` that holds only text.
    fn items(walk: *Walk, node: Document.Index) void {
        var run_start: ?Document.Index = null;
        var run_has_text = false;
        var children = walk.document.children(node);
        while (children.next()) |child| {
            const is_text = walk.document.kind(child) == .text;
            const makes_box = !is_text and walk.plan.displays[child].outer != .none and !walk.isHidden(child);
            // A forced line break is text (css-text-3 §5.1).
            const is_break = makes_box and !walk.plan.displays[child].is_out_of_flow and isLineBreak(walk.document, child);
            if (is_break or (makes_box and walk.plan.displays[child].outer == .contents and walk.holdsTextAlone(child))) {
                if (run_start == null) run_start = child;
                run_has_text = true;
                continue;
            }
            if (makes_box) {
                if (run_start) |start| walk.itemRun(start, child, run_has_text);
                run_start = null;
                run_has_text = false;
                if (walk.plan.displays[child].outer == .contents) {
                    // Its children are items of `node` too.
                    const opened = walk.open(child);
                    defer walk.ui.close(opened);
                    walk.items(child);
                } else walk.block(child);
                continue;
            }
            if (run_start == null) run_start = child;
            if (is_text and !isSpace(walk.document.text(child))) run_has_text = true;
        }
        if (run_start) |start| walk.itemRun(start, walk.document.end(node), run_has_text);
    }

    /// Whether `node`, an element of `display: contents`, holds a text that is
    /// not white space alone and no box, however deep.
    fn holdsTextAlone(walk: *const Walk, node: Document.Index) bool {
        const document = walk.document;
        const stop = document.end(node);
        var has_text = false;
        var child = node + 1;
        while (child < stop) {
            if (document.kind(child) == .text) {
                has_text = has_text or !isSpace(document.text(child));
            } else if (walk.plan.displays[child].outer == .none or walk.isHidden(child)) {
                child = document.end(child);
                continue;
            } else if (walk.plan.displays[child].outer != .contents) return false;
            child += 1;
        }
        return has_text;
    }

    /// Declares the siblings from `start` up to `stop`, none of which makes a
    /// box of its own in a flex or grid container: as one anonymous paragraph
    /// where the run `has_text` to show, and otherwise each element alone.
    fn itemRun(walk: *Walk, start: Document.Index, stop: Document.Index, has_text: bool) void {
        var child = start;
        if (has_text) {
            const opened = walk.ui.openParagraph(anonymous.with(.{ .justify_self = .auto }), .{ .is_anonymous = true });
            defer walk.ui.closeParagraph(opened);
            while (child < stop) : (child = walk.document.end(child)) walk.inlineItem(child);
            return;
        }
        while (child < stop) : (child = walk.document.end(child)) {
            if (walk.document.kind(child) == .element) walk.block(child);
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
        if (display.outer == .none or walk.isHidden(node)) return walk.unboxed(node);
        if (display.is_out_of_flow or display.outer == .atomic or display.outer == .block) {
            walk.block(node);
            return;
        }
        if (walk.plan.pictures.get(node)) |bytes| return walk.picture(node, bytes);
        // An inline box, or an element with no box of its own.
        const opened = walk.open(node);
        defer walk.ui.close(opened);
        if (isLineBreak(document, node)) {
            walk.ui.write("\n", .{});
            return;
        }
        // An empty text carries the font of a box that starts with none of
        // its own.
        const child = node + 1;
        const stop = document.end(node);
        if (child == stop or document.kind(child) != .text) walk.ui.write("", .{});
        if (walk.plan.rubies[node] == .annotations) return walk.annotations(node);
        walk.inlineItems(child, stop);
    }

    /// Declares the siblings from `start` up to `stop` inside a paragraph, with
    /// an inline table around each run of parts of one.
    fn inlineItems(walk: *Walk, start: Document.Index, stop: Document.Index) void {
        var child = start;
        while (child < stop) {
            if (walk.isPart(child)) {
                const end = walk.partsEnd(child, stop);
                walk.inlineTable(child, end);
                child = end;
            } else {
                walk.inlineItem(child);
                child = walk.document.end(child);
            }
        }
    }

    /// Declares an inline table around the parts of one from `start` up to
    /// `end`, without the white space between them.
    fn inlineTable(walk: *Walk, start: Document.Index, end: Document.Index) void {
        const opened = walk.ui.open(anonymous.with(.{ .display = .inline_table }));
        defer walk.ui.close(opened);
        var child = start;
        while (child < end) : (child = walk.document.end(child)) {
            if (walk.isPart(child) or walk.isBoxless(child)) walk.block(child);
        }
    }

    /// Where the parts of a table end that start with `start` and have only
    /// white space and elements without a box between them, at `stop` at the
    /// latest.
    fn partsEnd(walk: *const Walk, start: Document.Index, stop: Document.Index) Document.Index {
        const document = walk.document;
        var end = start;
        var child = start;
        while (child < stop) : (child = document.end(child)) {
            if (document.kind(child) == .text and isSpace(document.text(child))) continue;
            if (walk.isBoxless(child)) continue;
            if (!walk.isPart(child)) break;
            end = document.end(child);
        }
        return end;
    }

    /// Whether `node` is an element whose `display` is `none`.
    fn isBoxless(walk: *const Walk, node: Document.Index) bool {
        return walk.document.kind(node) == .element and walk.plan.displays[node].outer == .none;
    }

    fn isPart(walk: *const Walk, node: Document.Index) bool {
        return walk.document.kind(node) == .element and walk.plan.displays[node].is_part;
    }

    /// Declares the children of ruby annotation container `node`: each
    /// annotation, and one around each run of other inline content that is not
    /// white space (css-ruby-1 §2.2).
    fn annotations(walk: *Walk, node: Document.Index) void {
        const document = walk.document;
        const stop = document.end(node);
        var child = node + 1;
        while (child < stop) {
            const is_text = document.kind(child) == .text;
            if (if (is_text) isSpace(document.text(child)) else walk.plan.isAnnotation(child) or walk.plan.displays[child].is_out_of_flow or walk.plan.displays[child].outer == .none) {
                walk.inlineItem(child);
                child = document.end(child);
                continue;
            }
            var end = child;
            while (end < stop and !(document.kind(end) == .element and walk.plan.isAnnotation(end))) end = document.end(end);
            const opened = walk.ui.openParagraph(anonymous.with(.{ .display = .ruby_text, .column_span = std.math.maxInt(u16) }), .{});
            defer walk.ui.closeParagraph(opened);
            walk.inlineItems(child, end);
            child = end;
        }
    }

    fn classOf(walk: *const Walk, node: Document.Index) Class {
        const document = walk.document;
        if (document.kind(node) == .text) {
            const text = document.text(node);
            if (!isSpace(text)) return .inline_level;
            // White space that its element preserves is content, and what
            // would collapse away makes no box (CSS 2.2 §9.2.2.1).
            return switch (walk.plan.collapses[document.parent(node) orelse return .space]) {
                .collapse => .space,
                .preserve_breaks => if (std.mem.findAny(u8, text, "\n\r") != null) .inline_level else .space,
                .preserve, .preserve_spaces, .break_spaces => if (text.len != 0) .inline_level else .space,
            };
        }
        const display = walk.plan.displays[node];
        if (display.outer == .none or display.is_out_of_flow) return .neutral;
        return switch (display.outer) {
            .none => .neutral,
            .block => if (display.is_part and walk.plan.isAnnotation(document.parent(node).?)) .inline_level else .block_level,
            .atomic => .inline_level,
            .inline_box, .contents => if (walk.plan.hasBlockInside(node) and !walk.plan.isUnbroken(node)) .block_level else .inline_level,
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
