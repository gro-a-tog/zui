//! Where along its timeline an animation starts and ends: the lengths of
//! CSS's `animation-range` and `view-timeline-inset`, and the named ranges
//! that a view timeline has (scroll-animations-1 §3.1), as scroll offsets in
//! logical pixels. The search for the offset that holds a sticky box in place
//! follows `std.sort.partitionPoint`.

const std = @import("std");
const css_values = @import("../css/values.zig");
const position = @import("../layout/position.zig");
const Tape = @import("../Tape.zig");
const tree = @import("../css/tree.zig");
const zooming = @import("../css/cascade/zoom.zig");
const Core = @import("../Window.zig");

/// A length along a timeline, a percentage of which is of the range it is in.
pub const Length = union(enum) {
    sum: Sum,
    /// One that needs the font of its element, the window or a container, or
    /// that a function such as `min()` gives.
    calculation: *const Calculation,

    pub const Sum = struct { px: f32 = 0, share: f32 = 0 };

    /// A tree of `css_values.Value`, its root first.
    pub const Calculation = struct { nodes: []const css_values.Node };

    pub fn pixels(px: f32) Length {
        return .{ .sum = .{ .px = px } };
    }

    pub fn percent(percentage: f32) Length {
        return .{ .sum = .{ .share = percentage / 100 } };
    }
};

/// The name of a range that a timeline has: CSS's `<timeline-range-name>`,
/// those of a view timeline and then those that only one of the pointer has
/// (pointer-animations-1 §2.1).
pub const Name = enum { cover, contain, entry, exit, entry_crossing, exit_crossing, scroll, fill, fit };

/// A point of a timeline.
pub const Point = struct {
    /// The range it is measured from the start of, or null for the whole
    /// timeline.
    range: ?Name = null,
    at: Length,
};

/// The part of a timeline that an animation is attached to, the whole unless
/// `animation-range` says otherwise.
pub const Range = struct {
    start: Point = .{ .at = .percent(0) },
    end: Point = .{ .at = .percent(100) },
};

/// How far inside the scrollport a view timeline has its edges, each null for
/// `auto`, the container's `scroll-padding`.
pub const Inset = struct {
    start: ?Length = null,
    end: ?Length = null,
};

/// What the lengths that `element` declares are measured by.
pub const Units = struct {
    core: *Core,
    element: tree.Element,

    /// `length` in pixels of the window, where a percentage is of `basis`.
    pub fn resolve(units: Units, length: Length, basis: f64) f64 {
        const styles = units.core.styles orelse return switch (length) {
            .sum => |sum| sum.share * basis + sum.px,
            .calculation => 0,
        };
        const is_share = length == .sum and length.sum.px == 0;
        const zoom: f64 = if (styles.rules.has_zoom and !is_share) zooming.insideOf(styles, units.core, units.element) else 1;
        switch (length) {
            .sum => |sum| return sum.share * basis + sum.px * zoom,
            .calculation => |calculation| {
                var context = styles.unitsAt(units.core, units.element, @floatCast(zoom));
                context.percent_basis = basis / zoom;
                const value: css_values.Value = .{ .calc = .{ .start = 0, .len = @intCast(calculation.nodes.len), .accepts = .length_percentage } };
                const found = value.resolve(calculation.nodes, context, .length_percentage) orelse return 0;
                return if (std.math.isNan(found.value)) 0 else std.math.clamp(found.value * zoom, -1e9, 1e9);
            },
        }
    }

    /// Where `point` is on a timeline whose ranges are `spans`.
    pub fn resolvePoint(units: Units, point: Point, spans: *const Spans) f64 {
        const span = spans.of(point.range) orelse spans.whole;
        return span.start + units.resolve(point.at, span.end - span.start);
    }
};

/// A part of a timeline, in pixels along it.
pub const Span = struct { start: f64, end: f64 };

