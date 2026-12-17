//! The stale-view check: after each frame that ran a body, run the body of
//! every view the frame skipped and report one that declares other than
//! the window shows.
//!
//! zui skips a view whose props hash as they did, so a view that reads app
//! state through a pointer needs a revision beside the pointer in its
//! props. One that lacks it shows what it showed before, and nothing else
//! notices. `docs/design.md` names this check for that mistake ("Synthesis
//! decision", change 3).
//!
//! The check runs the bodies in an event pass that no event names, as
//! `event_pass.runAll` runs every body for a wake that reaches them all, so
//! that each body declares into a scratch tape and changes nothing in the
//! window: no view is made or destroyed, no query answers true, and no
//! render-only record is kept. At the first check after a view rendered,
//! what it declared becomes what the window shows of it. At each later
//! check before it renders again, the frame skipped it, and a body that now
//! declares something else is reported once, with the first element and
//! field that differ and what made the frame run.
//!
//! The pass compares what an event pass declares: the elements, their keys
//! and their order, every field of the `style.Box` each body hands `open`,
//! `mount` and the rest, each text's bytes and style, and each icon. A body
//! that differs only in what an event pass leaves out, such as a paragraph's
//! alignment, a text decoration, a custom property or a description for a
//! screen reader, goes unseen.
//!
//! `-Dstale-check` compiles the check into every window and turns it on. A
//! build without it has no field and runs no code for it, except a test
//! build, which compiles it in for its own tests and leaves it off.
//!
//! The comparison of two boxes follows `expectEqualDeepInner` of
//! std/testing.zig: by the kind of each type, through pointers and slices,
//! recording the path to the first field that differs where std prints it.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const options = @import("debug_options");
const event_pass = @import("../event_pass.zig");
const inherit = @import("../inherit.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const trace = @import("../trace.zig");
const Ui = @import("../Ui.zig");
const Core = @import("../Window.zig");

const log = std.log.scoped(.stale);

/// Whether the build has the check: with `-Dstale-check`, and in a test
/// build, whose tests turn it on for a window of their own.
pub const is_compiled = options.stale_check or builtin.is_test;

/// What a window keeps for the check, or nothing when the build has none.
pub const State = if (is_compiled) Check else struct {};

/// A view index that names no view, for the wake that the check's event
/// pass delivers, so that `Ui.wasWoken` is false in every body.
const no_view = std.math.maxInt(u32);

/// What a window keeps for the check.
pub const Check = struct {
    /// Whether the window runs the check after each frame that ran a body.
    is_on: bool = options.stale_check,
    /// Whether a finding goes to `std.log` as an error, which fails the
    /// test that made it. A test of the check itself turns it off and reads
    /// `findings`.
    is_logged: bool = true,
    /// Whether the event pass under way is the check's own.
    is_running: bool = false,
    /// By view row: what the view declared at the first check after it
    /// last rendered, which is what the window shows of it.
    shown: std.ArrayList(Shown) = .empty,
    /// By depth of the bodies that run inside one another: the boxes that
    /// the body running at that depth declared, beside the scratch tape of
    /// the same depth, which `Window.beginEvent` hands it.
    boxes: std.ArrayList(std.ArrayList(Declared)) = .empty,
    /// What marked views to render since the last check.
    causes: Causes = .{},
    /// The event passes counted when a cause was last taken from one, so
    /// that each pass gives one cause.
    noted_pass: u32 = 0,
    /// Every finding since the window opened or a test cleared them.
    findings: std.ArrayList(Finding) = .empty,

    pub fn deinit(check: *Check, gpa: Allocator) void {
        for (check.shown.items) |*shown| shown.deinit(gpa);
        check.shown.deinit(gpa);
        for (check.boxes.items) |*boxes| boxes.deinit(gpa);
        check.boxes.deinit(gpa);
        check.findings.deinit(gpa);
        check.* = undefined;
    }
};

/// The box an element was declared with, which the tape keeps only in the
/// columns that layout and paint read.
///
/// A pointer in a box need only hold for the call that declares it, so
/// the check hashes each field of the box through its pointers then, and
/// later reads only the fields that hold no pointer.
pub const Declared = struct {
    node: u32,
    box: style.Box,
    /// Each field of `box`, hashed through its pointers and slices.
    hashes: [box_fields.len]u64,

    fn init(node: u32, box: style.Box) Declared {
        var hashes: [box_fields.len]u64 = undefined;
        inline for (box_fields, 0..) |name, i| hashes[i] = hashDeep(0, @field(box, name));
        return .{ .node = node, .box = box, .hashes = hashes };
    }
};

const box_fields = @typeInfo(style.Box).@"struct".field_names;

/// What a view showed: what its body declared at the first check after it
/// last rendered.
pub const Shown = struct {
    /// A copy of the elements, the texts and the icons the view declared,
    /// the lists of a tape that `compare` reads. The rest stay empty.
    tape: Tape = .empty,
    boxes: std.ArrayList(Declared) = .empty,
    /// The view's `renders` then.
    renders: u32 = 0,
    /// The group its slot handed it then. A view whose slot hands it
    /// another is restyled with no body run, and shows what the new group
    /// makes of its texts.
    handed: inherit.Handed = .{},
    /// Whether `tape` holds what the view in this row declared.
    is_set: bool = false,
    /// Whether a finding has named the view since it last rendered.
    is_reported: bool = false,

    fn deinit(shown: *Shown, gpa: Allocator) void {
        shown.tape.deinit(gpa);
        shown.boxes.deinit(gpa);
    }

    /// Copies what a body declared into `tape` and `boxes`, the elements
    /// column by column as `clone` of std/multi_array_list.zig does, into
    /// lists that keep their capacity. The window's tape for the depth keeps
    /// its own, so a warm frame allocates nothing in either.
    fn keep(shown: *Shown, gpa: Allocator, tape: *const Tape, boxes: []const Declared) Allocator.Error!void {
        const kept = &shown.tape;
        try kept.nodes.resize(gpa, tape.nodes.len);
        const from = tape.nodes.slice();
        const into = kept.nodes.slice();
        inline for (comptime std.enums.values(std.MultiArrayList(Tape.Element).Field)) |column| {
            @memcpy(into.items(column), from.items(column));
        }
        inline for (.{ "texts", "bytes", "icons" }) |name| {
            @field(kept, name).clearRetainingCapacity();
            try @field(kept, name).appendSlice(gpa, @field(tape, name).items);
        }
        shown.boxes.clearRetainingCapacity();
        try shown.boxes.appendSlice(gpa, boxes);
    }
};

/// What made a frame run bodies: the first few marks since the last check.
pub const Causes = struct {
    buffer: [capacity]Cause = undefined,
    len: u8 = 0,
    /// How many more there were than `capacity`.
    more: u32 = 0,

    pub const capacity = 4;

    fn add(causes: *Causes, cause: Cause) void {
        if (causes.len != 0 and std.meta.eql(causes.buffer[causes.len - 1].view, cause.view)) return;
        if (causes.len == capacity) {
            causes.more += 1;
            return;
        }
        causes.buffer[causes.len] = cause;
        causes.len += 1;
    }

    pub fn slice(causes: *const Causes) []const Cause {
        return causes.buffer[0..causes.len];
    }
};

/// One reason a view was marked to render.
pub const Cause = struct {
    /// The view marked, or the deepest view an event pass ran.
    view: u32,
    what: What,

    pub const What = union(enum) {
        /// `Window.invalidate`, or a mark that no event pass made.
        invalidate,
        /// An event pass, by the kind of what it delivered.
        event: std.meta.Tag(event_pass.Delivery),
    };
};

/// A view that declares other than the window shows.
pub const Finding = struct {
    /// The view's row, and the key of the slot that mounts it.
    view: u32,
    key: Tape.Key,
    /// The view's type, as `@typeName` writes it.
    type_name: []const u8,
    /// The window's frame that skipped it.
    frame: u32,
    difference: Difference,
    causes: Causes,

    pub fn format(finding: Finding, writer: *Writer) Writer.Error!void {
        const difference = &finding.difference;
        try writer.print("view {d} ({s}, key 0x{x}) was skipped by frame {d} and declares other than the window shows: element {d}", .{
            finding.view, finding.type_name, @backingInt(finding.key), finding.frame, difference.element,
        });
        if (difference.key) |key| try writer.print(" (key 0x{x})", .{@backingInt(key)});
        try writer.print(" differs in {s}: {s} now, {s} shown. The frame ran for ", .{ difference.path.slice(), difference.now.slice(), difference.shown.slice() });
        const causes = finding.causes.slice();
        if (causes.len == 0) try writer.writeAll("a mark no event made");
        for (causes, 0..) |cause, i| {
            if (i != 0) try writer.writeAll(", ");
            switch (cause.what) {
                .invalidate => try writer.print("a mark of view {d}", .{cause.view}),
                .event => |kind| try writer.print("a {t} that reached view {d}", .{ kind, cause.view }),
            }
        }
        if (finding.causes.more != 0) try writer.print(" and {d} more", .{finding.causes.more});
        try writer.writeAll(".");
    }
};

/// Where two declarations first differ: the element, the path of fields
/// to the value, and the value on each side as text.
pub const Difference = struct {
    element: u32 = 0,
    key: ?Tape.Key = null,
    path: Text = .{},
    now: Text = .{},
    shown: Text = .{},
};

/// A short text kept in place, cut at its capacity.
pub const Text = struct {
    buffer: [capacity]u8 = undefined,
    len: u8 = 0,

    pub const capacity = 120;

    pub fn slice(text: *const Text) []const u8 {
        return text.buffer[0..text.len];
    }

    fn print(text: *Text, comptime format: []const u8, args: anytype) void {
        var writer: Writer = .fixed(text.buffer[text.len..]);
        writer.print(format, args) catch {};
        text.len += @intCast(writer.end);
    }

    fn truncate(text: *Text, len: u8) void {
        text.len = len;
    }
};

/// Runs the check after a frame that ran a body, when the window has it on.
/// A check that runs out of memory leaves the frame unchecked, so that the
/// check never fails what the frame did.
pub fn afterFrame(core: *Core) void {
    const check = &core.stale_check;
    if (!check.is_on) return;
    const zone = trace.Zone.begin(.{ .src = @src(), .name = "stale check" });
    defer zone.end();
    defer check.causes = .{};
    runPass(core) catch log.warn("frame {d} went unchecked: out of memory", .{core.frame});
}

fn runPass(core: *Core) Allocator.Error!void {
    const check = &core.stale_check;
    const gpa = core.gpa;
    const rows = core.views.len;
    if (check.shown.items.len < rows) try check.shown.appendNTimes(gpa, .{}, rows - check.shown.items.len);
    const pending = core.pending;
    const focus_request = core.focus_request;
    for (core.views.items(.dirty)) |*marks| marks.event = true;
    core.delivery = .{ .wake = no_view };
    check.is_running = true;
    defer {
        check.is_running = false;
        core.delivery = null;
        for (core.views.items(.dirty)) |*marks| marks.event = false;
        // The bodies may only have asked; the pass answered nothing.
        core.pending = pending;
        core.focus_request = focus_request;
        core.open.clearRetainingCapacity();
    }
    core.open.clearRetainingCapacity();
    var ui: Ui = .{ .core = core, .mode = .event, .current = Core.root, .key = Core.root_key, .tape = core.tapeOf(Core.root), .base = 0 };
    try core.renderRootFn(core.views.items(.header)[Core.root], &ui);
}

/// Keeps the box of element `node`, which the body running at `depth`
/// declared in the check's event pass, beside the scratch tape. The first
/// element of a body starts its list.
pub fn noteBox(core: *Core, depth: u32, node: u32, box: style.Box) Allocator.Error!void {
    const check = &core.stale_check;
    if (!check.is_running) return;
    const gpa = core.gpa;
    while (check.boxes.items.len <= depth) try check.boxes.append(gpa, .empty);
    const boxes = &check.boxes.items[depth];
    if (node == 0) boxes.clearRetainingCapacity();
    try boxes.append(gpa, .init(node, box));
}

/// Ends a body that ran in an event pass. In the check's own pass, it takes
/// what view `index` of type `type_name` declared at `depth` as what the
/// window shows when the view rendered since, and otherwise compares the
/// two. In any other pass, it notes what the pass was for.
pub fn endBody(core: *Core, index: u32, type_name: []const u8, depth: u32) void {
    const check = &core.stale_check;
    if (!check.is_running) return noteEvent(core, index);
    const tape = &core.scratch.items[depth];
    if (check.boxes.items.len <= depth) check.boxes.append(core.gpa, .empty) catch return;
    const boxes = &check.boxes.items[depth];
    // A body that declared nothing left the boxes of the body before.
    if (tape.nodes.len == 0) boxes.clearRetainingCapacity();
    const shown = &check.shown.items[index];
    const renders = core.views.items(.renders)[index];
    const handed = core.handed.items[index];
    if (!shown.is_set or shown.renders != renders or shown.handed.group != handed.group or shown.handed.declared != handed.declared) {
        shown.keep(core.gpa, tape, boxes.items) catch {
            shown.is_set = false;
            return;
        };
        shown.renders = renders;
        shown.handed = handed;
        shown.is_set = true;
        shown.is_reported = false;
        return;
    }
    if (shown.is_reported) return;
    const difference = compare(&shown.tape, shown.boxes.items, tape, boxes.items) orelse return;
    shown.is_reported = true;
    const finding: Finding = .{
        .view = index,
        .key = core.views.items(.key)[index],
        .type_name = type_name,
        .frame = core.frame,
        .difference = difference,
        .causes = check.causes,
    };
    if (check.is_logged) log.err("{f}", .{finding});
    check.findings.append(core.gpa, finding) catch {};
}

/// Forgets what the view in row `index` showed, since a new view takes the
/// row.
pub fn forget(core: *Core, index: u32) void {
    const check = &core.stale_check;
    if (index < check.shown.items.len) check.shown.items[index].is_set = false;
}

/// Writes `bytes` over text `text` of what view `index` shows, as
/// `Tape.rewriteText` wrote them over the window's tape with no body run,
/// so that the body that now declares them is not taken for stale.
pub fn noteRewrite(core: *Core, index: u32, text: u32, bytes: []const u8) void {
    const check = &core.stale_check;
    if (!check.is_on or index >= check.shown.items.len) return;
    const shown = &check.shown.items[index];
    if (!shown.is_set or text >= shown.tape.texts.items.len) return;
    _ = shown.tape.rewriteText(text, bytes);
}

/// Notes that view `index` was marked to render.
pub fn noteMark(core: *Core, index: u32) void {
    const check = &core.stale_check;
    if (!check.is_on or check.is_running) return;
    check.causes.add(.{ .view = index, .what = .invalidate });
}

/// Notes what the event pass under way is for, once a pass, at its first
/// body to end, which is the deepest on its path.
fn noteEvent(core: *Core, index: u32) void {
    const check = &core.stale_check;
    if (!check.is_on) return;
    const delivery = core.delivery orelse return;
    if (check.noted_pass == core.pending.event_passes) return;
    check.noted_pass = core.pending.event_passes;
    check.causes.add(.{ .view = index, .what = .{ .event = std.meta.activeTag(delivery) } });
}

/// Where what a body declares now, `tape` and `boxes`, first differs from
/// what it declared before, `was` and `was_boxes`, or null when the two
/// are the same. Elements come in order, and within one its place in the
/// tree, its key, its box, and then its text or its icon. What a box that
/// a sheet's `::before`, `::after` or `::marker` made holds is the sheet's,
/// whose counters may number it anew with no body run, so only its place
/// and its key count.
pub fn compare(was: *const Tape, was_boxes: []const Declared, tape: *const Tape, boxes: []const Declared) ?Difference {
    const nodes = tape.nodes.slice();
    const was_nodes = was.nodes.slice();
    const len = @min(nodes.len, was_nodes.len);
    var box_at: usize = 0;
    var was_box_at: usize = 0;
    var generated_end: u32 = 0;
    for (0..len) |i| {
        const node: u32 = @intCast(i);
        var difference: Difference = .{ .element = node, .key = was_nodes.items(.key)[i] };
        inline for (.{ "kind", "parent", "end", "key" }) |name| {
            const column = @field(std.MultiArrayList(Tape.Element).Field, name);
            if (diffValue(nodes.items(column)[i], was_nodes.items(column)[i], &difference, name)) return difference;
        }
        if (Tape.generatedOf(nodes, node) != null) generated_end = nodes.items(.end)[i];
        if (node < generated_end) continue;
        const box = boxOf(boxes, &box_at, node);
        const was_box = boxOf(was_boxes, &was_box_at, node);
        if (diffBoxes(box, was_box, &difference)) return difference;
        switch (nodes.items(.kind)[i]) {
            .text => {
                const text = tape.texts.items[nodes.items(.payload)[i]];
                const was_text = was.texts.items[was_nodes.items(.payload)[i]];
                if (diffBytes(tape.textBytes(text), was.textBytes(was_text), &difference)) return difference;
                if (diffText(text, was_text, &difference)) return difference;
            },
            .icon => {
                const icon = tape.icons.items[nodes.items(.payload)[i]];
                const was_icon = was.icons.items[was_nodes.items(.payload)[i]];
                icon_fields: inline for (@typeInfo(Tape.Icon).@"struct".field_names) |name| {
                    if (comptime std.mem.eql(u8, name, "record")) continue :icon_fields;
                    if (diffValue(@field(icon, name), @field(was_icon, name), &difference, "icon." ++ name)) return difference;
                }
            },
            .box, .slot => {},
        }
    }
    if (nodes.len == was_nodes.len) return null;
    var difference: Difference = .{ .element = @intCast(len) };
    difference.path.print("the number of elements", .{});
    difference.now.print("{d}", .{nodes.len});
    difference.shown.print("{d}", .{was_nodes.len});
    return difference;
}

/// The box of element `node` in `boxes`, which are in the order of their
/// elements, from `at.*` on, or null for an element declared with none,
/// such as a box a sheet's `::before` made. Moves `at.*` past it.
fn boxOf(boxes: []const Declared, at: *usize, node: u32) ?*const Declared {
    while (at.* < boxes.len) {
        const declared = &boxes[at.*];
        if (declared.node > node) return null;
        at.* += 1;
        if (declared.node == node) return declared;
    }
    return null;
}

/// Whether two declared boxes differ, by the hashes of their fields, and
/// where: the field and the values in it, for a field that holds no
/// pointer, and the field alone for one that does.
fn diffBoxes(now: ?*const Declared, shown: ?*const Declared, difference: *Difference) bool {
    const now_box = now orelse {
        if (shown == null) return false;
        difference.path.print("box", .{});
        difference.now.print("none", .{});
        difference.shown.print("a box", .{});
        return true;
    };
    const shown_box = shown orelse {
        difference.path.print("box", .{});
        difference.now.print("a box", .{});
        difference.shown.print("none", .{});
        return true;
    };
    inline for (box_fields, 0..) |name, i| {
        if (now_box.hashes[i] != shown_box.hashes[i]) {
            if (comptime !hasPointer(@FieldType(style.Box, name))) {
                if (diffValue(@field(now_box.box, name), @field(shown_box.box, name), difference, "box." ++ name)) return true;
            }
            difference.path.print("box." ++ name, .{});
            difference.now.print("another value", .{});
            difference.shown.print("the value it read through a pointer before", .{});
            return true;
        }
    }
    return false;
}

/// Whether a value of `T` holds a pointer or a slice anywhere.
fn hasPointer(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .pointer => true,
        .optional => |optional| hasPointer(optional.child),
        .array => |array| hasPointer(array.child),
        .@"struct" => |info| {
            if (info.layout == .@"bitpack") return false;
            inline for (info.field_types) |Field| {
                if (hasPointer(Field)) return true;
            }
            return false;
        },
        .@"union" => |info| {
            if (info.layout == .@"bitpack") return false;
            inline for (info.field_types) |Field| {
                if (hasPointer(Field)) return true;
            }
            return false;
        },
        else => false,
    };
}

