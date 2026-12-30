//! What the values of `Motions.Stepped.flips` were before a restyle, read back
//! from the tape, for `value_motions.zig` to start a transition from. A tape
//! keeps what the layout and the paint use, so a value that it does not tell from
//! the element's own is that one.

const std = @import("std");
const Allocator = std.mem.Allocator;
const style = @import("../../style.zig");
const deep = @import("../../style/deep.zig");
const Tape = @import("../../Tape.zig");
const classes = @import("../classes.zig");
const Style = @import("Style.zig");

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
    const own = computed.rare(.layers);
    const empty: Tape.Decor = .{ .node = node, .shadow = null, .gradient = null, .opacity = 1 };
    const decor: *const Tape.Decor = if (tape.decorOf(node)) |index| &tape.decors.items[index] else &empty;
    // The body gives the layers where the sheet names no image.
    const images = if (own.background_image.len == 0 and own.backgrounds.len != 0)
        own.background_image
    else if (decor.gradient != null and !std.meta.eql(decor.gradient, computed.gradient))
        try simpleImage(arena, decor.gradient.?, own.background_image)
    else
        try imagesOf(arena, decor.effect.backgrounds, own.background_image);
    try before.set(arena, .background_image, .{ .images = images });
    const masks = if (own.mask_image.len == 0 and own.images != null) own.mask_image else masks: {
        const held = decor.effect.images orelse break :masks try imagesOf(arena, &.{}, own.mask_image);
        break :masks try imagesOf(arena, held.mask, own.mask_image);
    };
    try before.set(arena, .mask_image, .{ .images = masks });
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

/// The images that `layers` draw, or `own` where they are those. A layer of no
/// image draws none, and no tape keeps it.
fn imagesOf(arena: Allocator, layers: []const style.Background, own: []const style.paint.Image) Allocator.Error![]const style.paint.Image {
    var images: std.ArrayList(style.paint.Image) = try .initCapacity(arena, layers.len);
    for (layers) |*layer| if (layer.image != .none) images.appendAssumeCapacity(layer.unplaced());
    var i: usize = 0;
    for (own) |image| {
        if (image == .none) continue;
        if (i == images.items.len or !deep.eql(images.items[i], image)) return images.items;
        i += 1;
    }
    return if (i == images.items.len) own else images.items;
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