/// Where the ranges of a timeline are.
pub const Spans = struct {
    /// The whole timeline.
    whole: Span,
    named: Named,

    const Named = union(enum) {
        /// A scroll timeline has no named range.
        none,
        /// Each range of a timeline of the pointer is the whole.
        pointer,
        view: struct { contain: Span, entry_crossing: Span, exit_crossing: Span, scroll: Span },
    };

    /// The range `name`, or null where the timeline has none of that name.
    pub fn of(spans: *const Spans, name: ?Name) ?Span {
        const range = name orelse return spans.whole;
        switch (spans.named) {
            .none => return null,
            .pointer => return switch (range) {
                .cover, .contain, .fill, .fit => spans.whole,
                .entry, .exit, .entry_crossing, .exit_crossing, .scroll => null,
            },
            .view => |*named| return switch (range) {
                .cover => spans.whole,
                .contain => named.contain,
                .entry => .{ .start = spans.whole.start, .end = named.contain.start },
                .exit => .{ .start = named.contain.end, .end = spans.whole.end },
                .entry_crossing => named.entry_crossing,
                .exit_crossing => named.exit_crossing,
                .scroll => named.scroll,
                .fill, .fit => null,
            },
        }
    }
};

/// The box that a view timeline follows through the scrollport of the scroll
/// container around it, along one axis.
pub const Subject = struct {
    /// The tape of the container, and its clip there.
    tape: *Tape,
    clip: u32,
    /// The element of `tape` that is the subject or mounts the view it is in.
    node: u32,
    is_horizontal: bool,
    scale: f32,
    /// Its border edges while the container is unscrolled, and the edges it
    /// is seen between, each from the start of the scrollport.
    start: f64,
    end: f64,
    seen: Span,
    /// The largest offset of the container.
    limit: f64,

    /// The scroll offsets of the ranges (scroll-animations-1 §3.1), each past
    /// what the container can scroll to where the box is so near an end.
    pub fn spans(subject: *const Subject) Spans {
        const start = subject.start;
        const end = subject.end;
        const seen = subject.seen;
        const last_start = subject.offsetAt(start, seen.start, .latest);
        const first_end = subject.offsetAt(end, seen.end, .earliest);
        const cover: Span = .{ .start = subject.offsetAt(start, seen.end, .latest), .end = subject.offsetAt(end, seen.start, .earliest) };
        return .{ .whole = cover, .named = .{ .view = .{
            .contain = .{
                .start = @min(subject.offsetAt(start, seen.start, .earliest), first_end),
                .end = @max(last_start, subject.offsetAt(end, seen.end, .latest)),
            },
            .entry_crossing = .{ .start = cover.start, .end = first_end },
            .exit_crossing = .{ .start = last_start, .end = cover.end },
            .scroll = .{ .start = 0, .end = subject.limit },
        } } };
    }

    /// The offset at which `edge` is at `at` in the scrollport: the first or
    /// the last such offset, as a sticky box stays in place over several.
    fn offsetAt(subject: *const Subject, edge: f64, at: f64, which: enum { earliest, latest }) f64 {
        const scratch = subject.tape.positionScratch() orelse return edge - at;
        if (scratch.stickies.items.len == 0) return edge - at;
        const clip = &subject.tape.clips.items[subject.clip];
        const kept = clip.offset;
        defer clip.offset = kept;
        const offset = if (subject.is_horizontal) &clip.offset.x else &clip.offset.y;
        // Paint puts a sticky box on device pixels, so half of one is no
        // difference.
        const half = 0.5 / subject.scale;
        var low: u32 = 0;
        var high: u32 = @floor(subject.limit * subject.scale);
        while (low < high) {
            const middle = low + (high - low + @intFromBool(which == .latest)) / 2;
            offset.* = @as(f32, @floatFromInt(middle)) / subject.scale;
            const place = edge + subject.stickyShift() - offset.* - at;
            switch (which) {
                .earliest => if (place <= half) {
                    high = middle;
                } else {
                    low = middle + 1;
                },
                .latest => if (place >= -half) {
                    low = middle;
                } else {
                    high = middle - 1;
                },
            }
        }
        offset.* = @as(f32, @floatFromInt(low)) / subject.scale;
        return edge + subject.stickyShift() - at;
    }

    /// How far the sticky boxes inside the container move the subject at the
    /// container's offset.
    fn stickyShift(subject: *const Subject) f64 {
        const inner = position.stickyShift(subject.tape, subject.node, subject.scale);
        const outer = position.stickyShift(subject.tape, subject.tape.clips.items[subject.clip].node, subject.scale);
        return if (subject.is_horizontal) inner.x - outer.x else inner.y - outer.y;
    }
};
