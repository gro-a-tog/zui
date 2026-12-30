//! The declarations of `transition` and `animation` whose value needs the
//! element: `var()`, `if()`, `attr()`, `sibling-index()` or `1em`. One is written out
//! with what the element knows in place, and read as the sheet's own are. A
//! memo keyed by what was written keeps each, so that a steady frame
//! allocates nothing.

const std = @import("std");
const Allocator = std.mem.Allocator;
const css_values = @import("../values.zig");
const Core = @import("../../Window.zig");
const Customs = @import("Customs.zig");
const Measured = @import("Measured.zig");
const Rules = @import("Rules.zig");
const Styles = @import("Styles.zig");
const Token = @import("../tokenizer.zig").Token;
const tree = @import("../tree.zig");
const OwnMotions = @This();

/// The read of each declaration for each map of custom properties it was
/// asked for, where it needs nothing else of the element.
by_customs: std.hash_map.Auto(CustomsKey, u32) = .empty,
/// The read of each declaration for each value it was written out as.
by_text: std.hash_map.Auto(TextKey, u32) = .empty,
/// Room for the declaration written out for one element.
text: std.ArrayList(u8) = .empty,
/// How many reads `by_text` holds before `isFull`.
limit: u32 = 4096,

const CustomsKey = struct { read: u32, customs: Customs.Map };
const TextKey = struct { read: u32, digest: u64 };

/// What `writtenFor` does with the lengths in a value: it writes what they are
/// for the element, or keeps them as written.
pub const Lengths = enum { computes, keeps };

pub fn deinit(kept: *OwnMotions, gpa: Allocator) void {
    kept.by_customs.deinit(gpa);
    kept.by_text.deinit(gpa);
    kept.text.deinit(gpa);
    kept.* = undefined;
}

/// Forgets every read, whose declarations belong to a sheet that went or were
/// forgotten by `Motions.forgetOwn`.
pub fn reset(kept: *OwnMotions) void {
    kept.by_customs.clearRetainingCapacity();
    kept.by_text.clearRetainingCapacity();
}

/// Whether values that changed from frame to frame filled the memo, after
/// which the cascade forgets it and restyles every view.
pub fn isFull(kept: *const OwnMotions) bool {
    return kept.by_text.count() > kept.limit;
}

/// The index in `Motions.reads` of what the declaration that read `waiting`
/// waits for computes to for `element`: its lists, or the initial values where
/// it is invalid at computed-value time.
pub fn read(gpa: Allocator, core: *const Core, element: tree.Element, waiting: u32) Allocator.Error!u32 {
    const styles = core.styles.?;
    const kept = &styles.own_motions;
    const motions = &styles.motions;
    const customs = styles.customsOf(element);
    const by_customs: CustomsKey = .{ .read = waiting, .customs = customs };
    if (kept.by_customs.get(by_customs)) |found| return found;
    const asked = motions.reads.items[waiting];
    var reads_element = false;
    const reads = try readsOf(gpa, styles, customs, asked.needs);
    const written = try writtenFor(gpa, core, element, reads, asked.declaration, asked.needs, .computes, &reads_element);
    const by_text: TextKey = .{ .read = waiting, .digest = std.hash.Wyhash.hash(0, written orelse "") };
    const found = kept.by_text.get(by_text) orelse found: {
        try kept.by_text.ensureUnusedCapacity(gpa, 1);
        const made = try motions.addOwn(gpa, &styles.rules, waiting, written);
        kept.by_text.putAssumeCapacity(by_text, made);
        break :found made;
    };
    // The bytes of a live value change while its map stays the same.
    if (!asked.needs.contains(.attributes) and !reads_element and !styles.customs.isLive(reads)) try kept.by_customs.put(gpa, by_customs, found);
    return found;
}

