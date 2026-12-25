//! Block flow by CSS 2.2: widths and horizontal margins by §10.3.3 and
//! §10.4, boxes stacked by §9.4.1, and vertical margins collapsed by §8.3.1,
//! but past a `min-height` as WebKitGTK 2.54 collapses them. Both height
//! passes walk a container with a `Stack`, so a child's place and its
//! parent's height agree.

const std = @import("std");
const assert = std.safety.assert;
const Allocator = std.mem.Allocator;
const Tape = @import("../Tape.zig");
const SelfAlignment = @import("grid.zig").SelfAlignment;

/// Margins that adjoin, which collapse into one margin: the largest of the
/// positive margins less the largest magnitude of the negative ones, as
/// CSS 2.2 section 8.3.1 sums them. With no positive margin it is the most
/// negative, and with no margin at all it is zero.
pub const Strut = struct {
    /// The largest margin that is not negative, or 0.
    positive: f32 = 0,
    /// The most negative margin, or 0.
    negative: f32 = 0,

    pub const empty: Strut = .{};

    /// A strut of one margin.
    pub fn of(margin: f32) Strut {
        var strut: Strut = .empty;
        strut.add(margin);
        return strut;
    }

    /// Adds a margin that adjoins the ones the strut holds.
    pub fn add(strut: *Strut, margin: f32) void {
        // No margin is NaN, and a comparison is one instruction where
        // `@max` and `@min` of two variables also handle NaN.
        if (margin > strut.positive) strut.positive = margin;
        if (margin < strut.negative) strut.negative = margin;
    }

    /// Adds every margin of `other`, which adjoins the ones the strut holds.
    pub fn join(strut: *Strut, other: Strut) void {
        if (other.positive > strut.positive) strut.positive = other.positive;
        if (other.negative < strut.negative) strut.negative = other.negative;
    }

    /// The one margin the strut's margins collapse into.
    pub fn collapsed(strut: Strut) f32 {
        return strut.positive + strut.negative;
    }
};

/// What a block-level box offers the margins around it: the margins that
/// adjoin its top border edge and its bottom border edge, each with the
/// margins of its children that collapse through the edge, and whether the
/// two adjoin each other.
pub const Margins = struct {
    top: Strut = .empty,
    bottom: Strut = .empty,
    /// Its top and bottom margins adjoin, as those of an empty box do, so
    /// that the margins before it collapse through it with those after it.
    /// Its top border edge still counts `top` alone.
    is_through: bool = false,

    /// The margins of a box whose children's margins stay inside it: its
    /// own.
    pub fn own(top: f32, bottom: f32) Margins {
        return .{ .top = .of(top), .bottom = .of(bottom) };
    }
};

/// What a block-level box declares along the width of its containing
/// block, in the terms of CSS 2.2 section 10.3.3. A null length is `auto`.
/// The width is of the border box: zui's own unit, which a `content_box`
/// width reaches by adding its padding before it comes here.
pub const Declared = struct {
    margin_left: ?f32,
    width: ?f32,
    margin_right: ?f32,
    /// The border and the padding across the box, which its border box is
    /// never narrower than, since its content is never narrower than zero.
    floor: f32 = 0,
    /// `min-width` and `max-width` of the border box. The minimum wins
    /// where the two disagree, as section 10.4 has it.
    least: f32 = 0,
    most: f32 = std.math.inf(f32),
};

/// A block's used width and margins across its containing block.
pub const Used = struct {
    margin_left: f32,
    width: f32,
    margin_right: f32,
};

/// Solves `margin-left + width + margin-right` equal to `containing`, the
/// width of the containing block's content box, as CSS 2.2 section 10.3.3
/// does for a block-level box in normal flow, and bounds the width as
/// section 10.4 does: a tentative width over the maximum is solved again
/// with the maximum as its width, and one under the minimum with the
/// minimum.
///
/// An `auto` width takes what the margins leave, with an `auto` margin as
/// zero. With a width, `auto` margins share what is left, both halves when
/// both are `auto`, unless nothing is left, when they are zero. A box with
/// no `auto` is over-constrained, and its right margin gives way, as the
/// section has it for a containing block whose direction is left to right.
pub fn widths(containing: f32, declared: Declared) Used {
    var used = solve(containing, declared.margin_left, declared.width, declared.margin_right, declared.floor);
    if (used.width > declared.most) used = solve(containing, declared.margin_left, declared.most, declared.margin_right, declared.floor);
    if (used.width < declared.least) used = solve(containing, declared.margin_left, declared.least, declared.margin_right, declared.floor);
    return used;
}

/// `widths` in a containing block that reads from right to left, where the
/// left margin of an over-constrained box gives way.
pub fn widthsReversed(containing: f32, declared: Declared) Used {
    var mirrored = declared;
    mirrored.margin_left = declared.margin_right;
    mirrored.margin_right = declared.margin_left;
    const used = widths(containing, mirrored);
    return .{ .margin_left = used.margin_right, .width = used.width, .margin_right = used.margin_left };
}

fn solve(containing: f32, margin_left: ?f32, width: ?f32, margin_right: ?f32, floor: f32) Used {
    const left = margin_left orelse 0;
    const right = margin_right orelse 0;
    const sized = width orelse {
        const filled = @max(containing - left - right, floor);
        return .{ .margin_left = left, .width = filled, .margin_right = containing - left - filled };
    };
    const own = @max(sized, floor);
    const free = containing - own - left - right;
    // Section 10.3.3: when the box and its margins that are not `auto` are
    // wider than the containing block, an `auto` margin is zero.
    if (free > 0) {
        if (margin_left == null and margin_right == null) return .{ .margin_left = free / 2, .width = own, .margin_right = free / 2 };
        if (margin_left == null) return .{ .margin_left = free, .width = own, .margin_right = right };
    }
    return .{ .margin_left = left, .width = own, .margin_right = containing - left - own };
}

