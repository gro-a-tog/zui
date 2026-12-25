//! What CSS paints past a background color, a solid border and a shadow:
//! border and outline styles, background layers, clip paths, filters,
//! masks and blend modes. A value that names a list or a shape holds a
//! slice or a pointer, which must outlive the frame's paint.

const std = @import("std");
const geometry = @import("../geometry.zig");
const luminanceOf = @import("../color.zig").luminance;
const space = @import("../space.zig");
const images = @import("../image.zig");
const Calculation = @import("calculation.zig").Calculation;
const Color = geometry.Color;

/// How one side of a border or an outline is drawn, as css-backgrounds-3
/// §border-style names the styles.
pub const BorderStyle = enum(u4) {
    /// No border, and the side's width counts for nothing.
    none,
    /// As `none`, which matters only where table borders collapse.
    hidden,
    solid,
    /// Dashes three times as long as the side is wide, with gaps as long,
    /// laid out so that each corner is a whole dash.
    dashed,
    /// Square dots as long as the side is wide, with gaps as long.
    dotted,
    /// Two lines, each a third of the width, with the space between them.
    double,
    /// Carved into the page: the outer half as `inset` draws it, the inner
    /// half as `outset` does.
    groove,
    /// Raised from the page: the outer half as `outset` draws it, the inner
    /// half as `inset` does.
    ridge,
    /// The box looks sunk into the page: the top and left sides darker,
    /// the bottom and right lighter.
    inset,
    /// The box looks raised from the page: the top and left sides lighter,
    /// the bottom and right darker.
    outset,

    /// Whether the side draws nothing, so that its width counts for
    /// nothing in layout, as CSS computes it.
    pub fn isNone(border_style: BorderStyle) bool {
        return border_style == .none or border_style == .hidden;
    }
};

/// Which way the color of a border goes on a side that looks sunk into the
/// page or raised from it.
pub const Shade = enum {
    darken,
    lighten,

    /// `color` in the shade, as WebKit's `calculateBorderStyleColor` makes it:
    /// a dark color is lightened even where it sinks, a very light one kept
    /// where it rises.
    pub fn of(shade: Shade, color: Color) Color {
        const luminance = luminanceOf(color);
        if (luminance <= 0.014443844) {
            const once = lightened(color);
            return if (shade == .darken) once else lightened(once);
        }
        return switch (shade) {
            .darken => darkened(color),
            .lighten => if (luminance > 0.83077) color else lightened(color),
        };
    }

    fn lightened(color: Color) Color {
        if (color.r == 0 and color.g == 0 and color.b == 0) return .{ .r = 84, .g = 84, .b = 84, .a = color.a };
        const largest = largestOf(color);
        return scaled(color, @min(1, largest + 0.33) / largest);
    }

    fn darkened(color: Color) Color {
        if (std.meta.eql(color, Color.rgb(0xffffff))) return .rgb(0xababab);
        const largest = largestOf(color);
        return scaled(color, @max(0, (largest - 0.33) / largest));
    }

    /// The largest channel, from 0 to 1.
    fn largestOf(color: Color) f32 {
        return @as(f32, @floatFromInt(@max(color.r, color.g, color.b))) / 255;
    }

    fn scaled(color: Color, factor: f32) Color {
        var result = color;
        inline for (.{ "r", "g", "b" }) |channel| {
            const byte: f32 = @floatFromInt(@field(color, channel));
            @field(result, channel) = @round(std.math.clamp(byte / 255 * (factor * 255), 0, 255));
        }
        return result;
    }
};

/// The style of each side of a border.
pub const BorderStyles = struct {
    top: BorderStyle = .solid,
    right: BorderStyle = .solid,
    bottom: BorderStyle = .solid,
    left: BorderStyle = .solid,

    pub const solid: BorderStyles = .{};

    pub fn all(border_style: BorderStyle) BorderStyles {
        return .{ .top = border_style, .right = border_style, .bottom = border_style, .left = border_style };
    }

    /// Whether a side is drawn in a shade of its color.
    pub fn isShaded(styles: BorderStyles) bool {
        inline for (.{ styles.top, styles.right, styles.bottom, styles.left }) |side| switch (side) {
            .groove, .ridge, .inset, .outset => return true,
            else => {},
        };
        return false;
    }

    /// Whether every side is solid, as zui draws a border unless told
    /// otherwise.
    pub fn isSolid(styles: BorderStyles) bool {
        return styles.top == .solid and styles.right == .solid and styles.bottom == .solid and styles.left == .solid;
    }
};

/// The color of each side of a border, as css-backgrounds-3
/// §border-color gives each its own.
pub const BorderColors = struct {
    top: Color,
    right: Color,
    bottom: Color,
    left: Color,

    pub fn all(color: Color) BorderColors {
        return .{ .top = color, .right = color, .bottom = color, .left = color };
    }

    /// The color of each side as an array, top, right, bottom and left.
    pub fn sides(colors: BorderColors) [4]Color {
        return .{ colors.top, colors.right, colors.bottom, colors.left };
    }

    /// Whether every side has one color.
    pub fn isUniform(colors: BorderColors) bool {
        return std.meta.eql(colors.top, colors.right) and std.meta.eql(colors.top, colors.bottom) and std.meta.eql(colors.top, colors.left);
    }
};

/// A line drawn around an element's border box, outside it, that takes no
/// space: css-ui-4 §outline-props.
pub const Outline = struct {
    /// How wide the line is, in logical pixels: CSS's `medium` is 3.
    width: f32 = 3,
    /// CSS's `auto` draws as `solid`.
    style: BorderStyle = .solid,
    color: Color = .rgb(0x000000),
    /// How far outside the border box the line starts, in logical pixels.
    /// A negative offset draws it inside.
    offset: f32 = 0,

    /// How far the line's outer edge stands from the edges of a box of
    /// `size`, across and down: out by its offset and its width, and no
    /// farther in than leaves it twice its width long on each axis (css-ui-4
    /// §outline-offset).
    pub fn reach(outline: Outline, size: geometry.Size) geometry.Size {
        const out = outline.offset + outline.width;
        return .{ .w = @max(out, outline.width - size.w / 2), .h = @max(out, outline.width - size.h / 2) };
    }
};

