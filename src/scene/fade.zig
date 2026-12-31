//! Whether an opacity fades an element as one picture.
//!
//! css-color-4 §3.3 draws an element with what is inside it and then fades
//! the picture. Where no part of it lies over another, each part faded alone
//! gives the same picture, and costs no texture.

const std = @import("std");
const geometry = @import("../geometry.zig");
const filter_reach = @import("filter_reach.zig");
const scene = @import("../scene.zig");
const text_decoration = @import("text_decoration.zig");
const typographic = @import("../text/typographic.zig");
const Tape = @import("../Tape.zig");
const Rect = geometry.Rect;

/// Whether what the element of `decor` and those inside it draw fades as one
/// picture: it goes into a group for an effect anyway, or a part of it lies
/// over another. An element that shows nothing needs no picture.
pub noinline fn isWhole(tape: *const Tape, decor: *const Tape.Decor) bool {
    if (decor.effect.isGroup()) return true;
    return decor.opacity > 0 and decor.opacity < 1 and !hasOnePart(tape, decor) and overlaps(tape, decor.node);
}

/// Whether an element of `look` that faded apart may have come to draw a part
/// over another since the frame before, whose first record of it is `drawn`:
/// a shadow, which moves, or a background or a border that did not show.
pub fn mayMeet(decor: *const Tape.Decor, look: *const Tape.Paint, drawn: *const scene.Record) bool {
    if (decor.shadow != null or drawn.kind != .quad or (drawn.color.a == 0 and look.background.a != 0)) return true;
    if (!scene.hasBorder(look.border_widths)) return false;
    // Rounder corners bring the border closer to what it holds.
    const next: scene.Record = .quad(.{ .rect = drawn.rect, .corner_radii = look.radius });
    return (drawn.border_color.a == 0 and look.border_color.a != 0) or !std.mem.eql(u16, &drawn.a, &next.a);
}

/// Whether the element of `decor` holds nothing and draws a background alone,
/// whatever its colors, so that no walk has to say that it fades apart.
fn hasOnePart(tape: *const Tape, decor: *const Tape.Decor) bool {
    const nodes = tape.nodes.slice();
    const n = decor.node;
    const effect = &decor.effect;
    return nodes.items(.kind)[n] == .box and nodes.items(.end)[n] == n + 1 and
        decor.shadow == null and decor.image == null and decor.path == Tape.Decor.none and
        effect.outline == null and effect.images == null and effect.backgrounds.len == 0 and effect.more_shadows_len == 0 and
        !scene.hasBorder(nodes.items(.paint)[n].border_widths) and
        scene.substitutesOf(tape) == null and tape.columnScratch() == null;
}

/// A rectangle that an element draws.
const Part = struct {
    rect: Rect,
    /// What it leaves out, for a border or a line around nothing.
    hole: Rect = .{},
    /// The text that draws it, as an index into `nodes`, or `none`.
    text: u32 = none,

    const none = std.math.maxInt(u32);

    fn meets(a: Part, b: Part) bool {
        const both = scene.intersect(a.rect, b.rect);
        return both.w > 0 and both.h > 0 and !holds(a.hole, b.rect) and !holds(b.hole, a.rect);
    }

    fn holds(hole: Rect, rect: Rect) bool {
        return rect.x >= hole.x and rect.y >= hole.y and rect.x + rect.w <= hole.x + hole.w and rect.y + rect.h <= hole.y + hole.h;
    }
};