/// The walk down the children of one block container in a block formatting
/// context, which places each child's top border edge after the margins
/// that collapse before it, as CSS 2.2 section 8.3.1 collapses them, and
/// ends with the container's content height and its own margins.
///
/// A margin collapses with the margins it adjoins: a child's top margin
/// with the bottom margin of the child before it, and through any child
/// between them whose margins adjoin each other; the first child's top
/// margin with the container's when `joins_top` says that no border,
/// padding or formatting context stands between them; and the last child's
/// bottom margin with the container's when `finish` is told the same of the
/// bottom.
pub const Stack = struct {
    /// Whether the container's top margin adjoins its first child's.
    joins_top: bool,
    /// The margins at the container's top edge: its own, and those of its
    /// leading children that collapse with it.
    top: Strut,
    /// The margins that wait for the next child's top margin: the last
    /// child's bottom margin, and those of children after it that collapse
    /// through.
    pending: Strut = .empty,
    /// The bottom border edge of the last child that does not collapse
    /// through, from the top of the container's content box.
    cursor: f32 = 0,
    /// Whether no child that does not collapse through has been placed.
    is_leading: bool = true,

    /// A walk over the children of a container whose own top margin is
    /// `top`.
    pub fn init(joins_top: bool, top: Strut) Stack {
        return .{ .joins_top = joins_top, .top = top };
    }

    /// Places the next child, whose margins are `margins` and whose border
    /// box is `height` high, and returns where its top border edge is, from
    /// the top of the container's content box.
    ///
    /// A child whose margins collapse through it has its top border edge
    /// where it would be with a bottom border: after the margins before it
    /// and its own top margin. One whose margins collapse with the
    /// container's top margin is at the top of the content box, which is
    /// then the container's own top border edge.
    pub fn place(stack: *Stack, margins: Margins, height: f32) f32 {
        if (stack.is_leading and stack.joins_top) {
            stack.top.join(margins.top);
            if (margins.is_through) {
                stack.top.join(margins.bottom);
                return 0;
            }
            stack.is_leading = false;
            stack.cursor = height;
            stack.pending = margins.bottom;
            return 0;
        }
        var before = stack.pending;
        before.join(margins.top);
        const at = stack.cursor + before.collapsed();
        if (margins.is_through) {
            stack.pending = before;
            stack.pending.join(margins.bottom);
            return at;
        }
        stack.is_leading = false;
        stack.cursor = at + height;
        stack.pending = margins.bottom;
        return at;
    }

    /// What `finish` returns: the height of the container's content, and
    /// the margins it offers its own parent.
    pub const Finished = struct {
        content: f32,
        margins: Margins,
    };

    /// Ends the walk. `joins_bottom` says that the container's height is
    /// `auto` and no border, padding or formatting context stands between
    /// its bottom margin and its last child's, and `bottom` is its own
    /// bottom margin. `may_collapse_through` says that its height is `auto`
    /// or zero, its minimum height is zero, and it has no border or padding
    /// above or below and starts no formatting context, so that its margins
    /// collapse through it when its children's all do.
    pub fn finish(stack: Stack, joins_bottom: bool, bottom: Strut, may_collapse_through: bool) Finished {
        if (stack.is_leading and stack.joins_top and may_collapse_through) {
            var through = stack.top;
            through.join(bottom);
            return .{ .content = 0, .margins = .{ .top = through, .bottom = through, .is_through = true } };
        }
        if (joins_bottom) {
            var after = bottom;
            after.join(stack.pending);
            return .{ .content = stack.cursor, .margins = .{ .top = stack.top, .bottom = after } };
        }
        return .{ .content = stack.cursor + stack.pending.collapsed(), .margins = .{ .top = stack.top, .bottom = bottom } };
    }
};

/// What layout keeps of one element for block flow.
pub const Entry = struct {
    /// Its parent stacks its children as blocks, so it is a block-level box
    /// of the parent's block formatting context.
    is_in_flow: bool = false,
    /// For a block container, the margins of its children that collapse
    /// through its edges, which its parent joins with its own.
    margins: Margins = .{},
    /// The width its parent gave it before its edges moved to device
    /// pixels, which a text cuts its lines at.
    width: f32 = 0,
    /// Its height is definite once its parent placed it: a percent that
    /// layout resolved against a definite height (CSS 2.2 section 10.5),
    /// or that of a flex item that stretched (css-flexbox-1 section 9.8).
    has_definite_height: bool = false,
    /// For a block container, whether it reads from right to left.
    is_right_to_left: bool = false,
    /// For a block-level box, the alignment across that moves it, or `auto`.
    justify: SelfAlignment = .auto,
};

/// What layout keeps for block flow and for the elements that make no box
/// of their own, on a tape that has any. Each list keeps its capacity from
/// one layout to the next, so a steady frame allocates nothing.
pub const Scratch = struct {
    /// One for each element being laid out, by its index, on a tape with a
    /// block container.
    entries: std.ArrayList(Entry) = .empty,
    /// The elements that make a box, as a tape of their own in which an
    /// element whose `display` is `contents` has given its children to its
    /// parent and one whose `display` is `none` is gone with everything
    /// inside it. Layout lays this tape out in the place of a tape that has
    /// any such element.
    boxes: Tape = .empty,
    /// The index on the original tape of each element of `boxes`.
    nodes: std.ArrayList(u32) = .empty,
    /// Whether `boxes` is made from the copy of a tape in which each
    /// paragraph is a text.
    is_of_paragraphs: bool = false,
    /// For each index of the original tape, how many elements before it
    /// make a box, with one more at the end for the length of `boxes`.
    before: std.ArrayList(u32) = .empty,
    /// The elements whose `display` is `none` and that are inside no other
    /// such element, in declaration order, which paint passes over with
    /// everything inside them.
    hidden: std.ArrayList(u32) = .empty,
    /// Whether the leaf that layout asked last was a paragraph, which the
    /// leaf of a tape with paragraphs says, so that a text cut as block
    /// flow cuts it is told from a paragraph, which cuts its own lines.
    is_paragraph_heard: bool = false,

    pub fn deinit(scratch: *Scratch, gpa: Allocator) void {
        scratch.entries.deinit(gpa);
        // The tape of boxes borrows the scratch of the tape it is made from
        // while it is laid out, and holds none of its own.
        assert(scratch.boxes.layout_scratch == null);
        scratch.boxes.deinit(gpa);
        scratch.nodes.deinit(gpa);
        scratch.before.deinit(gpa);
        scratch.hidden.deinit(gpa);
        scratch.* = undefined;
    }
};

const testing = std.testing;
const TestWindow = @import("../testing.zig").Window;
const hit = @import("../hit.zig");

test Strut {
    // Section 8.3.1: the largest positive margin less the largest magnitude
    // of the negative ones.
    var strut: Strut = .empty;
    try testing.expectEqual(0, strut.collapsed());
    strut.add(20);
    strut.add(10);
    try testing.expectEqual(20, strut.collapsed());
    strut.add(-5);
    strut.add(-15);
    try testing.expectEqual(5, strut.collapsed());
    // With no positive margin, the most negative.
    var negative = Strut.of(-4);
    negative.add(-9);
    try testing.expectEqual(-9, negative.collapsed());
    negative.join(strut);
    try testing.expectEqual(5, negative.collapsed());
}

test "an auto width fills the containing block less its margins (CSS 2.2 10.3.3)" {
    const used = widths(300, .{ .margin_left = 10, .width = null, .margin_right = 20 });
    try testing.expectEqual(Used{ .margin_left = 10, .width = 270, .margin_right = 20 }, used);
    // An auto margin beside an auto width is zero.
    try testing.expectEqual(Used{ .margin_left = 0, .width = 280, .margin_right = 20 }, widths(300, .{ .margin_left = null, .width = null, .margin_right = 20 }));
    // The content is never narrower than zero, so the border and padding
    // stand, and the right margin gives way.
    try testing.expectEqual(Used{ .margin_left = 10, .width = 30, .margin_right = -10 }, widths(30, .{ .margin_left = 10, .width = null, .margin_right = 20, .floor = 30 }));
}

