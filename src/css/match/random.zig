//! A random window and random sheets, for the tests of matching and for the
//! program that times it. The tree and the first two kinds of sheet are
//! those of the probe that measured the design
//! (`.audit/probes/css-engine/match.zig`), drawn from the same seed by the
//! same calls in the same order, so a sheet here finds the pairs the probe
//! found:
//!
//!   - `mixedSheet`: rules of one to four compounds of ids, classes and
//!     tags, joined by descendant and child combinators.
//!   - `classSheet`: rules of one class each, as zui's classes are.
//!
//! The third kind, `selectorSheet`, is new. Its rules use every combinator
//! that the caller allows and every pseudo-class that matching answers, with
//! attribute selectors and some that never match, over the attributes,
//! states and texts that a second generator adds to the probe's tree.
//!
//! The probe's tree becomes a window of views: an element with one child
//! and no id, chosen by the second generator, is a slot, and its child is
//! the first element of the view it mounts. The tree the selectors see is
//! the probe's, since a slot is the parent of the first element of its view.
//!
//! The generators follow the probe, and the window follows the test views
//! of `tree.zig`: a `View` whose body declares from data its props point to.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Tape = @import("../../Tape.zig");
const Ui = @import("../../Ui.zig");
const style = @import("../../style.zig");

pub const kind_count = 24;
pub const class_count = 300;
pub const id_count = 200;
const attribute_count = 6;
const depth_limit = 12;

/// The ids `#i0` to `#i199` name. An id comes only from a name known in the
/// compiler.
const ids: [id_count]Tape.Id = ids: {
    @setEvalBranchQuota(100_000);
    var all: [id_count]Tape.Id = undefined;
    for (&all, 0..) |*id, i| id.* = .named(std.fmt.comptimePrint("i{d}", .{i}));
    break :ids all;
};

/// The values of attributes, chosen to meet each matcher of the third sheet.
const values = [_][]const u8{ "v0", "v1", "v1-x", "v2", "V2", "w1 v3 w2", "v3", "x v0", "" };

/// The texts the second generator declares: white space, which leaves an
/// element `:empty`, and a letter, which does not.
const texts = [_][]const u8{ " ", "x" };

pub const Options = struct {
    elements: u32 = 10_000,
    /// The probe's seed.
    seed: u64 = 0x5eed,
    /// The seed of what the probe's tree lacks: slots, attributes, states and
    /// texts.
    extra_seed: u64 = 0xe17a,
};

pub const Element = struct {
    parent: u32,
    /// One past the last descendant.
    end: u32,
    kind: u16,
    /// An index into the ids, or `no_id`.
    id: u16,
    class_len: u8 = 0,
    classes: [3]u16 = undefined,
    attribute_len: u8 = 0,
    attributes: [2]style.Attribute = undefined,
    states: Tape.Selectable.States = .empty,
    /// Whether it is a slot, whose one child is the first element of the
    /// view it mounts.
    is_slot: bool = false,
    /// A text declared just before it, as its sibling, or for a leaf, inside
    /// it, as an index into `texts`.
    text_before: ?u8 = null,
    text_inside: ?u8 = null,

    pub const no_id = std.math.maxInt(u16);

    fn hasClass(element: Element, class: u16) bool {
        return std.mem.findScalar(u16, element.classes[0..element.class_len], class) != null;
    }
};