/// A length that may be a share of something else, as CSS's
/// length-percentage is: `px` logical pixels plus `percent` of the basis,
/// a fraction from 0 to 1. Of a conic gradient's stop, `px` is in degrees
/// and `percent` a share of a turn.
pub const Distance = struct {
    px: f32 = 0,
    percent: f32 = 0,

    pub fn pixels(px: f32) Distance {
        return .{ .px = px };
    }

    pub fn share(percent: f32) Distance {
        return .{ .percent = percent };
    }

    /// The length, in logical pixels, against `basis`.
    pub fn resolve(distance: Distance, basis: f32) f32 {
        return distance.px + distance.percent * basis;
    }
};

/// A point of a box: from its left edge and from its top edge, as CSS's
/// `background-position` and the `at` of a gradient or a shape place one.
pub const Position = struct {
    x: Distance = .share(0.5),
    y: Distance = .share(0.5),

    pub const center: Position = .{};
    pub const top_left: Position = .{ .x = .{}, .y = .{} };
};

/// A color of a gradient, and where along it the color is. A stop with no
/// position goes half way between its neighbors, the first at the start and
/// the last at the end, as css-images-3 §color-stop-fixup places it.
///
/// A stop that `is_hint` is a transition hint of css-images-4
/// §color-transition-hint, made with `hint`: no color of its own, and where
/// between the color stops on each side of it their colors mix half and
/// half. It always has a place, and never comes first or last.
pub const Stop = struct {
    color: Color,
    at: ?Distance = null,
    is_hint: bool = false,
    /// The color before it was fitted into `color`, for one that eight bits
    /// of sRGB cannot hold. The gradient mixes this one.
    exact: ?*const ExactColor = null,

    /// A transition hint at `at`.
    pub fn hint(at: Distance) Stop {
        return .{ .color = .transparent, .at = at, .is_hint = true };
    }
};

/// A color space that a gradient mixes its colors in, as css-color-4 §12.1
/// names the spaces of `<color-interpolation-method>`.
pub const ColorSpace = enum(u5) {
    srgb,
    srgb_linear,
    display_p3,
    display_p3_linear,
    a98_rgb,
    prophoto_rgb,
    rec2020,
    rec2100_pq,
    rec2100_hlg,
    rec2100_linear,
    xyz_d50,
    xyz_d65,
    lab,
    lch,
    oklab,
    oklch,
    hsl,
    hwb,

    /// Whether one of its components is a hue, which `HueMethod` turns.
    pub fn isPolar(color_space: ColorSpace) bool {
        return switch (color_space) {
            .lch, .oklch, .hsl, .hwb => true,
            else => false,
        };
    }
};

/// A color as a sheet gives it: three components in `space` and an alpha, any
/// of which may be missing, as `none` is, and then takes the value of the
/// color it mixes with (css-color-4 §12.2).
pub const ExactColor = struct {
    space: ColorSpace,
    components: [3]f32,
    alpha: f32 = 1,
    missing: [4]bool = @splat(false),
};

/// Which way a hue goes round between two colors, as css-color-4 §12.4
/// names the ways.
pub const HueMethod = enum(u2) { shorter, longer, increasing, decreasing };

/// How a gradient mixes the colors between two stops: in a color space,
/// premultiplied by alpha, a hue going round as `hue` says, as css-color-4
/// §12 interpolates. A gradient whose colors are all of sRGB's legacy
/// syntax mixes them in sRGB, and one with any other in Oklab, as
/// css-images-4 §coloring-gradient-line has it.
pub const Interpolation = struct {
    space: ColorSpace = .srgb,
    hue: HueMethod = .shorter,

    pub const srgb: Interpolation = .{};
    pub const oklab: Interpolation = .{ .space = .oklab };
};

/// A corner of a box, which a linear gradient may point to.
pub const Corner = enum(u2) { top_left, top_right, bottom_right, bottom_left };

/// A gradient along a line, as `linear-gradient()` of css-images-3: the
/// line runs through the center of its box at `angle`, and is as long as it
/// must be for the corners farthest along it to take the first and the
/// last stop.
pub const Linear = struct {
    /// Where the line points, in degrees clockwise from up, as
    /// `style.Gradient.angle`.
    angle: f32 = 180,
    /// The corner the line points to, as `to top right` names one, in
    /// place of `angle`, or null.
    to_corner: ?Corner = null,
    stops: []const Stop,
    /// Whether the stops repeat past the last one, as
    /// `repeating-linear-gradient()`.
    repeating: bool = false,
    interpolation: Interpolation = .srgb,

    /// Where the line points in a box of `width` by `height`, in degrees
    /// clockwise from up: `angle`, or for a corner the angle that points
    /// into the corner's quarter at right angles to the line through the
    /// two corners beside it, as css-images-3 §linear-gradient-syntax
    /// turns `to top right`.
    pub fn angleIn(linear: Linear, width: f32, height: f32) f32 {
        const corner = linear.to_corner orelse return linear.angle;
        const across = std.math.radiansToDegrees(std.math.atan2(height, width));
        return switch (corner) {
            .top_right => across,
            .bottom_right => 180 - across,
            .bottom_left => 180 + across,
            .top_left => 360 - across,
        };
    }
};

/// How far a radial gradient's ending shape reaches, as css-images-3
/// §radial-size names its sizes.
pub const Extent = union(enum) {
    closest_side,
    farthest_side,
    closest_corner,
    farthest_corner,
    /// The radii across and down. A circle takes `x` for both.
    radii: struct { x: Distance, y: Distance },
};

/// A gradient out from a point, as `radial-gradient()`: the stops go from
/// the center at 0 to the ending shape at 1.
pub const Radial = struct {
    circle: bool = false,
    extent: Extent = .farthest_corner,
    center: Position = .center,
    stops: []const Stop,
    repeating: bool = false,
    interpolation: Interpolation = .srgb,
};

/// A gradient around a point, as `conic-gradient()` of css-images-4: the
/// stops go clockwise from `from` degrees, a turn from 0 to 1.
pub const Conic = struct {
    from: f32 = 0,
    center: Position = .center,
    stops: []const Stop,
    repeating: bool = false,
    interpolation: Interpolation = .srgb,
};