test "auto margins center a block with a width, and a lone auto margin takes what is left (CSS 2.2 10.3.3)" {
    try testing.expectEqual(Used{ .margin_left = 100, .width = 100, .margin_right = 100 }, widths(300, .{ .margin_left = null, .width = 100, .margin_right = null }));
    try testing.expectEqual(Used{ .margin_left = 190, .width = 100, .margin_right = 10 }, widths(300, .{ .margin_left = null, .width = 100, .margin_right = 10 }));
    try testing.expectEqual(Used{ .margin_left = 10, .width = 100, .margin_right = 190 }, widths(300, .{ .margin_left = 10, .width = 100, .margin_right = null }));
    // Wider than the containing block: the auto margins are zero.
    try testing.expectEqual(Used{ .margin_left = 0, .width = 400, .margin_right = -100 }, widths(300, .{ .margin_left = null, .width = 400, .margin_right = null }));
}

test "an over-constrained block keeps its left margin, and its right margin gives way (CSS 2.2 10.3.3)" {
    try testing.expectEqual(Used{ .margin_left = 10, .width = 100, .margin_right = 190 }, widths(300, .{ .margin_left = 10, .width = 100, .margin_right = 50 }));
    try testing.expectEqual(Used{ .margin_left = 50, .width = 300, .margin_right = -50 }, widths(300, .{ .margin_left = 50, .width = 300, .margin_right = 0 }));
}

test "min-width and max-width bound the width, and the equation is solved again (CSS 2.2 10.4)" {
    // A maximum on an auto width leaves room that auto margins take.
    try testing.expectEqual(Used{ .margin_left = 50, .width = 200, .margin_right = 50 }, widths(300, .{ .margin_left = null, .width = null, .margin_right = null, .most = 200 }));
    try testing.expectEqual(Used{ .margin_left = 0, .width = 150, .margin_right = 150 }, widths(300, .{ .margin_left = 0, .width = 100, .margin_right = 0, .least = 150 }));
    // The minimum wins over the maximum.
    try testing.expectEqual(Used{ .margin_left = 0, .width = 120, .margin_right = 180 }, widths(300, .{ .margin_left = 0, .width = null, .margin_right = 0, .least = 120, .most = 80 }));
}

test "margins collapse between siblings and through an empty box (CSS 2.2 8.3.1)" {
    // A child 10 high with a bottom margin of 30, an empty child with
    // margins of -10 and 40, and a child with a top margin of -25: the
    // margins between the first and the last collapse into 40 - 25.
    var stack: Stack = .init(false, .empty);
    try testing.expectEqual(0, stack.place(.own(0, 30), 10));
    // The top edge of the empty child counts no margin below it.
    try testing.expectEqual(10 + 20, stack.place(.{ .top = .of(-10), .bottom = .of(40), .is_through = true }, 0));
    try testing.expectEqual(25, stack.place(.own(-25, 0), 10));
    try testing.expectEqual(Stack.Finished{ .content = 35, .margins = .{} }, stack.finish(false, .empty, false));
}

test "a first child's top margin and a last child's bottom margin collapse with their parent's (CSS 2.2 8.3.1)" {
    var stack: Stack = .init(true, .of(10));
    try testing.expectEqual(0, stack.place(.own(25, 18), 40));
    try testing.expectEqual(40 + 18, stack.place(.own(15, 30), 20));
    const finished = stack.finish(true, .of(20), false);
    try testing.expectEqual(78, finished.content);
    try testing.expectEqual(25, finished.margins.top.collapsed());
    try testing.expectEqual(30, finished.margins.bottom.collapsed());
    // A parent whose bottom does not join keeps the last margin inside.
    var kept: Stack = .init(true, .of(10));
    _ = kept.place(.own(25, 5), 40);
    try testing.expectEqual(Stack.Finished{ .content = 45, .margins = .{ .top = .of(25), .bottom = .of(20) } }, kept.finish(false, .of(20), false));
}

test "a parent whose children all collapse through collapses through itself (CSS 2.2 8.3.1)" {
    var stack: Stack = .init(true, .of(5));
    try testing.expectEqual(0, stack.place(.{ .top = .of(30), .bottom = .of(30), .is_through = true }, 0));
    const finished = stack.finish(true, .of(-8), true);
    try testing.expect(finished.margins.is_through);
    try testing.expectEqual(0, finished.content);
    try testing.expectEqual(22, finished.margins.top.collapsed());
    try testing.expectEqual(finished.margins.top, finished.margins.bottom);
    // With padding on top the children's margins go to the bottom.
    var padded: Stack = .init(false, .of(5));
    _ = padded.place(.{ .top = .of(30), .bottom = .of(30), .is_through = true }, 0);
    const bottom = padded.finish(true, .of(-8), false);
    try testing.expectEqual(Stack.Finished{ .content = 0, .margins = .{ .top = .of(5), .bottom = .{ .positive = 30, .negative = -8 } } }, bottom);
}

/// A tape that a test builds by hand in declaration order, as a body
/// declares one, and lays out with `layout.run`.
const Built = struct {
    tape: Tape = .empty,

    const bidi = @import("../text/bidi.zig");
    const layout = @import("../layout.zig");
    const geometry = @import("../geometry.zig");
    const style = @import("../style.zig");

    fn deinit(built: *Built) void {
        built.tape.deinit(testing.allocator);
    }

    /// Appends an element and returns it. A null `parent` makes the root.
    fn add(built: *Built, kind: Tape.Kind, parent: ?Tape.Node, declared: style.Box) !Tape.Node {
        const tape = &built.tape;
        const index: u32 = @intCast(tape.nodes.len);
        const parent_index = if (parent) |p| @backingInt(p) else index;
        try tape.nodes.append(testing.allocator, .{
            .kind = kind,
            .parent = parent_index,
            .end = index + 1,
            .key = @fromBackingInt(index),
            .layout = .{
                .direction = declared.direction,
                .align_main = declared.align_main,
                .align_cross = declared.align_cross,
                .width = declared.width,
                .height = declared.height,
                .padding = declared.insets(),
                .gap = declared.gap,
                .scroll = declared.scroll,
            },
            .paint = .{ .background = declared.background, .border_color = declared.border.color, .border_widths = declared.border.widths, .radius = declared.radius },
            .payload = 0,
            .rect = .{ .x = std.math.nan(f32), .y = std.math.nan(f32), .w = std.math.nan(f32), .h = std.math.nan(f32) },
        });
        if (declared.hasRareLayout()) try tape.appendRareLayout(testing.allocator, .init(index, declared), declared.lengths);
        const ends = tape.nodes.items(.end);
        const parents = tape.nodes.items(.parent);
        var ancestor = parent_index;
        while (true) : (ancestor = parents[ancestor]) {
            ends[ancestor] = index + 1;
            if (ancestor == 0) break;
        }
        return @fromBackingInt(index);
    }

    fn box(built: *Built, parent: ?Tape.Node, declared: style.Box) !Tape.Node {
        return built.add(.box, parent, declared);
    }

    fn rect(built: *const Built, node: Tape.Node) geometry.Rect {
        return built.tape.nodes.items(.rect)[@backingInt(node)];
    }

    /// Lays the tape out in a space `width` wide with no bound down, and
    /// returns the root's size with its margins.
    fn layOut(built: *Built, width: f32) !geometry.Size {
        return layout.run(Allocator.Error, &built.tape, .{ .width = width, .height = std.math.inf(f32) }, Lines{}, Lines.size);
    }

    fn expectRect(built: *const Built, node: Tape.Node, x: f32, y: f32, w: f32, h: f32) !void {
        try testing.expectEqual(geometry.Rect{ .x = x, .y = y, .w = w, .h = h }, built.rect(node));
    }

    /// Sizes each leaf as a paragraph 250 wide on lines 20 high, which
    /// wraps at the width it is given.
    const Lines = struct {
        fn size(_: Lines, _: Tape.Node, width: ?f32) Allocator.Error!geometry.Size {
            const available = width orelse return .{ .w = 250, .h = 20 };
            if (available <= 0) return .{ .w = 50, .h = 100 };
            return .{ .w = @min(250, available), .h = @ceil(250 / available) * 20 };
        }
    };

    fn fixed(w: f32, h: f32) style.Box {
        return .{ .width = .{ .fixed = w }, .height = .{ .fixed = h } };
    }

    fn high(h: f32, extra: style.Box) style.Box {
        var declared = extra;
        declared.height = .{ .fixed = h };
        return declared;
    }

    fn margins(top: f32, bottom: f32) style.Margin {
        return .{ .top = .{ .fixed = top }, .bottom = .{ .fixed = bottom } };
    }
};

