//! What the values of `Motions.Stepped.flips` were before a restyle, read back
//! from the tape, for `value_motions.zig` to start a transition from. A tape
//! keeps what the layout and the paint use, so a value that it does not tell from
//! the element's own is that one.

const std = @import("std");
const Allocator = std.mem.Allocator;
const style = @import("../../style.zig");
const deep = @import("../../style/deep.zig");
const text_decoration = @import("../../scene/text_decoration.zig");
const Tape = @import("../../Tape.zig");
const classes = @import("../classes.zig");
const Style = @import("Style.zig");
const Property = Style.Property;
const Value = Style.Value;

/// Has `before`, what `Style.declared` read of the element at `node` of `tape`,
/// say of each of `Stepped.flips` what the element showed, or what `computed`,
/// its style now, does where that is the same to see.
pub fn setBefore(arena: Allocator, before: *Style, tape: *const Tape, node: u32, computed: *const Style) Allocator.Error!void {
    if (std.meta.eql(usedOverflow(before), usedOverflow(computed))) {
        before.overflow_x = computed.overflow_x;
        before.overflow_y = computed.overflow_y;
    }
    // Only a grid keeps how it aligns its items and its tracks.
    if (!before.display.isGrid()) {
        before.justify_items = computed.justify_items;
        before.grid_align_items = computed.grid_align_items;
        before.grid_justify_content = computed.grid_justify_content;
        before.grid_align_content = computed.grid_align_content;
    }
    // A list item and its kin make the box of another display.
    if (before.display.box() == computed.display.box() and before.display.isGrid() == computed.display.isGrid()) before.display = computed.display;
    before.gradient = computed.gradient;
    inline for (.{ "top", "right", "bottom", "left" }) |side| {
        // One of no style and no width is kept as a solid one.
        const line = &@field(before, "border_" ++ side ++ "_style");
        if (line.* == .solid and @field(before.border_widths, side) == 0 and @field(computed, "border_" ++ side ++ "_style") != .solid) line.* = .none;
    }
    const empty: Tape.Decor = .{ .node = node, .shadow = null, .gradient = null, .opacity = 1 };
    const decor: *const Tape.Decor = if (tape.decorOf(node)) |index| &tape.decors.items[index] else &empty;
    try setLayers(arena, before, decor, computed);
    // A record of a transform alone keeps it.
    if (!before.hasRare(.transforms)) try before.set(arena, .transform_box, .{ .transform_box = computed.rare(.transforms).transform_box });
    if (tape.decorations != null) if (text_decoration.Declared.get(tape, tape.decorOf(node) orelse return)) |entry| {
        try before.set(arena, .text_decoration_line, .{ .decoration_lines = entry.declared.line });
        try before.set(arena, .text_decoration_style, .{ .decoration_style = entry.declared.style });
    };
}

/// `value`, that of `property`, or the empty list for one that gives each layer
/// what a property that is not set does (css-backgrounds-3 §layering).
pub fn withoutInitials(property: Property, value: Value) Value {
    return switch (property) {
        .background_repeat, .mask_repeat => if (areAll(value.repeats, .{})) .{ .repeats = &.{} } else value,
        .background_clip, .mask_clip, .mask_origin => if (areAll(value.box_edges, .border_box)) .{ .box_edges = &.{} } else value,
        .background_origin => if (areAll(value.box_edges, .padding_box)) .{ .box_edges = &.{} } else value,
        .background_attachment => if (areAll(value.attachments, .scroll)) .{ .attachments = &.{} } else value,
        .background_blend_mode => if (areAll(value.blends, .normal)) .{ .blends = &.{} } else value,
        .mask_mode => if (areAll(value.mask_modes, .match_source)) .{ .mask_modes = &.{} } else value,
        .mask_composite => if (areAll(value.composites, .add)) .{ .composites = &.{} } else value,
        else => value,
    };
}

fn areAll(list: anytype, initial: @typeInfo(@TypeOf(list)).pointer.child) bool {
    return for (list) |one| {
        if (!std.meta.eql(one, initial)) break false;
    } else true;
}