/// What a background layer or a mask draws.
pub const Image = union(enum) {
    /// Nothing, as `none` in `background-image`: a layer that draws no
    /// image and keeps its clip, which the background color takes when it
    /// is the bottom layer (css-backgrounds-3 §background-color).
    none,
    linear: Linear,
    radial: Radial,
    conic: Conic,
    /// A picture that `image.Store` holds, by its handle. One that is not
    /// ready draws nothing.
    picture: images.Handle,
    /// A picture that a sheet names with `url()`: a `data:` URL, or the
    /// path of a file, which `image.Store.named` loads. The text outlives
    /// the frame, as the sheet's does. One that is not ready draws nothing.
    url: []const u8,
    /// The images of an `image-set()`, of which `resolved` takes one. None of
    /// them is a set. A set of none draws nothing.
    set: []const SetOption,
    /// An image made of others, all of them behind one pointer, since few
    /// layers draw one.
    composed: *const ComposedImage,

    /// The image that a window of `scale` device pixels to a logical one
    /// draws, never a set, and how many of its pixels lie in a logical one:
    /// of a set, the option of the lowest resolution that `scale` does not
    /// pass, or else the one of the highest (css-images-4
    /// §image-set-notation).
    pub fn resolved(image: Image, scale: f32) Resolved {
        if (image != .set) return .{ .image = image, .resolution = 1 };
        var best: ?SetOption = null;
        for (image.set) |option| {
            const chosen = best orelse {
                best = option;
                continue;
            };
            const is_closer = if (option.resolution < scale) option.resolution > chosen.resolution else chosen.resolution < scale or option.resolution < chosen.resolution;
            if (is_closer) best = option;
        }
        const option = best orelse return .{ .image = .none, .resolution = 0 };
        return .{ .image = option.image, .resolution = option.resolution };
    }

    pub const Resolved = struct { image: Image, resolution: f32 };

    /// Whether it names a picture by `url()`, or an image that it is made of
    /// does.
    pub fn namesPicture(image: Image) bool {
        return switch (image) {
            .url => true,
            .set => |options| for (options) |option| {
                if (option.image.namesPicture()) break true;
            } else false,
            .composed => |composed| composed.namesPicture(),
            .none, .linear, .radial, .conic, .picture => false,
        };
    }

    /// Whether a filter in it may draw past the image that it filters.
    pub fn spreads(image: Image) bool {
        return switch (image) {
            .set => |options| for (options) |option| {
                if (option.image.spreads()) break true;
            } else false,
            .composed => |composed| composed.spreads(),
            .none, .linear, .radial, .conic, .picture, .url => false,
        };
    }
};

/// An image made of others.
pub const ComposedImage = union(enum) {
    /// What `filter()` makes of an image.
    filter: FilteredImage,
    /// The images of a `cross-fade()`, all drawn at one size and added up,
    /// each by its share.
    cross_fade: []const FadedImage,
    /// An `image()` that names a picture, and the color it fills its size
    /// with while the picture is not ready.
    fallback: FallbackImage,

    /// `Image.namesPicture` for the images it is made of.
    pub fn namesPicture(composed: *const ComposedImage) bool {
        return switch (composed.*) {
            .filter => |filtered| filtered.image.namesPicture(),
            .cross_fade => |all| for (all) |faded| {
                if (faded.image.namesPicture()) break true;
            } else false,
            .fallback => |backed| backed.image.namesPicture(),
        };
    }

    /// `Image.spreads` for the images it is made of.
    pub fn spreads(composed: *const ComposedImage) bool {
        return switch (composed.*) {
            .filter => |filtered| Filter.spreads(filtered.filter) or filtered.image.spreads(),
            .cross_fade => |all| for (all) |faded| {
                if (faded.image.spreads()) break true;
            } else false,
            .fallback => |backed| backed.image.spreads(),
        };
    }
};

/// An image and what filters it, as `filter()` of filter-effects-1
/// §FilterCSSImageValue holds them. The result is as large as the image and
/// cut to it.
pub const FilteredImage = struct {
    image: Image,
    filter: []const Filter,
};

/// One image of a `cross-fade()` (css-images-4 §cross-fade-function).
pub const FadedImage = struct {
    image: Image,
    /// The filter that leaves the image's share of what shows.
    fade: [1]Filter,

    /// `image` with `at`, from 0 to 1, as its share.
    pub fn of(image: Image, at: f32) FadedImage {
        return .{ .image = image, .fade = .{.{ .opacity = at }} };
    }

    pub fn share(faded: FadedImage) f32 {
        return faded.fade[0].opacity;
    }
};

/// A picture, and the one color stop of the image that stands in for it.
pub const FallbackImage = struct {
    image: Image,
    color: [1]Stop,
};

/// One image of an `image-set()`, and how many of its pixels lie in a logical
/// one. At a resolution of 0 it draws nothing.
pub const SetOption = struct {
    image: Image,
    resolution: f32 = 1,
};

/// One side of the size of a background layer's image.
pub const LayerLength = union(enum) {
    /// The image's own size along the side, kept in proportion to the
    /// other side when that is given: a gradient fills the box.
    auto,
    length: Distance,
    /// The length that a math function gives, such as `min(100%, 300px)`,
    /// where no `Distance` holds it.
    calculation: *const Calculation,

    /// The length, in logical pixels, against `basis`, or null for `auto`.
    pub fn resolve(length: LayerLength, basis: f32) ?f32 {
        return switch (length) {
            .auto => null,
            .length => |distance| distance.resolve(basis),
            .calculation => |calculation| calculation.resolve(basis, 0),
        };
    }
};

/// How large a background layer's image is, as `background-size`.
pub const LayerSize = union(enum) {
    /// As large as fits inside the box, in proportion.
    contain,
    /// As small as covers the box, in proportion.
    cover,
    size: struct { width: LayerLength = .auto, height: LayerLength = .auto },

    pub const auto: LayerSize = .{ .size = .{} };

    /// Whether it gives neither side a length, as most layers' does.
    pub inline fn isAuto(size: LayerSize) bool {
        return size == .size and size.size.width == .auto and size.size.height == .auto;
    }
};

