//! The elements whose values read the live values of registered custom
//! properties that their transitions move (css-properties-values-api-1
//! §animation-behavior-of-custom-properties), each with the values that
//! read them and where those values land in its view's tape, so that a
//! frame that moves nothing else of such an element writes only what the
//! moved values reach.
//!
//! The cascade restyles an element whose custom properties move whole at
//! the first frame of its motion, and notes, as it computes each of its
//! contextual values, whether `Resolver` built the value from its
//! `Holes`. `record` then keeps a `Reader` of the element when every value
//! that reads one of its live values was built from holes and lands where
//! a frame can write it alone: the images of the element's own background
//! layers, which `MovingLayers` gives it a pair of lists for, or nowhere,
//! as the `gradient` that `background-image` also sets lands nowhere under
//! images. A value that reads a live value any other way, a custom
//! property of the element whose own value holds a `var()`, a property
//! that inherits, an animation of custom properties, or a transition of
//! zui's own that moves the layers, keeps no reader, and the cascade
//! restyles that element whole at each frame, as it did before.
//!
//! At each frame after, `Styles.stepCustomMotions` asks `CustomMotions`
//! to move the element's live values with no text written, and `write`
//! fills each value from its holes with them and writes it where it lands.
//! A reader holds while nothing else of its element changed: its view's
//! body has not run and its view has not been restyled whole since, and
//! the cascade has not restyled the element alone, which `drop` marks. A
//! value whose holes leave where they were fitted, or a list of layers
//! that no longer is the element's own, ends the reader, and the cascade
//! restyles the element whole.
//!
//! Modelled on `CustomMotions`, whose `running` list keeps each element's
//! entries together in the order the cascade reaches them and keeps its
//! capacity when an entry goes, an `std.ArrayList` (std/array_list.zig)
//! whose `replaceRangeAssumeCapacity` takes out a reader's reads.

const std = @import("std");
const Allocator = std.mem.Allocator;
const registered = @import("../registered.zig");
const Sheet = @import("../Sheet.zig");
const inherit = @import("../../inherit.zig");
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const CustomMotions = @import("CustomMotions.zig");
const Customs = @import("Customs.zig");
const Holes = @import("Holes.zig");
const MovingLayers = @import("MovingLayers.zig");
const Resolver = @import("Resolver.zig");
const Rules = @import("Rules.zig");
const Style = @import("Style.zig");
const Background = style.Background;
const LiveReaders = @This();

/// The elements followed, in the order they were recorded.
readers: std.ArrayList(Reader) = .empty,
/// The values each reader writes, each reader's together.
reads: std.ArrayList(Read) = .empty,
/// The reader after the one `find` found last, which the next element
/// most often is, since the cascade records them in the order it reaches
/// them and steps them in that order too.
hint: usize = 0,
/// What the restyle under way computed of its element's contextual values,
/// while `is_noting`.
noted: std.ArrayList(Noted) = .empty,
is_noting: bool = false,
/// Room for the values `write` fills, which `MovingLayers` copies.
scratch: std.heap.ArenaAllocator.State = .init,

/// An element whose moving values a frame writes alone.
pub const Reader = struct {
    element: Tape.Key,
    /// The key of the view that declares it, its place there, and the
    /// view's `renders` and the pass of the cascade that last restyled the
    /// view whole when it was recorded.
    view: Tape.Key,
    node: u32,
    renders: u32,
    pass: u32,
    /// Where its values lie in `reads`.
    start: u32,
    end: u32,
};

/// A contextual value of a reader that reads a live value.
pub const Read = struct {
    /// Its index in `Rules.contextual`, and the forms of its holes'
    /// values it was compiled for, which find its `Holes`.
    contextual: u32,
    forms: u16,
    landing: Landing,
    /// Where each hole's value comes from, in the order of the holes.
    sources: [Holes.max_holes]Source,
};

/// Where a value lands in its element's tape.
pub const Landing = enum {
    /// The images of its decor's background layers, one to a layer, in a
    /// list of a pair of `MovingLayers`.
    layers,
    /// Nowhere: the `gradient` that `background-image` sets, which the
    /// layers it also sets take the place of.
    nothing,
};