/// `setBefore` for what `decor`, that of the element, holds.
fn setLayers(arena: Allocator, before: *Style, decor: *const Tape.Decor, computed: *const Style) Allocator.Error!void {
    const own = computed.rare(.layers);
    const more = computed.rare(.more_layers);
    const backgrounds = decor.effect.backgrounds;
    var layers = before.rare(.layers).*;
    var more_layers = before.rare(.more_layers).*;
    // The body gives the layers where the sheet names no image.
    layers.background_image = if (own.background_image.len == 0 and own.backgrounds.len != 0)
        own.background_image
    else if (decor.gradient != null and !std.meta.eql(decor.gradient, computed.gradient))
        try simpleImage(arena, decor.gradient.?, own.background_image)
    else
        try imagesOf(arena, backgrounds, own.background_image);
    // A simple gradient is a layer of which nothing else is said.
    const behind: Layers = .{ .arena = arena, .images = layers.background_image, .layers = if (decor.gradient != null) &blank else backgrounds };
    layers.background_repeat = try behind.listOf(own.background_repeat, .{}, repeatsOf);
    layers.background_origin = try behind.listOf(own.background_origin, .padding_box, originOf);
    more_layers.background_blend_mode = try behind.listOf(more.background_blend_mode, .normal, blendOf);
    // These say of the color too how it is painted.
    var under = behind;
    if (under.layers.len == 0) under.layers = &blank;
    layers.background_clip = try under.listOf(own.background_clip, .border_box, clipOf);
    more_layers.background_attachment = try under.listOf(more.background_attachment, .scroll, attachmentOf);

    if (own.mask_image.len == 0 and own.images != null) layers.mask_image = &.{} else {
        const held: []const style.Background = if (decor.effect.images) |images| images.mask else &.{};
        layers.mask_image = try imagesOf(arena, held, own.mask_image);
        const over: Layers = .{ .arena = arena, .images = layers.mask_image, .layers = held };
        layers.mask_repeat = try over.listOf(own.mask_repeat, .{}, repeatsOf);
        more_layers.mask_clip = try over.listOf(more.mask_clip, .border_box, clipOf);
        more_layers.mask_origin = try over.listOf(more.mask_origin, .border_box, originOf);
        more_layers.mask_mode = try over.listOf(more.mask_mode, .match_source, modeOf);
        more_layers.mask_composite = try over.listOf(more.mask_composite, .add, compositeOf);
    }
    // One that blends is isolated by that.
    if (layers.blend != .normal) layers.isolation = own.isolation;
    more_layers.image_rendering = more.image_rendering;
    more_layers.image_orientation = more.image_orientation;
    // Only an element with a picture keeps how those look.
    if (decor.effect.images != null or backgrounds.len != 0 or decor.image != null) {
        const images: style.Images = if (decor.effect.images) |images| images.* else .{};
        more_layers.image_rendering = if (decor.image) |*picture| picture.rendering else images.rendering;
        more_layers.image_orientation = images.turn;
    }
    more_layers.object_fit = more.object_fit;
    if (decor.image) |*picture| if (more.object_fit != null) {
        more_layers.object_fit = picture.fit;
    };
    try before.setRare(arena, .layers, layers);
    try before.setRare(arena, .more_layers, more_layers);
}

const blank = [_]style.Background{.{ .image = .none }};