/// Whether a background layer's image tiles along one axis, as
/// `background-repeat` says.
pub const Repeat = enum(u2) {
    repeat,
    /// One image only.
    no_repeat,
    /// As many whole images as fit, the first and the last at the edges,
    /// with the space shared between them.
    space,
    /// As many whole images as fit, scaled to fill the box exactly.
    round,
};

/// One of an element's boxes, as `background-clip` and `-origin` name
/// them, and the clips that are no box. Only a clip takes `text`,
/// `no_clip`, `border_area` and `border_area_text`: a layer is placed in a
/// box.
pub const BoxEdge = enum(u3) {
    border_box,
    padding_box,
    content_box,
    /// Nowhere, as `mask-clip: no-clip` of css-masking-1 leaves a mask
    /// layer to paint past the border box.
    no_clip,
    /// The glyphs of the text in the element and in its descendants,
    /// inside the border box, as `background-clip: text` of
    /// css-backgrounds-4 §background-clip clips a background layer. This
    /// and the tags after it are the shapes, which `isShape` tells from
    /// the boxes by their place in the list.
    text,
    /// Where the border paints, by its widths and its styles and whatever
    /// its colors, as `background-clip: border-area` of css-backgrounds-4
    /// §background-clip clips a background layer.
    border_area,
    /// Where the border paints and the glyphs of the text, as
    /// `background-clip: border-area text` clips a layer to both.
    border_area_text,

    /// Whether a layer clipped so paints through the glyphs of the text.
    pub fn isText(edge: BoxEdge) bool {
        return edge == .text or edge == .border_area_text;
    }

    /// Whether a layer clipped so paints where the border does.
    pub fn isBorderArea(edge: BoxEdge) bool {
        return edge == .border_area or edge == .border_area_text;
    }

    /// Whether a layer clipped so is cut by a shape that is no box, which
    /// paint draws as the mask of a group.
    pub fn isShape(edge: BoxEdge) bool {
        // One comparison, since the paint of every layer asks.
        return @backingInt(edge) >= @backingInt(BoxEdge.text);
    }

    comptime {
        for (std.enums.values(BoxEdge)) |edge| {
            std.safety.assert(edge.isShape() == (edge.isText() or edge.isBorderArea()));
        }
    }
};

/// Where a background layer is fixed, as `background-attachment` of
/// css-backgrounds-3 §background-attachment says.
pub const Attachment = enum(u2) {
    /// To the element's box, which scrolls with what is around it.
    scroll,
    /// To the viewport: the layer's origin box is the window, and it stays
    /// put when the page scrolls.
    fixed,
    /// To the element's content, which scrolls inside the element.
    local,
};

/// Which value of a mask layer's image is the mask, as `mask-mode` of
/// css-masking-1 §the-mask-mode says.
pub const MaskMode = enum(u2) {
    /// The image's alpha, since zui's images are pictures and gradients and
    /// no SVG `<mask>` element.
    match_source,
    /// The image's alpha.
    alpha,
    /// The image's luminance multiplied by its alpha, as css-masking-1
    /// §MaskValues computes it.
    luminance,
};

/// How a mask layer meets the layers under it, as `mask-composite` of
/// css-masking-1 §the-mask-composite names the Porter-Duff operators. The
/// layer is the source and what the layers under it made is the
/// destination. The bottom layer's operator is not read.
pub const Composite = enum(u2) {
    /// The source over the destination.
    add,
    /// The source where it falls outside the destination.
    subtract,
    /// The source where it falls inside the destination.
    intersect,
    /// The source and the destination where each falls outside the other.
    exclude,

    /// The mask value where `source` meets `destination`, each from 0 to 1.
    pub fn apply(op: Composite, source: f32, destination: f32) f32 {
        return switch (op) {
            .add => source + destination * (1 - source),
            .subtract => source * (1 - destination),
            .intersect => source * destination,
            .exclude => source * (1 - destination) + destination * (1 - source),
        };
    }
};

/// One layer of an element's background or of its mask: an image, how
/// large, where, how it tiles, the box it paints in and the box it is
/// placed in, as css-backgrounds-3 §backgrounds and css-masking-1
/// §the-mask name each. A background layer reads `attachment` and `blend`,
/// and a mask layer reads `mode` and `composite`.
pub const Background = struct {
    image: Image,
    size: LayerSize = .auto,
    position: Position = .top_left,
    repeat_x: Repeat = .repeat,
    repeat_y: Repeat = .repeat,
    /// The box the layer paints in, cut to its rounded corners.
    clip: BoxEdge = .border_box,
    /// The box the layer is placed and sized in.
    origin: BoxEdge = .padding_box,
    attachment: Attachment = .scroll,
    /// How the layer mixes with the layers and the color under it, inside
    /// the element alone: `background-blend-mode` of compositing-1.
    blend: Blend = .normal,
    mode: MaskMode = .match_source,
    composite: Composite = .add,
};

/// How a border image fills a side between its corners, as
/// `border-image-repeat` of css-backgrounds-3 §border-image-repeat says.
pub const ImageRepeat = enum(u2) {
    /// One slice, scaled to fill the side.
    stretch,
    /// Slices of their scaled size, the middle one centered on the side.
    repeat,
    /// As many whole slices as fit, scaled to fill the side exactly.
    round,
    /// As many whole slices as fit, with the space shared around them.
    space,
};

/// How wide one side of a border image or its outset is, as
/// `border-image-width` and `border-image-outset` take it.
pub const ImageWidth = union(enum) {
    /// A multiple of the border's width on the side.
    times: f32,
    /// A length, or a share of the border image area's width for a left or
    /// a right side and of its height for a top or a bottom one.
    length: Distance,
    /// The width of the slice on the side, which only
    /// `border-image-width` takes.
    auto,
};