/// A hash of `value` that follows every pointer and slice, as
/// `std.hash.autoHashStrat` hashes with `.DeepRecursive`
/// (std/hash/auto_hash.zig), with a float hashed by its bits, which std
/// refuses, and as a chain of one-shot `Wyhash.hash` calls, as
/// `view.hashProps` makes its hash.
fn hashDeep(seed: u64, value: anytype) u64 {
    const T = @TypeOf(value);
    switch (@typeInfo(T)) {
        .void => return seed,
        .bool => return hashDeep(seed, @intFromBool(value)),
        .int => |int| {
            const Padded = @Int(.unsigned, @sizeOf(T) * 8);
            const bits: Padded = @as(@Int(.unsigned, int.bits), @bitCast(value));
            return std.hash.Wyhash.hash(seed, std.mem.asBytes(&bits));
        },
        .float => |float| return hashDeep(seed, @as(@Int(.unsigned, float.bits), @bitCast(value))),
        .@"enum" => return hashDeep(seed, @backingInt(value)),
        .error_set => return hashDeep(seed, @intFromError(value)),
        .pointer => |pointer| switch (pointer.size) {
            .one => switch (@typeInfo(pointer.child)) {
                .@"fn", .@"opaque" => return hashDeep(seed, @intFromPtr(value)),
                else => return hashDeep(hashDeep(seed, true), value.*),
            },
            .slice => {
                var hash = hashDeep(seed, value.len);
                for (value) |item| hash = hashDeep(hash, item);
                return hash;
            },
            .many, .c => return hashDeep(seed, @intFromPtr(value)),
        },
        .optional => {
            const payload = value orelse return hashDeep(seed, false);
            return hashDeep(hashDeep(seed, true), payload);
        },
        .array => {
            var hash = seed;
            for (value) |item| hash = hashDeep(hash, item);
            return hash;
        },
        .vector => |vector| {
            var hash = seed;
            for (0..vector.len) |i| hash = hashDeep(hash, value[i]);
            return hash;
        },
        .@"struct" => |info| {
            if (info.layout == .@"bitpack") return hashDeep(seed, @as(info.backing_integer.?, @bitCast(value)));
            var hash = seed;
            inline for (info.field_names, info.field_attrs) |name, attrs| {
                if (!attrs.@"comptime") hash = hashDeep(hash, @field(value, name));
            }
            return hash;
        },
        .@"union" => |info| {
            if (info.layout == .@"bitpack") return hashDeep(seed, @as(info.backing_integer.?, @bitCast(value)));
            if (info.tag_type == null) @compileError("the stale-view check cannot hash the untagged union " ++ @typeName(T));
            switch (value) {
                inline else => |payload, tag| return hashDeep(hashDeep(seed, tag), payload),
            }
        },
        else => @compileError("the stale-view check cannot hash " ++ @typeName(T)),
    }
}