/// A hole's value: a live value, or one that stays.
pub const Source = union(enum) {
    live: Customs.Slot,
    fixed: registered.Typed,
};

/// A contextual value the restyle under way computed: whether `Resolver`
/// built it from holes, and that value.
pub const Noted = struct {
    contextual: u32,
    property: Style.Property,
    filled: ?Style.Value,
};

/// What `record` needs of the element the cascade restyled, besides what
/// it noted.
pub const Element = struct {
    key: Tape.Key,
    view: Tape.Key,
    node: u32,
    renders: u32,
    pass: u32,
    /// Its custom properties.
    map: Customs.Map,
    /// Whether a value of its own custom properties holds a `var()`.
    has_own_var: bool,
    /// The transition and the animation of zui's own properties that the
    /// sheet gives it.
    transition: ?*const style.Transition,
    has_animation: bool,
};

/// What `record` reads of the cascade.
pub const Cascade = struct {
    customs: *const Customs,
    resolver: *const Resolver,
    rules: *Rules,
    motions: *const CustomMotions,
};

pub fn deinit(readers: *LiveReaders, gpa: Allocator) void {
    readers.readers.deinit(gpa);
    readers.reads.deinit(gpa);
    readers.noted.deinit(gpa);
    readers.scratch.promote(gpa).deinit();
    readers.* = undefined;
}

/// Forgets every reader, when the sheet or the custom properties they read
/// went.
pub fn clear(readers: *LiveReaders) void {
    readers.readers.clearRetainingCapacity();
    readers.reads.clearRetainingCapacity();
    readers.hint = 0;
}

/// Starts to note what the restyle of an element computes, and forgets the
/// element's reader, which the restyle makes stale.
pub fn startNoting(readers: *LiveReaders, element: Tape.Key) void {
    if (readers.find(element)) |at| readers.remove(at);
    readers.noted.clearRetainingCapacity();
    readers.is_noting = true;
}

/// Notes that the restyle under way computed the contextual value at
/// `contextual` of `rules`, and `filled` when `Resolver` built it from
/// holes.
pub fn note(readers: *LiveReaders, gpa: Allocator, rules: *const Rules, contextual: u32, filled: ?Style.Value) Allocator.Error!void {
    for (readers.noted.items) |noted| {
        if (noted.contextual == contextual) return;
    }
    try readers.noted.append(gpa, .{ .contextual = contextual, .property = rules.contextual[contextual].property, .filled = filled });
}

/// Forgets the reader of `element`, which the cascade restyled.
pub fn drop(readers: *LiveReaders, element: Tape.Key) void {
    if (readers.readers.items.len == 0) return;
    if (readers.find(element)) |at| readers.remove(at);
}

/// The index of the reader of `element`, or null when it has none.
pub fn find(readers: *LiveReaders, element: Tape.Key) ?usize {
    const items = readers.readers.items;
    const at = readers.hint;
    const index = if (at < items.len and items[at].element == element) at else for (items, 0..) |reader, i| {
        if (reader.element == element) break i;
    } else return null;
    readers.hint = index + 1;
    return index;
}

/// Takes out the reader at `at` and its reads.
pub fn remove(readers: *LiveReaders, at: usize) void {
    const reader = readers.readers.orderedRemove(at);
    const len = reader.end - reader.start;
    readers.reads.replaceRangeAssumeCapacity(reader.start, len, &.{});
    for (readers.readers.items[at..]) |*later| {
        later.start -= len;
        later.end -= len;
    }
    readers.hint = at;
}

/// Whether the reader at `at` still holds for its element at `node` of the
/// view of key `view`, whose `renders` and last pass are given.
pub fn holds(readers: *const LiveReaders, at: usize, view: Tape.Key, node: u32, renders: u32, pass: u32) bool {
    const reader = readers.readers.items[at];
    return reader.view == view and reader.node == node and reader.renders == renders and reader.pass == pass;
}