/// The one rule of a sheet, which sets what declaration `declaration` of the
/// window's sheet computes to for `element`, of which its value needs
/// `needs`, with the custom properties `reads`, which `readsOf` gives, or
/// null where it is invalid at computed-value time. It holds until the next
/// call. Notes in `reads_element` whether it counts the element's siblings or
/// computes a length of it.
pub fn writtenFor(gpa: Allocator, core: *const Core, element: tree.Element, reads: Customs.Map, declaration: u32, needs: Rules.Needs, lengths: Lengths, reads_element: *bool) Allocator.Error!?[:0]const u8 {
    const styles = core.styles.?;
    const text = &styles.own_motions.text;
    const sheet = &styles.rules.sheet;
    const declared_value = sheet.declarations[declaration].value;
    var value: []const Token = sheet.tokens[declared_value.start..declared_value.end];
    if (needs.contains(.customs)) value = try styles.substituteFor(core, element, reads, value) orelse return null;
    if (lengths == .computes) {
        const computed = try Measured.compute(styles, core, element, value) orelse {
            reads_element.* = true;
            return null;
        };
        if (computed.ptr != value.ptr) reads_element.* = true;
        value = computed;
    }
    text.clearRetainingCapacity();
    var out: std.Io.Writer.Allocating = .fromArrayList(gpa, text);
    defer text.* = out.toArrayList();
    write(&out.writer, core, element, styles.customs.sourceOf(sheet.source), sheet.propertyName(sheet.declarations[declaration]), value, reads_element) catch return error.OutOfMemory;
    const written = out.written();
    return written[0 .. written.len - 1 :0];
}

/// The custom properties of an element with `customs` that a declaration of
/// motion which needs `needs` reads: none, or those that no keyframe declares,
/// since the others hold their initial value in a property that no animation
/// moves (css-variables-1 §animation-tainted).
pub fn readsOf(gpa: Allocator, styles: *Styles, customs: Customs.Map, needs: Rules.Needs) Allocator.Error!Customs.Map {
    if (!needs.contains(.customs)) return .empty;
    const frames = styles.motions.custom_frames;
    if (frames.len == 0) return customs;
    const held = styles.customs.get(customs);
    const own = try gpa.alloc(Customs.Own, held.len);
    defer gpa.free(own);
    var count: usize = 0;
    var has_tainted = false;
    for (held) |property| {
        const is_tainted = for (frames) |frame| {
            if (css_values.eqlCustomName(frame.name, property.name)) break true;
        } else false;
        if (is_tainted) has_tainted = true;
        // `step` takes the rest from the map as from a parent's.
        const inherits = if (styles.customs.registrationOf(property.name)) |registration| registration.inherits else true;
        if (!is_tainted and inherits) continue;
        own[count] = .{ .name = property.name, .value = if (is_tainted) null else property.value };
        count += 1;
    }
    if (!has_tainted) return customs;
    return styles.customs.step(gpa, styles.rules.sheet.source, customs, own[0..count]);
}

/// Writes a rule that sets `property` to `tokens` of `source`, and a NUL, with
/// the number that each `sibling-index()` and `sibling-count()` is for
/// `element`. Notes in `reads_element` whether there is one.
fn write(writer: *std.Io.Writer, core: *const Core, element: tree.Element, source: []const u8, property: []const u8, tokens: []const Token, reads_element: *bool) std.Io.Writer.Error!void {
    try writer.print("x {{ {s}: ", .{property});
    var i: usize = 0;
    while (i < tokens.len) : (i += 1) {
        const token = tokens[i];
        // Two tokens that no source holds side by side stay two.
        if (i != 0 and tokens[i - 1].loc.end != token.loc.start) try writer.writeAll("/**/");
        const raw = token.loc.slice(source);
        if (token.tag == .function) if (Rules.siblingCounter(raw)) |counter| {
            const end = if (i + 1 < tokens.len and tokens[i + 1].tag == .whitespace) i + 2 else i + 1;
            if (end < tokens.len and tokens[end].tag == .r_paren) {
                const position = tree.positionOf(core, element);
                try writer.print("{d}", .{switch (counter) {
                    .index => position.index,
                    .count => position.count,
                }});
                reads_element.* = true;
                i = end;
                continue;
            }
        };
        try writer.writeAll(raw);
    }
    try writer.writeAll(" }\x00");
}