test "blocks stack down their container, each as wide as its content box (CSS 2.2 9.4.1, 10.3.3)" {
    var built: Built = .{};
    defer built.deinit();
    const root = try built.box(null, .{ .display = .block, .width = .{ .fixed = 300 }, .padding = .all(10) });
    const a = try built.box(root, Built.high(20, .{}));
    const b = try built.box(root, Built.fixed(100, 10));
    const c = try built.box(root, .{ .display = .block, .padding = .all(5) });
    const d = try built.box(c, Built.fixed(50, 15));
    const size = try built.layOut(1000);
    try testing.expectEqual(Built.geometry.Size{ .w = 300, .h = 75 }, size);
    try built.expectRect(a, 10, 10, 280, 20);
    try built.expectRect(b, 10, 30, 100, 10);
    try built.expectRect(c, 10, 40, 280, 25);
    try built.expectRect(d, 15, 45, 50, 15);
}

test "auto margins center a block, and a percent width is of the content box (CSS 2.2 10.3.3)" {
    var built: Built = .{};
    defer built.deinit();
    const root = try built.box(null, .{ .display = .block, .width = .{ .fixed = 300 } });
    var centered = Built.fixed(100, 10);
    centered.margin = .{ .left = .auto, .right = .auto };
    const a = try built.box(root, centered);
    var pushed = Built.fixed(100, 10);
    pushed.margin = .{ .left = .auto, .right = .{ .fixed = 20 } };
    const b = try built.box(root, pushed);
    const c = try built.box(root, .{ .width = .{ .percent = 0.5 }, .height = .{ .fixed = 10 }, .margin = .{ .left = .{ .percent = 0.1 } } });
    const d = try built.box(root, .{ .height = .{ .fixed = 10 }, .max_width = .{ .fixed = 200 }, .margin = .{ .left = .auto, .right = .auto } });
    var wide = Built.fixed(400, 10);
    wide.margin = .{ .left = .auto, .right = .auto };
    const e = try built.box(root, wide);
    _ = try built.layOut(1000);
    try built.expectRect(a, 100, 0, 100, 10);
    try built.expectRect(b, 180, 10, 100, 10);
    try built.expectRect(c, 30, 20, 150, 10);
    try built.expectRect(d, 50, 30, 200, 10);
    try built.expectRect(e, 0, 40, 400, 10);
}

test "in a block that reads from right to left, the left margin gives way (CSS 2.2 10.3.3)" {
    var built: Built = .{};
    defer built.deinit();
    const root = try built.box(null, .{ .display = .block, .width = .{ .fixed = 300 } });
    try built.tape.declareDirection(testing.allocator, @backingInt(root), .right_to_left);
    var held = Built.fixed(100, 10);
    held.margin = .{ .left = .{ .fixed = 7 }, .right = .{ .fixed = 20 } };
    const a = try built.box(root, held);
    const b = try built.box(root, Built.fixed(350, 10));
    var centered = Built.fixed(100, 10);
    centered.margin = .{ .left = .auto, .right = .auto };
    const c = try built.box(root, centered);
    const inner = try built.box(root, .{ .display = .block, .width = .{ .fixed = 200 } });
    try built.tape.declareDirection(testing.allocator, @backingInt(inner), .left_to_right);
    const d = try built.box(inner, Built.fixed(50, 10));
    // An element that makes no box hands its direction down.
    const wrapper = try built.box(inner, .{ .display = .contents });
    try built.tape.declareDirection(testing.allocator, @backingInt(wrapper), .right_to_left);
    const e = try built.box(wrapper, .{ .display = .block, .width = .{ .fixed = 80 } });
    const f = try built.box(e, Built.fixed(30, 10));
    _ = try built.layOut(1000);
    try built.expectRect(a, 180, 0, 100, 10);
    try built.expectRect(b, -50, 10, 350, 10);
    try built.expectRect(c, 100, 20, 100, 10);
    try built.expectRect(inner, 100, 30, 200, 20);
    try built.expectRect(d, 100, 30, 50, 10);
    try built.expectRect(e, 100, 40, 80, 10);
    try built.expectRect(f, 150, 40, 30, 10);
}

test "a text of its own starts at the right of a block that reads from right to left, and wraps within it (css-text-3 §6.1)" {
    for ([_]struct { Built.bidi.Direction, f32, Built.geometry.Rect }{
        .{ .left_to_right, 300, .{ .x = 0, .y = 0, .w = 300, .h = 20 } },
        .{ .right_to_left, 300, .{ .x = 50, .y = 0, .w = 250, .h = 20 } },
        .{ .right_to_left, 100, .{ .x = 0, .y = 0, .w = 100, .h = 60 } },
    }) |case| {
        const direction, const width, const expected = case;
        var built: Built = .{};
        defer built.deinit();
        const root = try built.box(null, .{ .display = .block, .width = .{ .fixed = width } });
        try built.tape.declareDirection(testing.allocator, @backingInt(root), direction);
        const line = try built.add(.text, root, .{});
        _ = try built.layOut(1000);
        try testing.expectEqual(expected, built.rect(line));
    }
}

test "a text of its own fills the room beside a float in a block that reads from right to left (CSS 2.2 §9.5)" {
    var built: Built = .{};
    defer built.deinit();
    const root = try built.box(null, .{ .display = .flow_root, .width = .{ .fixed = 300 } });
    try built.tape.declareDirection(testing.allocator, @backingInt(root), .right_to_left);
    _ = try built.box(root, .{ .float = .right, .width = .{ .fixed = 20 }, .height = .{ .fixed = 30 } });
    const line = try built.add(.text, root, .{});
    _ = try built.layOut(1000);
    try testing.expectEqual(0, built.rect(line).x);
    try testing.expectEqual(280, built.rect(line).w);
}