fn diffBytes(now: []const u8, shown: []const u8, difference: *Difference) bool {
    if (std.mem.eql(u8, now, shown)) return false;
    difference.path.print("text", .{});
    difference.now.print("\"{s}\"", .{now});
    difference.shown.print("\"{s}\"", .{shown});
    return true;
}

/// Whether a text's style differs, leaving out where its bytes start and
/// what layout and paint write.
fn diffText(now: Tape.Text, shown: Tape.Text, difference: *Difference) bool {
    const skipped = [_][]const u8{ "start", "len", "has_content", "line", "used", "content", "first_record", "end_record", "bidi" };
    fields: inline for (@typeInfo(Tape.Text).@"struct".field_names) |name| {
        inline for (skipped) |skip| {
            if (comptime std.mem.eql(u8, skip, name)) continue :fields;
        }
        if (diffValue(@field(now, name), @field(shown, name), difference, "text." ++ name)) return true;
    }
    return false;
}

/// Whether `now` and `shown` differ, and if so, records where in
/// `difference`, under the path `name`.
fn diffValue(now: anytype, shown: @TypeOf(now), difference: *Difference, comptime name: []const u8) bool {
    const start = difference.path.len;
    difference.path.print(name, .{});
    if (diff(@TypeOf(now), now, shown, difference)) return true;
    difference.path.truncate(start);
    return false;
}