const testing = std.testing;
const animation = @import("../../animation.zig");
const examples = @import("examples.zig");
const font_size_examples = @import("font_size_examples.zig");
const Card = font_size_examples.Card;
const Dial = font_size_examples.Dial;
const stepTo = font_size_examples.stepTo;
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const Ui = @import("../../Ui.zig");
const TestWindow = @import("../../testing.zig").Window;

/// The box `id` of class `item`, with `value` in `data-t`.
fn item(comptime id: []const u8, comptime value: []const u8) examples.Element {
    return comptime .{ .box = .{ .id = .named(id), .classes = examples.classes(&.{ "item", id }), .attributes = &.{.{ .name = .named("data-t"), .value = value }} } };
}

const three: examples.Element = .{ .box = .{ .id = .named("list"), .classes = examples.classes(&.{"list"}) }, .children = &.{ item("a", "100ms"), item("b", "2s"), item("c", "red") } };

/// What the sheet gives the element named `id`, or null for no motion.
fn declared(window: *const TestWindow, id: Tape.Id) ?animation.Declared {
    const node = examples.find(window, id);
    return for (window.core.styles.?.motionsOf(0)) |found| {
        if (found.node == node) break found;
    } else null;
}

/// Checks `time` against `ms` milliseconds.
fn expectTime(ms: i64, time: std.Io.Duration) !void {
    try testing.expectApproxEqAbs(@as(f64, @floatFromInt(ms)), @as(f64, @floatFromInt(time.nanoseconds)) / std.time.ns_per_ms, 0.001);
}

/// Checks the delays of the animations of the three items, in milliseconds.
fn expectDelays(window: *const TestWindow, delays: [3]i64) !void {
    for (delays, [_]Tape.Id{ .named("a"), .named("b"), .named("c") }) |delay, id| try expectTime(delay, declared(window, id).?.animation.?.delay);
}

test "a time of a motion takes var(), sibling-index() and attr() of each element (css-variables-1 §using-variables)" {
    const grow = "@keyframes grow { to { width: 100px } } ";
    for ([_]struct { []const u8, [3]i64 }{
        .{ ".item { animation: grow 1s; animation-delay: calc(var(--i) * 80ms) } .a { --i: 0 } .b { --i: 1 } .c { --i: 2 }", .{ 0, 80, 160 } },
        .{ ".item { animation: grow 1s calc((sibling-index() - 1) * 80ms) }", .{ 0, 80, 160 } },
        .{ ".item { animation: grow 1s calc(sibling-count() * 1s) }", .{ 3000, 3000, 3000 } },
        // An invalid one leaves the initial value, not the rule before it.
        .{ ".item { animation: grow 1s; animation-delay: 5s; animation-delay: attr(data-t type(<time>)) }", .{ 100, 2000, 0 } },
        .{ ".item { animation: grow 1s; animation-delay: 5s; animation-delay: var(--none) }", .{ 0, 0, 0 } },
        .{ ".item { animation: grow 1s; animation-delay: var(--none, 3s) }", .{ 3000, 3000, 3000 } },
        .{ ".item { animation: grow 1s; --d: 4s; animation-delay: if(style(--late): var(--d); else: 1s) } .b { --late: 1 }", .{ 1000, 4000, 1000 } },
    }) |case| {
        var buffer: [256]u8 = undefined;
        var window = try examples.open(&three, try std.mem.print(&buffer, "{s}{s}", .{ grow, case[0] }));
        defer window.deinit();
        try expectDelays(&window, case[1]);
        // A body that runs again finds the same reads.
        const reads = window.core.styles.?.motions.reads.items.len;
        window.invalidate();
        try window.frame();
        try expectDelays(&window, case[1]);
        try testing.expectEqual(reads, window.core.styles.?.motions.reads.items.len);
    }
}