/// The parts met so far, none over another.
const Parts = struct {
    tape: *const Tape,
    list: std.ArrayList(Part),

    /// How many are compared one by one. Past it, two neighbors count as one.
    const most = 16;

    /// Adds `part` and returns whether it lies over one of them. Texts on the
    /// lines of one paragraph lie beside each other, though their rectangles
    /// may not, and count as one part.
    fn add(parts: *Parts, part: Part) bool {
        if (!(part.rect.w > 0 and part.rect.h > 0)) return false;
        var lines: ?*Part = null;
        for (parts.list.items) |*other| {
            if (!part.meets(other.*)) continue;
            if (!isOnLinesOf(parts.tape, part.text, other.text)) return true;
            lines = other;
        }
        if (lines) |same| {
            same.rect = scene.hull(same.rect, part.rect);
            return false;
        }
        parts.list.appendBounded(part) catch {
            parts.halve();
            parts.list.appendAssumeCapacity(part);
        };
        return false;
    }

    /// Makes one part of each two neighbors, which may then lie over what
    /// neither of them does.
    fn halve(parts: *Parts) void {
        const items = parts.list.items;
        for (0..items.len / 2) |i| {
            const a = items[2 * i];
            const b = items[2 * i + 1];
            items[i] = .{ .rect = scene.hull(a.rect, b.rect), .text = if (isOnLinesOf(parts.tape, a.text, b.text)) a.text else Part.none };
        }
        parts.list.shrinkRetainingCapacity(items.len / 2);
    }

    /// Whether the lines of one paragraph hold the texts `a` and `b`.
    fn isOnLinesOf(tape: *const Tape, a: u32, b: u32) bool {
        if (a == Part.none or b == Part.none) return false;
        const first = scene.lineHolderOf(tape, a);
        return first == .paragraph and std.meta.eql(first, scene.lineHolderOf(tape, b));
    }
};

/// Whether a part of what element `n` of `tape` and the elements inside it
/// draw lies over another, as far as their boxes tell. Where the tape does not
/// say what one draws, as of a mounted view, or a scroll or a plane moves it,
/// it does.
noinline fn overlaps(tape: *const Tape, n: u32) bool {
    const nodes = tape.nodes.slice();
    const end = nodes.items(.end)[n];
    if (movesInside(tape, n, end)) return true;
    const rects = nodes.items(.rect);
    const paddings = nodes.items(.layout);
    const tables = scene.substitutesOf(tape);
    const columns = tape.columnScratch();
    var buffer: [Parts.most]Part = undefined;
    var parts: Parts = .{ .tape = tape, .list = .initBuffer(&buffer) };
    for (nodes.items(.kind)[n..end], n..) |kind, at| {
        const m: u32 = @intCast(at);
        if (kind == .slot) return true;
        // A part of a table draws in the box of each cell, and a box that
        // columns broke in each of them.
        if (tables) |found| if (found.substituteOf(m) != null) return true;
        if (columns) |found| if (found.cut.fragmentsOf(m).len != 0) return true;
        const decor = if (tape.decorOf(m)) |found| &tape.decors.items[found] else null;
        if (m != n) if (decor) |own| if (own.effect.isGroup()) return true;
        if (addOwn(&parts, m, decor)) return true;
        const is_drawn = switch (kind) {
            .slot => unreachable,
            .box => if (decor) |own| own.image != null or own.path != Tape.Decor.none else false,
            .text => is_text: {
                const run = &tape.texts.items[nodes.items(.payload)[m]];
                if (isTight(tape, run) or isLined(tape, m, run)) return true;
                break :is_text true;
            },
            .icon => true,
        };
        if (!is_drawn) continue;
        const padding = paddings[m].padding;
        const content: Rect = .{ .x = rects[m].x + padding.left, .y = rects[m].y + padding.top, .w = rects[m].w - padding.left - padding.right, .h = rects[m].h - padding.top - padding.bottom };
        if (parts.add(.{ .rect = content, .text = if (kind == .text) m else Part.none })) return true;
    }
    return false;
}

/// Whether the letters of `run`, a text of `tape`, stand so close that they may
/// lie over each other: closer by more than the space that a font leaves beside
/// a letter, which is about a twentieth of its size.
fn isTight(tape: *const Tape, run: *const Tape.Text) bool {
    if (run.spacing == .none) return false;
    return tape.spacings.?.get(run.spacing).letterSpacing().resolve(run.size) < -run.size / 20;
}

/// Whether `run`, the text of element `n` of `tape`, may draw a line, a shadow,
/// emphasis marks or the box of a first line or a first letter beside its
/// glyphs, or stands in a vertical line. The tape keeps its lists of them after
/// the last text that had any, so each text is asked.
fn isLined(tape: *const Tape, n: u32, run: *const Tape.Text) bool {
    if (run.spacing != .none) {
        const spacing = tape.spacings.?.get(run.spacing);
        if (spacing.emphasis != null or spacing.writing.mode.isVertical()) return true;
    }
    if (tape.decorations != null and text_decoration.isAround(tape, n)) return true;
    if (typographic.hasDrawnFirsts(tape, n)) return true;
    const shadows = tape.text_shadows orelse return false;
    return shadows.around(tape, n).list().len != 0;
}