/// Whether `now` and `shown` differ, by the kind of `T`, as
/// `expectEqualDeepInner` of std/testing.zig compares two values, with a
/// float compared by its bits. On a difference it adds the rest of the path
/// and both values to `difference`.
fn diff(comptime T: type, now: T, shown: T, difference: *Difference) bool {
    switch (@typeInfo(T)) {
        .void => return false,
        .bool, .int, .@"enum", .error_set => {
            if (now == shown) return false;
            return leaf(now, shown, difference);
        },
        .float => |float| {
            const Bits = @Int(.unsigned, float.bits);
            if (@as(Bits, @bitCast(now)) == @as(Bits, @bitCast(shown))) return false;
            return leaf(now, shown, difference);
        },
        .optional => {
            const now_value = now orelse {
                if (shown == null) return false;
                difference.now.print("null", .{});
                difference.shown.print("a value", .{});
                return true;
            };
            const shown_value = shown orelse {
                difference.now.print("a value", .{});
                difference.shown.print("null", .{});
                return true;
            };
            return diff(@TypeOf(now_value), now_value, shown_value, difference);
        },
        .pointer => |pointer| switch (pointer.size) {
            .one => switch (@typeInfo(pointer.child)) {
                .@"fn", .@"opaque" => {
                    if (now == shown) return false;
                    return leaf(now, shown, difference);
                },
                else => {
                    if (now == shown) return false;
                    return diff(pointer.child, now.*, shown.*, difference);
                },
            },
            .slice => {
                if (now.len != shown.len) {
                    difference.path.print(".len", .{});
                    return leaf(now.len, shown.len, difference);
                }
                for (now, shown, 0..) |a, b, i| {
                    const start = difference.path.len;
                    difference.path.print("[{d}]", .{i});
                    if (diff(pointer.child, a, b, difference)) return true;
                    difference.path.truncate(start);
                }
                return false;
            },
            .many, .c => {
                if (now == shown) return false;
                return leaf(now, shown, difference);
            },
        },
        .array => |array| {
            for (now, shown, 0..) |a, b, i| {
                const start = difference.path.len;
                difference.path.print("[{d}]", .{i});
                if (diff(array.child, a, b, difference)) return true;
                difference.path.truncate(start);
            }
            return false;
        },
        .vector => |vector| {
            for (0..vector.len) |i| {
                const start = difference.path.len;
                difference.path.print("[{d}]", .{i});
                if (diff(vector.child, now[i], shown[i], difference)) return true;
                difference.path.truncate(start);
            }
            return false;
        },
        .@"struct" => |info| {
            if (info.layout == .@"bitpack") {
                if (now == shown) return false;
                return leaf(@as(info.backing_integer.?, @bitCast(now)), @as(info.backing_integer.?, @bitCast(shown)), difference);
            }
            inline for (info.field_names, info.field_types, info.field_attrs) |name, Field, attrs| {
                if (attrs.@"comptime") continue;
                const start = difference.path.len;
                difference.path.print("." ++ name, .{});
                if (diff(Field, @field(now, name), @field(shown, name), difference)) return true;
                difference.path.truncate(start);
            }
            return false;
        },
        .@"union" => |info| {
            if (info.layout == .@"bitpack") {
                if (now == shown) return false;
                return leaf(@as(info.backing_integer.?, @bitCast(now)), @as(info.backing_integer.?, @bitCast(shown)), difference);
            }
            if (info.tag_type == null) @compileError("the stale-view check cannot compare the untagged union " ++ @typeName(T));
            if (std.meta.activeTag(now) != std.meta.activeTag(shown)) {
                difference.now.print(".{t}", .{std.meta.activeTag(now)});
                difference.shown.print(".{t}", .{std.meta.activeTag(shown)});
                return true;
            }
            switch (now) {
                inline else => |value, tag| {
                    const start = difference.path.len;
                    difference.path.print(".{t}", .{tag});
                    if (diff(@TypeOf(value), value, @field(shown, @tagName(tag)), difference)) return true;
                    difference.path.truncate(start);
                    return false;
                },
            }
        },
        else => @compileError("the stale-view check cannot compare " ++ @typeName(T)),
    }
}