test "a shorthand of motion with var() sets each of its longhands, and none where it is invalid" {
    var window = try examples.open(&three,
        \\@keyframes grow { to { width: 100px } }
        \\.list { --timing: 2s ease-in 300ms; --name: grow; --count: 3 }
        \\.item { animation: 9s grow; transition: width 9s }
        \\.a { animation: var(--name) var(--timing) var(--count) both; transition: opacity var(--timing), height 1s }
        \\.b { animation: var(--name) var(--none); transition: opacity var(--none) }
        \\.c { animation-name: none, var(--name); transition-property: var(--name), opacity }
    );
    defer window.deinit();
    const a = declared(&window, .named("a")).?;
    try testing.expectEqualStrings("grow", a.animation.?.keyframes.name);
    try expectTime(2000, a.animation.?.duration);
    try expectTime(300, a.animation.?.delay);
    try testing.expectEqual(@as(f32, 3), a.animation.?.iterations);
    try testing.expectEqual(.both, a.animation.?.fill);
    try testing.expect(a.transition.?.properties.eql(.initOne(.opacity)));
    try expectTime(300, a.transition.?.delay);
    try testing.expect(a.transition.?.next.?.properties.eql(.initOne(.height)));
    const b = declared(&window, .named("b")).?;
    try testing.expectEqual(null, b.animation);
    try testing.expectEqual(std.Io.Duration.zero, b.transition.?.timing.eased.duration);
    const c = declared(&window, .named("c")).?;
    try testing.expectEqualStrings("grow", c.animation.?.keyframes.name);
    try testing.expect(c.transition.?.next.?.properties.eql(.initOne(.opacity)));
}

test "an inherited declaration of motion takes what var() gives the parent (css-cascade-5 §inheriting)" {
    var window = try examples.open(&three,
        \\.list { --d: 2s; --sizes: allow-keywords; transition: width var(--d); interpolate-size: var(--sizes) }
        \\.item { --d: 5s; transition: inherit; interpolate-size: numeric-only }
        \\.b { interpolate-size: var(--none) }
        \\.b { transition: height var(--d) }
        \\.list { transition-delay: var(--d) }
        \\.c { transition-delay: var(--none, inherit) }
    );
    defer window.deinit();
    try expectTime(2000, declared(&window, .named("a")).?.transition.?.timing.eased.duration);
    try expectTime(5000, declared(&window, .named("b")).?.transition.?.timing.eased.duration);
    try expectTime(2000, declared(&window, .named("c")).?.transition.?.delay);
    // `unset`, which an invalid value acts as, inherits `interpolate-size`.
    for ([_]Tape.Id{ .named("list"), .named("a"), .named("b") }, [_]style.InterpolateSize{ .allow_keywords, .numeric_only, .allow_keywords }) |id, sizes| {
        try testing.expectEqual(sizes, declared(&window, id).?.sizes);
    }
}

test "a motion reads a custom property that keyframes declare as if nothing set it (css-variables-1 §animation-tainted)" {
    var window = try examples.open(&three,
        \\@property --kept { syntax: "<time>"; inherits: false; initial-value: 7s }
        \\@keyframes grow { to { width: 100px; --d: 9s } }
        \\.item { --d: 2s; --kept: 3s; animation: grow 1s }
        \\.a { animation-delay: var(--d, 4s) }
        \\.b { animation-delay: var(--kept) }
        \\.c { animation-delay: var(--e, 1s) }
    );
    defer window.deinit();
    try expectDelays(&window, .{ 4000, 3000, 1000 });
}

