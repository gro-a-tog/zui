//! Where along its timeline an animation starts and ends: the lengths of
//! CSS's `animation-range` and `view-timeline-inset`, and the named ranges
//! that a view timeline has (scroll-animations-1 §3.1), as scroll offsets in
//! logical pixels. The search for the offset that holds a sticky box in place
//! follows `std.sort.partitionPoint`.

const std = @import("std");
const css_values = @import("../css/values.zig");
const geometry = @import("../geometry.zig");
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
    /// How far along the timeline can come.
    limit: f64,
    named: Named,

    const Named = union(enum) {
        /// Each range of a scroll timeline is the whole, as
        /// web-platform-tests has it.
        scroll,
        /// Each range of a timeline of the pointer is the whole.
        pointer,
        view: struct { contain: Span, entry_crossing: Span, exit_crossing: Span },
    };

    /// The range `name`, or null where the timeline has none of that name.
    pub fn of(spans: *const Spans, name: ?Name) ?Span {
        const range = name orelse return spans.whole;
        switch (spans.named) {
            .scroll => return spans.whole,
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
                .scroll => .{ .start = 0, .end = spans.limit },
                .fill, .fit => null,
            },
        }
    }
};

/// The part of a timeline that an animation runs over, in pixels along it.
pub const Extent = struct {
    start: f64,
    end: f64,
    /// Whether the timeline ends, or can come no further, where this does, so
    /// that the animation is not over there (web-animations-2 §2.4.4).
    holds_end: bool,

    /// The part `range` of a timeline whose ranges are `spans`.
    pub fn of(range: *const Range, units: Units, spans: *const Spans) Extent {
        const end = units.resolvePoint(range.end, spans);
        return .{
            .start = units.resolvePoint(range.start, spans),
            .end = end,
            .holds_end = @abs(end - spans.limit) < epsilon or @abs(end - spans.whole.end) < epsilon,
        };
    }

    /// Less than this apart, two places are one.
    pub const epsilon = 1.0 / 64.0;

    /// How far `at` is through the extent.
    pub fn progressAt(extent: Extent, at: f64) f64 {
        const from_start = at - extent.start;
        const from_end = at - extent.end;
        // The last nanosecond of `run_seconds`.
        if (@abs(from_end) < epsilon and extent.holds_end) return 1 - 1e-15;
        // One with no length is past, once it began.
        if (extent.end - extent.start < epsilon) return if (from_start > -epsilon) 2 else -1;
        if (@abs(from_start) < epsilon) return 0;
        if (@abs(from_end) < epsilon) return 1;
        return from_start / (extent.end - extent.start);
    }
};

/// The box that a view timeline follows through the scrollport of the scroll
/// container around it, along one axis.
pub const Subject = struct {
    /// The tape of the container, and its clip there, or null for the window.
    tape: *Tape,
    clip: ?u32,
    /// The element of `tape` that is the subject or mounts the view it is in.
    node: u32,
    is_horizontal: bool,
    /// Whether the timeline starts at the right or at the bottom, at the
    /// largest offset.
    is_reversed: bool,
    scale: f32,
    /// Its border edges at the start of the timeline, and the edges it is seen
    /// between, each from the start side of the scrollport.
    start: f64,
    end: f64,
    seen: Span,
    /// The largest offset of the container.
    limit: f64,

    /// The scroll offsets of the ranges (scroll-animations-1 §3.1), from the
    /// start of the timeline, each past what the container can scroll to where
    /// the box is so near an end.
    pub fn spans(subject: *const Subject) Spans {
        const start = subject.start;
        const end = subject.end;
        const seen = subject.seen;
        const last_start = subject.offsetAt(start, seen.start, .latest);
        const first_end = subject.offsetAt(end, seen.end, .earliest);
        const cover: Span = .{ .start = subject.offsetAt(start, seen.end, .latest), .end = subject.offsetAt(end, seen.start, .earliest) };
        return .{ .whole = cover, .limit = subject.limit, .named = .{ .view = .{
            .contain = .{
                .start = @min(subject.offsetAt(start, seen.start, .earliest), first_end),
                .end = @max(last_start, subject.offsetAt(end, seen.end, .latest)),
            },
            .entry_crossing = .{ .start = cover.start, .end = first_end },
            .exit_crossing = .{ .start = last_start, .end = cover.end },
        } } };
    }

    /// The offset at which `edge` is at `at` in the scrollport: the first or
    /// the last such offset, as a sticky box stays in place over several.
    fn offsetAt(subject: *const Subject, edge: f64, at: f64, which: enum { earliest, latest }) f64 {
        const scratch = subject.tape.positionScratch() orelse return edge - at;
        if (scratch.stickies.items.len == 0) return edge - at;
        const index = subject.clip orelse return edge + subject.stickyShift() - at;
        const clip = &subject.tape.clips.items[index];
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
            const along = @as(f32, @floatFromInt(middle)) / subject.scale;
            offset.* = subject.fromStart(along);
            const place = edge + subject.stickyShift() - along - at;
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
        offset.* = subject.fromStart(@as(f32, @floatFromInt(low)) / subject.scale);
        return edge + subject.stickyShift() - at;
    }

    /// The container's offset at `along` of the timeline.
    fn fromStart(subject: *const Subject, along: f32) f32 {
        return if (subject.is_reversed) @as(f32, @floatCast(subject.limit)) - along else along;
    }

    /// How far the sticky boxes inside the container move the subject away
    /// from the start side at the container's offset.
    fn stickyShift(subject: *const Subject) f64 {
        const inner = position.stickyShift(subject.tape, subject.node, subject.scale);
        const outer: geometry.Point = if (subject.clip) |clip| position.stickyShift(subject.tape, subject.tape.clips.items[clip].node, subject.scale) else .{};
        const shift = if (subject.is_horizontal) inner.x - outer.x else inner.y - outer.y;
        return if (subject.is_reversed) -shift else shift;
    }
};