test "minimums and maximums bound a block, and box_sizing counts its padding (CSS 2.2 10.4, 10.7)" {
    var built: Built = .{};
    defer built.deinit();
    const root = try built.box(null, .{ .display = .block, .width = .{ .fixed = 300 } });
    const a = try built.box(root, .{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 10 }, .min_width = .{ .fixed = 150 } });
    const b = try built.box(root, .{ .height = .{ .fixed = 10 }, .max_width = .{ .percent = 0.5 } });
    const c = try built.box(root, .{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 10 }, .padding = .all(10), .box_sizing = .content_box });
    const d = try built.box(root, .{ .min_height = .{ .fixed = 30 } });
    const e = try built.box(root, .{ .height = .{ .fixed = 50 }, .max_height = .{ .fixed = 20 } });
    const f = try built.box(root, .{ .width = .{ .fit = .{ .max = 80 } }, .height = .{ .fixed = 10 } });
    _ = try built.layOut(1000);
    try built.expectRect(a, 0, 0, 150, 10);
    try built.expectRect(b, 0, 10, 150, 10);
    try built.expectRect(c, 0, 20, 120, 30);
    try built.expectRect(d, 0, 50, 300, 30);
    try built.expectRect(e, 0, 80, 300, 20);
    try built.expectRect(f, 0, 100, 80, 10);
}

test "margins between siblings collapse into one, negative ones as section 8.3.1 sums them (CSS 2.2 8.3.1)" {
    var built: Built = .{};
    defer built.deinit();
    const root = try built.box(null, .{ .display = .block, .width = .{ .fixed = 100 } });
    const a = try built.box(root, Built.high(10, .{ .margin = Built.margins(0, 30) }));
    const b = try built.box(root, Built.high(10, .{ .margin = Built.margins(20, -5) }));
    const c = try built.box(root, Built.high(10, .{ .margin = Built.margins(-10, 0) }));
    const size = try built.layOut(1000);
    try built.expectRect(a, 0, 0, 100, 10);
    try built.expectRect(b, 0, 40, 100, 10);
    try built.expectRect(c, 0, 40, 100, 10);
    try testing.expectEqual(50, size.h);
}

test "a first child's top margin and a last child's bottom margin collapse through their parent (CSS 2.2 8.3.1)" {
    var built: Built = .{};
    defer built.deinit();
    const root = try built.box(null, .{ .display = .block, .width = .{ .fixed = 100 } });
    const p = try built.box(root, .{ .display = .block, .margin = Built.margins(10, 5) });
    const q = try built.box(p, Built.high(20, .{ .margin = Built.margins(25, 30) }));
    const s = try built.box(root, Built.high(10, .{}));
    const size = try built.layOut(1000);
    try built.expectRect(p, 0, 25, 100, 20);
    try built.expectRect(q, 0, 25, 100, 20);
    try built.expectRect(s, 0, 75, 100, 10);
    try testing.expectEqual(85, size.h);
}

test "a parent with a height of its own keeps its last child's bottom margin inside (CSS 2.2 8.3.1)" {
    var built: Built = .{};
    defer built.deinit();
    const root = try built.box(null, .{ .display = .block, .width = .{ .fixed = 100 } });
    const sized = try built.box(root, .{ .display = .block, .height = .{ .fixed = 40 }, .margin = Built.margins(0, 6) });
    _ = try built.box(sized, Built.high(10, .{ .margin = Built.margins(0, 50) }));
    const after = try built.box(root, Built.high(10, .{}));
    _ = try built.layOut(1000);
    try built.expectRect(sized, 0, 0, 100, 40);
    try built.expectRect(after, 0, 46, 100, 10);
}

test "margins collapse through a parent whose percent height has no basis, which is auto (CSS 2.2 8.3.1, 10.5)" {
    var built: Built = .{};
    defer built.deinit();
    const root = try built.box(null, .{ .display = .block, .width = .{ .fixed = 100 } });
    const share = try built.box(root, .{ .display = .block, .height = .{ .percent = 0.5 }, .margin = Built.margins(0, 6) });
    _ = try built.box(share, Built.high(10, .{ .margin = Built.margins(0, 20) }));
    _ = try built.box(root, .{ .display = .block, .height = .{ .percent = 0.5 }, .margin = Built.margins(4, 30) });
    const after = try built.box(root, Built.high(10, .{}));
    _ = try built.layOut(1000);
    try built.expectRect(share, 0, 0, 100, 10);
    try built.expectRect(after, 0, 40, 100, 10);
}

test "padding keeps a child's margins inside its parent, as in the list of CSS 2.2 section 8.1" {
    // The example's list has a margin of 12 and padding of 3, and its items
    // a margin of 12 and padding of 12 on every side but the right. Each
    // item holds a line 16 high. The items' margins collapse between them,
    // and the list's padding keeps them from the list's own.
    var built: Built = .{};
    defer built.deinit();
    const root = try built.box(null, .{ .display = .block, .width = .{ .fixed = 300 } });
    const list = try built.box(root, .{ .display = .block, .margin = .all(12), .padding = .all(3) });
    const item: Built.style.Box = .{ .display = .block, .margin = .all(12), .padding = .{ .top = 12, .bottom = 12, .left = 12 } };
    const first = try built.box(list, item);
    const line = try built.box(first, Built.high(16, .{}));
    const second = try built.box(list, item);
    _ = try built.box(second, Built.high(16, .{}));
    const size = try built.layOut(1000);
    try built.expectRect(list, 12, 12, 276, 122);
    try built.expectRect(first, 27, 27, 246, 40);
    try built.expectRect(line, 39, 39, 234, 16);
    try built.expectRect(second, 27, 79, 246, 40);
    try testing.expectEqual(146, size.h);
}

test "margins collapse through an empty block, and through a block of no height whose children are empty (CSS 2.2 8.3.1)" {
    var built: Built = .{};
    defer built.deinit();
    const root = try built.box(null, .{ .display = .block, .width = .{ .fixed = 100 } });
    _ = try built.box(root, Built.high(10, .{ .margin = Built.margins(0, 30) }));
    const empty = try built.box(root, .{ .display = .block, .margin = Built.margins(-10, 5) });
    const b = try built.box(root, Built.high(10, .{ .margin = Built.margins(-25, 0) }));
    const flat = try built.box(root, .{ .display = .block, .height = .{ .fixed = 0 }, .margin = Built.margins(20, 0) });
    _ = try built.box(flat, .{ .display = .block, .margin = Built.margins(30, 30) });
    const c = try built.box(root, Built.high(10, .{ .margin = Built.margins(10, 0) }));
    // A minimum height stops margins collapsing through a block.
    const held = try built.box(root, .{ .display = .block, .min_height = .{ .fixed = 1 }, .margin = Built.margins(20, 20) });
    const d = try built.box(root, Built.high(10, .{}));
    _ = try built.layOut(1000);
    // The empty block's top edge is where a bottom border would put it.
    try built.expectRect(empty, 0, 30, 100, 0);
    try built.expectRect(b, 0, 15, 100, 10);
    try built.expectRect(c, 0, 55, 100, 10);
    try built.expectRect(held, 0, 85, 100, 1);
    try built.expectRect(d, 0, 106, 100, 10);
}