/// Records both values of a difference as text.
fn leaf(now: anytype, shown: @TypeOf(now), difference: *Difference) bool {
    const T = @TypeOf(now);
    switch (@typeInfo(T)) {
        .@"enum" => |info| if (info.mode == .exhaustive) {
            difference.now.print(".{t}", .{now});
            difference.shown.print(".{t}", .{shown});
        } else {
            // A name hashed into a number, such as a `Tape.Class`, has no tag.
            difference.now.print("0x{x}", .{@backingInt(now)});
            difference.shown.print("0x{x}", .{@backingInt(shown)});
        },
        .pointer => {
            difference.now.print("{*}", .{now});
            difference.shown.print("{*}", .{shown});
        },
        else => {
            difference.now.print("{any}", .{now});
            difference.shown.print("{any}", .{shown});
        },
    }
    return true;
}

const testing = std.testing;
const TestWindow = @import("../testing.zig").Window;

/// What the app of these tests keeps: a count that a label shows, and the
/// revision that moves on with each change of it.
const Counter = struct {
    count: u32 = 0,
    revision: u32 = 0,

    fn set(counter: *Counter, count: u32) void {
        counter.count = count;
        counter.revision += 1;
    }
};

/// A label that shows the count, which it reads through a pointer, with
/// the revision beside it in its props.
const Label = struct {
    pub const Props = struct { counter: *const Counter, revision: u32 };

    pub fn render(_: *Label, ui: *Ui, props: Props) !void {
        ui.print("{d}", .{props.counter.count}, .{});
    }
};