/// The probe's tree, with what the window needs to declare it.
pub const Plan = struct {
    elements: []Element,
    tags: [kind_count]Tape.Tag,
    classes: [class_count]Tape.Class,
    attribute_names: [attribute_count]Tape.Attribute.Name,
    /// Each element's classes as zui names them, three places each.
    element_classes: []Tape.Class,
    /// The probe's generator as it stands after the tree, which its mixed
    /// sheet draws from next.
    prng: std.Random.DefaultPrng,

    pub fn init(gpa: Allocator, options: Options) Allocator.Error!Plan {
        var plan: Plan = .{
            .elements = &.{},
            .tags = undefined,
            .classes = undefined,
            .attribute_names = undefined,
            .element_classes = &.{},
            .prng = .init(options.seed),
        };
        var name: [8]u8 = undefined;
        for (&plan.tags, 0..) |*tag, i| tag.* = .fromName(std.mem.print(&name, "t{d}", .{i}) catch unreachable);
        for (&plan.classes, 0..) |*class, i| class.* = .fromName(std.mem.print(&name, "c{d}", .{i}) catch unreachable);
        for (&plan.attribute_names, 0..) |*attribute, i| attribute.* = .fromName(std.mem.print(&name, "a{d}", .{i}) catch unreachable);

        var elements: std.ArrayList(Element) = .empty;
        errdefer elements.deinit(gpa);
        const random = plan.prng.random();
        try elements.append(gpa, randomElement(random, 0));
        while (elements.items.len < options.elements) try grow(gpa, &elements, random, options.elements, 0, 1);
        elements.items[0].end = @intCast(elements.items.len);
        plan.elements = try elements.toOwnedSlice(gpa);
        errdefer gpa.free(plan.elements);

        var extra_prng: std.Random.DefaultPrng = .init(options.extra_seed);
        plan.addExtras(extra_prng.random());
        plan.element_classes = try gpa.alloc(Tape.Class, plan.elements.len * 3);
        for (plan.elements, 0..) |element, e| {
            for (element.classes[0..element.class_len], 0..) |class, k| plan.element_classes[(e * 3) + k] = plan.classes[class];
        }
        return plan;
    }

    pub fn deinit(plan: *Plan, gpa: Allocator) void {
        gpa.free(plan.elements);
        gpa.free(plan.element_classes);
        plan.* = undefined;
    }

    /// Adds slots, attributes, states and texts, from a generator of their
    /// own, so that the probe's draws stay as they were.
    fn addExtras(plan: *Plan, random: std.Random) void {
        const elements = plan.elements;
        for (elements, 0..) |*element, e| {
            if (random.uintLessThan(u32, 4) == 0) {
                element.attribute_len = 1 + @as(u8, @intFromBool(random.boolean()));
                for (element.attributes[0..element.attribute_len], 0..) |*attribute, k| attribute.* = .{
                    // Two attributes of one element have two names.
                    .name = plan.attribute_names[(random.uintLessThan(u32, attribute_count - 1) + k) % attribute_count],
                    .value = values[random.uintLessThan(usize, values.len)],
                };
            }
            if (random.uintLessThan(u32, 7) == 0) {
                const states = std.enums.values(Tape.Selectable.State);
                element.states.insert(states[random.uintLessThan(usize, states.len)]);
                element.states.insert(states[random.uintLessThan(usize, states.len)]);
            }
            if (e != 0 and random.uintLessThan(u32, 10) == 0) element.text_before = random.uintLessThan(u8, texts.len);
            if (element.end == e + 1 and random.uintLessThan(u32, 10) == 0) element.text_inside = random.uintLessThan(u8, texts.len);
            // A slot has one child, which is no slot itself, and no id,
            // which would give it the key of a sibling with the same id.
            const has_one_child = element.end > e + 1 and elements[e + 1].end == element.end;
            const is_child_of_slot = e > 0 and elements[e - 1].is_slot and elements[e].parent == e - 1;
            if (e != 0 and has_one_child and element.id == Element.no_id and !is_child_of_slot and random.uintLessThan(u32, 3) != 0) element.is_slot = true;
        }
    }

    /// What element `e` declares.
    pub fn boxOf(plan: *const Plan, e: u32) style.Box {
        const element = &plan.elements[e];
        return .{
            .id = if (element.id == Element.no_id) .none else ids[element.id],
            .tag = plan.tags[element.kind],
            .classes = plan.element_classes[e * 3 ..][0..element.class_len],
            .attributes = element.attributes[0..element.attribute_len],
            .states = element.states,
        };
    }

    /// Whether `rule` matches element `e`, found by walking the plan's own
    /// tree right to left with no index, no filter and nothing given up
    /// early, as the probe's `matchesFrom` walks it. It is what the tests
    /// hold matching over the window to.
    pub fn matches(plan: *const Plan, rule: *const Rule, e: u32) bool {
        return plan.matchesFrom(rule, rule.len - 1, e);
    }

    fn matchesFrom(plan: *const Plan, rule: *const Rule, k: usize, e: u32) bool {
        const compound = rule.compounds[k];
        if (!compound.matches(plan.elements[e])) return false;
        if (k == 0) return true;
        if (e == 0) return false;
        const parent = plan.elements[e].parent;
        switch (compound.combinator) {
            .child => return plan.matchesFrom(rule, k - 1, parent),
            .descendant => {
                var up = e;
                while (up != 0) {
                    up = plan.elements[up].parent;
                    if (plan.matchesFrom(rule, k - 1, up)) return true;
                }
                return false;
            },
            .next_sibling, .subsequent_sibling => {
                var previous: ?u32 = null;
                var sibling = parent + 1;
                while (sibling < e) : (sibling = plan.elements[sibling].end) {
                    if (compound.combinator == .subsequent_sibling and plan.matchesFrom(rule, k - 1, sibling)) return true;
                    previous = sibling;
                }
                return compound.combinator == .next_sibling and previous != null and plan.matchesFrom(rule, k - 1, previous.?);
            },
        }
    }

    /// How many views the window of the plan has.
    pub fn viewCount(plan: *const Plan) u32 {
        var count: u32 = 1;
        for (plan.elements) |element| count += @intFromBool(element.is_slot);
        return count;
    }
};