/// What the layers of a background or of a mask say beside their images.
const Layers = struct {
    arena: Allocator,
    layers: []const style.Background,
    /// Their images, with those of no image, for which no layer stands.
    images: []const style.paint.Image,

    /// What each of the images has by `partOf`, or `own`, the element's list of
    /// it, where that says the same of each. An empty list says `initial`.
    fn listOf(lists: Layers, own: anytype, initial: std.meta.Child(@TypeOf(own)), comptime partOf: fn (*const style.Background) std.meta.Child(@TypeOf(own))) Allocator.Error!@TypeOf(own) {
        const parts = try lists.arena.alloc(@TypeOf(initial), @max(lists.images.len, lists.layers.len));
        @memset(parts, initial);
        var is_same = true;
        var is_initial = true;
        var at: usize = 0;
        for (lists.layers) |*layer| {
            while (at < lists.images.len and lists.images[at] == .none and layer.image != .none) at += 1;
            if (at == parts.len) break;
            const part = partOf(layer);
            parts[at] = part;
            if (!std.meta.eql(part, if (own.len == 0) initial else own[at % own.len])) is_same = false;
            if (!std.meta.eql(part, initial)) is_initial = false;
            at += 1;
        }
        return if (is_same) own else if (is_initial) &.{} else parts;
    }
};

fn repeatsOf(layer: *const style.Background) classes.Repeats {
    return .{ .x = layer.repeat_x, .y = layer.repeat_y };
}

fn clipOf(layer: *const style.Background) style.paint.BoxEdge {
    return layer.clip;
}

fn originOf(layer: *const style.Background) style.paint.BoxEdge {
    return layer.origin;
}

fn attachmentOf(layer: *const style.Background) style.paint.Attachment {
    return layer.attachment;
}

fn blendOf(layer: *const style.Background) style.Blend {
    return layer.blend;
}

fn modeOf(layer: *const style.Background) style.paint.MaskMode {
    return layer.mode;
}

fn compositeOf(layer: *const style.Background) style.paint.Composite {
    return layer.composite;
}

/// The overflow of each axis of a box of the style `s`, in which one that scrolls
/// has the other scroll too (css-overflow-3 §3.1), and `scroll` is `auto`.
fn usedOverflow(s: *const Style) [2]classes.Overflow {
    var used: [2]classes.Overflow = .{ s.overflow_x, s.overflow_y };
    const scrolls = used[0].isScrolling() or used[1].isScrolling();
    for (&used) |*overflow| overflow.* = switch (overflow.*) {
        .visible => if (scrolls) .auto else .visible,
        .clip => if (scrolls) .hidden else .clip,
        .scroll => .auto,
        .hidden, .auto => overflow.*,
    };
    return used;
}

/// The images that `layers` draw, or `own` where they are those. A tape keeps a
/// layer of no image only at the bottom of a background (`classes.layersOf`).
fn imagesOf(arena: Allocator, layers: []const style.Background, own: []const style.paint.Image) Allocator.Error![]const style.paint.Image {
    var images: std.ArrayList(style.paint.Image) = try .initCapacity(arena, layers.len);
    var has_image = false;
    for (layers) |*layer| {
        images.appendAssumeCapacity(layer.unplaced());
        has_image = has_image or layer.image != .none;
    }
    // That layer alone stands for no image.
    if (!has_image) images.clearRetainingCapacity();
    const held = images.items;
    if (held.len != 0 and endsInNone(held) != endsInNone(own)) return held;
    var i: usize = 0;
    for (own) |image| {
        if (image == .none) continue;
        while (i < held.len and held[i] == .none) i += 1;
        if (i == held.len or !deep.eql(held[i], image)) return held;
        i += 1;
    }
    return for (held[i..]) |image| {
        if (image != .none) break held;
    } else own;
}

fn endsInNone(images: []const style.paint.Image) bool {
    return images.len != 0 and images[images.len - 1] == .none;
}

/// The image that `gradient` draws, or `own` where it draws that
/// (`classes.simpleGradient`).
fn simpleImage(arena: Allocator, gradient: style.Gradient, own: []const style.paint.Image) Allocator.Error![]const style.paint.Image {
    if (own.len == 1) if (classes.simpleGradient(&.{.{ .image = own[0] }})) |shown| if (std.meta.eql(shown, gradient)) return own;
    const images = try arena.alloc(style.paint.Image, 1);
    const stops = try arena.dupe(style.paint.Stop, &.{ .{ .color = gradient.from }, .{ .color = gradient.to } });
    images[0] = .{ .linear = .{ .angle = gradient.angle, .stops = stops } };
    return images;
}