test "a transition that var() times or names moves a size, a font size and a custom property" {
    for ([_][]const u8{
        ".inner { --w: 100px; width: var(--w); transition: width var(--t) linear }",
        ".inner { --w: 100px; width: var(--w); transition: var(--p) 1s linear } .card { --p: --w }",
        ".inner { --p: --w; --w: 100px; width: var(--w); transition: var(--p) 1s linear }",
        ".inner { font-size: calc(var(--w) / 10); width: 10em; transition: var(--p) 1s linear } .card { --p: font-size }",
        ".inner { font-size: 10px; width: 10em; transition: all var(--t) linear } .on .inner { font-size: 20px }",
    }) |looks| {
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer,
            \\@property --w {{ syntax: "<length>"; inherits: true; initial-value: 0px }}
            \\.card {{ width: 400px; --t: 1s; --w: 100px }} .on {{ --w: 200px }} {s} .on .inner {{ --w: 200px }}
        , .{looks}));
        defer dial.window.deinit();
        try testing.expectEqual(@as(f32, 100), examples.rect(&dial.window, .named("inner")).w);
        try dial.turn(true);
        try dial.step(500);
        try testing.expectApproxEqAbs(150, examples.rect(&dial.window, .named("inner")).w, 0.5);
        try dial.step(1000);
        try testing.expectApproxEqAbs(200, examples.rect(&dial.window, .named("inner")).w, 0.5);
    }
}

/// The three items, inside a box that declares `--i`.
const Counting = struct {
    pub const Props = struct { i: *const u32 };

    pub fn render(_: *Counting, ui: *Ui, props: Props) !void {
        const list = ui.open(three.box);
        defer ui.close(list);
        ui.printCustom(list, "--i", "{d}", .{props.i.*});
        for (three.children) |child| ui.close(ui.open(child.box));
    }
};

test "a change of what a motion waits for reaches it, and a memo that filled up is made again" {
    var i: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Counting, .{ .i = &i }, .{ .sheet =
        \\@keyframes grow { to { width: 100px } }
        \\.item { animation: grow 1s linear(0, 0.2 var(--at, 50%), 1) calc(var(--i) * 1ms) }
        \\@media (width > 5000px) { .item { --i: 70 } }
    });
    defer window.deinit();
    try window.frame();
    const styles = window.core.styles.?;
    styles.own_motions.limit = 2;
    for (1..12) |next| {
        i = @intCast(next);
        window.invalidate();
        try window.frame();
        try expectDelays(&window, @splat(i));
        try testing.expect(styles.motions.reads.items.len - styles.motions.sheet_reads <= 4);
    }
    try window.dispatch(.{ .resize = .{ .size = .{ .w = 6000, .h = 200 }, .scale = 1 } });
    try window.frame();
    try expectDelays(&window, @splat(70));
}

test "a frame of a transition that var() times allocates nothing" {
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    var is_on = false;
    var window: TestWindow = try .init(failing.allocator(), testing.io, Card, .{ .is_on = &is_on }, .{ .sheet =
        \\.card { --t: 1s; width: 400px; height: 200px }
        \\.inner { width: 100px; height: 40px; transition: width var(--t) linear calc(sibling-index() * 0s) }
        \\.on .inner { width: 200px }
    });
    defer window.deinit();
    try window.frame();
    for ([_]bool{ true, false, true }, 0..) |next, i| {
        is_on = next;
        window.invalidate();
        const allocated_bytes = failing.allocated_bytes;
        try window.frame();
        if (i == 2) try testing.expectEqual(allocated_bytes, failing.allocated_bytes);
    }
    try stepTo(&window, 100);
    const allocated_bytes = failing.allocated_bytes;
    for (2..6) |frame| {
        try stepTo(&window, @intCast(frame * 100));
        try testing.expectEqual(0, window.core.stats.views_rendered);
    }
    try testing.expectEqual(allocated_bytes, failing.allocated_bytes);
}