/// Keeps a reader of `element`, whose restyle the cascade just finished
/// and whose contextual values `startNoting` noted since, when what reads
/// its live values all lands where `write` can write it: see the top of
/// this file. Keeps none otherwise, and the cascade restyles the element
/// whole at its next frame.
pub fn record(readers: *LiveReaders, gpa: Allocator, element: Element, tape: *const Tape, cascade: Cascade) Allocator.Error!void {
    readers.is_noting = false;
    if (element.has_own_var or element.has_animation) return;
    const transitions = cascade.motions.transitionsOf(element.key);
    if (transitions.len == 0) return;
    for (transitions) |running| {
        if (running.way != .typed) return;
        const slot = running.slot orelse return;
        if (cascade.customs.live.items[@backingInt(slot)].count != 1) return;
    }
    const sheet = &cascade.rules.sheet;
    const first: u32 = @intCast(readers.reads.items.len);
    errdefer readers.reads.shrinkRetainingCapacity(first);
    var has_layers = false;
    var has_nothing = false;
    for (readers.noted.items) |noted| {
        const value = noted.filled orelse {
            if (readsAny(sheet, cascade.rules.contextual[noted.contextual], transitions)) return readers.reads.shrinkRetainingCapacity(first);
            continue;
        };
        const landing: Landing = switch (noted.property) {
            .background_image => .layers,
            .gradient => .nothing,
            else => return readers.reads.shrinkRetainingCapacity(first),
        };
        switch (landing) {
            .layers => {
                if (!landsInLayers(tape, element.node, value, cascade.rules) or movesLayers(element.transition)) return readers.reads.shrinkRetainingCapacity(first);
                has_layers = true;
            },
            .nothing => has_nothing = true,
        }
        var read: Read = .{ .contextual = noted.contextual, .forms = 0, .landing = landing, .sources = undefined };
        if (!sourcesOf(&read, element.map, transitions, cascade)) return readers.reads.shrinkRetainingCapacity(first);
        try readers.reads.append(gpa, read);
    }
    if (has_nothing and !has_layers) return readers.reads.shrinkRetainingCapacity(first);
    try readers.readers.append(gpa, .{
        .element = element.key,
        .view = element.view,
        .node = element.node,
        .renders = element.renders,
        .pass = element.pass,
        .start = first,
        .end = @intCast(readers.reads.items.len),
    });
}

/// Whether the declaration of `contextual` names a property that one of
/// `transitions` moves. Any identifier of the name counts, as a `var()`
/// of it or of a fallback inside one does.
fn readsAny(sheet: *const Sheet, contextual: Rules.Contextual, transitions: []const CustomMotions.Running) bool {
    const declaration = sheet.declarations[contextual.declaration];
    for (sheet.tokens[declaration.value.start..declaration.value.end]) |token| {
        if (token.tag != .ident) continue;
        const name = token.loc.slice(sheet.source);
        for (transitions) |running| {
            if (Customs.eqlName(name, running.nameOf())) return true;
        }
    }
    return false;
}

/// Whether `value`, the images of `background-image`, lands one to a layer
/// in the background layers of element `node` of `tape`, in a list one of
/// the pairs of `rules.moving` holds for the element alone. A single linear
/// gradient is left to the cascade, which may draw it as the decor's
/// gradient instead (`classes.simpleGradient`) once its numbers move.
fn landsInLayers(tape: *const Tape, node: u32, value: Style.Value, rules: *Rules) bool {
    const images = switch (value) {
        .images => |images| images,
        else => return false,
    };
    const found = tape.decorOf(node) orelse return false;
    const decor = tape.decors.items[found];
    const current = decor.effect.backgrounds;
    if (decor.gradient != null or current.len != images.len) return false;
    if (current.len == 1 and current[0].image == .linear) return false;
    for (current, images) |layer, image| {
        if (!Style.eqlDeep(layer.image, image)) return false;
    }
    return rules.moving.isOwned(current);
}

/// Whether the transition of zui's own properties `transition` moves the
/// background, which would start from layers a frame writes alone.
fn movesLayers(transition: ?*const style.Transition) bool {
    var item = transition;
    while (item) |at| : (item = at.next) {
        if (at.properties.contains(.background)) return true;
    }
    return false;
}