/// An image that draws an element's border in place of its styles, or the
/// border of its mask, as css-backgrounds-3 §border-images and
/// css-masking-1 §the-mask-border make one: the image cut by four lines
/// into nine slices, the corners drawn at the corners, the sides along the
/// sides and the middle over the padding box when `fill` says so. Each
/// array goes top, right, bottom, left, as `geometry.Edges` does.
pub const BorderImage = struct {
    source: Image,
    /// How far each line is from its side of the image: a number of the
    /// image's own pixels, or a share of its width or height. A gradient's
    /// own size is the border image area's.
    slice: [4]Distance = @splat(.share(1)),
    fill: bool = false,
    width: [4]ImageWidth = @splat(.{ .times = 1 }),
    /// How far the border image area reaches past the border box.
    outset: [4]ImageWidth = @splat(.{ .times = 0 }),
    repeat_x: ImageRepeat = .stretch,
    repeat_y: ImageRepeat = .stretch,
    /// What of the image the mask takes, for a border of the mask, where
    /// `mask-border-mode` makes `.alpha` the initial value.
    mode: MaskMode = .alpha,
};

/// The corners of a box past what `Box.radius` says of them. Each list goes
/// top-left, top-right, bottom-right, bottom-left.
pub const Contour = struct {
    /// The radii of each corner across and down, a percent of each being of
    /// the border box's width and height, or null for a corner that
    /// `Box.radius` gives its radius.
    radii: [4]?Radius = @splat(null),
    /// The superellipse parameter of each corner, css-borders-4
    /// §corner-shape-value: `round`, `square`, `bevel`, `scoop`, `notch`,
    /// `squircle` or a number between.
    shapes: [4]f32 = @splat(round),
    /// `border-shape`, which gives the element its edge in place of its
    /// corners.
    border_shape: ?*const BorderShape = null,

    pub const Radius = struct { x: Distance = .{}, y: Distance = .{} };

    pub const round: f32 = 1;
    pub const squircle: f32 = 2;
    pub const square: f32 = std.math.inf(f32);
    pub const bevel: f32 = 0;
    pub const scoop: f32 = -1;
    pub const notch: f32 = -std.math.inf(f32);
};

/// The edges of an element's border as `border-shape` of css-borders-4
/// §border-shape-prop gives them: the border fills what is between `outer`
/// and `inner`, or with no `inner` is a stroke along `outer`.
pub const BorderShape = struct {
    outer: Edge,
    inner: ?Edge = null,

    /// A shape that is no polygon, and the box it is of.
    pub const Edge = struct { shape: ClipPath, box: Box };

    pub const Box = enum { border_box, padding_box, content_box, half_border_box };
};

/// The images an element paints past its background layers, and the corners
/// that cut all it paints, which few elements have, behind one pointer of
/// `style.Box`: the image that draws its border, how the pictures of every
/// layer are drawn, and its mask, whose layers' mask values multiply the
/// alpha of it and everything inside it, as css-masking-1 §the-mask makes
/// them, with the border image of the mask, which masks too.
pub const Images = struct {
    /// `border-image`.
    border: ?BorderImage = null,
    /// The layers of `mask`, the first on top, each composited with what
    /// the layers under it made by its `composite`.
    mask: []const Background = &.{},
    /// `mask-border`.
    mask_border: ?BorderImage = null,
    /// `image-rendering`, of every picture these and the background name.
    rendering: Rendering = .auto,
    /// `image-orientation`, of every picture they name by `url()`.
    turn: images.Store.Turn = .from_image,
    contour: ?Contour = null,
    /// `object-view-box`, of the picture that the element draws.
    view_box: ?*const ClipPath = null,

    /// Whether it says nothing that an element without one does not do.
    pub fn isEmpty(group: Images) bool {
        return group.border == null and !group.hasMask() and group.rendering == .auto and group.turn == .from_image and group.contour == null and group.view_box == null;
    }

    /// Whether it says the radii of corners and nothing else.
    pub fn isRadiiAlone(group: Images) bool {
        const contour = group.contour orelse return false;
        if (!std.meta.eql(contour.shapes, (Contour{}).shapes)) return false;
        var rest = group;
        rest.contour = null;
        return rest.isEmpty();
    }

    /// The size of what the element shows of a picture of `size`.
    pub fn viewSize(group: Images, size: geometry.Size) geometry.Size {
        const view = (group.view_box orelse return size).viewOf(size);
        return .{ .w = view.w, .h = view.h };
    }

    /// Whether it masks the element, which then draws into a texture
    /// first.
    pub fn hasMask(group: Images) bool {
        return group.mask.len != 0 or group.mask_border != null;
    }
};

/// A radius of a circle or an ellipse of a clip path, as css-shapes-1
/// §typedef-shape-radius gives one.
pub const ShapeRadius = union(enum) {
    closest_side,
    farthest_side,
    closest_corner,
    farthest_corner,
    length: Distance,

    /// The radius of a circle whose center is at `center` of a box of
    /// `size`.
    pub fn ofCircle(radius: ShapeRadius, center: geometry.Point, size: geometry.Size) f32 {
        return switch (radius) {
            .closest_side => @min(near(center.x, size.w), near(center.y, size.h)),
            .farthest_side => @max(far(center.x, size.w), far(center.y, size.h)),
            // A share is of the diagonal over the square root of two,
            // css-shapes-1 §funcdef-basic-shape-circle.
            .length => |length| length.resolve(@sqrt(size.w * size.w + size.h * size.h) / std.math.sqrt2),
            .closest_corner, .farthest_corner => radius.toCorner(center, size),
        };
    }

    /// The radius across, or down when `is_down`, of an ellipse whose center
    /// is at `center` of a box of `size`.
    pub fn ofEllipse(radius: ShapeRadius, is_down: bool, center: geometry.Point, size: geometry.Size) f32 {
        const at = if (is_down) center.y else center.x;
        const length = if (is_down) size.h else size.w;
        return switch (radius) {
            .closest_side => near(at, length),
            .farthest_side => far(at, length),
            .length => |given| given.resolve(length),
            .closest_corner, .farthest_corner => radius.toCorner(center, size),
        };
    }

    fn toCorner(radius: ShapeRadius, center: geometry.Point, size: geometry.Size) f32 {
        if (radius == .closest_corner) return std.math.hypot(near(center.x, size.w), near(center.y, size.h));
        return std.math.hypot(far(center.x, size.w), far(center.y, size.h));
    }

    fn near(at: f32, length: f32) f32 {
        return @min(@abs(at), @abs(length - at));
    }

    fn far(at: f32, length: f32) f32 {
        return @max(@abs(at), @abs(length - at));
    }
};