test "margins collapse through a block whose height is a percent of an auto one, and through none of a definite one (CSS 2.2 8.3.1, 10.5)" {
    var built: Built = .{};
    defer built.deinit();
    const root = try built.box(null, .{ .display = .block, .width = .{ .fixed = 100 } });
    for ([_]Built.style.Sizing{ .{ .fit = .{} }, .{ .fixed = 40 } }) |height| {
        const around = try built.box(root, .{ .display = .flow_root, .height = height });
        const share = try built.box(around, .{ .display = .block, .height = .{ .percent = 0.25 }, .margin = Built.margins(20, 5) });
        const after = try built.box(around, Built.high(10, .{ .margin = Built.margins(8, 0) }));
        _ = try built.layOut(1000);
        const rects = built.tape.nodes.items(.rect);
        const top = rects[@backingInt(around)].y;
        const is_definite = height == .fixed;
        try testing.expectEqual(@as(f32, if (is_definite) 10 else 0), rects[@backingInt(share)].h);
        try testing.expectEqual(top + 20, rects[@backingInt(share)].y);
        try testing.expectEqual(top + @as(f32, if (is_definite) 38 else 20), rects[@backingInt(after)].y);
    }
}

test "a flow_root, a scroll container and a flex container keep their children's margins inside (CSS 2.2 8.3.1)" {
    var built: Built = .{};
    defer built.deinit();
    const root = try built.box(null, .{ .display = .block, .width = .{ .fixed = 100 } });
    _ = try built.box(root, Built.high(10, .{ .margin = Built.margins(0, 15) }));
    const own = try built.box(root, .{ .display = .flow_root, .margin = Built.margins(10, 0) });
    const q = try built.box(own, Built.high(20, .{ .margin = Built.margins(25, 0) }));
    const scrolled = try built.box(root, .{ .display = .block, .scroll = .vertical });
    const r = try built.box(scrolled, Built.high(20, .{ .margin = Built.margins(15, 0) }));
    const flex = try built.box(root, .{});
    const s = try built.box(flex, Built.high(20, .{ .margin = Built.margins(5, 0) }));
    // An empty one does not let margins collapse through it either.
    const empty = try built.box(root, .{ .display = .flow_root, .margin = Built.margins(20, 20) });
    const t = try built.box(root, Built.high(10, .{}));
    _ = try built.layOut(1000);
    try built.expectRect(own, 0, 25, 100, 45);
    try built.expectRect(q, 0, 50, 100, 20);
    try built.expectRect(scrolled, 0, 70, 100, 35);
    try built.expectRect(r, 0, 85, 100, 20);
    try built.expectRect(flex, 0, 105, 100, 25);
    // A flex item keeps its content's width under zui's `align_cross`.
    try built.expectRect(s, 0, 110, 0, 20);
    try built.expectRect(empty, 0, 150, 100, 0);
    try built.expectRect(t, 0, 170, 100, 10);
}

test "align-content moves the content of a block container as one box, which starts at the top where it does not fit (css-align-3 5.1.1, 4.4)" {
    const cases = [_]struct { alignment: Built.style.AlignContent, fits: f32, over: f32 }{
        .{ .alignment = .flow_start, .fits = 0, .over = 0 },
        .{ .alignment = .center_auto, .fits = 25, .over = 0 },
        .{ .alignment = .center_unsafe, .fits = 25, .over = -10 },
        .{ .alignment = .end_auto, .fits = 50, .over = 0 },
        .{ .alignment = .flow_end_unsafe, .fits = 50, .over = -20 },
        .{ .alignment = .space_between, .fits = 0, .over = 0 },
        .{ .alignment = .space_around, .fits = 25, .over = 0 },
    };
    for (cases) |case| {
        var built: Built = .{};
        defer built.deinit();
        const root = try built.box(null, .{ .display = .block, .width = .{ .fixed = 100 } });
        const tall = try built.box(root, .{ .display = .block, .align_content = case.alignment, .height = .{ .fixed = 110 }, .padding = .{ .top = 10 } });
        const a = try built.box(tall, Built.high(20, .{ .margin = Built.margins(5, 5) }));
        const b = try built.box(tall, Built.high(10, .{ .margin = Built.margins(5, 10) }));
        const low = try built.box(root, .{ .display = .block, .align_content = case.alignment, .height = .{ .fixed = 20 } });
        const c = try built.box(low, Built.high(40, .{}));
        _ = try built.layOut(1000);
        try built.expectRect(a, 0, 15 + case.fits, 100, 20);
        try built.expectRect(b, 0, 40 + case.fits, 100, 10);
        try built.expectRect(c, 0, 110 + case.over, 100, 40);
    }
}

test "align-content keeps the margins and the floats of a block container's children inside (css-align-3 5.1.1)" {
    var built: Built = .{};
    defer built.deinit();
    const root = try built.box(null, .{ .display = .block, .width = .{ .fixed = 100 } });
    const fitted = try built.box(root, .{ .display = .block, .align_content = .center_auto });
    const a = try built.box(fitted, Built.high(20, .{ .margin = Built.margins(5, 5) }));
    const held = try built.box(root, .{ .display = .block, .align_content = .flow_end_auto, .height = .{ .fixed = 100 } });
    const b = try built.box(held, Built.high(10, .{}));
    const float = try built.box(held, .{ .float = .left, .width = .{ .fixed = 20 }, .height = .{ .fixed = 30 } });
    _ = try built.layOut(1000);
    try built.expectRect(fitted, 0, 0, 100, 30);
    try built.expectRect(a, 0, 5, 100, 20);
    try built.expectRect(b, 0, 90, 100, 10);
    try built.expectRect(float, 0, 100, 20, 30);
}

test "a percent height is of a parent with a height of its own, and is auto otherwise (CSS 2.2 10.5)" {
    var built: Built = .{};
    defer built.deinit();
    const root = try built.box(null, .{ .display = .block, .width = .{ .fixed = 100 } });
    const sized = try built.box(root, .{ .display = .block, .height = .{ .fixed = 100 } });
    const half = try built.box(sized, .{ .height = .{ .percent = 0.5 } });
    const fitted = try built.box(root, .{ .display = .block });
    const auto = try built.box(fitted, .{ .display = .block, .height = .{ .percent = 0.5 } });
    _ = try built.box(auto, Built.high(30, .{}));
    _ = try built.layOut(1000);
    try built.expectRect(half, 0, 0, 100, 50);
    try built.expectRect(fitted, 0, 100, 100, 30);
    try built.expectRect(auto, 0, 100, 100, 30);
}

test "a float and a text take a percent height, beside floats and away from them (CSS 2.2 10.5)" {
    var built: Built = .{};
    defer built.deinit();
    const root = try built.box(null, .{ .display = .block, .width = .{ .fixed = 124.6 } });
    // The text is on two lines at the 125 pixels its box snaps to and on
    // three at 124.6.
    const alone = try built.box(root, .{ .display = .flow_root, .height = .{ .fixed = 100 } });
    const text = try built.add(.text, alone, .{ .height = .{ .percent = 0.5 } });
    const beside = try built.box(root, .{ .display = .flow_root, .height = .{ .fixed = 100 } });
    const float = try built.box(beside, .{ .float = .left, .width = .{ .fixed = 20 }, .height = .{ .percent = 0.7 } });
    const around = try built.add(.text, beside, .{ .height = .{ .percent = 0.5 } });
    _ = try built.layOut(1000);
    try testing.expectEqual(50, built.rect(text).h);
    try testing.expectEqual(70, built.rect(float).h);
    try testing.expectEqual(50, built.rect(around).h);
}