/// Whether what an element from `n` up to `end` holds stands elsewhere than
/// its rectangle says: in a plane, in a scroll container, or in one that
/// sticks to one. The element `n` moves with all that it holds, but a box out
/// of flow that it does not contain.
fn movesInside(tape: *const Tape, n: u32, end: u32) bool {
    for (tape.declaredTransforms()) |*declared| {
        if (declared.node > n and declared.node < end and declared.role != .none) return true;
    }
    for (tape.clips.items) |clip| {
        if (clip.node >= n and clip.node < end and clip.scroll != .none) return true;
    }
    const may_leave = if (tape.positionScratch()) |scratch| scratch.met.has_group else false;
    for (tape.declaredPositions()) |declared| {
        if (declared.node <= n or declared.node >= end) continue;
        switch (declared.position) {
            .sticky => return true,
            .absolute, .fixed => if (may_leave) return true,
            .static, .relative, .anchored => {},
        }
    }
    return false;
}

/// Adds what element `n` draws of its own under what it holds: its shadow,
/// its background, its border and its outline. Returns whether a part of it
/// lies over another.
fn addOwn(parts: *Parts, n: u32, decor: ?*const Tape.Decor) bool {
    const tape = parts.tape;
    const nodes = tape.nodes.slice();
    const rect = nodes.items(.rect)[n];
    const look = &nodes.items(.paint)[n];
    const effect: Tape.Effect = if (decor) |own| own.effect else .{};
    const gradient = if (decor) |own| own.gradient else null;
    // A look may give the element a background and a border at any time.
    const has_look = if (tape.targetOf(n)) |found| tape.targets.items[found].flags.hasAny(.{ .hover = true, .active = true, .focus = true }) else false;
    const is_filled = has_look or look.background.a != 0 or gradient != null or effect.backgrounds.len != 0;
    const is_bordered = scene.hasBorder(look.border_widths) and (has_look or look.border_color.a != 0 or effect.border_colors != null);
    if (is_filled and is_bordered) return true;
    if (effect.backgrounds.len > 1 or (effect.backgrounds.len == 1 and (look.background.a != 0 or gradient != null))) return true;
    if (effect.more_shadows_len != 0) return true;
    if (effect.images) |images| if (images.border != null) return true;
    if (is_filled) {
        if (parts.add(.{ .rect = rect })) return true;
    } else if (is_bordered) {
        if (parts.add(.{ .rect = rect, .hole = insideOf(rect, look) })) return true;
    }
    if (decor) |own| if (own.shadow) |cast| if (cast.color.a != 0) {
        // An outer shadow is cut inside the box only under a background that
        // shows it, and an inset one lies over the background.
        const reach = 1.5 * @max(cast.blur, 0) + cast.spread;
        const shadow: Part = if (cast.inset)
            .{ .rect = rect }
        else
            .{ .rect = .{ .x = rect.x + cast.offset.x - reach, .y = rect.y + cast.offset.y - reach, .w = rect.w + 2 * reach, .h = rect.h + 2 * reach }, .hole = if (scene.isOpaque(look.*, gradient)) .{} else rect };
        if (parts.add(shadow)) return true;
    };
    if (effect.outline) |outline| if (outline.width > 0) {
        const line: Part = .{ .rect = filter_reach.grown(rect, outline.offset + outline.width), .hole = filter_reach.grown(rect, outline.offset) };
        if (parts.add(line)) return true;
    };
    return false;
}

/// A rectangle inside the border of an element of `look` that the curves of
/// its corners stay out of.
fn insideOf(rect: Rect, look: *const Tape.Paint) Rect {
    const widths = look.border_widths;
    const radius = look.radius;
    // A quarter of a circle is this far from the corner of its square.
    const curve = (1 - @sqrt(0.5)) * @max(@max(radius.top_left, radius.top_right), @max(radius.bottom_left, radius.bottom_right));
    const left = @max(widths.left, curve);
    const top = @max(widths.top, curve);
    return .{ .x = rect.x + left, .y = rect.y + top, .w = rect.w - left - @max(widths.right, curve), .h = rect.h - top - @max(widths.bottom, curve) };
}