/// A label that reads the count through a pointer and has no revision.
const Forgetful = struct {
    pub const Props = struct { counter: *const Counter };

    pub fn render(_: *Forgetful, ui: *Ui, props: Props) !void {
        const row = ui.open(.{ .id = .named("row"), .background = if (props.counter.count > 2) .rgb(0xff0000) else .rgb(0x00ff00) });
        defer ui.close(row);
        ui.print("{d}", .{props.counter.count}, .{});
    }
};

/// A root that mounts both labels.
const Board = struct {
    pub const Props = struct { counter: *const Counter };

    pub fn render(_: *Board, ui: *Ui, props: Props) !void {
        const column = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(column);
        _ = ui.mount(Label, .{ .counter = props.counter, .revision = props.counter.revision }, .{ .id = .named("label") });
        _ = ui.mount(Forgetful, .{ .counter = props.counter }, .{ .id = .named("forgetful") });
    }
};

/// A root that mounts the label with its revision.
const Honest = struct {
    pub const Props = struct { counter: *const Counter };

    pub fn render(_: *Honest, ui: *Ui, props: Props) !void {
        const column = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(column);
        _ = ui.mount(Label, .{ .counter = props.counter, .revision = props.counter.revision }, .{ .id = .named("label") });
    }
};

test "a view that reads through a pointer with a revision in its props passes the check" {
    var counter: Counter = .{};
    var window: TestWindow = try .init(testing.allocator, testing.io, Honest, .{ .counter = &counter }, .{});
    defer window.deinit();
    window.core.stale_check.is_on = true;
    try window.frame();
    for (1..4) |count| {
        counter.set(@intCast(count));
        window.invalidate();
        try window.frame();
    }
    try testing.expectEqual(0, window.core.stale_check.findings.items.len);
}