test "a percent height is of every definite height of its containing block: a percent of one, a stretched flex item and a grown one (CSS 2.2 10.5, css-sizing-3 2.1, css-flexbox-1 9.8)" {
    var built: Built = .{};
    defer built.deinit();
    const root = try built.box(null, .{ .direction = .row, .width = .{ .fixed = 300 }, .height = .{ .fixed = 200 } });
    // A percent of a fixed height is definite, and so is a percent of it.
    const sized = try built.box(root, .{ .display = .block, .width = .{ .fixed = 100 }, .height = .{ .fixed = 200 } });
    const half = try built.box(sized, .{ .display = .block, .height = .{ .percent = 0.5 } });
    const quarter = try built.box(half, .{ .display = .block, .height = .{ .percent = 0.5 } });
    // An item stretched across a row of definite height is definite.
    const stretched = try built.box(root, .{ .display = .block, .width = .{ .fixed = 100 }, .height = .fill });
    const of_stretched = try built.box(stretched, .{ .display = .block, .height = .{ .percent = 0.25 } });
    // An item grown along a column of definite height is definite.
    const column = try built.box(root, .{ .width = .{ .fixed = 100 }, .height = .fill });
    _ = try built.box(column, Built.high(40, .{}));
    const grown = try built.box(column, .{ .display = .block, .width = .fill, .height = .fill });
    const of_grown = try built.box(grown, .{ .display = .block, .height = .{ .percent = 0.5 } });
    _ = try built.layOut(1000);
    try built.expectRect(half, 0, 0, 100, 100);
    try built.expectRect(quarter, 0, 0, 100, 50);
    try built.expectRect(of_stretched, 100, 0, 100, 50);
    try built.expectRect(grown, 200, 40, 100, 160);
    try built.expectRect(of_grown, 200, 40, 100, 80);
}

test "a minimum that makes a block taller than its content drops its last child's bottom margin, as WebKit does" {
    var built: Built = .{};
    defer built.deinit();
    const root = try built.box(null, .{ .display = .block, .width = .{ .fixed = 100 } });
    const raised = try built.box(root, .{ .display = .block, .min_height = .{ .fixed = 30 }, .margin = Built.margins(0, 20) });
    _ = try built.box(raised, Built.high(10, .{ .margin = Built.margins(0, 50) }));
    const b = try built.box(root, Built.high(10, .{}));
    const low = try built.box(root, .{ .display = .block, .min_height = .{ .fixed = 5 }, .margin = Built.margins(0, 20) });
    _ = try built.box(low, Built.high(10, .{ .margin = Built.margins(0, 50) }));
    const c = try built.box(root, Built.high(10, .{}));
    _ = try built.layOut(1000);
    try built.expectRect(raised, 0, 0, 100, 30);
    try built.expectRect(b, 0, 50, 100, 10);
    try built.expectRect(low, 0, 60, 100, 10);
    try built.expectRect(c, 0, 120, 100, 10);
}

test "a maximum that cuts a block keeps its last child's bottom margin inside (CSS 2.2 8.3.1, 10.7)" {
    // Each block holds a child 20 high over a margin of 50, and has a margin
    // of 4 of its own above the block after it.
    for ([_]Built.style.Box{
        .{ .max_height = .{ .fixed = 15 } },
        .{ .max_height = .{ .percent = 0.15 } },
        .{ .height = .{ .fit = .{ .max = 15 } } },
        .{ .height = .min_content, .max_height = .{ .fixed = 15 } },
        .{ .max_height = .{ .fixed = 20 } },
        .{ .max_height = .{ .percent = 0.2 } },
    }, [_]f32{ 19, 19, 19, 19, 70, 70 }) |declared, top| {
        // The height of the block around them is a length, and then the share
        // that its item of a row takes once the row is placed.
        for ([_]Built.style.Sizing{ .{ .fixed = 100 }, .fill }) |height| {
            var built: Built = .{};
            defer built.deinit();
            const row = try built.box(null, .{ .direction = .row, .width = .{ .fixed = 100 }, .height = .{ .fixed = 100 } });
            const around = try built.box(row, .{ .display = .block, .width = .fill, .height = height });
            var held = declared;
            held.display = .block;
            held.margin = Built.margins(0, 4);
            const cut = try built.box(around, held);
            _ = try built.box(cut, Built.high(20, .{ .margin = Built.margins(0, 50) }));
            const after = try built.box(around, Built.high(10, .{}));
            _ = try built.layOut(1000);
            try built.expectRect(cut, 0, 0, 100, @min(top - 4, 20));
            try built.expectRect(after, 0, top, 100, 10);
        }
    }
}

test "a block in a flex column is a flex item as wide as its widest child" {
    var built: Built = .{};
    defer built.deinit();
    const root = try built.box(null, .{});
    const blocks = try built.box(root, .{ .display = .block });
    const a = try built.box(blocks, Built.fixed(80, 10));
    const b = try built.box(blocks, .{});
    _ = try built.box(b, Built.fixed(120, 5));
    _ = try built.layOut(1000);
    try built.expectRect(blocks, 0, 0, 120, 15);
    try built.expectRect(a, 0, 0, 80, 10);
    try built.expectRect(b, 0, 10, 120, 5);
}

test "a text in a block fills its width and wraps at it" {
    var built: Built = .{};
    defer built.deinit();
    const root = try built.box(null, .{ .display = .block, .width = .{ .fixed = 100 }, .padding = .all(5) });
    const text = try built.add(.text, root, .{});
    const size = try built.layOut(1000);
    try built.expectRect(text, 5, 5, 90, 60);
    try testing.expectEqual(70, size.h);
}

test "display none takes no space and leaves its subtree empty (css-display-3)" {
    var built: Built = .{};
    defer built.deinit();
    const root = try built.box(null, .{ .gap = 5, .width = .{ .fixed = 100 } });
    const a = try built.box(root, Built.fixed(10, 10));
    const hidden = try built.box(root, .{ .display = .none, .height = .{ .fixed = 50 }, .margin = .all(10) });
    const inside = try built.box(hidden, Built.fixed(20, 20));
    const b = try built.box(root, Built.fixed(10, 10));
    const size = try built.layOut(1000);
    try built.expectRect(a, 0, 0, 10, 10);
    try built.expectRect(hidden, 0, 0, 0, 0);
    try built.expectRect(inside, 0, 0, 0, 0);
    try built.expectRect(b, 0, 15, 10, 10);
    try testing.expectEqual(25, size.h);
    try testing.expectEqualSlices(u32, &.{@backingInt(hidden)}, built.tape.layout_scratch.?.block.hidden.items);
}