/// The shape that cuts an element and everything it paints, as `clip-path`
/// of css-masking-1, with shapes of css-shapes-1 §basic-shape-functions.
/// The reference box is the border box, and a share is of that box.
pub const ClipPath = union(enum) {
    /// The box moved in by each side's distance, with rounded corners.
    inset: Inset,
    circle: struct { radius: ShapeRadius = .closest_side, center: Position = .center },
    ellipse: struct { x: ShapeRadius = .closest_side, y: ShapeRadius = .closest_side, center: Position = .center },
    /// The points, in order, filled by the nonzero rule.
    polygon: []const Point,

    pub const Inset = struct {
        top: Distance = .{},
        right: Distance = .{},
        bottom: Distance = .{},
        left: Distance = .{},
        radius: geometry.Corners = .{},
        /// Whether `clip` gave it, which cuts an element and makes no
        /// stacking context of it (css-masking-1 §clip-property).
        is_clip: bool = false,

        /// The box it leaves of `box`, whose corners it may round.
        pub fn within(inset: Inset, box: geometry.Rect) geometry.Rect {
            const x = inset.left.resolve(box.w);
            const y = inset.top.resolve(box.h);
            return .{
                .x = box.x + x,
                .y = box.y + y,
                .w = @max(box.w - inset.right.resolve(box.w) - x, 0),
                .h = @max(box.h - inset.bottom.resolve(box.h) - y, 0),
            };
        }
    };
    pub const Point = struct { x: Distance, y: Distance };

    /// A rectangle that holds the shape cut from `box`, which may reach past
    /// the box.
    pub fn extent(shape: ClipPath, box: geometry.Rect) geometry.Rect {
        const size: geometry.Size = .{ .w = box.w, .h = box.h };
        switch (shape) {
            .inset => |inset| return inset.within(box),
            .circle => |circle| {
                const center: geometry.Point = .{ .x = circle.center.x.resolve(box.w), .y = circle.center.y.resolve(box.h) };
                const radius = circle.radius.ofCircle(center, size);
                return around(box, center, .{ radius, radius });
            },
            .ellipse => |ellipse| {
                const center: geometry.Point = .{ .x = ellipse.center.x.resolve(box.w), .y = ellipse.center.y.resolve(box.h) };
                return around(box, center, .{ ellipse.x.ofEllipse(false, center, size), ellipse.y.ofEllipse(true, center, size) });
            },
            .polygon => |points| {
                if (points.len == 0) return .{ .x = box.x, .y = box.y, .w = 0, .h = 0 };
                var least: @Vector(2, f32) = @splat(std.math.inf(f32));
                var most: @Vector(2, f32) = @splat(-std.math.inf(f32));
                for (points) |point| {
                    const at: @Vector(2, f32) = .{ point.x.resolve(box.w), point.y.resolve(box.h) };
                    least = @min(least, at);
                    most = @max(most, at);
                }
                return .{ .x = box.x + least[0], .y = box.y + least[1], .w = most[0] - least[0], .h = most[1] - least[1] };
            },
        }
    }

    /// The part of a picture of `size` that the shape shows as an
    /// `object-view-box`, in the picture's own pixels, which is all of it
    /// where the shape has no area (css-images-5 §object-view-box).
    pub fn viewOf(shape: ClipPath, size: geometry.Size) geometry.Rect {
        const whole: geometry.Rect = .{ .w = size.w, .h = size.h };
        const view = shape.extent(whole);
        return if (view.w > 0 and view.h > 0) view else whole;
    }

    fn around(box: geometry.Rect, center: geometry.Point, radii: [2]f32) geometry.Rect {
        return .{ .x = box.x + center.x - radii[0], .y = box.y + center.y - radii[1], .w = 2 * radii[0], .h = 2 * radii[1] };
    }

    test extent {
        const box: geometry.Rect = .{ .x = 10, .y = 20, .w = 40, .h = 20 };
        const inset: ClipPath = .{ .inset = .{ .top = .pixels(5), .left = .pixels(-20), .right = .share(0.25) } };
        try std.testing.expectEqual(geometry.Rect{ .x = -10, .y = 25, .w = 50, .h = 15 }, inset.extent(box));
        const circle: ClipPath = .{ .circle = .{ .radius = .{ .length = .pixels(30) } } };
        try std.testing.expectEqual(geometry.Rect{ .x = 0, .y = 0, .w = 60, .h = 60 }, circle.extent(box));
        const ellipse: ClipPath = .{ .ellipse = .{ .center = .top_left } };
        try std.testing.expectEqual(geometry.Rect{ .x = 10, .y = 20, .w = 0, .h = 0 }, ellipse.extent(box));
        const polygon: ClipPath = .{ .polygon = &.{ .{ .x = .pixels(-5), .y = .{} }, .{ .x = .share(1), .y = .{} }, .{ .x = .{}, .y = .share(2) } } };
        try std.testing.expectEqual(geometry.Rect{ .x = 5, .y = 20, .w = 45, .h = 40 }, polygon.extent(box));
    }

    /// Whether `clip` gave the shape, as `Inset.is_clip` says.
    pub fn isClip(path: *const ClipPath) bool {
        return path.* == .inset and path.inset.is_clip;
    }
};

/// A shadow cast by what an element paints, by its alpha, as
/// `drop-shadow()` of filter-effects-1.
pub const DropShadow = struct {
    offset: geometry.Point = .{},
    /// The standard deviation of the Gaussian, in logical pixels.
    blur: f32 = 0,
    color: Color = .rgb(0x000000),
    /// For the shadow of an element that a perspective bends, which each
    /// place in the window moves by its own offset, takes a place of the
    /// shadow to the one that casts it, in logical pixels of the window, in
    /// place of `offset`. The scene sets it.
    bend: ?*const space.Homography = null,
};