test "a view that reads through a pointer with no revision is reported once, with its element, field and cause" {
    var counter: Counter = .{};
    var window: TestWindow = try .init(testing.allocator, testing.io, Board, .{ .counter = &counter }, .{});
    defer window.deinit();
    const check = &window.core.stale_check;
    check.is_on = true;
    check.is_logged = false;
    try window.frame();
    try testing.expectEqual(0, check.findings.items.len);

    counter.set(1);
    window.invalidate();
    try window.frame();
    try testing.expectEqual(1, check.findings.items.len);
    const finding = check.findings.items[0];
    try testing.expectEqual(window.core.by_key.get(finding.key).?, finding.view);
    try testing.expectStringEndsWith(finding.type_name, "Forgetful");
    // The row's background is the same, and its text is the first
    // difference.
    try testing.expectEqual(1, finding.difference.element);
    try testing.expectEqualStrings("text", finding.difference.path.slice());
    try testing.expectEqualStrings("\"1\"", finding.difference.now.slice());
    try testing.expectEqualStrings("\"0\"", finding.difference.shown.slice());
    try testing.expectEqual(Cause{ .view = Core.root, .what = .invalidate }, finding.causes.slice()[0]);

    // It stays stale, and is not reported again.
    counter.set(2);
    window.invalidate();
    try window.frame();
    try testing.expectEqual(1, check.findings.items.len);

    var bytes: [512]u8 = undefined;
    var writer: Writer = .fixed(&bytes);
    try writer.print("{f}", .{finding});
    try testing.expect(std.mem.find(u8, writer.buffered(), "differs in text: \"1\" now, \"0\" shown. The frame ran for a mark of view 0.") != null);
}