/// A view that declares the element of the plan at `root` and those inside
/// it, mounting a view of its own at each slot.
pub const View = struct {
    pub const Props = struct {
        plan: *const Plan,
        root: u32,
    };

    pub fn render(_: *View, ui: *Ui, props: Props) !void {
        declare(ui, props.plan, props.root);
    }

    fn declare(ui: *Ui, plan: *const Plan, e: u32) void {
        const element = ui.open(plan.boxOf(e));
        defer ui.close(element);
        const elements = plan.elements;
        if (elements[e].text_inside) |text| ui.write(texts[text], .{});
        var child = e + 1;
        while (child < elements[e].end) : (child = elements[child].end) {
            if (elements[child].text_before) |text| ui.write(texts[text], .{});
            if (elements[child].is_slot) {
                _ = ui.mount(View, .{ .plan = plan, .root = child + 1 }, plan.boxOf(child));
            } else {
                declare(ui, plan, child);
            }
        }
    }
};

/// The probe's `randomElement`, with its draws in its order.
fn randomElement(random: std.Random, parent: u32) Element {
    const kind = random.uintLessThan(u16, kind_count);
    const id = if (random.uintLessThan(u32, 100) < 3) random.uintLessThan(u16, id_count) else Element.no_id;
    var element: Element = .{ .parent = parent, .end = 0, .kind = kind, .id = id };
    const roll = random.uintLessThan(u32, 100);
    const want: u8 = if (roll < 20) 0 else if (roll < 65) 1 else if (roll < 90) 2 else 3;
    while (element.class_len < want) {
        const class = skewed(random, class_count);
        if (element.hasClass(class)) continue;
        element.classes[element.class_len] = class;
        element.class_len += 1;
    }
    return element;
}

/// The probe's `grow`.
fn grow(gpa: Allocator, elements: *std.ArrayList(Element), random: std.Random, limit: u32, parent: u32, depth: u32) Allocator.Error!void {
    const at: u32 = @intCast(elements.items.len);
    try elements.append(gpa, randomElement(random, parent));
    if (depth < depth_limit) {
        const fan = random.uintLessThan(u32, if (depth < 3) 12 else 5);
        for (0..fan) |_| {
            if (elements.items.len >= limit) break;
            try grow(gpa, elements, random, limit, at, depth + 1);
        }
    }
    elements.items[at].end = @intCast(elements.items.len);
}