/// The matrix of SVG's `feColorMatrix type="matrix"`, filter-effects-1
/// §feColorMatrixElement: four rows of five, red, green, blue and then
/// alpha, each giving one channel of a pixel's straight color from the
/// four and a constant, clamped from 0 to 1. A constant is in channel
/// values from 0 to 1, as the specification's `values` are, which list
/// the rows in this order.
pub const ColorMatrix = [4][5]f32;

/// A `<filter>` element that a `filter` names with `url(#id)`,
/// filter-effects-1 §FilterElement: its primitives in order, the first
/// reading what the element paints, `SourceGraphic`, and each after it
/// what the one before made, as primitives that name no `in` read.
///
/// A primitive is a `Filter`: `blur` is `feGaussianBlur` with one
/// standard deviation, `color_matrix` is `feColorMatrix`, and each other
/// function is the primitive filter-effects-1 §ShorthandEquivalents gives
/// it. A primitive that is a `url` is skipped. Each works on colors in
/// sRGB, so it draws as a filter whose `color-interpolation-filters` is
/// `sRGB` does, and the filter draws past the element as far as its
/// primitives reach, so its region of `x`, `y`, `width` and `height` is
/// not read.
pub const FilterElement = struct {
    id: []const u8,
    primitives: []const Filter,

    /// The element of `elements` whose id is `id`, or null.
    pub fn find(elements: []const FilterElement, id: []const u8) ?*const FilterElement {
        for (elements) |*element| {
            if (std.mem.eql(u8, element.id, id)) return element;
        }
        return null;
    }
};

/// One function of a `filter` or a `backdrop-filter`, as
/// filter-effects-1 §filter-functions defines each, or a reference to a
/// filter element. An amount of 1 leaves the picture as it was for each but
/// `grayscale`, `invert` and `sepia`, which leave it at 0.
pub const Filter = union(enum) {
    /// A Gaussian blur, by its standard deviation in logical pixels.
    blur: f32,
    brightness: f32,
    contrast: f32,
    grayscale: f32,
    /// A turn of the hue, in degrees.
    hue_rotate: f32,
    invert: f32,
    opacity: f32,
    saturate: f32,
    sepia: f32,
    drop_shadow: DropShadow,
    /// `feColorMatrix`, which only a filter element holds.
    color_matrix: *const ColorMatrix,
    /// `url(#id)`: the filter element whose id is the text after `#`, among
    /// those the window's program declares. A list of filters that names an
    /// id no element has draws no filter at all, as filter-effects-1
    /// §FilterProperty ignores the whole list.
    url: []const u8,

    /// How far past what it filters the filter draws, in logical pixels,
    /// with a `url` measured by the element of `elements` it names.
    pub fn reach(filter: Filter, elements: []const FilterElement) f32 {
        return switch (filter) {
            .blur => |deviation| 3 * @abs(deviation),
            .drop_shadow => |cast| 3 * @abs(cast.blur) + @max(@abs(cast.offset.x), @abs(cast.offset.y)),
            .url => |id| if (FilterElement.find(elements, id)) |element| reachOf(element.primitives, &.{}) else 0,
            else => 0,
        };
    }

    /// How far past what they filter `filters` draw, applied in order, in
    /// logical pixels.
    pub fn reachOf(filters: []const Filter, elements: []const FilterElement) f32 {
        var total: f32 = 0;
        for (filters) |filter| total += filter.reach(elements);
        return total;
    }

    /// How far past what they filter `filters` draw what they read again:
    /// `reachOf` without the last step that spreads, after which each filter
    /// reads a pixel alone.
    pub fn innerReachOf(filters: []const Filter, elements: []const FilterElement) f32 {
        var total: f32 = 0;
        var inner: f32 = 0;
        for (filters) |filter| {
            const own = switch (filter) {
                .blur => 0,
                // A shadow moves before it blurs.
                .drop_shadow => |cast| if (cast.blur == 0) 0 else @max(@abs(cast.offset.x), @abs(cast.offset.y)),
                .url => |id| if (FilterElement.find(elements, id)) |element| innerReachOf(element.primitives, &.{}) else 0,
                else => continue,
            };
            inner = total + own;
            total += filter.reach(elements);
        }
        return inner;
    }

    /// Whether `filters` may draw past what they filter.
    pub fn spreads(filters: []const Filter) bool {
        for (filters) |filter| switch (filter) {
            .blur, .drop_shadow, .url => return true,
            else => {},
        };
        return false;
    }

    /// Whether each `url` of `filters` names an element of `elements`, so
    /// that the list draws.
    pub fn resolves(filters: []const Filter, elements: []const FilterElement) bool {
        for (filters) |filter| switch (filter) {
            .url => |id| if (FilterElement.find(elements, id) == null) return false,
            else => {},
        };
        return true;
    }
};

/// How a picture is scaled, as `image-rendering` of css-images-3
/// §the-image-rendering says.
pub const Rendering = enum(u2) {
    /// By the renderer's smooth filter.
    auto,
    smooth,
    /// Each texel a square of its one color, the nearest texel to each
    /// pixel.
    pixelated,
    /// With no smoothing that blurs an edge, which zui draws as it draws
    /// `pixelated`.
    crisp_edges,

    /// Whether a pixel takes the nearest texel.
    pub fn isNearest(rendering: Rendering) bool {
        return rendering == .pixelated or rendering == .crisp_edges;
    }
};

/// How a group mixes with what is under it, as `mix-blend-mode` of
/// compositing-1 and `plus-lighter` of compositing-2 name the modes.
pub const Blend = enum(u8) {
    normal,
    multiply,
    screen,
    overlay,
    darken,
    lighten,
    color_dodge,
    color_burn,
    hard_light,
    soft_light,
    difference,
    exclusion,
    hue,
    saturation,
    color,
    luminosity,
    /// Adds the two, each times its alpha, and holds each channel at 1
    /// (compositing-2 §plus-lighter).
    plus_lighter,
    /// `normal`, of an element that `isolation: isolate` makes a stacking
    /// context, whose descendants mix with nothing behind it.
    isolate,

    /// Whether it draws a group otherwise than over what is under it.
    pub fn mixes(blend: Blend) bool {
        return blend != .normal and blend != .isolate;
    }
};