test "a finding names the event that made the frame run, by the kind of what it delivered" {
    var counter: Counter = .{};
    var window: TestWindow = try .init(testing.allocator, testing.io, Board, .{ .counter = &counter }, .{});
    defer window.deinit();
    const check = &window.core.stale_check;
    check.is_on = true;
    check.is_logged = false;
    try window.frame();

    // A wake of the label alone, the first view the board mounts, runs the
    // path to it, which skips the forgetful view while the count changes
    // under it.
    counter.set(1);
    const label: u32 = 1;
    try window.wake(.{ .tokens = &.{@fromBackingInt(@backingInt(window.core.views.items(.key)[label]))} });
    try window.frame();
    try testing.expectEqual(1, check.findings.items.len);
    const finding = check.findings.items[0];
    try testing.expectStringEndsWith(finding.type_name, "Forgetful");
    try testing.expectEqual(Cause{ .view = label, .what = .{ .event = .wake } }, finding.causes.slice()[0]);

    var bytes: [512]u8 = undefined;
    var writer: Writer = .fixed(&bytes);
    try writer.print("{f}", .{finding});
    var wanted: [64]u8 = undefined;
    try testing.expectStringEndsWith(writer.buffered(), try std.mem.print(&wanted, "The frame ran for a wake that reached view {d}.", .{label}));
}

test "a box field that a stale view would change is named by its path" {
    var counter: Counter = .{ .count = 2 };
    var window: TestWindow = try .init(testing.allocator, testing.io, Board, .{ .counter = &counter }, .{});
    defer window.deinit();
    const check = &window.core.stale_check;
    check.is_on = true;
    check.is_logged = false;
    try window.frame();
    counter.set(3);
    window.invalidate();
    try window.frame();
    try testing.expectEqual(1, check.findings.items.len);
    const difference = check.findings.items[0].difference;
    try testing.expectEqual(0, difference.element);
    try testing.expectEqualStrings("box.background.r", difference.path.slice());
}

test "a view that renders again shows what it declares, and the check changes no counter of the frame" {
    var counter: Counter = .{};
    var window: TestWindow = try .init(testing.allocator, testing.io, Board, .{ .counter = &counter }, .{});
    defer window.deinit();
    const check = &window.core.stale_check;
    check.is_on = true;
    check.is_logged = false;
    try window.frame();
    counter.set(1);
    window.invalidate();
    try window.frame();
    try testing.expectEqual(1, check.findings.items.len);
    // The root and the label with its revision.
    try testing.expectEqual(2, window.core.stats.views_rendered);
    try testing.expectEqual(0, window.core.stats.event_passes);

    // A mark of the stale view itself runs its body, and the window then
    // shows what it declares.
    window.core.invalidate(window.core.by_key.get(check.findings.items[0].key).?);
    try window.frame();
    counter.revision += 1;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(1, check.findings.items.len);
}