/// Fills in where each hole of `read` takes its value from, and the forms
/// of those values, and returns whether its `Holes` were compiled for them:
/// a hole of a property that one of `transitions` moves reads its live
/// value, and any other the value that `map` gives it, which stays while
/// the reader holds.
fn sourcesOf(read: *Read, map: Customs.Map, transitions: []const CustomMotions.Running, cascade: Cascade) bool {
    const customs = cascade.customs;
    const found = foundOf(cascade.resolver, read.contextual) orelse return false;
    var values: [Holes.max_holes]registered.Typed = undefined;
    const source = customs.sourceOf(cascade.rules.sheet.source);
    for (found.holes, read.sources[0..found.holes.len], values[0..found.holes.len]) |hole, *from, *value| {
        const moving = for (transitions) |running| {
            if (Customs.eqlName(running.nameOf(), hole.name)) break running;
        } else null;
        const tokens = customs.valueOf(map, hole.name) orelse return false;
        if (moving) |running| {
            const slot = running.slot.?;
            const live = &customs.live.items[@backingInt(slot)];
            // The element's map shows the live value itself: a copy of the
            // tokens of its region.
            if (tokens.len == 0 or tokens[0].loc.start != live.region().at) return false;
            from.* = .{ .live = slot };
            value.* = live.region().typed;
            continue;
        }
        if (customs.typedOf(tokens) != null) return false;
        value.* = switch (registered.compute(hole.syntax, tokens, source)) {
            .typed => |typed| typed,
            .kept, .invalid => return false,
        };
        from.* = .{ .fixed = value.* };
    }
    read.forms = Holes.formsOf(values[0..found.holes.len]);
    return holesOf(cascade.resolver, read.contextual, read.forms) != null;
}

fn foundOf(resolver: *const Resolver, contextual: u32) ?*const Resolver.Found {
    if (contextual >= resolver.templates.items.len) return null;
    return switch (resolver.templates.items[contextual]) {
        .found => |*found| found,
        .unknown, .none => null,
    };
}

/// The holes the contextual value at `contextual` compiled into for values
/// of the forms `forms`.
fn holesOf(resolver: *const Resolver, contextual: u32, forms: u16) ?*const Holes {
    const found = foundOf(resolver, contextual) orelse return null;
    for (found.compiled.items) |*compiled| {
        if (compiled.forms == forms) return if (compiled.holes) |*holes| holes else null;
    }
    return null;
}

/// Writes each value of the reader at `at` that reads a live value into
/// `tape`, whose element `node` it reads, built from its holes with the
/// live values `customs` holds now, and returns what that changed, or null
/// when a value leaves where its holes were fitted or its landing is no
/// longer where it was, after which the cascade restyles the element
/// whole.
pub fn write(
    readers: *LiveReaders,
    gpa: Allocator,
    at: usize,
    tape: *Tape,
    node: u32,
    customs: *const Customs,
    resolver: *const Resolver,
    moving: *MovingLayers,
) Allocator.Error!?inherit.Change {
    const reader = readers.readers.items[at];
    var scratch = readers.scratch.promote(gpa);
    defer readers.scratch = scratch.state;
    _ = scratch.reset(.retain_capacity);
    var change: inherit.Change = .none;
    for (readers.reads.items[reader.start..reader.end]) |*read| {
        if (read.landing == .nothing) continue;
        const holes = holesOf(resolver, read.contextual, read.forms) orelse return null;
        var values: [Holes.max_holes]registered.Typed = undefined;
        for (read.sources[0..holes.holes.len], values[0..holes.holes.len]) |source, *value| value.* = switch (source) {
            // What its region holds, as `Customs.typedOf` reads it.
            .live => |slot| customs.live.items[@backingInt(slot)].region().typed,
            .fixed => |typed| typed,
        };
        const filled = try holes.fill(scratch.allocator(), values[0..holes.holes.len]) orelse return null;
        switch (read.landing) {
            .layers => {
                const found = tape.decorOf(node) orelse return null;
                const decor = &tape.decors.items[found];
                const current = decor.effect.backgrounds;
                const images = filled.images;
                if (images.len != current.len) return null;
                var next: [16]Background = undefined;
                const made = next[0..current.len];
                for (made, current, images) |*layer, was, image| {
                    layer.* = was;
                    layer.image = image;
                }
                decor.effect.backgrounds = try moving.rewrite(gpa, current, made) orelse return null;
                change = change.max(.paint);
            },
            .nothing => unreachable,
        }
    }
    return change;
}