test "a line to a corner points into its quarter at right angles to the diagonal through the corners beside it" {
    const stops = [_]Stop{ .{ .color = .rgb(0) }, .{ .color = .rgb(0) } };
    // In a square, the corners are at 45 degrees from the sides.
    try std.testing.expectApproxEqAbs(45, (Linear{ .to_corner = .top_right, .stops = &stops }).angleIn(100, 100), 1e-4);
    // In a box twice as wide as it is tall, the line to the top right is
    // closer to up than the diagonal is.
    const across = std.math.radiansToDegrees(std.math.atan2(@as(f32, 1), 2));
    try std.testing.expectApproxEqAbs(across, (Linear{ .to_corner = .top_right, .stops = &stops }).angleIn(200, 100), 1e-4);
    try std.testing.expectApproxEqAbs(180 - across, (Linear{ .to_corner = .bottom_right, .stops = &stops }).angleIn(200, 100), 1e-4);
    try std.testing.expectApproxEqAbs(180 + across, (Linear{ .to_corner = .bottom_left, .stops = &stops }).angleIn(200, 100), 1e-4);
    try std.testing.expectApproxEqAbs(360 - across, (Linear{ .to_corner = .top_left, .stops = &stops }).angleIn(200, 100), 1e-4);
    try std.testing.expectEqual(30, (Linear{ .angle = 30, .stops = &stops }).angleIn(200, 100));
}

test "a set takes its lowest resolution that is no less than the window's, and else its highest" {
    const options = [_]SetOption{
        .{ .image = .{ .url = "3x" }, .resolution = 3 },
        .{ .image = .{ .url = "1x" } },
        .{ .image = .{ .url = "2x" }, .resolution = 2 },
    };
    const set: Image = .{ .set = &options };
    for ([_]f32{ 0.5, 1, 1.5, 2, 4 }, [_][]const u8{ "1x", "1x", "2x", "2x", "3x" }) |scale, name| {
        try std.testing.expectEqualStrings(name, set.resolved(scale).image.url);
    }
    try std.testing.expectEqual(3, set.resolved(4).resolution);
    try std.testing.expectEqual(.none, (Image{ .set = &.{} }).resolved(1).image);
}

test "a shape's radius reaches a side or a corner of its box, in a circle and in an ellipse (css-shapes-1 §typedef-shape-radius)" {
    const size: geometry.Size = .{ .w = 300, .h = 400 };
    const center: geometry.Point = .{ .x = 60, .y = 80 };
    const cases = [_]struct { ShapeRadius, f32, f32, f32 }{
        .{ .closest_side, 60, 60, 80 },
        .{ .farthest_side, 320, 240, 320 },
        .{ .closest_corner, 100, 100, 100 },
        .{ .farthest_corner, 400, 400, 400 },
        .{ .{ .length = .pixels(7) }, 7, 7, 7 },
    };
    for (cases) |case| {
        const radius, const circle, const across, const down = case;
        try std.testing.expectEqual(circle, radius.ofCircle(center, size));
        try std.testing.expectEqual(across, radius.ofEllipse(false, center, size));
        try std.testing.expectEqual(down, radius.ofEllipse(true, center, size));
    }
    try std.testing.expectApproxEqAbs(25 * @sqrt(2.0), (ShapeRadius{ .length = .share(0.1) }).ofCircle(center, size), 0.001);
}

test "a distance adds its pixels to its share of the basis" {
    try std.testing.expectEqual(30, (Distance{ .px = 10, .percent = 0.25 }).resolve(80));
}

test "a filter reaches past what it filters by three deviations of its blur" {
    try std.testing.expectEqual(12, (Filter{ .blur = 4 }).reach(&.{}));
    try std.testing.expectEqual(11, (Filter{ .drop_shadow = .{ .offset = .{ .x = 2, .y = -5 }, .blur = 2 } }).reach(&.{}));
    try std.testing.expectEqual(0, (Filter{ .sepia = 1 }).reach(&.{}));
}

test "what filters read again reaches no further than their last step that spreads begins (filter-effects-1 §FilterProperty)" {
    const cast: Filter = .{ .drop_shadow = .{ .offset = .{ .x = -5, .y = 4 }, .color = .rgb(0x000000) } };
    var blurred = cast;
    blurred.drop_shadow.blur = 2;
    const named: FilterElement = .{ .id = "soft", .primitives = &.{ .{ .blur = 1 }, blurred } };
    for ([_]struct { []const Filter, f32 }{
        .{ &.{}, 0 },
        .{ &.{ .{ .brightness = 2 }, .{ .blur = 2 }, .{ .invert = 1 } }, 0 },
        .{ &.{cast}, 0 },
        .{ &.{blurred}, 5 },
        .{ &.{ .{ .blur = 2 }, cast, .{ .sepia = 1 } }, 6 },
        .{ &.{ blurred, .{ .blur = 1 } }, 11 },
        .{ &.{ .{ .blur = 2 }, .{ .url = "soft" } }, 14 },
    }) |case| try std.testing.expectEqual(case[1], Filter.innerReachOf(case[0], &.{named}));
}

test "a url() reaches as far as the primitives of the filter element it names, and one that names none draws nothing" {
    const threshold: ColorMatrix = .{ .{ 1, 0, 0, 0, 0 }, .{ 0, 1, 0, 0, 0 }, .{ 0, 0, 1, 0, 0 }, .{ 0, 0, 0, 24, -10 } };
    const elements = [_]FilterElement{.{ .id = "neck", .primitives = &.{ .{ .blur = 6.5 }, .{ .color_matrix = &threshold } } }};
    const named = [_]Filter{ .{ .url = "neck" }, .{ .blur = 1 } };
    try std.testing.expectEqual(22.5, Filter.reachOf(&named, &elements));
    try std.testing.expect(Filter.resolves(&named, &elements));
    const missing = [_]Filter{ .{ .blur = 1 }, .{ .url = "gone" } };
    try std.testing.expect(!Filter.resolves(&missing, &elements));
    try std.testing.expectEqual(null, FilterElement.find(&elements, "gone"));
}