test "display contents gives its children to a flex parent, gaps and all (css-display-3)" {
    var built: Built = .{};
    defer built.deinit();
    const root = try built.box(null, .{ .direction = .row, .gap = 4 });
    const a = try built.box(root, Built.fixed(10, 10));
    const wrapper = try built.box(root, .{ .display = .contents, .padding = .all(7), .margin = .all(9) });
    const x = try built.box(wrapper, Built.fixed(20, 10));
    const y = try built.box(wrapper, Built.fixed(30, 10));
    const b = try built.box(root, Built.fixed(10, 10));
    const size = try built.layOut(1000);
    try built.expectRect(a, 0, 0, 10, 10);
    try built.expectRect(wrapper, 0, 0, 0, 0);
    try built.expectRect(x, 14, 0, 20, 10);
    try built.expectRect(y, 38, 0, 30, 10);
    try built.expectRect(b, 72, 0, 10, 10);
    try testing.expectEqual(Built.geometry.Size{ .w = 82, .h = 10 }, size);
}

test "display contents on the first element lays it out as a block (css-display-3)" {
    var built: Built = .{};
    defer built.deinit();
    const root = try built.box(null, .{ .display = .contents, .width = .fill });
    const a = try built.box(root, Built.high(10, .{ .margin = Built.margins(0, 10) }));
    const b = try built.box(root, Built.high(10, .{ .margin = Built.margins(5, 0) }));
    _ = try built.layOut(200);
    try built.expectRect(a, 0, 0, 200, 10);
    try built.expectRect(b, 0, 20, 200, 10);
}

test "blocks laid out again read nothing from the time before" {
    var built: Built = .{};
    defer built.deinit();
    const root = try built.box(null, .{ .display = .block, .width = .{ .fixed = 300 } });
    const p = try built.box(root, .{ .display = .block, .margin = Built.margins(10, 5) });
    _ = try built.box(p, Built.high(20, .{ .margin = Built.margins(25, 30) }));
    _ = try built.box(root, .{ .display = .none });
    _ = try built.box(root, Built.high(10, .{}));
    _ = try built.layOut(1000);
    const first = try testing.allocator.dupe(Built.geometry.Rect, built.tape.nodes.items(.rect));
    defer testing.allocator.free(first);
    @memset(built.tape.nodes.items(.rect), .{ .x = std.math.nan(f32), .y = std.math.nan(f32), .w = 1, .h = 1 });
    _ = try built.layOut(1000);
    try testing.expectEqualSlices(Built.geometry.Rect, first, built.tape.nodes.items(.rect));
}

/// A view of blocks with an element whose `display` is `none`, which holds
/// a clickable box and a text, and one whose `display` is `contents`, which
/// declares a background, a shadow and a clip of its own.
const Hiding = struct {
    pub const Props = struct {};

    const Ui = @import("../Ui.zig");

    pub fn render(_: *Hiding, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .display = .block, .width = .fill, .height = .fill });
        defer ui.close(root);
        {
            const hidden = ui.open(.{ .display = .none });
            defer ui.close(hidden);
            ui.close(ui.open(.{ .id = .named("hidden"), .width = .{ .fixed = 100 }, .height = .{ .fixed = 50 }, .clickable = true, .background = .rgb(0xff0000), .hover = .{ .background = .rgb(0xff00ff) } }));
            ui.write("unseen", .{});
        }
        {
            const wrapper = ui.open(.{ .display = .contents, .background = .rgb(0x00ff00), .shadow = .{ .blur = 4 }, .clip = true });
            defer ui.close(wrapper);
            ui.close(ui.open(.{ .height = .{ .fixed = 20 }, .margin = .{ .bottom = .{ .fixed = 10 } }, .background = .rgb(0x0000ff) }));
        }
        ui.close(ui.open(.{ .height = .{ .fixed = 20 }, .margin = .{ .top = .{ .fixed = 5 } }, .background = .rgb(0x000000) }));
    }
};

test "an element whose display is none paints nothing and takes no pointer, and a warm frame of blocks allocates nothing" {
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    var window: TestWindow = try .init(failing.allocator(), testing.io, Hiding, .{}, .{ .size = .{ .w = 200, .h = 100 } });
    defer window.deinit();
    try window.frame();

    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    // The wrapper's own background has no size, and it has no shadow and
    // no clip. The blocks are 10 apart, where their margins collapse.
    try testing.expectEqual(3, records.len);
    try testing.expectEqual(Built.geometry.Rect{}, records[0].rect);
    try testing.expectEqual(Built.geometry.Rect{ .w = 200, .h = 20 }, records[1].rect);
    try testing.expectEqual(Built.geometry.Rect{ .y = 30, .w = 200, .h = 20 }, records[2].rect);
    try testing.expectEqual(0, window.core.scene.segments.items[0].clips.items.len);
    // Where the hidden box would be, nothing takes the pointer.
    try testing.expectEqual(null, hit.find(&window.core, .{ .x = 50, .y = 25 }, .pointer));

    // The second frame is the first to fill the second of the tape's two
    // lists of texts, as it is for any view with a text, so the third is
    // the first steady one.
    window.invalidate();
    try window.frame();
    const before = failing;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(before.allocations, failing.allocations);
    try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
}

/// A view that mounts a view with a clickable box inside an element whose
/// `display` is `none`.
const Host = struct {
    pub const Props = struct {};

    pub fn render(_: *Host, ui: *Hiding.Ui, _: Props) !void {
        const root = ui.open(.{ .display = .block, .width = .fill, .height = .fill });
        defer ui.close(root);
        const hidden = ui.open(.{ .display = .none });
        defer ui.close(hidden);
        _ = ui.mount(Guest, .{}, .{ .id = .named("guest") });
    }

    const Guest = struct {
        pub const Props = struct {};

        pub fn render(_: *Guest, ui: *Hiding.Ui, _: Guest.Props) !void {
            ui.close(ui.open(.{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 50 }, .clickable = true, .background = .rgb(0xff0000) }));
        }
    };
};

test "a view mounted inside an element whose display is none draws nothing and takes no pointer" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Host, .{}, .{ .size = .{ .w = 200, .h = 100 } });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(null, hit.find(&window.core, .{ .x = 20, .y = 20 }, .pointer));
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    try testing.expectEqual(0, records.len);
}

/// A flow root `width` wide holding a text that wraps, at a size whose
/// glyphs the testing stack makes 6.5 wide, so that "aaa bb" is 39.
const Snapped = struct {
    pub const Props = struct { width: f32 };

    pub fn render(_: *Snapped, ui: *Hiding.Ui, props: Props) !void {
        const root = ui.open(.{ .display = .flow_root, .width = .{ .fixed = props.width } });
        defer ui.close(root);
        ui.write("aaa bb", .{ .wrap = .words, .size = 13 });
    }
};

test "a text cuts its line in a box narrower than the line by less than a device pixel, and holds it in one as wide" {
    var heights: [2]f32 = undefined;
    for ([_]f32{ 39, 38.6 }, &heights) |width, *height| {
        var window: TestWindow = try .init(testing.allocator, testing.io, Snapped, .{ .width = width }, .{ .size = .{ .w = 200, .h = 100 } });
        defer window.deinit();
        try window.frame();
        height.* = window.core.tapeOf(0).nodes.items(.rect)[1].h;
    }
    // A box of 38.6 snaps to 39 device pixels, which holds the line whole,
    // but CSS cuts a line of 39 in a box of 38.6, so "bb" takes a row of
    // its own.
    try testing.expectEqual(heights[0] * 2, heights[1]);
}