/// The probe's `skewed`: low numbers come up far more often than high ones,
/// as a few classes do in a real sheet.
fn skewed(random: std.Random, count: u16) u16 {
    const u = random.float(f32);
    return @intFromFloat(@as(f32, @floatFromInt(count)) * u * u);
}

/// The probe's mixed sheet, drawn from where the plan's generator stands
/// after the tree.
pub fn mixedSheet(gpa: Allocator, plan: *Plan, rule_count: u32) Allocator.Error![:0]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    const random = plan.prng.random();
    for (0..rule_count) |_| {
        const roll = random.uintLessThan(u32, 100);
        const len: u32 = if (roll < 35) 1 else if (roll < 70) 2 else if (roll < 90) 3 else 4;
        for (0..len) |k| {
            var compound: [3]u16 = .{ no_part, no_part, no_part };
            var kind: u16 = no_part;
            var id: u16 = no_part;
            const pick = random.uintLessThan(u32, 100);
            if (pick < 5) {
                id = random.uintLessThan(u16, id_count);
            } else if (pick < 70) {
                compound[0] = skewed(random, class_count);
                if (random.uintLessThan(u32, 4) == 0) compound[1] = skewed(random, class_count);
                if (random.uintLessThan(u32, 5) == 0) kind = random.uintLessThan(u16, kind_count);
            } else {
                kind = random.uintLessThan(u16, kind_count);
            }
            const is_child = random.uintLessThan(u32, 10) < 3;
            if (k > 0) out.writer.writeAll(if (is_child) " > " else " ") catch return error.OutOfMemory;
            writeCompound(&out.writer, kind, id, compound[0..2]) catch return error.OutOfMemory;
        }
        out.writer.writeAll(" {}\n") catch return error.OutOfMemory;
    }
    return out.toOwnedSliceSentinel(0);
}

const no_part = std.math.maxInt(u16);

fn writeCompound(writer: *std.Io.Writer, kind: u16, id: u16, classes: []const u16) std.Io.Writer.Error!void {
    if (kind != no_part) try writer.print("t{d}", .{kind});
    if (id != no_part) try writer.print("#i{d}", .{id});
    for (classes) |class| {
        if (class != no_part) try writer.print(".c{d}", .{class});
    }
}

/// The probe's class sheet: rule `r` is the class `r` modulo the classes.
pub fn classSheet(gpa: Allocator, rule_count: u32) Allocator.Error![:0]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    for (0..rule_count) |r| out.writer.print(".c{d} {{}}\n", .{r % class_count}) catch return error.OutOfMemory;
    return out.toOwnedSliceSentinel(0);
}

pub const Combinator = enum { descendant, child, next_sibling, subsequent_sibling };

/// The combinators a sheet may join its compounds with.
pub const Combinators = std.EnumSet(Combinator);

/// A rule of a plain sheet: compounds of a tag, an id and classes, as the
/// probe's rules have them, joined by any combinator.
pub const Rule = struct {
    compounds: [4]Compound,
    len: u8,

    pub const Compound = struct {
        kind: u16 = no_part,
        id: u16 = no_part,
        classes: [2]u16 = .{ no_part, no_part },
        /// How it relates to the compound on its left.
        combinator: Combinator = .descendant,

        fn matches(compound: Compound, element: Element) bool {
            if (compound.kind != no_part and compound.kind != element.kind) return false;
            if (compound.id != no_part and compound.id != element.id) return false;
            for (compound.classes) |class| {
                if (class != no_part and !element.hasClass(class)) return false;
            }
            return true;
        }
    };
};

