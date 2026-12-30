//! Finds the views in which an element with a transform draws over what comes
//! after it. Such an element is a stacking context (css-transforms-1
//! §transform-rendering), which goes over what is in flow around it (CSS 2.2
//! Appendix E). A walk in tree order draws the same picture only where nothing
//! after the element reaches into what the element draws.

const std = @import("std");
const animation = @import("../animation.zig");
const geometry = @import("../geometry.zig");
const position = @import("../layout/position.zig");
const scene = @import("../scene.zig");
const scrollable_overflow = @import("scrollable_overflow.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const Rect = geometry.Rect;

/// Whether an element of `tape`, that of view `index`, that a transform makes a
/// stacking context may draw over one after it. The paint has given each
/// transform its role.
pub noinline fn coversLater(target: *const scene.Scene, tape: *const Tape, index: u32) bool {
    if (tape.declaredPositions().len != 0) return false;
    // One that lies over an element after it stays there until it has moved
    // back, though it rests clear of it.
    if (index < target.spatial.items.len and target.spatial.items[index].is_covering) return true;
    // An origin on its way may take what turns or is seen about it anywhere,
    // and a shadow or an outline on its way may grow.
    if (animation.movesOrigins(&target.animations, index) or animation.movesInk(&target.animations, index)) return true;
    var view: View = .init(tape);
    for (tape.declaredTransforms(), 0..) |*declared, i| {
        if (view.ends[declared.node] == view.ends.len or declared.role == .participant or !isContext(tape, declared)) continue;
        // Keyframes may take it anywhere.
        if (declared.animation) |list| if (list.setsPlane()) return true;
        const reach = Reach.of(tape, @intCast(i), view.inkOf(declared.node)) orelse return true;
        if (view.isReached(declared.node, reach)) return true;
    }
    return false;
}

/// Whether the element whose 3D record of `tape` is `declared` makes a stacking
/// context by what it declares of 3D space.
fn isContext(tape: *const Tape, declared: *const Tape.Transform) bool {
    return declared.role != .none or position.isTransformContainer(tape, declared.node);
}

/// What the elements of a tape draw past their boxes, by the last layout.
const View = struct {
    tape: *const Tape,
    parents: []const u32,
    ends: []const u32,
    rects: []const Rect,
    /// Whether an element casts a shadow outward or has an outline.
    has_decors: bool,
    /// Whether an element gives the texts in it a shadow.
    has_text_shadows: bool,
    overlaps: Tape.Overlaps,
    /// How many more elements it looks at before it takes one to be reached,
    /// which is right in any view and spares a long one the square of its length.
    left: usize,

    fn init(tape: *const Tape) View {
        const nodes = tape.nodes.slice();
        var view: View = .{
            .tape = tape,
            .parents = nodes.items(.parent),
            .ends = nodes.items(.end),
            .rects = nodes.items(.rect),
            .has_decors = for (tape.decors.items) |*decor| {
                if (decor.shadow != null or decor.effect.outline != null) break true;
            } else false,
            .has_text_shadows = if (tape.text_shadows) |declared| declared.entries.items.len != 0 else false,
            .overlaps = undefined,
            .left = 32 * (nodes.len + 16),
        };
        view.overlaps = if (tape.layout_scratch) |scratch| kept: {
            if (scratch.overlaps == .unknown) scratch.overlaps = view.findOverlaps();
            break :kept scratch.overlaps;
        } else view.findOverlaps();
        return view;
    }

    noinline fn findOverlaps(view: *const View) Tape.Overlaps {
        var spills: Spills = .init(view, 1, @intCast(view.ends.len));
        if (spills.next() != null) return .spills;
        for (view.ends, 0..) |end, n| if (end - n > 2 and view.hasMeeting(@intCast(n))) return .boxes;
        return .none;
    }

    /// Whether a box in element `n` may lie over one before it: each is right of
    /// the line so far or below it, as in rows and in lines of them, unless one is.
    fn hasMeeting(view: *const View, n: u32) bool {
        const nowhere: @Vector(4, f32) = @splat(-std.math.inf(f32));
        var above = nowhere;
        var line = nowhere;
        var next = n + 1;
        while (next < view.ends[n]) : (next = view.ends[next]) {
            const rect = view.rects[next];
            const edges = edgesOf(rect);
            // Below the line it starts one.
            if (rect.y >= line[1]) {
                above = @max(above, line);
                line = edges;
            } else {
                if (Reach.ofEdges(line).isOver(rect)) return true;
                line = @max(line, edges);
            }
            if (Reach.ofEdges(above).isOver(rect)) return true;
        }
        return false;
    }

    /// Whether no element draws where another one outside of it does.
    fn isApart(view: *const View) bool {
        return view.overlaps == .none and !view.has_decors and !view.has_text_shadows;
    }

    /// Whether something after `node`, in no stacking context of its own, draws
    /// in `first_reach`, where the element draws, or may in a view too long to say.
    fn isReached(view: *View, node: u32, first_reach: Reach) bool {
        if (view.isApart() and first_reach.isInside(view.rects[node])) return false;
        const tape = view.tape;
        var reach = first_reach;
        var at = node;
        while (view.parents[at] != at) {
            const first = view.ends[at];
            at = view.parents[at];
            const end = view.ends[at];
            var next = first;
            while (next < end) : (next = view.ends[next]) {
                if (view.isSpent(1)) return true;
                if (reach.isOver(view.rects[next]) and !view.isStacked(next, node)) return true;
            }
            if (first != end) {
                var inks: Inks = .init(view, first, end);
                if (view.isSpent(inks.length(first))) return true;
                while (inks.next()) |ink| if (reach.isOver(ink.rect) and !view.isStacked(ink.node, node)) return true;
            }
            // Past a clip it shows nowhere else, wherever a scroll moves it.
            if (tape.clips.items.len != 0) if (tape.clipOf(at)) |clip| {
                if (tape.clips.items[clip].edge.isPlain()) reach = .ofRect(view.rects[at]);
            };
        }
        return false;
    }

    /// Counts `len` more, and returns whether it has looked at as many as it may.
    fn isSpent(view: *View, len: usize) bool {
        view.left -|= len;
        return view.left == 0;
    }

    /// Whether `node`, which comes after `earlier` and is outside of it, is in a
    /// stacking context that a transform makes, but in none around both. Such a
    /// one goes over `earlier` in either order.
    fn isStacked(view: *const View, node: u32, earlier: u32) bool {
        const declared = view.tape.declaredTransforms();
        var at = node;
        while (at > earlier) : (at = view.parents[at]) {
            if (view.tape.transformOf(at)) |found| if (isContext(view.tape, &declared[found])) return true;
        }
        return false;
    }

    /// A rectangle that holds what element `node` and those inside it draw,
    /// where layout put them.
    fn inkOf(view: *const View, node: u32) Rect {
        var ink = view.rects[node];
        const clip = if (view.tape.clips.items.len != 0) view.tape.clipOf(node) else null;
        const cuts = if (clip) |at| view.tape.clips.items[at].edge.isPlain() else false;
        var inks: Inks = .init(view, node, if (cuts) node + 1 else view.ends[node]);
        while (inks.next()) |inner| ink = scene.hull(ink, inner.rect);
        return ink;
    }
};

/// What an element draws, which may reach past its box or the one around it.
const Ink = struct {
    node: u32,
    rect: Rect,
};

/// The ink of the elements of a view from one up to another.
const Inks = struct {
    view: *const View,
    end: u32,
    decors: []const Tape.Decor,
    shadows: []const Tape.TextShadows.Entry,
    spills: ?Spills,

    fn init(view: *const View, first: u32, end: u32) Inks {
        const tape = view.tape;
        const decors = tape.decors.items;
        const shadows = if (view.has_text_shadows) tape.text_shadows.?.entries.items else &.{};
        return .{
            .view = view,
            .end = end,
            .decors = if (view.has_decors) decors[std.sort.lowerBound(Tape.Decor, decors, first, orderNode(Tape.Decor))..] else &.{},
            .shadows = shadows[std.sort.lowerBound(Tape.TextShadows.Entry, shadows, first, orderNode(Tape.TextShadows.Entry))..],
            .spills = if (view.overlaps == .spills) .init(view, @max(first, 1), end) else null,
        };
    }

    /// How many elements it looks at, the first of which is `first`.
    fn length(inks: *const Inks, first: u32) usize {
        return inks.decors.len + inks.shadows.len + if (inks.spills != null) inks.end - first else 0;
    }

    fn next(inks: *Inks) ?Ink {
        while (inks.decors.len != 0 and inks.decors[0].node < inks.end) {
            const decor = &inks.decors[0];
            inks.decors = inks.decors[1..];
            if (decor.shadow == null and decor.effect.outline == null) continue;
            return .{ .node = decor.node, .rect = decorInk(decor, inks.view.rects[decor.node]) };
        }
        while (inks.shadows.len != 0 and inks.shadows[0].node < inks.end) {
            const entry = &inks.shadows[0];
            inks.shadows = inks.shadows[1..];
            const rect = inks.view.rects[entry.node];
            var ink = rect;
            for (entry.list()) |cast| ink = scene.hull(ink, shadowInk(rect, cast.offset, 1.5 * @max(cast.blur, 0)));
            return .{ .node = entry.node, .rect = ink };
        }
        return if (inks.spills) |*spills| spills.next() else null;
    }
};

fn orderNode(comptime T: type) fn (u32, T) std.math.Order {
    return struct {
        fn order(node: u32, item: T) std.math.Order {
            return std.math.order(node, item.node);
        }
    }.order;
}

/// What `decor` draws of the element whose border box is `rect`, with its outer
/// shadows and its outline.
fn decorInk(decor: *const Tape.Decor, rect: Rect) Rect {
    var ink = rect;
    if (decor.shadow) |cast| ink = scene.hull(ink, castInk(rect, cast));
    for (decor.effect.moreShadows()) |cast| ink = scene.hull(ink, castInk(rect, cast));
    if (decor.effect.outline) |outline| if (scene.showsOutline(outline)) {
        const reach = outline.reach(.{ .w = rect.w, .h = rect.h });
        ink = scene.hull(ink, .{ .x = rect.x - reach.w, .y = rect.y - reach.h, .w = rect.w + 2 * reach.w, .h = rect.h + 2 * reach.h });
    };
    return ink;
}

/// As far as the renderers draw the box shadow `cast` of the border box `rect`.
fn castInk(rect: Rect, cast: style.Shadow) Rect {
    if (cast.inset) return rect;
    return shadowInk(rect, cast.offset, @as(f32, cast.spread) + 1.5 * @max(cast.blur, 0));
}

fn shadowInk(rect: Rect, offset: geometry.Point, reach: f32) Rect {
    return .{ .x = rect.x + offset.x - reach, .y = rect.y + offset.y - reach, .w = @max(rect.w + 2 * reach, 0), .h = @max(rect.h + 2 * reach, 0) };
}

/// The elements from one up to another that stand past the box around them, and
/// the texts that show past it, but for what a clip among them cuts.
const Spills = struct {
    view: *const View,
    at: u32,
    end: u32,
    clips: []const Tape.Clip,

    fn init(view: *const View, first: u32, end: u32) Spills {
        const clips = view.tape.clips.items;
        return .{
            .view = view,
            .at = first,
            .end = end,
            .clips = clips[std.sort.lowerBound(Tape.Clip, clips, first, orderNode(Tape.Clip))..],
        };
    }

    fn next(spills: *Spills) ?Ink {
        const view = spills.view;
        const kinds = view.tape.nodes.items(.kind);
        while (spills.at < spills.end) {
            const n = spills.at;
            spills.at = n + 1;
            if (spills.clips.len != 0 and spills.clips[0].node == n) {
                if (spills.clips[0].edge.isPlain()) spills.at = view.ends[n];
                while (spills.clips.len != 0 and spills.clips[0].node < spills.at) spills.clips = spills.clips[1..];
            }
            const rect = if (kinds[n] == .text) textInk(view.tape, n) else view.rects[n];
            if (!isInside(rect, view.rects[view.parents[n]])) return .{ .node = n, .rect = rect };
        }
        return null;
    }

    /// Whether `rect` reaches less than a pixel past `around`, which is what
    /// edges that stand on device pixels leave.
    fn isInside(rect: Rect, around: Rect) bool {
        const slack: @Vector(4, f32) = @splat(1);
        return @reduce(.And, edgesOf(rect) < edgesOf(around) + slack);
    }
};

/// A rectangle that holds the letters of the text at element `n` of `tape`: its
/// box, as long as its line where it does not wrap, and as high as the letters
/// where its lines are lower than they are.
fn textInk(tape: *const Tape, n: u32) Rect {
    const nodes = tape.nodes.slice();
    const run = &tape.texts.items[nodes.items(.payload)[n]];
    var rect = nodes.items(.rect)[n];
    if (run.max_lines == Tape.paragraph_lines) return scrollable_overflow.linesRect(tape, nodes.items(.parent)[n], rect);
    if (run.has_content and run.wrap == .none and run.overflow == .visible) {
        const is_turned = if (tape.layout_scratch) |scratch| scratch.apart.has_modes else false;
        const past = @max(run.content.w - if (is_turned) @max(rect.w, rect.h) else rect.w, 0);
        rect.x -= past;
        rect.w += 2 * past;
        if (is_turned) {
            rect.y -= past;
            rect.h += 2 * past;
        }
    }
    if (run.line_height != 0 and run.line_height < run.size) {
        const past = run.size - run.line_height;
        rect.y -= past;
        rect.h += 2 * past;
    }
    return rect;
}

/// The right and the bottom edge of `rect`, and the left and the top one
/// negated, so that one comparison of all four says whether it is inside or
/// over another.
fn edgesOf(rect: Rect) @Vector(4, f32) {
    return .{ rect.x + rect.w, rect.y + rect.h, -rect.x, -rect.y };
}

/// The least rectangle around what an element draws and where its transform
/// puts that.
const Reach = struct {
    /// Its edges, as `edgesOf` has them.
    edges: @Vector(4, f32),

    /// That of the element of 3D record `index` of `tape`, which draws `ink`,
    /// once no transition moves it, or null when a part of it lands behind the
    /// eye.
    fn of(tape: *const Tape, index: u32, ink: Rect) ?Reach {
        const declared = &tape.declaredTransforms()[index];
        if (declared.role == .none) return .ofRect(ink);
        const pivot = declared.origin.in(animation.referenceBox(tape, declared));
        const rest = animation.restOf(tape, declared);
        const start: @Vector(2, f32) = .{ ink.x, ink.y };
        const size: @Vector(2, f32) = .{ ink.w, ink.h };
        var low = start;
        var high = start + size;
        if (rest.isPlanar()) {
            // A perspective leaves what stays in the plane where it is.
            const half = size * @as(@Vector(2, f32), @splat(0.5));
            const about: @Vector(2, f32) = .{ pivot.x, pivot.y };
            const middle = start + half - about;
            const x: @Vector(2, f32) = .{ rest.r0.x, rest.r1.x };
            const y: @Vector(2, f32) = .{ rest.r0.y, rest.r1.y };
            const z: @Vector(2, f32) = .{ rest.r0.z, rest.r1.z };
            const moved: @Vector(2, f32) = .{ rest.r0.w, rest.r1.w };
            const place = about + moved + (x * @as(@Vector(2, f32), @splat(middle[0]))) + (y * @as(@Vector(2, f32), @splat(middle[1]))) - (z * @as(@Vector(2, f32), @splat(pivot.z)));
            const extent = (@abs(x) * @as(@Vector(2, f32), @splat(half[0]))) + (@abs(y) * @as(@Vector(2, f32), @splat(half[1])));
            low = @min(low, place - extent);
            high = @max(high, place + extent);
        } else {
            const matrix = scene.perspectiveOf(false, tape, index).times(rest.about(pivot));
            for ([_]f32{ low[0], high[0], low[0], high[0] }, [_]f32{ low[1], low[1], high[1], high[1] }) |x, y| {
                const corner = matrix.timesVec4(.{ .x = x, .y = y, .z = 0, .w = 1 });
                if (corner.w <= 0) return null;
                const place: @Vector(2, f32) = .{ corner.x / corner.w, corner.y / corner.w };
                low = @min(low, place);
                high = @max(high, place);
            }
        }
        return .ofEdges(.{ high[0], high[1], -low[0], -low[1] });
    }

    fn ofRect(rect: Rect) Reach {
        return .ofEdges(edgesOf(rect));
    }

    fn ofEdges(edges: @Vector(4, f32)) Reach {
        // More than a rounding of an edge lies over a box.
        const slack: @Vector(4, f32) = @splat(0.01);
        return .{ .edges = edges - slack };
    }

    /// Whether it reaches no further than `rect`.
    fn isInside(reach: Reach, rect: Rect) bool {
        return @reduce(.And, reach.edges <= edgesOf(rect));
    }

    /// Whether some of `rect` is in it.
    fn isOver(reach: Reach, rect: Rect) bool {
        return @reduce(.And, reach.edges > @Vector(4, f32){ rect.x, rect.y, -(rect.x + rect.w), -(rect.y + rect.h) });
    }
};