/// Rules drawn as the probe draws its mixed sheet, with combinators drawn
/// from `combinators`.
pub fn plainRules(gpa: Allocator, seed: u64, count: u32, combinators: Combinators) Allocator.Error![]Rule {
    var prng: std.Random.DefaultPrng = .init(seed);
    const random = prng.random();
    const rules = try gpa.alloc(Rule, count);
    for (rules) |*rule| {
        const roll = random.uintLessThan(u32, 100);
        rule.* = .{ .compounds = @splat(.{}), .len = if (roll < 35) 1 else if (roll < 70) 2 else if (roll < 90) 3 else 4 };
        for (rule.compounds[0..rule.len]) |*compound| {
            const pick = random.uintLessThan(u32, 100);
            if (pick < 5) {
                compound.id = random.uintLessThan(u16, id_count);
            } else if (pick < 70) {
                compound.classes[0] = skewed(random, class_count);
                if (random.uintLessThan(u32, 4) == 0) compound.classes[1] = skewed(random, class_count);
                if (random.uintLessThan(u32, 5) == 0) compound.kind = random.uintLessThan(u16, kind_count);
            } else {
                compound.kind = random.uintLessThan(u16, kind_count);
            }
            var nth = random.uintLessThan(usize, combinators.count());
            var it = combinators.iterator();
            while (it.next()) |combinator| {
                if (nth == 0) compound.combinator = combinator;
                nth -%= 1;
            }
        }
    }
    return rules;
}

/// The text of a sheet of `rules`, one rule to a line.
pub fn writeRules(gpa: Allocator, rules: []const Rule) Allocator.Error![:0]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    for (rules) |rule| {
        for (rule.compounds[0..rule.len], 0..) |compound, k| {
            if (k > 0) out.writer.writeAll(switch (compound.combinator) {
                .descendant => " ",
                .child => " > ",
                .next_sibling => " + ",
                .subsequent_sibling => " ~ ",
            }) catch return error.OutOfMemory;
            writeCompound(&out.writer, compound.kind, compound.id, &compound.classes) catch return error.OutOfMemory;
        }
        out.writer.writeAll(" {}\n") catch return error.OutOfMemory;
    }
    return out.toOwnedSliceSentinel(0);
}

/// A sheet whose rules use every combinator of `combinators` and every
/// pseudo-class that matching answers, with attribute selectors, nesting,
/// and some pseudo-classes that never match.
pub fn selectorSheet(gpa: Allocator, seed: u64, rule_count: u32, combinators: Combinators) Allocator.Error![:0]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    var prng: std.Random.DefaultPrng = .init(seed);
    const random = prng.random();
    var allowed: [4][]const u8 = undefined;
    var allowed_len: usize = 0;
    var it = combinators.iterator();
    while (it.next()) |combinator| {
        allowed[allowed_len] = switch (combinator) {
            .descendant => " ",
            .child => " > ",
            .next_sibling => " + ",
            .subsequent_sibling => " ~ ",
        };
        allowed_len += 1;
    }
    std.debug.assert(allowed_len > 0);
    const writer = &out.writer;
    var r: u32 = 0;
    while (r < rule_count) : (r += 1) {
        const roll = random.uintLessThan(u32, 100);
        const len: u32 = if (roll < 35) 1 else if (roll < 75) 2 else 3;
        for (0..len) |k| {
            if (k > 0) writer.writeAll(allowed[random.uintLessThan(usize, allowed_len)]) catch return error.OutOfMemory;
            writeRandomCompound(writer, random) catch return error.OutOfMemory;
        }
        // One rule in ten nests a rule of its own, relative to it.
        if (random.uintLessThan(u32, 10) == 0 and r + 1 < rule_count) {
            writer.writeAll(" { ") catch return error.OutOfMemory;
            if (random.boolean()) writer.writeAll("&") catch return error.OutOfMemory;
            writer.writeAll(allowed[random.uintLessThan(usize, allowed_len)]) catch return error.OutOfMemory;
            writeRandomCompound(writer, random) catch return error.OutOfMemory;
            writer.writeAll(" {} }\n") catch return error.OutOfMemory;
            r += 1;
        } else {
            writer.writeAll(" {}\n") catch return error.OutOfMemory;
        }
    }
    return out.toOwnedSliceSentinel(0);
}

fn writeRandomCompound(writer: *std.Io.Writer, random: std.Random) std.Io.Writer.Error!void {
    const start = random.uintLessThan(u32, 100);
    if (start < 30) {
        try writer.print("t{d}", .{random.uintLessThan(u32, kind_count)});
    } else if (start < 70) {
        try writer.print(".c{d}", .{skewed(random, class_count)});
    } else if (start < 75) {
        try writer.print("#i{d}", .{random.uintLessThan(u32, id_count)});
    } else if (start < 85) {
        try writeAttribute(writer, random);
    } else {
        try writer.writeAll("*");
    }
    if (random.uintLessThan(u32, 5) == 0) try writer.print(".c{d}", .{skewed(random, class_count)});
    if (random.uintLessThan(u32, 7) == 0) try writeAttribute(writer, random);
    if (random.uintLessThan(u32, 3) == 0) try writePseudoClass(writer, random);
}

fn writeAttribute(writer: *std.Io.Writer, random: std.Random) std.Io.Writer.Error!void {
    const name = random.uintLessThan(u32, attribute_count);
    const value = random.uintLessThan(u32, 4);
    switch (random.uintLessThan(u32, 9)) {
        0 => try writer.print("[a{d}]", .{name}),
        1 => try writer.print("[a{d}=v{d}]", .{ name, value }),
        2 => try writer.print("[a{d}~=v{d}]", .{ name, value }),
        3 => try writer.print("[a{d}|=v{d}]", .{ name, value }),
        4 => try writer.print("[a{d}^=v]", .{name}),
        5 => try writer.print("[a{d}$=\"{d}\"]", .{ name, value }),
        6 => try writer.print("[a{d}*=\" v\"]", .{name}),
        7 => try writer.print("[a{d}=v{d} i]", .{ name, value }),
        else => try writer.print("[a{d}=\"V{d}\" s]", .{ name, value }),
    }
}

fn writePseudoClass(writer: *std.Io.Writer, random: std.Random) std.Io.Writer.Error!void {
    const class = skewed(random, class_count);
    const kind = random.uintLessThan(u32, kind_count);
    const pseudo_classes = [_][]const u8{
        ":first-child",          ":last-child",     ":only-child",            ":nth-child(2n+1)",
        ":nth-last-child(-n+2)", ":nth-of-type(2)", ":nth-last-of-type(odd)", ":first-of-type",
        ":last-of-type",         ":only-of-type",   ":empty",                 ":root",
        ":scope",                ":defined",        ":disabled",              ":enabled",
        ":checked",              ":open",           ":closed",                ":invalid",
        ":valid",                ":read-only",      ":read-write",            ":placeholder-shown",
        ":hover",                ":focus-within",   "::before",
    };
    const choice = random.uintLessThan(usize, pseudo_classes.len + 9);
    if (choice < pseudo_classes.len) return writer.writeAll(pseudo_classes[choice]);
    switch (choice - pseudo_classes.len) {
        0 => try writer.print(":not(.c{d})", .{class}),
        1 => try writer.print(":is(t{d}, .c{d})", .{ kind, class }),
        2 => try writer.print(":where(.c{d} > t{d}, [a1])", .{ class, kind }),
        3 => try writer.print(":has(> .c{d})", .{class}),
        4 => try writer.print(":has(.c{d})", .{class}),
        5 => try writer.print(":has(+ t{d})", .{kind}),
        6 => try writer.print(":has(~ .c{d} > t{d})", .{ class, kind }),
        7 => try writer.print(":not(:has(.c{d}))", .{class}),
        else => try writer.print(":nth-child(odd of .c{d})", .{class}),
    }
}
