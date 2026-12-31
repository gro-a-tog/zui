//! The scene: everything a renderer draws. Each view paints into a segment
//! it keeps between frames, a frame places each visible segment with a
//! `Placement` and lists what to draw as `DrawItem`s, and a renderer draws
//! every item's records as instanced rectangles. Records are extern structs
//! whose bytes go to the GPU unchanged.

const std = @import("std");
const Allocator = std.mem.Allocator;
const animation = @import("animation.zig");
const geometry = @import("geometry.zig");
const icon = @import("icon.zig");
const image_element = @import("image/element.zig");
const inline_layout = @import("layout/inline.zig");
const attached_layers = @import("scene/attached_layers.zig");
const inline_fragments = @import("scene/inline_fragments.zig");
const late_outlines = @import("scene/late_outlines.zig");
const layers = @import("scene/layers.zig");
const contour = @import("scene/contour.zig");
const contoured = @import("scene/contoured.zig");
pub const Outline = @import("scene/Outline.zig");
const plane_clip = @import("scene/plane_clip.zig");
const border_image = @import("scene/border_image.zig");
const Highlight = @import("selection/Highlight.zig");
const PlaneGroups = @import("scene/PlaneGroups.zig");
const plane_views = @import("scene/plane_views.zig");
const scrolled_perspective = @import("scene/scrolled_perspective.zig");
const view_groups = @import("scene/view_groups.zig");
pub const fade = @import("scene/fade.zig");
pub const filter_reach = @import("scene/filter_reach.zig");
pub const Stops = @import("scene/Stops.zig");
const changes = @import("scene/changes.zig");
pub const covering = @import("scene/covering.zig");
pub const popped = @import("scene/popped.zig");
pub const mounted_reach = @import("scene/mounted_reach.zig");
pub const context_stamp = @import("scene/context_stamp.zig");
pub const group_stamp = @import("scene/group_stamp.zig");
const ImageStore = @import("image/Store.zig");
const path = @import("path.zig");
const position = @import("layout/position.zig");
const css_clamp = @import("layout/clamp.zig");
const css_table = @import("layout/table.zig");
const space = @import("space.zig");
const style = @import("style.zig");
const Figure = style.shape.Figure;
const Tape = @import("Tape.zig");
const trace = @import("trace.zig");
const scene_fragments = @import("scene/fragments.zig");
const css_fragments = @import("layout/fragments.zig");
const css_flows = @import("layout/flows.zig");
const logical = @import("css/logical.zig");
const text_decoration = @import("scene/text_decoration.zig");
const text_shadow = @import("scene/text_shadow.zig");
pub const scrollable_overflow = @import("scene/scrollable_overflow.zig");
const emphasis = @import("scene/emphasis.zig");
const gap_rules = @import("scene/gap_rules.zig");
const marks = @import("text/emphasis.zig");
const text_element = @import("text/element.zig");
const typographic = @import("text/typographic.zig");
const vertical = @import("text/vertical.zig");
const video = @import("video.zig");
const visibility = @import("visibility.zig");
const Color = geometry.Color;
const Point = geometry.Point;
const Rect = geometry.Rect;
const Size = geometry.Size;

/// The width and height of an atlas page, in texels.
pub const atlas_page_size = 2048;

/// The number of pages an atlas can hold. A renderer holds only the pages
/// that the uploads reached, and so at most this many.
pub const atlas_max_pages = 4;

/// The two atlases. Glyph bitmaps are coverage in `a8`. Color glyphs and
/// images are `rgba8` with their alpha multiplied in.
pub const AtlasFormat = enum(u8) { a8, rgba8 };

/// A rectangle of texels in one atlas page.
pub const AtlasRect = extern struct {
    x: u16 = 0,
    y: u16 = 0,
    w: u16 = 0,
    h: u16 = 0,
};

/// One rectangle to draw. Records are drawn in order, later over earlier.
pub const Record = extern struct {
    /// Where to draw, in the segment's coordinates, in logical pixels. For
    /// a shadow, its rectangle before the blur, which draws past it.
    rect: Rect,
    /// For a quad, a gradient or a shadow, the corner radii as fixed-point
    /// lengths: top-left, top-right, bottom-right, bottom-left. For a glyph
    /// or an image, the source texels: x, y, width, height.
    a: [4]u16,
    /// For a quad, a gradient or an inset shadow, the border widths as
    /// fixed-point lengths: top, right, bottom, left. For an outer shadow,
    /// its blur as a fixed-point length first, which is twice the standard
    /// deviation of the Gaussian, and then zeros. For an image, the radii
    /// of the corners it is cut by, as a quad's are, or zeros for square
    /// ones.
    b: [4]u16 = @splat(0),
    /// For a quad, the background. For a gradient, the color where its line
    /// starts. For a shadow, its color. For a glyph, the color of the text.
    /// For an image, a tint that multiplies every texel.
    color: Color,
    /// For a quad or a gradient, the color of its border. For an image cut
    /// by a box, how far the box reaches past it, as `cutBy` says.
    border_color: Color = .transparent,
    kind: Kind,
    /// For a shadow, `inset_flag`, `later_flag` and `outside_flag`. For a
    /// styled quad, the corners whose two sides blend, as `corner_blend`
    /// says. For a ramp, its shape and flags. For a glyph, `corrected_flag`.
    /// For an image, `nearest_flag`, `picture_flag`, `piece_flag` and its
    /// serial.
    padding: u8 = 0,
    /// For a glyph or an image, the atlas page. For a gradient, where its
    /// line points, in steps of `angle_steps` to a turn clockwise from up.
    page: u16 = 0,
    /// For a gradient, the color where its line ends.
    end_color: Color = .transparent,

    pub const Kind = enum(u8) {
        /// A rectangle with a background, borders and rounded corners.
        quad,
        /// Coverage from the `a8` atlas, colored.
        glyph,
        /// Texels from the `rgba8` atlas, tinted.
        image,
        /// A rectangle with rounded corners, blurred by a Gaussian, in one
        /// color. It draws over its rectangle grown on every side by three
        /// standard deviations and half a device pixel. With no blur it
        /// draws as a quad with no border does. With `inset_flag` in
        /// `padding`, it is an inset shadow, as `insetShadow` says, which
        /// draws inside its rectangle.
        shadow,
        /// A quad whose background changes along a line from `color` to
        /// `end_color`. The line runs through the center of what the
        /// border surrounds, the background positioning area of
        /// css-backgrounds-3 §background-origin, and its two ends are where
        /// lines across it through the corners of that box farthest along
        /// it cross it. Under the border the gradient starts again at each
        /// multiple of that box's size, as §background-repeat tiles an
        /// image. The colors mix with their alpha multiplied in.
        gradient,
    };

    /// The number of steps in one turn of a gradient's angle.
    pub const angle_steps = 65536;

    /// The number of fixed-point steps in one logical pixel.
    pub const fixed_steps = 64;

    /// A length as fixed point. Lengths past the largest that fits saturate.
    pub fn fixed(length: f32) u16 {
        const largest: f32 = std.math.maxInt(u16);
        return @round(std.math.clamp(length * fixed_steps, 0, largest));
    }

    /// A fixed-point length in logical pixels, as `fixed` made it.
    pub fn lengthOf(steps: u16) f32 {
        return @as(f32, @floatFromInt(steps)) / fixed_steps;
    }

    pub const Quad = struct {
        rect: Rect,
        background: Color = .transparent,
        border_color: Color = .transparent,
        border_widths: geometry.Edges = .{},
        corner_radii: geometry.Corners = .{},
    };

    /// A rectangle with a background, borders and rounded corners.
    pub fn quad(options: Quad) Record {
        const radii = options.corner_radii;
        const widths = options.border_widths;
        return .{
            .rect = options.rect,
            .a = .{ fixed(radii.top_left), fixed(radii.top_right), fixed(radii.bottom_right), fixed(radii.bottom_left) },
            .b = .{ fixed(widths.top), fixed(widths.right), fixed(widths.bottom), fixed(widths.left) },
            .color = options.background,
            .border_color = options.border_color,
            .kind = .quad,
        };
    }

    pub const Shadow = struct {
        /// The shadow's rectangle before the blur.
        rect: Rect,
        corner_radii: geometry.Corners = .{},
        /// Twice the standard deviation of the Gaussian, in logical pixels,
        /// as `style.Shadow.blur` is.
        blur: f32 = 0,
        color: Color,
    };

    /// A rectangle with rounded corners, blurred.
    pub fn shadow(options: Shadow) Record {
        const radii = options.corner_radii;
        return .{
            .rect = options.rect,
            .a = .{ fixed(radii.top_left), fixed(radii.top_right), fixed(radii.bottom_right), fixed(radii.bottom_left) },
            .b = .{ fixed(options.blur), 0, 0, 0 },
            .color = options.color,
            .kind = .shadow,
        };
    }

    /// The bit of an outer shadow's `padding` that says that it shows only
    /// outside the box that casts it.
    pub const outside_flag: u8 = 0x04;

    /// The box that casts an outer shadow: the shadow's rectangle is this
    /// one moved by `offset` and grown by `spread` on every side.
    pub const Caster = struct {
        rect: Rect,
        corner_radii: geometry.Corners = .{},
    };

    /// The shadow record `record` cut by the box that casts it, whose corners
    /// are `radii`, as css-backgrounds-3 §shadow-shape clips one. The box is
    /// told by the shadow's `offset`, which holds as far as an `i16` of
    /// `inset_steps` reaches, past which a shadow is clear of its box, and
    /// its `spread`.
    pub fn cutByCaster(record: Record, offset: Point, spread: f32, radii: geometry.Corners) Record {
        const x = signedSteps(offset.x * inset_steps);
        const y = signedSteps(offset.y * inset_steps);
        const bits: u32 = @bitCast(spread);
        var result = record;
        result.padding |= outside_flag;
        result.b = .{ record.b[0], x, y, @truncate(bits) };
        result.page = @truncate(bits >> 16);
        result.border_color = packLengths(.{ fixed(radii.top_left), fixed(radii.top_right) });
        result.end_color = packLengths(.{ fixed(radii.bottom_right), fixed(radii.bottom_left) });
        return result;
    }

    /// The outer shadow `record` with no box to cut it, as `shadow` makes one.
    pub fn uncut(record: Record) Record {
        var result = record;
        result.padding &= ~outside_flag;
        result.b = .{ record.b[0], 0, 0, 0 };
        result.page = 0;
        result.border_color = .transparent;
        result.end_color = .transparent;
        return result;
    }

    /// The box that cuts an outer shadow, or null when none does.
    pub fn casterOf(record: Record) ?Caster {
        if (record.kind != .shadow or record.padding & outside_flag == 0) return null;
        const x: i16 = @bitCast(record.b[1]);
        const y: i16 = @bitCast(record.b[2]);
        const spread: f32 = @bitCast(@as(u32, record.b[3]) | (@as(u32, record.page) << 16));
        const near = unpackLengths(record.border_color);
        const far = unpackLengths(record.end_color);
        const steps: f32 = fixed_steps;
        return .{
            .rect = .{
                .x = record.rect.x + spread - @as(f32, @floatFromInt(x)) / inset_steps,
                .y = record.rect.y + spread - @as(f32, @floatFromInt(y)) / inset_steps,
                .w = record.rect.w - 2 * spread,
                .h = record.rect.h - 2 * spread,
            },
            .corner_radii = .{
                .top_left = @as(f32, @floatFromInt(near[0])) / steps,
                .top_right = @as(f32, @floatFromInt(near[1])) / steps,
                .bottom_right = @as(f32, @floatFromInt(far[0])) / steps,
                .bottom_left = @as(f32, @floatFromInt(far[1])) / steps,
            },
        };
    }

    /// Two lengths in the bytes of a color, each from its lowest.
    fn packLengths(lengths: [2]u16) Color {
        return .{ .r = @truncate(lengths[0]), .g = @truncate(lengths[0] >> 8), .b = @truncate(lengths[1]), .a = @truncate(lengths[1] >> 8) };
    }

    fn unpackLengths(color: Color) [2]u16 {
        return .{ @as(u16, color.r) | (@as(u16, color.g) << 8), @as(u16, color.b) | (@as(u16, color.a) << 8) };
    }

    /// An inset shadow, as css-backgrounds-3 §shadow-shape draws one: what
    /// of the padding box lies outside a hole, blurred. The padding box is
    /// the border box of `rect` and `corner_radii` less `border_widths`, as
    /// a quad's border surrounds it. The hole is the padding box moved by
    /// `offset` and shrunk by `spread` on every side, each rounded corner
    /// with it, as `grownRadius` moves one.
    pub const InsetShadow = struct {
        rect: Rect,
        corner_radii: geometry.Corners = .{},
        border_widths: geometry.Edges = .{},
        offset: Point = .{},
        /// Twice the standard deviation of the Gaussian, in logical pixels.
        blur: f32 = 0,
        spread: f32 = 0,
        color: Color,
    };

    /// The bit of a shadow's `padding` that marks it as an inset shadow.
    pub const inset_flag: u8 = 0x01;
    /// The bit of a shadow's `padding` that marks a shadow past the first
    /// of its element's list, which a look does not rewrite.
    pub const later_flag: u8 = 0x02;
    /// Steps of a logical pixel in an inset shadow's offset and spread.
    pub const inset_steps = 16;

    /// A record of an inset shadow, in the fields as a quad's for its
    /// border box and padding box, with the blur as a fixed-point length in
    /// `page`, the offset in `border_color` and the spread in `end_color`,
    /// each a signed number of `inset_steps`, two bytes each from the
    /// lowest.
    pub fn insetShadow(options: InsetShadow) Record {
        const radii = options.corner_radii;
        const widths = options.border_widths;
        const x = signedSteps(options.offset.x * inset_steps);
        const y = signedSteps(options.offset.y * inset_steps);
        const spread = signedSteps(options.spread * inset_steps);
        return .{
            .rect = options.rect,
            .a = .{ fixed(radii.top_left), fixed(radii.top_right), fixed(radii.bottom_right), fixed(radii.bottom_left) },
            .b = .{ fixed(widths.top), fixed(widths.right), fixed(widths.bottom), fixed(widths.left) },
            .color = options.color,
            .border_color = .{ .r = @truncate(x), .g = @truncate(x >> 8), .b = @truncate(y), .a = @truncate(y >> 8) },
            .kind = .shadow,
            .padding = inset_flag,
            .page = fixed(options.blur),
            .end_color = .{ .r = @truncate(spread), .g = @truncate(spread >> 8), .b = 0, .a = 0 },
        };
    }

    /// Whether the record is an inset shadow.
    pub fn isInset(record: Record) bool {
        return record.kind == .shadow and record.padding & inset_flag != 0;
    }

    /// The inset shadow a record of `insetShadow` holds, as nearly as its
    /// steps keep it.
    pub fn insetOf(record: Record) InsetShadow {
        const steps: f32 = inset_steps;
        const x: i16 = @bitCast(@as(u16, record.border_color.r) | (@as(u16, record.border_color.g) << 8));
        const y: i16 = @bitCast(@as(u16, record.border_color.b) | (@as(u16, record.border_color.a) << 8));
        const spread: i16 = @bitCast(@as(u16, record.end_color.r) | (@as(u16, record.end_color.g) << 8));
        const length = struct {
            fn of(value: u16) f32 {
                return @as(f32, @floatFromInt(value)) / fixed_steps;
            }
        }.of;
        return .{
            .rect = record.rect,
            .corner_radii = .{ .top_left = length(record.a[0]), .top_right = length(record.a[1]), .bottom_right = length(record.a[2]), .bottom_left = length(record.a[3]) },
            .border_widths = .{ .top = length(record.b[0]), .right = length(record.b[1]), .bottom = length(record.b[2]), .left = length(record.b[3]) },
            .offset = .{ .x = @as(f32, @floatFromInt(x)) / steps, .y = @as(f32, @floatFromInt(y)) / steps },
            .blur = length(record.page),
            .spread = @as(f32, @floatFromInt(spread)) / steps,
            .color = record.color,
        };
    }

    /// A quad whose background is `linear` in place of `options.background`.
    pub fn gradient(options: Quad, linear: style.Gradient) Record {
        var record: Record = .quad(options);
        record.kind = .gradient;
        record.color = linear.from;
        record.end_color = linear.to;
        record.page = angleOf(linear.angle);
        return record;
    }

    /// An angle in degrees as steps of `angle_steps` to a turn, the nearest
    /// one, from 0 up to a turn.
    pub fn angleOf(degrees: f32) u16 {
        const steps = @round(degrees * (@as(f32, angle_steps) / 360.0));
        return @trunc(@mod(steps, angle_steps));
    }

    /// The record with the alpha of each of its colors multiplied by
    /// `alpha`, which is from 0 to 1, to the nearest of 256 steps.
    pub fn faded(record: Record, alpha: f32) Record {
        var result = record;
        inline for (.{ "color", "border_color", "end_color" }) |name| {
            const color = &@field(result, name);
            color.a = @round(@as(f32, @floatFromInt(color.a)) * alpha);
        }
        // A ramp keeps its range where a border's color would be, an inset
        // shadow its offset and spread, an outer one the corners of the box
        // that cuts it, and an image its cut.
        switch (record.kind) {
            .gradient => if (record.padding & ramp_flag != 0) {
                result.border_color = record.border_color;
            },
            .shadow => if (record.padding & (inset_flag | outside_flag) != 0) {
                result.border_color = record.border_color;
                result.end_color = record.end_color;
            },
            .image => {
                result.border_color = record.border_color;
                result.end_color = record.end_color;
            },
            .quad, .glyph => {},
        }
        return result;
    }

    /// The bit of a glyph's `padding` that asks a renderer to correct its
    /// coverage by the luminance of its color, as text with darkened stems
    /// is drawn.
    pub const corrected_flag: u8 = 0x01;

    /// One glyph bitmap from the `a8` atlas, drawn in `color`.
    pub fn glyph(rect: Rect, source: AtlasRect, page: u16, color: Color) Record {
        return .{ .rect = rect, .a = .{ source.x, source.y, source.w, source.h }, .color = color, .kind = .glyph, .page = page };
    }

    /// A bitmap from the `rgba8` atlas, multiplied by `tint`.
    pub fn image(rect: Rect, source: AtlasRect, page: u16, tint: Color) Record {
        return .{ .rect = rect, .a = .{ source.x, source.y, source.w, source.h }, .color = tint, .kind = .image, .padding = picture_flag, .page = page };
    }

    /// The bit of an image's `padding` that asks a renderer to take each
    /// pixel from the texel nearest to it, as `image-rendering: pixelated`
    /// and `crisp-edges` scale a picture by css-images-3
    /// §the-image-rendering, where it would otherwise mix the four nearest.
    pub const nearest_flag: u8 = 0x01;

    /// How far before the place under a pixel's center, in texels, a renderer
    /// reads an image with `nearest_flag`, so that a center between two texels
    /// takes the earlier one, as in Chrome. It is more than a graphics card
    /// rounds by across an atlas page.
    pub const nearest_bias = 1.0 / 1024.0;

    /// The bit of an image's `padding` that says that it is a picture. A letter
    /// in colors of its own is an image without it.
    pub const picture_flag: u8 = 0x02;

    /// The bit of an image's `padding` that says that it is a piece of a
    /// picture and that the next piece starts at each side that the box of
    /// `cutBy` reaches past. In a plane the piece ends hard there, and at any
    /// other side the picture ends and fades over a pixel, as a quad does.
    pub const piece_flag: u8 = 0x04;

    /// `record` cut by `box` as `cutBy` cuts it, a piece of a picture that
    /// others beside it finish.
    pub fn pieceOf(record: Record, box: Rect, radii: geometry.Corners) Record {
        var result = record.cutBy(box, radii);
        result.padding |= piece_flag;
        return result;
    }

    /// The image record `record` of a picture whose cell in the atlas has
    /// `serial`, as `text.Atlas.ImageCell` says. No renderer reads it. It tells the
    /// record from that of the picture that had the room before, so that `compose`
    /// damages the picture.
    pub fn withSerial(record: Record, serial: u5) Record {
        var result = record;
        // Above the three flags.
        result.padding |= @as(u8, serial) << 3;
        return result;
    }

    /// Whether the record is a letter or an icon, whose picture was made for
    /// whole device pixels.
    pub fn isLetter(record: Record) bool {
        return record.kind == .glyph or (record.kind == .image and record.padding & picture_flag == 0);
    }

    /// The image record `record`, drawn by nearest texels when `is_nearest`.
    pub fn sampled(record: Record, is_nearest: bool) Record {
        var result = record;
        if (record.kind == .image) result.padding = (record.padding & ~nearest_flag) | if (is_nearest) nearest_flag else 0;
        return result;
    }

    /// Whether the record is an image drawn by nearest texels.
    pub fn isNearest(record: Record) bool {
        return record.kind == .image and record.padding & nearest_flag != 0;
    }

    /// Steps of a logical pixel in how far an image's cut reaches past its
    /// rectangle.
    pub const cut_steps = 16;

    /// The image record `record` cut by `box`, which holds its rectangle,
    /// rounded by `radii`, as css-backgrounds-3 §corner-clipping cuts a
    /// background picture's tiles by the box it paints in: `b` holds the
    /// radii, and `border_color` and `end_color` how far the box reaches
    /// past the rectangle to the left, up, to the right and down, two bytes
    /// each from the lowest, in steps of `cut_steps`. A reach past what two
    /// bytes hold is cut short, which moves only an edge too far away to
    /// touch the record and keeps a corner whose radius is under half of
    /// that.
    pub fn cutBy(record: Record, box: Rect, radii: geometry.Corners) Record {
        var result = record;
        result.b = .{ fixed(radii.top_left), fixed(radii.top_right), fixed(radii.bottom_right), fixed(radii.bottom_left) };
        const left = unsignedSteps((record.rect.x - box.x) * cut_steps);
        const top = unsignedSteps((record.rect.y - box.y) * cut_steps);
        const right = unsignedSteps((box.x + box.w - record.rect.x - record.rect.w) * cut_steps);
        const bottom = unsignedSteps((box.y + box.h - record.rect.y - record.rect.h) * cut_steps);
        result.border_color = .{ .r = @truncate(left), .g = @truncate(left >> 8), .b = @truncate(top), .a = @truncate(top >> 8) };
        result.end_color = .{ .r = @truncate(right), .g = @truncate(right >> 8), .b = @truncate(bottom), .a = @truncate(bottom >> 8) };
        return result;
    }

    /// The box an image record is cut by, as `cutBy` holds it: its own
    /// rectangle when it reaches no further.
    pub fn cutOf(record: Record) Rect {
        const steps: f32 = cut_steps;
        const left: f32 = @floatFromInt(@as(u16, record.border_color.r) | (@as(u16, record.border_color.g) << 8));
        const top: f32 = @floatFromInt(@as(u16, record.border_color.b) | (@as(u16, record.border_color.a) << 8));
        const right: f32 = @floatFromInt(@as(u16, record.end_color.r) | (@as(u16, record.end_color.g) << 8));
        const bottom: f32 = @floatFromInt(@as(u16, record.end_color.b) | (@as(u16, record.end_color.a) << 8));
        const rect = record.rect;
        return .{ .x = rect.x - left / steps, .y = rect.y - top / steps, .w = rect.w + (left + right) / steps, .h = rect.h + (top + bottom) / steps };
    }

    /// The rectangle where the picture of an image record ends: the record's
    /// own, or for a piece of a picture the box that cuts it.
    pub fn endsOf(record: Record) Rect {
        return if (record.padding & piece_flag == 0) record.rect else record.cutOf();
    }

    /// The record that stands where 3D context `index` of its segment
    /// draws, back to front, which `emitContext` turns into runs of records
    /// drawn through matrices. It is a quad with transparent colors, so a
    /// renderer that does not know it draws nothing. Its rectangle holds what
    /// the context draws, and `b` changes with `stamp`, so that damage finds a
    /// change.
    pub fn context(index: u32, box: Rect, stamp: u32) Record {
        return .{
            .rect = box,
            .a = .{ @truncate(index), @truncate(index >> 16), 0, 0 },
            .b = .{ @truncate(stamp), @truncate(stamp >> 16), 0, 0 },
            .color = .transparent,
            .kind = .quad,
            .end_color = context_mark,
        };
    }

    /// The `end_color` of a context record, which no other quad has: a
    /// quad's is transparent black, and fading keeps this one.
    pub const context_mark: Color = .{ .r = 0x3d, .g = 0x3d, .b = 0x3d, .a = 0 };

    /// The context that the record stands for, or null when it is no
    /// context record.
    pub fn contextIndex(record: Record) ?u32 {
        if (record.kind != .quad or !std.meta.eql(record.end_color, context_mark)) return null;
        return @as(u32, record.a[0]) | (@as(u32, record.a[1]) << 16);
    }

    /// The record that the run of a clip whose element rounds its corners
    /// starts with: the element's border box, with its radii and its border
    /// widths as the element's quad has them. What the border surrounds is
    /// the padding edge, whose curve css-backgrounds-3 §corner-clipping cuts
    /// what the run holds by, so a renderer cuts by the very curve that it
    /// draws a background's inner edge with. It is a quad with transparent
    /// colors, as a context record is, which draws nothing in a renderer
    /// that does not know it, and `curve_mark` in `end_color`. `compose`
    /// hands it to no renderer as a record, and gives its curve to the
    /// placements of what the run holds.
    pub fn curve(box: Rect, radii: geometry.Corners, widths: geometry.Edges) Record {
        var record: Record = .quad(.{ .rect = box, .border_widths = widths, .corner_radii = radii });
        record.end_color = curve_mark;
        return record;
    }

    /// The curve record of a run that stands in the window's coordinates,
    /// whatever moves the runs and the views around it, cut inside `box`,
    /// whose corners have `radii` and which moves with them.
    pub fn windowCurve(box: Rect, radii: geometry.Corners) Record {
        var record: Record = .curve(box, radii, .{});
        record.padding = window_flag;
        return record;
    }

    /// The `end_color` of a curve record, which no other quad has, and
    /// which fading keeps.
    pub const curve_mark: Color = .{ .r = 0x3c, .g = 0x3c, .b = 0x3c, .a = 0 };

    /// Whether the record is the one a run of a rounded clip starts with.
    pub fn isCurve(record: Record) bool {
        return record.kind == .quad and std.meta.eql(record.end_color, curve_mark);
    }

    /// The curve record of a run cut by edge `index` of its segment's
    /// `Scene.contours`, which lies in `box`: to what is inside the edge, or
    /// with `is_outside` to what is outside it. `stamp` tells one edge at
    /// that index from the next.
    pub fn contour(box: Rect, index: u32, stamp: u32, is_outside: bool) Record {
        var record: Record = .quad(.{ .rect = box });
        record.a = .{ @truncate(index), @truncate(index >> 16), @intFromBool(is_outside), 0 };
        record.b = .{ @truncate(stamp), @truncate(stamp >> 16), 0, 0 };
        record.padding = contour_flag;
        record.end_color = curve_mark;
        return record;
    }

    /// What tells the curve record of a contour from that of a rounded clip.
    const contour_flag = 1;

    /// Whether it is a record that `contour` made.
    pub fn isContour(record: Record) bool {
        return record.isCurve() and record.padding == contour_flag;
    }

    /// The `padding` of a curve record whose run stands in the window.
    const window_flag = 2;

    /// The `padding` of a curve record that cuts nothing.
    const filter_flag = 3;

    /// The record that starts the run of what a group draws whose filter
    /// reaches `reach` past what it reads, for an element with the border
    /// box `box`. It takes the place of a curve record, and what the run
    /// holds draws as far past the clip around it.
    pub fn filterRun(box: Rect, reach: f32) Record {
        const bits: u32 = @bitCast(reach);
        var record: Record = .quad(.{ .rect = box });
        record.a = .{ @truncate(bits), @truncate(bits >> 16), 0, 0 };
        record.padding = filter_flag;
        record.end_color = curve_mark;
        return record;
    }

    /// How far past the clip around it the run draws that the curve record
    /// starts, or null for a run that a curve cuts.
    fn filterReach(record: Record) ?f32 {
        if (record.padding != filter_flag) return null;
        return @bitCast(@as(u32, record.a[0]) | (@as(u32, record.a[1]) << 16));
    }

    /// Whether the run that the curve record starts stands in the window.
    fn isInWindow(record: Record) bool {
        return record.padding == window_flag;
    }

    /// The record that stands where entry `index` of the scene's `videos`
    /// draws its picture, which a renderer draws over `rect` from the
    /// player's picture. It is a quad with transparent colors, which draws
    /// nothing in a renderer that does not know it, as a context record
    /// is, and the index is in the red and green of its background, whose
    /// alpha is zero. `part` is the part of the video that shows in `rect`, its left,
    /// top, right and bottom, each from 0 at the video's start to 65535 at
    /// its end, and `radii` are the corners the picture is cut by, as an
    /// image's are. The record holds nothing of the picture, so a video
    /// that plays changes no record.
    pub fn video(index: u32, rect: Rect, part: [4]u16, radii: [4]u16) Record {
        return .{
            .rect = rect,
            .a = radii,
            .b = part,
            .color = .{ .r = @truncate(index), .g = @truncate(index >> 8), .b = 0, .a = 0 },
            .kind = .quad,
            .end_color = video_mark,
        };
    }

    /// The video record `record` cut by `box`, which holds its rectangle,
    /// in place of the rectangle. A side of `box` past the picture's edge
    /// has a bit in `padding`, left, top, right and bottom from the lowest,
    /// and in `b` how far past it is, in fixed point: the picture ends
    /// there, so its part needs no number. A distance that saturates is
    /// longer than any radius.
    pub fn videoCutBy(record: Record, box: Rect) Record {
        const rect = record.rect;
        const past = [4]f32{ rect.x - box.x, rect.y - box.y, box.x + box.w - rect.x - rect.w, box.y + box.h - rect.y - rect.h };
        var result = record;
        for (past, &result.b, 0..) |distance, *side, index| {
            const steps = fixed(distance);
            if (steps == 0) continue;
            side.* = steps;
            result.padding |= @as(u8, 1) << @intCast(index);
        }
        return result;
    }

    /// What a video record shows and what cuts it.
    pub const VideoCut = struct {
        /// The box whose corners the record's `a` rounds.
        box: Rect,
        /// The left, top, right and bottom of the part of the video in the
        /// record's rectangle, each as a fraction of the video.
        part: [4]f32,
        /// Whether `box` reaches past the record's rectangle.
        is_larger: bool,
    };

    /// The part and the box of a video record.
    pub fn videoCut(record: Record) VideoCut {
        var part: [4]f32 = undefined;
        var past: [4]f32 = @splat(0);
        for (record.b, &part, &past, 0..) |side, *share, *distance, index| {
            if (record.padding & (@as(u8, 1) << @intCast(index)) == 0) {
                share.* = @as(f32, @floatFromInt(side)) / 65535;
            } else {
                share.* = if (index < 2) 0 else 1;
                distance.* = @as(f32, @floatFromInt(side)) / fixed_steps;
            }
        }
        const rect = record.rect;
        return .{
            .box = .{ .x = rect.x - past[0], .y = rect.y - past[1], .w = rect.w + past[0] + past[2], .h = rect.h + past[1] + past[3] },
            .part = part,
            .is_larger = record.padding != 0,
        };
    }

    /// Whether an opaque picture of the video record `record` hides all of
    /// `under`, the record before it: a plain background that ends where the
    /// picture does. In a plane both fade over a pixel there, and the
    /// background would show around the picture.
    pub fn hides(record: Record, under: Record) bool {
        return under.kind == .quad and under.page == 0 and std.meta.eql(under.end_color, Color.transparent) and
            std.mem.allEqual(u16, &under.b, 0) and std.meta.eql(under.a, record.a) and
            std.meta.eql(under.rect, record.rect) and record.padding == 0 and record.end_color.a == 255;
    }

    /// The `end_color` of a video record, whose red, green and blue no
    /// other quad has. Its alpha is how opaque the video draws, which
    /// `faded` scales as it scales a color's.
    pub const video_mark: Color = .{ .r = 0x3f, .g = 0x3f, .b = 0x3f, .a = 255 };

    /// The entry of the scene's `videos` that the record draws, or null
    /// when it is no video record.
    pub fn videoIndex(record: Record) ?u32 {
        if (record.kind != .quad or record.end_color.r != video_mark.r or record.end_color.g != video_mark.g or record.end_color.b != video_mark.b) return null;
        return @as(u32, record.color.r) | (@as(u32, record.color.g) << 8);
    }

    /// How many videos a scene can show, which is how many indices a
    /// video record can hold.
    pub const max_videos = 1 << 16;

    /// A quad whose border draws each side in its style, as
    /// css-backgrounds-3 §border-style draws them, and whose background
    /// reaches under the border, as `background-clip: border-box` paints
    /// it, so that the gaps of a dashed border show it. `page` holds the
    /// styles, as `stylesOf` reads them. Solid on every side is a plain
    /// quad.
    pub fn styledQuad(options: Quad, styles: style.BorderStyles) Record {
        var record: Record = .quad(options);
        record.page = styleCode(styles);
        return record;
    }

    /// The bits of a styled quad's `padding` that mark the corners where the
    /// line between its two sides is antialiased and the two are drawn one
    /// after the other, top-left, top-right, bottom-right and bottom-left
    /// from the lowest. The four bits above them mark each such corner whose
    /// other side another record draws before this one.
    pub const corner_blend: u8 = 0x0f;
    pub const corner_after: u8 = 0xf0;

    /// The styles as the `page` of a quad: a side in each four bits from
    /// the lowest, top, right, bottom and left, each one more than its
    /// `style.BorderStyle`, so that no style is 0. Solid on every side is 0.
    pub fn styleCode(styles: style.BorderStyles) u16 {
        if (styles.isSolid()) return 0;
        var code: u16 = 0;
        inline for (.{ "top", "right", "bottom", "left" }, 0..) |name, side| {
            code |= (@as(u16, @backingInt(@field(styles, name))) + 1) << (4 * side);
        }
        return code;
    }

    /// The style of each side of a quad's border.
    pub fn stylesOf(record: Record) style.BorderStyles {
        if (record.kind != .quad or record.page == 0) return .solid;
        var styles: style.BorderStyles = .solid;
        inline for (.{ "top", "right", "bottom", "left" }, 0..) |name, side| {
            const nibble: u4 = @truncate(record.page >> (4 * side));
            @field(styles, name) = @fromBackingInt(nibble -| 1);
        }
        return styles;
    }

    /// One span of a gradient of any number of stops, its ramp between two
    /// stops, which `ramp` draws as a gradient record whose `padding` is
    /// not zero. A gradient of n stops is n - 1 spans over one
    /// rectangle, each drawing only where the gradient is between its two
    /// stops, so that every pixel takes the span it is in.
    pub const Ramp = struct {
        shape: Shape,
        /// Whether the gradient repeats, so that `t` is taken from 0 to 1
        /// again past each period.
        repeating: bool = false,
        /// Whether the span draws before its first stop and past its last,
        /// as the first and the last span of a gradient do.
        extends_before: bool = false,
        extends_after: bool = false,
        /// For a line, the top-left corner of the box it runs across, or,
        /// when it repeats, where its period starts. For a radial or a
        /// conic gradient, its center. From the rectangle's top-left
        /// corner, in logical pixels.
        origin: Point,
        /// For a line, the size of the box it runs across, whose center the
        /// line goes through and whose farthest corners along it take 0 and
        /// 1, as css-images-3 §linear-gradient-syntax draws one, or, when it
        /// repeats, the length of its period first. For a radial gradient,
        /// the radii of its ending shape across and down. For a conic
        /// gradient, the share of a turn that `t` goes from 0 to 1 over.
        /// Logical pixels.
        size: [2]f32,
        /// For a line, where it points, and for a conic gradient, where
        /// `t` is 0, in degrees clockwise from up. For a radial gradient,
        /// what comes off `t` before a repeating one takes it from 0 to 1
        /// again, from 0 to 1.
        angle: f32 = 0,
        /// Where along the gradient the two stops are. The span holds what
        /// is from the first up to the second, so a point on a stop shared
        /// by two spans takes the later, the color after a sharp change, as
        /// css-images-3 §coloring-gradient-line has it. A repeating span is
        /// within one period, from 0 to 1.
        range: [2]f32,
        from: Color,
        to: Color,
        /// The corner of the box the span paints in that cuts it, or null
        /// for a span whose own corners are its `radii`.
        cut: ?Cut = null,

        pub const Shape = enum(u2) { linear, radial, conic };

        /// One rounded corner of the box a span paints in, which cuts a
        /// span whose rectangle reaches into the corner's curve without
        /// sharing the box's corner, as css-backgrounds-3
        /// §corner-clipping clips a background to its box's curve and not
        /// each tile to its own. The span's own corners are then square.
        /// A tile that reaches into the curves of two corners is drawn as
        /// one span for each, which meet at `seams`.
        pub const Cut = struct {
            corner: Corner,
            /// The corner's radius, in logical pixels.
            radius: f32,
            /// How far the box's corner is past the same corner of the
            /// span's rectangle, across and then down, in logical pixels.
            reach: [2]f32,
            /// The sides of the span's rectangle where another span of the
            /// same tile goes on. A side that is a seam cuts hard at the
            /// pixel's center, the left and the top side keeping a center
            /// on them and the right and the bottom not, so that every
            /// pixel takes one of the two spans.
            seams: Sides = .{},

            pub const Corner = enum(u2) { top_left, top_right, bottom_right, bottom_left };

            pub const Sides = bitpack struct(u4) {
                left: bool = false,
                top: bool = false,
                right: bool = false,
                bottom: bool = false,
            };
        };

        /// Steps of a logical pixel in `origin` and `size`.
        pub const length_steps = 16;
        /// Steps of 1 in `range`.
        pub const range_steps = 4096;
        /// Steps of a turn in the period of a conic gradient.
        pub const turn_steps = 32768;
    };

    /// A record of one span of a gradient, in `rect` with `radii`. The
    /// fields hold it as `Ramp` says, with `b` the origin and the sizes in
    /// steps of `Ramp.length_steps`, the origin signed, `border_color` the
    /// range as two signed steps of `Ramp.range_steps`, and `padding` its
    /// shape and flags with the highest bit set.
    /// A span with a cut holds it in `a` in place of its radii, as
    /// `cut_flag` says.
    pub fn ramp(rect: Rect, radii: geometry.Corners, options: Ramp) Record {
        const steps: f32 = Ramp.length_steps;
        const size_steps: [2]f32 = if (options.shape == .conic) .{ options.size[0] * Ramp.turn_steps, 0 } else .{ options.size[0] * steps, options.size[1] * steps };
        const t0 = signedSteps(options.range[0] * Ramp.range_steps);
        const t1 = signedSteps(options.range[1] * Ramp.range_steps);
        const page: u16 = switch (options.shape) {
            .linear, .conic => angleOf(options.angle),
            .radial => @trunc(@mod(@round(options.angle * angle_steps), angle_steps)),
        };
        const a: [4]u16 = if (options.cut) |cut|
            .{ fixed(cut.radius), fixed(cut.reach[0]), fixed(cut.reach[1]), @as(u16, @backingInt(cut.corner)) | (@as(u16, @as(u4, @bitCast(cut.seams))) << 2) }
        else
            .{ fixed(radii.top_left), fixed(radii.top_right), fixed(radii.bottom_right), fixed(radii.bottom_left) };
        return .{
            .rect = rect,
            .a = a,
            .b = .{ signedSteps(options.origin.x * steps), signedSteps(options.origin.y * steps), unsignedSteps(size_steps[0]), unsignedSteps(size_steps[1]) },
            .color = options.from,
            .border_color = .{ .r = @truncate(t0), .g = @truncate(t0 >> 8), .b = @truncate(t1), .a = @truncate(t1 >> 8) },
            .kind = .gradient,
            .padding = ramp_flag | @as(u8, @backingInt(options.shape)) | (@as(u8, @intFromBool(options.repeating)) << 2) |
                (@as(u8, @intFromBool(options.extends_before)) << 3) | (@as(u8, @intFromBool(options.extends_after)) << 4) |
                (if (options.cut != null) cut_flag else 0),
            .page = page,
            .end_color = options.to,
        };
    }

    /// The ramp `record` of a conic gradient drawn stretched to a box of
    /// another shape, as css-backgrounds-3 §border-image-slice stretches a
    /// slice of a border image, by `stretch` more down than across: a
    /// point's angle is taken from its offset across times this, which is
    /// its angle in the gradient's own box. `b` keeps it where a conic ramp
    /// has no second size, as the smaller of it and its inverse in steps
    /// of `stretch_steps`, with `stretched_down` set when that is its
    /// inverse, which scales the offset down in place of across, and as 0
    /// when it is 1. Apart from `ramp`, which makes far more ramps of
    /// other shapes than conic ones.
    pub fn stretched(record: Record, stretch: f32) Record {
        var result = record;
        result.b[3] = if (stretch == 1)
            0
        else if (stretch < 1)
            @max(unsignedSteps(stretch * stretch_steps), 1)
        else
            stretched_down | @max(unsignedSteps(stretch_steps / stretch), 1);
        return result;
    }

    /// The stretch of a conic ramp, as `stretched` keeps it.
    pub fn stretchOf(record: Record) f32 {
        const steps = record.b[3];
        const kept = @as(f32, @floatFromInt(steps & ~stretched_down)) / stretch_steps;
        if (kept == 0) return 1;
        return if (steps & stretched_down != 0) 1 / kept else kept;
    }

    /// Steps of 1 in the smaller of a conic ramp's stretch and its inverse,
    /// and the bit that marks the inverse.
    pub const stretch_steps = 32767;
    pub const stretched_down: u16 = 0x8000;

    /// The bit of `padding` that marks a gradient record as a ramp.
    pub const ramp_flag: u8 = 0x80;

    /// The bit of a ramp's `padding` that marks it as cut by a corner of
    /// its box, as `Ramp.Cut` says. Its `a` then holds the corner's radius
    /// and its reach across and down, as fixed-point lengths, and last the
    /// corner in the lowest two bits and the seams in the four above them,
    /// left, top, right and bottom from the lowest.
    pub const cut_flag: u8 = 0x20;

    /// Whether the record is a ramp: a span of a gradient of many stops.
    pub fn isRamp(record: Record) bool {
        return record.kind == .gradient and record.padding & ramp_flag != 0;
    }

    /// The ramp a record of `ramp` holds, as nearly as its steps keep it.
    pub fn rampOf(record: Record) Ramp {
        const steps: f32 = Ramp.length_steps;
        const shape: Ramp.Shape = @fromBackingInt(@as(u2, @truncate(record.padding)));
        const t0: i16 = @bitCast(@as(u16, record.border_color.r) | (@as(u16, record.border_color.g) << 8));
        const t1: i16 = @bitCast(@as(u16, record.border_color.b) | (@as(u16, record.border_color.a) << 8));
        const x: i16 = @bitCast(record.b[0]);
        const y: i16 = @bitCast(record.b[1]);
        const page: f32 = @floatFromInt(record.page);
        return .{
            .shape = shape,
            .repeating = record.padding & (1 << 2) != 0,
            .extends_before = record.padding & (1 << 3) != 0,
            .extends_after = record.padding & (1 << 4) != 0,
            .origin = .{ .x = @as(f32, @floatFromInt(x)) / steps, .y = @as(f32, @floatFromInt(y)) / steps },
            .size = if (shape == .conic)
                .{ @as(f32, @floatFromInt(record.b[2])) / Ramp.turn_steps, 0 }
            else
                .{ @as(f32, @floatFromInt(record.b[2])) / steps, @as(f32, @floatFromInt(record.b[3])) / steps },
            .angle = if (shape == .radial) page / angle_steps else page * (360.0 / @as(f32, angle_steps)),
            .range = .{ @as(f32, @floatFromInt(t0)) / Ramp.range_steps, @as(f32, @floatFromInt(t1)) / Ramp.range_steps },
            .from = record.color,
            .to = record.end_color,
            .cut = if (record.padding & cut_flag != 0) .{
                .corner = @fromBackingInt(@as(u2, @truncate(record.a[3]))),
                .radius = lengthOf(record.a[0]),
                .reach = .{ lengthOf(record.a[1]), lengthOf(record.a[2]) },
                .seams = @bitCast(@as(u4, @truncate(record.a[3] >> 2))),
            } else null,
        };
    }

    fn signedSteps(value: f32) u16 {
        const clamped: i16 = @round(std.math.clamp(value, std.math.minInt(i16), std.math.maxInt(i16)));
        return @bitCast(clamped);
    }

    fn unsignedSteps(value: f32) u16 {
        return @round(std.math.clamp(value, 0, std.math.maxInt(u16)));
    }

    /// The record that opens, masks or closes effect group `index` of its
    /// segment, as `Scene.effects` lists the groups. It is a quad with transparent colors, as a context record
    /// is, and `group_mark` in `end_color`. An open record's rectangle
    /// holds everything the group draws, its effect's reach included.
    pub fn group(index: u32, box: Rect, part: GroupMark.Part) Record {
        return .{
            .rect = box,
            .a = .{ @truncate(index), @truncate(index >> 16), 0, 0 },
            .color = .transparent,
            .kind = .quad,
            .padding = @backingInt(part),
            .end_color = group_mark,
        };
    }

    /// The record that begins a layer of the mask of effect group `index`,
    /// whose records follow it up to the next such record or the close,
    /// and which meets the layers before it as `look` says.
    pub fn maskLayer(index: u32, box: Rect, look: MaskLook) Record {
        var record: Record = .group(index, box, .mask);
        record.a[2] = look.bits();
        return record;
    }

    /// The `end_color` of a group record, which no other quad has.
    pub const group_mark: Color = .{ .r = 0x3e, .g = 0x3e, .b = 0x3e, .a = 0 };

    /// What a mask record says of the layer of the mask after it, as
    /// css-masking-1 §the-mask-composite and §the-mask-mode make it. A
    /// group whose mask `is_folded` draws each layer on its own and folds
    /// its mask value into the mask that the layers before it made, by
    /// the layer's `composite`, the first layer's read as it is. Any other
    /// draws its one layer, whose alpha is the mask, as it is.
    pub const MaskLook = struct {
        composite: style.paint.Composite = .add,
        is_luminance: bool = false,
        is_folded: bool = false,

        /// The look in the 16 bits of a record's `a[2]`.
        fn bits(look: MaskLook) u16 {
            return @as(u16, @backingInt(look.composite)) | (@as(u16, @intFromBool(look.is_luminance)) << 2) | (@as(u16, @intFromBool(look.is_folded)) << 3);
        }

        fn ofBits(value: u16) MaskLook {
            return .{ .composite = @fromBackingInt(@as(u2, @truncate(value))), .is_luminance = value & 4 != 0, .is_folded = value & 8 != 0 };
        }
    };

    /// What a group record says: the group, as an index into its
    /// segment's groups, which of its records it is, and for a mask
    /// record, the look of the layer it begins.
    pub const GroupMark = struct {
        index: u32,
        part: Part,
        mask: MaskLook = .{},

        pub const Part = enum(u8) {
            /// What follows, up to the group's mask or its close, draws
            /// into the group's texture.
            open,
            /// What follows, up to the next mask record or the close,
            /// draws a layer of the group's mask, which multiplies the
            /// texture, as `MaskLook` says.
            mask,
            /// The group ends, and its texture is composited.
            close,
        };
    };

    /// The group a record opens, masks or closes, or null when it is no
    /// group record.
    pub fn groupOf(record: Record) ?GroupMark {
        if (record.kind != .quad or !std.meta.eql(record.end_color, group_mark)) return null;
        return .{ .index = @as(u32, record.a[0]) | (@as(u32, record.a[1]) << 16), .part = @fromBackingInt(record.padding), .mask = .ofBits(record.a[2]) };
    }
};

comptime {
    std.safety.assert(@sizeOf(Record) == 48);
    std.safety.assert(@offsetOf(Record, "a") == 16);
    std.safety.assert(@offsetOf(Record, "color") == 32);
    std.safety.assert(@offsetOf(Record, "kind") == 40);
    std.safety.assert(@offsetOf(Record, "page") == 42);
    std.safety.assert(@offsetOf(Record, "end_color") == 44);
}

/// The radii `radii`, top-left, top-right, bottom-right and bottom-left, of
/// a box `w` wide and `h` high, each scaled by the factor css-backgrounds-3
/// §corner-overlap gives where the radii at the two ends of a side add up
/// to more than the side: the least of each side over that sum, so that no
/// two curves along a side overlap. A corner here has one radius, which
/// counts along both of its sides. Both renderers scale a record's radii
/// so, and paint follows the curves they draw.
pub fn fitRadii(radii: [4]f32, w: f32, h: f32) [4]f32 {
    const r: Radii = radii;
    const sums = sidesOf(r);
    const lengths = lengthsOf(w, h);
    if (@reduce(.And, sums <= lengths)) return radii;
    const ones: Radii = @splat(1);
    const factor = @reduce(.Min, @select(f32, sums > lengths, lengths / sums, ones));
    return r * @as(Radii, @splat(factor));
}

/// Whether `fitRadii` leaves the radii `radii` of a box `w` wide and `h`
/// high as they are.
pub fn isFitted(radii: [4]f32, w: f32, h: f32) bool {
    return @reduce(.And, sidesOf(radii) <= lengthsOf(w, h));
}

/// `fitRadii` for the corners of a box of `size`.
pub fn fitCorners(corners: geometry.Corners, size: Size) geometry.Corners {
    const fitted = fitRadii(.{ corners.top_left, corners.top_right, corners.bottom_right, corners.bottom_left }, size.w, size.h);
    return .{ .top_left = fitted[0], .top_right = fitted[1], .bottom_right = fitted[2], .bottom_left = fitted[3] };
}

/// Four radii in the order of `fitRadii`, or four lengths that go with
/// them, one to a lane.
const Radii = @Vector(4, f32);

/// The lengths of the top, the right, the bottom and the left side of a box
/// `w` wide and `h` high, none less than zero.
fn lengthsOf(w: f32, h: f32) Radii {
    return @max(Radii{ w, h, w, h }, @as(Radii, @splat(0)));
}

/// The sum of the radii at the two ends of each side of a box, the top, the
/// right, the bottom and the left, whose corners are `r`.
fn sidesOf(r: Radii) Radii {
    return r + @shuffle(f32, r, undefined, @Vector(4, i32){ 1, 2, 3, 0 });
}

/// Where one segment is drawn in a frame.
pub const Placement = extern struct {
    /// Added to every record's rectangle, giving window coordinates.
    offset: Point = .{},
    /// Nothing is drawn outside this rectangle, in window coordinates.
    clip: Rect,
    /// Multiplies the alpha of every record.
    opacity: f32 = 1,
};

/// What `compose` does past placing segments and their runs. A frame that
/// does neither pays one test of this byte.
pub const Extras = bitpack struct(u8) {
    /// A scrollbar shows, which `setBars` says.
    bars: bool = false,
    /// A paint wrote a run of a clip whose element rounds its corners. It
    /// stays set once a paint did, as `Scene.has_scroller` does.
    curves: bool = false,
    /// A paint put an effect group into a plane, or a view, which may hold
    /// one. `PlaneGroups.spread` looks for groups there. It stays set too.
    plane_groups: bool = false,
    /// A view draws elsewhere than it did, in a scene with an effect group
    /// around views, which `view_groups.hold` then has hold what they draw.
    view_groups: bool = false,
    /// Text or a picture shows selected, which `Highlight.splice` puts
    /// among the items.
    highlight: bool = false,
    /// `PlaneGroups.spread` copied a group for this frame, by a stamp of what
    /// the group draws. A look that rewrites a record in it makes the copy old.
    group_copies: bool = false,
    /// A paint put a plane in an element that has a perspective and scrolls.
    /// `scrolled_perspective.follow` looks for those that a scroll moved. It
    /// stays set too.
    perspectives: bool = false,
    reserved: u1 = 0,

    /// Whether what looks alone rewrote shows only once `compose` ran.
    pub fn composesLooks(extras: Extras) bool {
        return extras.highlight or extras.group_copies or extras.view_groups;
    }
};

/// The curve of a rounded clip, as `compose` hands it to a renderer: what
/// the clip's curve record says, placed in the window. Nothing in a
/// placement that a curve cuts draws outside it, nor outside the curve
/// around it.
pub const Curve = struct {
    /// The element's border box, in window coordinates.
    rect: Rect,
    /// The radii and the border widths, as the curve record keeps them:
    /// what the border of a quad with these surrounds is what the clip
    /// lets through.
    radii: [4]u16,
    widths: [4]u16,
    /// The curve of the rounded clip around this one, as an index into
    /// `Scene.curves`, or `none`.
    parent: u32,
    /// The segment whose `Scene.contours` hold the edge that cuts here in
    /// place of a padding edge, or `none`, and the edge's index there. It
    /// lies in `rect`.
    traced: u32 = none,
    edge: u32 = 0,
    /// Tells one edge at that index from the next.
    stamp: u32 = 0,
    /// Whether the edge lets through what is outside it. Not a `bool`, so
    /// that a renderer can hash the bytes of a curve.
    is_outside: u32 = 0,

    pub const none = std.math.maxInt(u32);

    /// The curve that `record`, which `Record.contour` made for segment
    /// `segment`, says, placed at `offset`, inside curve `parent`.
    pub fn ofContour(segment: u32, record: Record, offset: Point, parent: u32) Curve {
        return .{
            .rect = .{ .x = offset.x + record.rect.x, .y = offset.y + record.rect.y, .w = record.rect.w, .h = record.rect.h },
            .radii = @splat(0),
            .widths = @splat(0),
            .parent = parent,
            .traced = segment,
            .edge = @as(u32, record.a[0]) | (@as(u32, record.a[1]) << 16),
            .stamp = @as(u32, record.b[0]) | (@as(u32, record.b[1]) << 16),
            .is_outside = record.a[2],
        };
    }

    /// The quad whose border surrounds what the curve lets through, with
    /// transparent colors, in window coordinates.
    pub fn quad(shape: Curve) Record {
        return .{ .rect = shape.rect, .a = shape.radii, .b = shape.widths, .color = .transparent, .kind = .quad };
    }

    /// The curve of the padding edge that the curve lets through, in window
    /// coordinates.
    pub fn padding(shape: Curve) PaddingCurve {
        var radii: [4]f32 = undefined;
        var widths: [4]f32 = undefined;
        for (&radii, &widths, shape.radii, shape.widths) |*radius, *width, a, b| {
            radius.* = @as(f32, @floatFromInt(a)) / Record.fixed_steps;
            width.* = @as(f32, @floatFromInt(b)) / Record.fixed_steps;
        }
        return .init(shape.rect, radii, widths);
    }
};

/// A run of one segment's records, drawn with one placement.
pub const DrawItem = struct {
    segment: u32,
    /// The first record of the run, and how many records it has.
    first: u32,
    len: u32,
    placement: u32,
};

/// Texels the core added to an atlas, for the renderer to copy into its
/// texture.
pub const AtlasUpload = struct {
    format: AtlasFormat,
    page: u16,
    rect: AtlasRect,
    /// Where the texels start in `Scene.upload_bytes`, row by row: one byte a
    /// texel for `a8`, four for `rgba8`.
    start: u32,
};

/// Grows `records` so that it can hold at least `additional_count` more,
/// as std's `ensureUnusedCapacity` does, which it is but for the inlining:
/// paint asks for room for every text, and LLVM makes std's a call there
/// once anything else in the program calls it too.
pub inline fn ensureUnusedRecords(records: *std.ArrayList(Record), gpa: Allocator, additional_count: usize) Allocator.Error!void {
    if (records.capacity - records.items.len >= additional_count) return;
    return records.ensureUnusedCapacity(gpa, additional_count);
}

/// What one view painted, in its own coordinates.
///
/// What a scroll container or a box that clips holds is a run of the same
/// segment, which draws with a placement of its own. A scroll then moves
/// that one placement, and every record stays where its view painted it,
/// so that a look still finds its element's record in its view's segment.
pub const Segment = struct {
    /// Changes whenever `records` changes, so that a renderer can keep a
    /// copy on the GPU and upload again only when it differs.
    generation: u32 = 0,
    records: std.ArrayList(Record) = .empty,
    /// The segments of the views this one mounts, in paint order. A renderer
    /// does not read them: `compose` turns them into placements and items.
    children: std.ArrayList(Child) = .empty,
    /// The runs that clip, in paint order, an outer one before the runs
    /// inside it. A renderer does not read them either.
    clips: std.ArrayList(Clip) = .empty,
    /// A rectangle that holds everything the segment draws and every
    /// element of its view that input can reach, in the segment's
    /// coordinates. It holds the glyphs that reach past the line boxes of
    /// their texts only where the window keeps damage, as `holdInk` says.
    bounds: Rect = .{},
    /// What its last paint kept for a scroll when it followed its view's
    /// stacking contexts, and nothing otherwise.
    stacking: Stacking = .{},
    /// The elements with a look whose effect paints their quad in other
    /// boxes than `appendDecorated` does, in the order of their records,
    /// which `repaint` reads to paint them again as their first paint did.
    effect_looks: std.ArrayList(EffectLook) = .empty,
    /// For a plane segment, the segment of the view whose planes it holds,
    /// and otherwise `Plane.none`. It never changes.
    planes_of: u32 = Plane.none,

    /// Empties the segment for a paint, as `paintStacked` writes one: its
    /// records, children, runs and what its stacking keeps, each list
    /// keeping its capacity, and moves its generation on.
    fn clearRetainingCapacity(segment: *Segment) void {
        segment.records.clearRetainingCapacity();
        segment.children.clearRetainingCapacity();
        segment.clips.clearRetainingCapacity();
        segment.effect_looks.clearRetainingCapacity();
        segment.stacking.sources.clearRetainingCapacity();
        if (segment.stacking.stickies) |stickies| stickies.clearRetainingCapacity();
        segment.generation +%= 1;
    }

    /// A segment that draws inside another one.
    pub const Child = struct {
        segment: u32,
        /// How many of the parent's records draw before the child. The rest
        /// draw over it.
        before: u32,
        /// Where the child's origin is, in the parent's coordinates.
        origin: Point,
        /// Multiplies the alpha of everything the child draws: the opacity
        /// of the elements around its slot in the parent's view, up to the
        /// innermost group.
        opacity: f32 = 1,
    };

    /// A run of the segment's records, with the children painted among
    /// them, that draws moved by `origin` and cut by `rect`. Runs nest as
    /// elements do in a tape: `end_clip` is one past the last run inside
    /// this one, as `end` is one past the last descendant there.
    pub const Clip = struct {
        /// The run's records, from `first` up to `end`.
        first: u32,
        end: u32,
        /// The children painted in the run, from `first_child` up to
        /// `end_child`.
        first_child: u32,
        end_child: u32,
        end_clip: u32,
        /// Added to the place of the run's records and children: the scroll
        /// offset of its element, negated.
        origin: Point,
        /// Nothing in the run draws outside this, in the segment's
        /// coordinates as they are before `origin` moves anything.
        rect: Rect,
    };
};

/// A run that draws above every view: the run of an anchored element, which
/// `position.plan` paints into its view's segment last and with an empty
/// cut, so that `compose` draws nothing of it where its view stands.
/// `composeTop` draws it after everything else.
pub const Top = struct {
    segment: u32,
    /// The run, as an index into the segment's `clips`.
    run: u32,
    /// Where the segment's origin is, in window coordinates.
    offset: Point,
};

/// What a segment that `position.plan` ordered keeps so that a scroll moves
/// its runs with no paint. Its runs do not stand in the order of its view's
/// clips, and a clip may have more than one: its own, and a copy around each
/// element painted away from its place inside the clip. Each sticky element
/// has a run that moves what it holds by the element's offset.
pub const Stacking = struct {
    /// For each run, by its index, the clip it is or copies, as an index
    /// into its view's `Tape.clips`, or `position.none` for a sticky
    /// element's run. Empty for a segment painted in declaration order.
    sources: std.ArrayList(u32) = .empty,
    /// The sticky elements' runs, behind a pointer, so that a segment is
    /// 128 bytes: at 104, `compose` loses a register to the stride. A plane
    /// segment keeps those inside its planes too, for what they reach.
    stickies: ?*std.ArrayList(StickyRun) = null,

    /// The run of a sticky element, and what a scroll needs to move it.
    pub const StickyRun = struct {
        /// The run, as an index into the segment's `clips`.
        run: u32,
        /// The clip whose scroll moves it, as an index into its view's
        /// `Tape.clips`, or `position.none`.
        clip: u32,
        /// The first record that it moves, as an index into the records of
        /// the segment that keeps it.
        first: u32,
        sticky: position.Sticky,
        /// The scrollport as paint found it.
        port: Rect,
        scale: f32,
        /// How far the run may move the 3D contexts that it holds, as
        /// `noteStuckContexts` found it.
        reach: [2]Point = @splat(.{}),

        /// Where the scroll of its clip, which is at `placed`, puts it. The
        /// runs before it, `around`, are where they are now, and the origin of
        /// each sticky element around it is in `runs`.
        fn originAt(sticky: *const StickyRun, placed: Point, around: []const StickyRun, runs: []const Segment.Clip) Point {
            if (sticky.sticky.outer != position.none) return sticky.originInside(placed, around, runs);
            return sticky.sticky.offset(sticky.port, placed, sticky.scale);
        }

        /// `originAt` of an element with a sticky one around it. Out of line, as
        /// few have one.
        noinline fn originInside(sticky: *const StickyRun, placed: Point, around: []const StickyRun, runs: []const Segment.Clip) Point {
            var scroll = placed;
            // What moves the element inside its containing block.
            var moved: Point = .{};
            var is_inside = true;
            var outer = sticky.sticky.outer;
            var i = around.len;
            while (outer != position.none and i > 0) {
                i -= 1;
                if (around[i].sticky.node != outer) continue;
                if (outer == sticky.sticky.block_outer) is_inside = false;
                const origin = runs[around[i].run].origin;
                scroll = .{ .x = scroll.x - origin.x, .y = scroll.y - origin.y };
                if (is_inside) moved = .{ .x = moved.x + origin.x, .y = moved.y + origin.y };
                outer = around[i].sticky.outer;
            }
            return sticky.sticky.movedBy(moved).offset(sticky.port, scroll, sticky.scale);
        }

        /// How far the run may move what it holds, up and to the left and down
        /// and to the right. Null where a scroll container of its view moves
        /// it, which cuts it too.
        fn extremes(stuck: *const StickyRun, tape: *const Tape) ?[2]Point {
            const sticky = &stuck.sticky;
            const ends: [2]Point = if (sticky.follow) |follow|
                follow.extremes(tape)
            else if (stuck.clip == position.none)
                @splat(position.movedAround(tape, sticky.node, stuck.scale))
            else
                return null;
            return .{
                .{ .x = @min(ends[0].x, 0), .y = @min(ends[0].y, 0) },
                .{ .x = @max(ends[1].x, 0), .y = @max(ends[1].y, 0) },
            };
        }
    };

    pub fn deinit(stacking: *Stacking, gpa: Allocator) void {
        stacking.sources.deinit(gpa);
        if (stacking.stickies) |stickies| {
            stickies.deinit(gpa);
            gpa.destroy(stickies);
        }
        stacking.* = undefined;
    }

    /// The sticky elements' runs that the last paint kept.
    pub fn stickyRuns(stacking: *const Stacking) []const StickyRun {
        const stickies = stacking.stickies orelse return &.{};
        return stickies.items;
    }
};

/// The segment of a window's root view, which the window makes first. Its
/// view is mounted in no other and hands nothing on.
pub const root_segment = 0;

/// What one view hands to the view around it: the positioned elements and
/// stacking contexts of its root's stacking context, when its root makes
/// none of its own, and every `fixed` element, each painted into a segment
/// of its own that the view around it places among its own elements in
/// the order of CSS 2.2 Appendix E, as a stacking context orders the
/// positioned elements of every element inside it that makes none.
pub const Lifted = struct {
    /// What the view hands, in the order of its tape's `position.Scratch`
    /// `lifts`.
    hands: std.ArrayList(Hand) = .empty,
    /// The segments that the view paints what it hands into, made the first
    /// time a paint needs one and kept for the next.
    segments: std.ArrayList(u32) = .empty,
    /// Where the record of each element with a look that a hand holds is,
    /// in the order of the tape's targets, as `Spatial.looks` keeps it for
    /// a plane.
    looks: std.ArrayList(LiftedLook) = .empty,

    pub fn deinit(lifted: *Lifted, gpa: Allocator) void {
        lifted.hands.deinit(gpa);
        lifted.segments.deinit(gpa);
        lifted.looks.deinit(gpa);
        lifted.* = undefined;
    }
};

/// One thing a view hands to the view around it.
pub const Hand = struct {
    /// The segment that holds what it paints.
    segment: u32,
    /// Its level, its `z-index` or 0.
    z: i32,
    /// Where `segment`'s origin is, in the coordinates of the view that
    /// hands it.
    origin: Point,
    /// Whether it is `fixed`, which only the root places, against the
    /// window, and along which axes it keeps its static position.
    is_fixed: bool = false,
    is_static: [2]bool = .{ false, false },
};

/// The record of an element with a look inside what a view hands.
pub const LiftedLook = struct {
    /// The element's target, as an index into its tape's `targets`.
    target: u32,
    segment: u32,
    record: u32,
};

/// What damage keeps of one segment: where the last `compose` placed it,
/// what of the window it covered then, and what it was drawn with.
/// `Scene.drawn` holds one for each segment, beside `segments` and not in
/// them, so that `compose` reads no more of a segment for damage.
pub const Drawn = struct {
    /// Where `compose` placed the segment: what it added to every record,
    /// what it cut the segment by, and what it faded it by.
    placement: Placement = .{ .clip = .{} },
    /// What of the window the segment covered when damage last looked at
    /// it, and the segment's `generation` then. A paint moves the
    /// generation on, so a segment whose generation is still this one was
    /// not painted since.
    covered: Rect = .{},
    generation: u32 = 0,
    /// How many paints of the segment ended since `compose` last placed it.
    /// Each moved its generation on by one, as each rewrite of a look does.
    paints: u32 = 0,
    state: State = .composed,
    /// Whether `Scene.drawn_children` holds the views the segment was drawn
    /// with, which it does where the paints since then may have put them in
    /// another order.
    has_order: bool = false,
    /// How often the body of the segment's view had run at its last paint,
    /// modulo 2^16, for a view that mounts others.
    renders: u16 = 0,
    /// The records and clips the segment was drawn with, which a paint
    /// leaves here for `compose` to compare with what it wrote. Swapped with
    /// the segment's own lists and never copied, so each keeps its capacity.
    records: std.ArrayList(Record) = .empty,
    clips: std.ArrayList(Segment.Clip) = .empty,
    /// Where each run of the segment was moved to when `compose` last
    /// placed it, by the run's index, so that it finds a run that a scroll
    /// moved since. A paint gives it the room.
    origins: std.ArrayList(Point) = .empty,

    /// Leaves the records and clips of `segment` here before a paint writes new
    /// ones. A segment painted again before a compose, or after a paint that
    /// failed, keeps what it set aside the first time, which is what was drawn.
    pub fn setAside(drawn: *Drawn, segment: *Segment) void {
        if (drawn.state == .painted) return;
        std.mem.swap(std.ArrayList(Record), &segment.records, &drawn.records);
        std.mem.swap(std.ArrayList(Segment.Clip), &segment.clips, &drawn.clips);
        drawn.state = .painted;
        drawn.has_order = false;
    }

    pub const State = enum(u8) {
        /// `compose` placed it.
        composed,
        /// It was painted since `compose` or a plane last showed it.
        painted,
        /// Planes draw it, where `compose` places nothing: a view in a plane
        /// of another, whose `covered` is then all that the plane's context
        /// covers, or what the planes of a view hold.
        held,
    };

    comptime {
        // A size that is a power of two saves `compose` and each look a step
        // where they index by the segment. A debug build's lists are larger.
        if (@sizeOf(usize) == 8 and @sizeOf(std.safety.Lock) == 0) std.safety.assert(@sizeOf(Drawn) == 128);
    }
};

/// A rectangle of whole device pixels, from the window's top-left corner.
pub const PixelRect = struct {
    x: u32 = 0,
    y: u32 = 0,
    w: u32 = 0,
    h: u32 = 0,

    /// The device pixels that `rect` reaches into, in logical pixels at
    /// `scale`, inside a window `size` device pixels large. An edge between
    /// two pixels moves out to the next boundary, so the result holds every
    /// pixel the rectangle covers in part.
    pub fn of(rect: Rect, scale: f32, size: [2]u32) PixelRect {
        const width: f32 = @floatFromInt(size[0]);
        const height: f32 = @floatFromInt(size[1]);
        const left = std.math.clamp(@floor(rect.x * scale), 0, width);
        const top = std.math.clamp(@floor(rect.y * scale), 0, height);
        const right = std.math.clamp(@ceil((rect.x + rect.w) * scale), 0, width);
        const bottom = std.math.clamp(@ceil((rect.y + rect.h) * scale), 0, height);
        // Written so that a NaN, which compares false, reaches no pixel.
        if (!(right > left and bottom > top)) return .{};
        return .{ .x = @trunc(left), .y = @trunc(top), .w = @trunc(right - left), .h = @trunc(bottom - top) };
    }

    pub fn isEmpty(rect: PixelRect) bool {
        return rect.w == 0 or rect.h == 0;
    }

    /// The smallest rectangle that holds both.
    pub fn join(a: PixelRect, b: PixelRect) PixelRect {
        const x = @min(a.x, b.x);
        const y = @min(a.y, b.y);
        return .{ .x = x, .y = y, .w = @max(a.x + a.w, b.x + b.w) - x, .h = @max(a.y + a.h, b.y + b.h) - y };
    }

    /// The pixels both hold, which is empty when they share none.
    pub fn intersect(a: PixelRect, b: PixelRect) PixelRect {
        const x = @max(a.x, b.x);
        const y = @max(a.y, b.y);
        const right = @min(a.x + a.w, b.x + b.w);
        const bottom = @min(a.y + a.h, b.y + b.h);
        if (right <= x or bottom <= y) return .{};
        return .{ .x = x, .y = y, .w = right - x, .h = bottom - y };
    }

    /// Whether some pixel is in both.
    pub fn overlaps(a: PixelRect, b: PixelRect) bool {
        return a.x < b.x + b.w and b.x < a.x + a.w and a.y < b.y + b.h and b.y < a.y + a.h;
    }

    /// Whether every pixel of `b` is in `a`.
    pub fn contains(a: PixelRect, b: PixelRect) bool {
        return b.x >= a.x and b.y >= a.y and b.x + b.w <= a.x + a.w and b.y + b.h <= a.y + a.h;
    }

    /// How many pixels it holds.
    pub fn pixels(rect: PixelRect) u64 {
        return @as(u64, rect.w) * rect.h;
    }
};

/// The device pixels that changed, as at most `capacity` rectangles that
/// share no pixel. A fixed buffer and a length, so that it never allocates.
pub const Damage = struct {
    rects_buffer: [capacity]PixelRect = undefined,
    rects_len: u8 = 0,
    /// Whether an `add` found nothing to add, since whoever set it to false.
    passed_over: bool = false,

    /// The most rectangles it keeps. A renderer draws the scene once for
    /// each, and a compositor composites each.
    pub const capacity = 8;

    pub fn rects(damage: *const Damage) []const PixelRect {
        return damage.rects_buffer[0..damage.rects_len];
    }

    pub fn isEmpty(damage: *const Damage) bool {
        return damage.rects_len == 0;
    }

    pub fn clear(damage: *Damage) void {
        damage.rects_len = 0;
    }

    /// Whether one rectangle of the damage holds every pixel of `rect`.
    pub fn holds(damage: *const Damage, rect: PixelRect) bool {
        if (rect.isEmpty()) return true;
        for (damage.rects()) |held| {
            if (held.contains(rect)) return true;
        }
        return false;
    }

    /// The smallest rectangle that holds every changed pixel.
    pub fn bounds(damage: *const Damage) PixelRect {
        var result: PixelRect = .{};
        for (damage.rects()) |rect| result = if (result.isEmpty()) rect else result.join(rect);
        return result;
    }

    /// Adds the pixels of `rect`. A rectangle merges into the smallest one
    /// that holds both with every rectangle it shares a pixel with, and
    /// with one that it fills a rectangle with exactly. When that leaves
    /// more than `capacity`, the nearest two merge, which are the two whose
    /// merged rectangle holds the fewest pixels that neither held.
    pub fn add(damage: *Damage, rect: PixelRect) void {
        if (damage.holds(rect)) {
            damage.passed_over = true;
            return;
        }
        var next = rect;
        while (true) {
            next = damage.absorb(next);
            if (damage.rects_len < capacity) break;
            // Full. Merge `next` into its nearest, or else the nearest two
            // of the rest, and look again for what the merge now touches.
            var best: usize = damage.rects_len;
            var best_other: usize = damage.rects_len;
            var best_waste: u64 = std.math.maxInt(u64);
            for (damage.rects(), 0..) |a, i| {
                const waste = a.join(next).pixels() - a.pixels() - next.pixels();
                if (waste < best_waste) {
                    best = i;
                    best_other = damage.rects_len;
                    best_waste = waste;
                }
                for (damage.rects()[i + 1 ..], i + 1..) |b, j| {
                    const pair_waste = a.join(b).pixels() - a.pixels() - b.pixels();
                    if (pair_waste < best_waste) {
                        best = i;
                        best_other = j;
                        best_waste = pair_waste;
                    }
                }
            }
            if (best_other == damage.rects_len) {
                next = next.join(damage.rects_buffer[best]);
                damage.remove(best);
            } else {
                const merged = damage.rects_buffer[best].join(damage.rects_buffer[best_other]);
                damage.remove(best_other);
                damage.remove(best);
                // Two fewer, so this adds with room to spare.
                damage.add(merged);
            }
        }
        damage.rects_buffer[damage.rects_len] = next;
        damage.rects_len += 1;
    }

    /// Adds every rectangle of `other`.
    pub fn addAll(damage: *Damage, other: *const Damage) void {
        for (other.rects()) |rect| damage.add(rect);
    }

    /// Takes every rectangle that `rect` should merge with out of the list,
    /// and returns `rect` merged with them.
    fn absorb(damage: *Damage, rect: PixelRect) PixelRect {
        var merged = rect;
        var i: usize = 0;
        while (i < damage.rects_len) {
            const other = damage.rects_buffer[i];
            const joined = merged.join(other);
            if (merged.overlaps(other) or joined.pixels() == merged.pixels() + other.pixels()) {
                merged = joined;
                damage.remove(i);
                // The larger rectangle may now reach one passed over.
                i = 0;
            } else {
                i += 1;
            }
        }
        return merged;
    }

    fn remove(damage: *Damage, index: usize) void {
        damage.rects_len -= 1;
        damage.rects_buffer[index] = damage.rects_buffer[damage.rects_len];
    }
};

/// The effect groups of one segment, by the index their records name.
/// `Scene.effects` holds one for each segment that ever had a group. A
/// paint of the segment that walks its decors writes them again.
pub const Effects = struct {
    groups: std.ArrayList(Group) = .empty,

    pub fn deinit(effects: *Effects, gpa: Allocator) void {
        effects.groups.deinit(gpa);
        effects.* = undefined;
    }
};

/// What one effect group does to what it draws: what its element declares
/// of `style/paint.zig`, past the records between its open and its close.
/// A renderer draws those records into a texture, filters the texture,
/// cuts it to the clip path, multiplies it by the mask, and composites it
/// with the blend mode, after it drew the backdrop filter's picture of what
/// is behind the element. Filter-effects-1 §FilterProperty, css-masking-1
/// §the-clip-path and §the-mask-image, and compositing-1
/// §mix-blend-mode give the order.
pub const Group = struct {
    /// The element that opened it, as an index into the nodes of the tape
    /// that its segment draws, or null for one that no element opened.
    node: ?u32 = null,
    /// The element's border box and its corners, in the segment's
    /// coordinates: what a backdrop filter reads and is cut to.
    box: Rect,
    radii: geometry.Corners,
    filter: []const style.Filter = &.{},
    backdrop_filter: []const style.Filter = &.{},
    /// What cuts the backdrop filter in place of `radii`, for a group in a
    /// plane that turns or stretches its box.
    backdrop_path: ?*const Figure = null,
    /// Where the clip path cuts what the group draws, in the segment's
    /// coordinates.
    clip_path: ?Figure = null,
    blend: style.Blend = .normal,
    /// How the group shows its texture when it is a picture, as `Picture`
    /// says, or null for a group that composites its texture where its
    /// records drew it. Whoever made the group keeps what it points at, and
    /// moves the picture by writing to it, which changes no record.
    picture: ?*const Picture = null,
    /// What multiplies all that it composites: the opacity of its element,
    /// and of those around it up to the next group.
    alpha: f32 = 1,
    /// What multiplies the picture of its backdrop filter besides: the
    /// opacity of the plane that a part of the group lies in.
    backdrop_alpha: f32 = 1,
    /// Whether the records of a mask follow those of its element.
    has_mask: bool = false,
    /// Whether it is a blurred shadow, whose records are the whole shape
    /// before the blur: a renderer with no room for its texture leaves it out.
    is_shadow: bool = false,
    /// How far its filter reaches past what it reads, for a group whose
    /// records are in a run that `filter_reach.open` opened, and a rectangle
    /// that holds all it reads, what it draws and reads again too.
    reach: f32 = 0,
    source: Rect = .{},
    /// What the group draws but for its 3D contexts, whose boxes the sort
    /// adds to the rectangle of its open record, or null for a group that
    /// can hold none, such as one of an element's layers.
    bounds: ?Rect = null,
    /// What the group draws before its effects, but for the views inside it,
    /// and what its clip path or its mask cuts that to.
    own: Rect = .{},
    limit: ?Rect = null,
    /// The record that opens it.
    opened: u32 = 0,
    /// The views inside it, as children of its segment from `first_child` up
    /// to `end_child`.
    first_child: u32 = 0,
    end_child: u32 = 0,

    /// Whether its clip path or its mask leaves nothing outside `bounds`,
    /// wherever a context inside it draws.
    pub fn isBounded(group: *const Group) bool {
        return group.clip_path != null or group.has_mask;
    }

    /// Whether the picture of its backdrop filter goes into its texture,
    /// under what its records draw, since another effect of the group draws
    /// the two as one. Any other picture draws over what is behind it before
    /// the texture does, cut by the clip path as the texture is, so that a
    /// change of the records alone filters nothing again.
    pub fn holdsBackdrop(group: *const Group) bool {
        return group.backdrop_filter.len != 0 and (group.filter.len != 0 or group.has_mask or group.blend != .normal);
    }
};

/// How an effect group shows its texture as a picture: a view transition's
/// `::view-transition-old()` or `::view-transition-new()`, which
/// css-view-transitions-1 §3.2 makes a replaced element whose image is
/// what its element painted. A renderer draws the group's records into its
/// texture where they stand, and keeps the texture while they stand, as it
/// does for every group. It then composites what the texture holds of
/// `from` stretched onto `to`, where any other group composites its texture
/// in place.
pub const Picture = struct {
    /// What the texture holds: where the group's records drew, in window
    /// coordinates.
    from: Rect,
    /// Where the picture shows now, in window coordinates.
    to: Rect,
    /// Multiplies the texture.
    opacity: f32 = 1,
    blend: Blend = .over,

    pub const Blend = enum(u8) {
        /// Source over what is under it.
        over,
        /// `plus-lighter` of compositing-2: the picture's premultiplied
        /// color and alpha added to what is under it, which mixes the two
        /// pictures of a pair by their opacities with nothing lost.
        add,
    };

    /// The point of the texture that shows at `point`, both in device
    /// pixels at `scale`.
    pub fn sourceOf(shown: Picture, point: [2]f32, scale: f32) [2]f32 {
        return .{
            (shown.from.x + (point[0] / scale - shown.to.x) * shown.from.w / shown.to.w) * scale,
            (shown.from.y + (point[1] / scale - shown.to.y) * shown.from.h / shown.to.h) * scale,
        };
    }
};

/// What a scene puts among the items that `compose` made of its segments.
pub const Inserted = struct {
    /// What stands there for each 3D context that holds an effect group.
    plane_groups: PlaneGroups = .empty,
    /// What shows a person's selection, made with the first one. The scene
    /// frees it.
    highlight: ?*Highlight = null,
};

/// The scrollbars a window shows, as `scrollbar.place` hands them over: their
/// records, in a segment of the scene's own, and the run of a view's
/// segment that each is drawn right after, cut as that run is cut, so that
/// a bar draws over what its container holds and under what its view paints
/// after the container. A renderer reads the segment as any other, and
/// `compose` places it.
pub const Bars = struct {
    /// The segment of the bars' records, or `none` before the first bar
    /// shows.
    segment: u32 = none,
    shown: std.ArrayList(Shown) = .empty,
    /// What the bars covered when `compose` last drew them, in window
    /// coordinates, and whether they changed since, so that a window that
    /// works out its damage damages where they were and where they are.
    covered: Rect = .{},
    is_changed: bool = false,

    pub const none = std.math.maxInt(u32);

    /// The bars of one container.
    pub const Shown = struct {
        /// The segment of the container's view, and the index of its run
        /// in that segment's `clips`.
        segment: u32,
        run: u32,
        /// The records in the bars' segment.
        first: u32,
        len: u32,
        /// Multiplies the alpha of the records, as a bar fades.
        opacity: f32,
    };
};

/// Takes `records` and `shown` as the bars the scene draws, swapping each
/// list in where it differs from what the scene holds, so that the records
/// of a bar that only fades are not uploaded again, and makes room for what
/// `compose` adds for them.
pub fn setBars(scene: *Scene, gpa: Allocator, records: *std.ArrayList(Record), shown: *std.ArrayList(Bars.Shown)) Allocator.Error!void {
    const bars = &scene.bars;
    if (bars.segment == Bars.none) {
        if (shown.items.len == 0) return;
        bars.segment = try scene.addSegment(gpa);
    }
    // `compose` makes room for a placement and two items for each segment
    // and each run, and each bar takes one placement and one item more.
    var count = scene.segments.items.len + shown.items.len;
    for (scene.segments.items) |*segment| count += segment.clips.items.len;
    try scene.placements.ensureTotalCapacity(gpa, count);
    try scene.items.ensureTotalCapacity(gpa, 2 * count);
    const segment = &scene.segments.items[bars.segment];
    // Each list the scene hands back is the caller's to fill next frame, so
    // it first gets the capacity of the one it swaps with, exactly, which
    // leaves the two alike and a steady frame allocating nothing.
    const is_same_records = std.mem.eql(u8, std.mem.sliceAsBytes(segment.records.items), std.mem.sliceAsBytes(records.items));
    if (!is_same_records) {
        try segment.records.ensureTotalCapacityPrecise(gpa, records.capacity);
        std.mem.swap(std.ArrayList(Record), &segment.records, records);
        segment.generation +%= 1;
    }
    const is_same_shown = std.mem.eql(u8, std.mem.sliceAsBytes(bars.shown.items), std.mem.sliceAsBytes(shown.items));
    if (!is_same_shown) {
        try bars.shown.ensureTotalCapacityPrecise(gpa, shown.capacity);
        std.mem.swap(std.ArrayList(Bars.Shown), &bars.shown, shown);
    }
    bars.is_changed = !is_same_records or !is_same_shown;
    scene.extras.bars = bars.shown.items.len != 0;
    if (bars.is_changed) {
        if (scene.has_damage) scene.damageRect(bars.covered);
        bars.covered = .{};
    }
}

/// Draws the bars of run `run` of segment `index`, which `composeSpan` just
/// drew at `offset`, cut by `cut` and by the curve `curve` of a rounded
/// container, faded by `opacity`. `compose` takes this path only in a frame
/// that shows a bar, so that one that shows none pays nothing for bars.
noinline fn composeBars(comptime has_damage: bool, comptime extras: Extras, scene: *Scene, index: u32, run: u32, offset: Point, cut: Rect, opacity: f32, curve: CurveIndex(extras)) void {
    if (cut.w <= 0 or cut.h <= 0) return;
    const bars = &scene.bars;
    const records = scene.segments.items[bars.segment].records.items;
    for (bars.shown.items) |shown| {
        if (shown.segment != index or shown.run != run) continue;
        const placement: u32 = @intCast(scene.placements.items.len);
        appendPlacement(extras, scene, .{ .offset = offset, .clip = cut, .opacity = opacity * shown.opacity }, curve);
        scene.items.appendAssumeCapacity(.{ .segment = bars.segment, .first = shown.first, .len = shown.len, .placement = placement });
        if (has_damage and bars.is_changed) {
            for (records[shown.first..][0..shown.len]) |record| {
                const rect = drawnRect(record);
                const covered = intersect(cut, .{ .x = offset.x + rect.x, .y = offset.y + rect.y, .w = rect.w, .h = rect.h });
                scene.damageRect(covered);
                bars.covered = if (bars.covered.w == 0) covered else hull(bars.covered, covered);
            }
        }
    }
}

pub const Scene = struct {
    /// The window's size in logical pixels.
    viewport: Size = .{},
    /// The filter elements that a group's `url(#id)` names, which the
    /// window's program declares.
    filters: []const style.paint.FilterElement = &.{},
    /// Device pixels for each logical pixel.
    scale: f32 = 1,
    /// What the window shows where nothing is drawn.
    background: Color = .transparent,
    segments: std.ArrayList(Segment) = .empty,
    /// What to draw this frame, in order, and where.
    placements: std.ArrayList(Placement) = .empty,
    items: std.ArrayList(DrawItem) = .empty,
    /// Texels the atlases gained since the last draw. The core empties both
    /// lists after the renderer's `draw` returns.
    uploads: std.ArrayList(AtlasUpload) = .empty,
    upload_bytes: std.ArrayList(u8) = .empty,
    /// The device pixels that changed since the frame a renderer last drew.
    /// The core empties it after the renderer's `draw` returns.
    damage: Damage = .{},
    /// What damage keeps of each segment, by the segment's index. A
    /// renderer does not read it.
    drawn: std.ArrayList(Drawn) = .empty,
    /// The views that each segment was drawn with, by the segment's index,
    /// where its `Drawn.has_order` says so. Swapped with the segment's own list
    /// as `Drawn.records` is, and no longer than the segments that needed one.
    drawn_children: std.ArrayList(std.ArrayList(Segment.Child)) = .empty,
    /// Whether the core works out `damage`, which it does for a renderer
    /// that draws only the damage. Without, `damage` stays empty and no
    /// frame does any work for it.
    has_damage: bool = false,
    /// What each segment holds of CSS's shared 3D space, by the segment's
    /// index. A segment past the end has no plane.
    spatial: std.ArrayList(Spatial) = .empty,
    /// The transitions of the planes, which paint reads for the transform
    /// each plane shows. A renderer does not read it.
    animations: animation.Table = .empty,
    /// The pictures the window holds, which paint reads for the texels of
    /// each picture it draws. A renderer does not read it. The window frees
    /// it, since a load under way needs an `Io` to stop.
    images: ImageStore = .empty,
    /// The rasters of the paths the window draws, which paint keeps. A
    /// renderer does not read it.
    paths: path.Cache = .empty,
    /// The videos the window shows, which paint reads for where each one
    /// draws, and a renderer for the picture a video record draws.
    videos: video.Table = .empty,
    /// The runs that `composeTop` draws over everything, in the order it
    /// draws them, which damage reads to find where a record of one shows.
    /// A renderer does not read it.
    top_layer: std.ArrayList(Top) = .empty,
    /// The runs that the window's pop-ups draw, which `compose` passes over, for
    /// `popped.isShown`.
    popped: std.ArrayList(Top) = .empty,
    /// The effect groups of each segment, by the segment's index. A segment
    /// past the end has none.
    effects: std.ArrayList(Effects) = .empty,
    /// The traced edges of each segment, by its index. A segment past the
    /// end has none.
    contours: std.ArrayList(contoured.Traces) = .empty,
    /// What each view hands to the view around it, by the index of the
    /// view's segment. A segment past the end hands nothing. A renderer
    /// does not read it.
    lifted: std.ArrayList(Lifted) = .empty,
    /// Set by a paint whose view hands the view around it something other
    /// than it handed before, which the window then paints again, and
    /// cleared by the window.
    is_lift_changed: bool = false,
    /// What paint keeps while it paints a tape that hides elements, as
    /// `visibility.Scratch` says.
    hiding: visibility.Scratch = .empty,
    /// What the mounted views draw past their slots.
    mounted: mounted_reach.Kept = .{},
    /// Set once a paint measures a clip that scrolls, so that a window with
    /// no scroll container asks nothing of its scrollbars when the pointer
    /// moves or presses.
    has_scroller: bool = false,
    /// Set once a paint puts a view into an effect group, so that a window
    /// with no such group asks nothing of where its views draw.
    has_view_groups: bool = false,
    /// By the index of its segment, where each view may draw with no effect
    /// group to measure again, once `has_view_groups` is set.
    reaches: std.ArrayList(view_groups.Reach) = .empty,
    /// What cuts the view of each segment, for `view_groups.hold`, as long as
    /// `reaches`.
    view_cuts: std.ArrayList(view_groups.Cut) = .empty,
    /// The scrollbars that show, which `compose` draws after the runs of
    /// their containers.
    bars: Bars = .{},
    /// What `compose` does past placing runs, which a frame that does none
    /// of it tests once.
    extras: Extras = .{},
    /// The curves of the rounded clips that cut what `compose` placed this
    /// frame, each with the one around it, in the order `compose` met them.
    curves: std.ArrayList(Curve) = .empty,
    /// For each placement, by its index, the innermost of `curves` that
    /// cuts it, or `Curve.none`. A placement past the end has none, as does
    /// every placement of a scene that never painted a rounded clip, which
    /// keeps this empty.
    placement_curves: std.ArrayList(u32) = .empty,
    /// What goes among the items once `compose` has placed the segments.
    inserted: Inserted = .{},
    /// Counts the passes of `plane_views.measure`.
    plane_pass: u32 = 0,
    /// Moves on with each frame that may have changed more than what records
    /// hold, their marks of groups left out. A renderer keeps what it worked
    /// out of the rest while this stands, and never at 0, where a scene made
    /// by hand leaves it.
    arrangement: u32 = 0,
    /// Moves on with each layout of the window, which puts out of date what paint
    /// keeps of the one before.
    layouts: u32 = 0,
    /// By a segment's index, how often texels that its records draw became
    /// others in their place in the atlas. A segment past the end is at 0.
    texel_moves: std.ArrayList(u32) = .empty,
    /// The moves that count for every segment.
    shared_texel_moves: u32 = 0,

    pub const empty: Scene = .{};

    /// How often texels that records of segment `index` draw changed with none
    /// of the records changed. A renderer that keeps what they drew asks it
    /// beside the segment's generation.
    pub fn texelMovesOf(scene: *const Scene, index: u32) u32 {
        const moves = scene.texel_moves.items;
        return (if (index < moves.len) moves[index] else 0) +% scene.shared_texel_moves;
    }

    /// Whether a renderer may keep what records of the scene drew, and texels
    /// that move are counted by segment. While it keeps none, a frame counts
    /// all that move as one with `countSharedTexelMove`.
    pub fn countsBySegment(scene: *const Scene) bool {
        return scene.effects.items.len != 0 or scene.spatial.items.len != 0;
    }

    /// Counts a change of texels that records of any segment may draw.
    pub fn countSharedTexelMove(scene: *Scene) void {
        scene.shared_texel_moves +%= 1;
    }

    /// Counts a change of texels that records of segment `index` draw. Out of
    /// line, as only an animated picture's next frame makes one.
    pub noinline fn countTexelMove(scene: *Scene, gpa: Allocator, index: u32) Allocator.Error!void {
        const moves = &scene.texel_moves;
        if (index >= moves.items.len) try moves.appendNTimes(gpa, 0, index + 1 - moves.items.len);
        moves.items[index] +%= 1;
    }

    /// The innermost curve that cuts placement `placement`, as an index
    /// into `curves`, or `Curve.none`.
    pub fn curveOf(scene: *const Scene, placement: u32) u32 {
        const curves = scene.placement_curves.items;
        return if (placement < curves.len) curves[placement] else Curve.none;
    }

    /// The window's size in device pixels, which is the size a renderer
    /// draws.
    pub fn pixelSize(scene: *const Scene) [2]u32 {
        return .{ @round(scene.viewport.w * scene.scale), @round(scene.viewport.h * scene.scale) };
    }

    /// Adds a segment that is no view's, for records of the scene's own, and
    /// returns its index.
    pub fn addSegment(scene: *Scene, gpa: Allocator) Allocator.Error!u32 {
        try scene.segments.ensureUnusedCapacity(gpa, 1);
        try scene.drawn.ensureUnusedCapacity(gpa, 1);
        const index: u32 = @intCast(scene.segments.items.len);
        scene.segments.appendAssumeCapacity(.{});
        // `drawn` keeps one for each segment, as the window keeps it.
        if (scene.drawn.items.len == index) scene.drawn.appendAssumeCapacity(.{});
        return index;
    }

    /// Adds to the damage every device pixel that `rect` reaches into, in
    /// window coordinates and logical pixels.
    pub fn damageRect(scene: *Scene, rect: Rect) void {
        scene.damage.add(.of(rect, scene.scale, scene.pixelSize()));
    }

    /// Whether a plane drew segment `index` last, and it was not painted
    /// since. Never in a scene that keeps no damage.
    pub fn isMounted(scene: *const Scene, index: u32) bool {
        return index < scene.drawn.items.len and scene.drawn.items[index].state == .held;
    }

    /// Whether something goes by where the records of segment `index` draw: a group
    /// in it or around it, a plane that draws it, or the view around it.
    pub inline fn holdsBounds(scene: *const Scene, index: u32) bool {
        return index < scene.effects.items.len or scene.has_view_groups or scene.mounted.is_used or scene.isMounted(index);
    }

    /// Adds to the damage what segment `index` covers when a plane draws it,
    /// where a rewrite of its records shows. `compose` finds the rewrite too,
    /// but a frame that only rewrites records has none.
    pub noinline fn damageMounted(scene: *Scene, index: u32) void {
        if (scene.isMounted(index)) scene.damageRect(scene.drawn.items[index].covered);
    }

    /// Sets aside the views of segment `index`, whose records `Drawn.setAside`
    /// did, where the paint may put them in another order. Out of line, as few
    /// paints may.
    pub noinline fn setOrderAside(scene: *Scene, gpa: Allocator, index: u32) Allocator.Error!void {
        const drawn = &scene.drawn.items[index];
        if (drawn.has_order) return;
        const kept = &scene.drawn_children;
        if (index >= kept.items.len) try kept.appendNTimes(gpa, .empty, index + 1 - kept.items.len);
        std.mem.swap(std.ArrayList(Segment.Child), &scene.segments.items[index].children, &kept.items[index]);
        drawn.has_order = true;
    }

    /// Says that every pixel of the window changed.
    pub fn damageAll(scene: *Scene) void {
        const size = scene.pixelSize();
        scene.damage.clear();
        scene.damage.add(.{ .w = size[0], .h = size[1] });
    }

    pub fn deinit(scene: *Scene, gpa: Allocator) void {
        for (scene.segments.items) |*segment| {
            segment.records.deinit(gpa);
            segment.children.deinit(gpa);
            segment.clips.deinit(gpa);
            segment.stacking.deinit(gpa);
            segment.effect_looks.deinit(gpa);
        }
        for (scene.drawn.items) |*drawn| {
            drawn.records.deinit(gpa);
            drawn.clips.deinit(gpa);
            drawn.origins.deinit(gpa);
        }
        scene.drawn.deinit(gpa);
        for (scene.drawn_children.items) |*children| children.deinit(gpa);
        scene.drawn_children.deinit(gpa);
        scene.reaches.deinit(gpa);
        scene.view_cuts.deinit(gpa);
        for (scene.spatial.items) |*spatial| spatial.deinit(gpa);
        scene.spatial.deinit(gpa);
        scene.animations.deinit(gpa);
        scene.segments.deinit(gpa);
        scene.placements.deinit(gpa);
        scene.items.deinit(gpa);
        scene.uploads.deinit(gpa);
        scene.upload_bytes.deinit(gpa);
        scene.paths.deinit(gpa);
        scene.videos.deinit(gpa);
        scene.top_layer.deinit(gpa);
        scene.popped.deinit(gpa);
        for (scene.effects.items) |*effects| effects.deinit(gpa);
        scene.effects.deinit(gpa);
        for (scene.contours.items) |*traces| traces.deinit(gpa);
        scene.contours.deinit(gpa);
        for (scene.lifted.items) |*lifted| lifted.deinit(gpa);
        scene.lifted.deinit(gpa);
        scene.hiding.deinit(gpa);
        scene.mounted.deinit(gpa);
        scene.bars.shown.deinit(gpa);
        scene.curves.deinit(gpa);
        scene.placement_curves.deinit(gpa);
        scene.texel_moves.deinit(gpa);
        scene.inserted.plane_groups.deinit(gpa);
        if (scene.inserted.highlight) |highlight| {
            highlight.deinit(gpa);
            gpa.destroy(highlight);
        }
        scene.* = undefined;
    }
};

/// Paints a laid-out tape into the segment of its view: one quad for each
/// element that has a background, a border or a look, in declaration order,
/// the glyphs of each text, and one child for each slot. An element with a
/// shadow paints it first, an element with a gradient paints a gradient for
/// its quad. An element's opacity fades the group that holds all it and its
/// descendants paint, or each record where none lies over another. Every
/// element paints as it does at rest, and each target learns where its
/// record is.
/// `segments` gives the segment of each view, by the index a slot holds.
/// `system` is a pointer to the `text.System` that laid the texts out, and
/// what it rasterizes on the way goes to `scene.uploads`. `frame` is the
/// number of the frame, which `text/element.zig` explains.
pub fn paint(
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    index: u32,
    segments: []const u32,
) @TypeOf(system.*).Error!void {
    // A tape one of whose clips rounds its padding edge takes a walk of its
    // own from then on, which the list of transforms that the mark gives
    // it leads to, as `paintMarked` says.
    if (tape.clips.items.len != 0 and hasUnmarkedCurve(tape)) return paintMarked(scene, gpa, system, frame, tape, index, segments);
    const zone = trace.Zone.begin(.{ .src = @src(), .name = "paint segment" });
    defer zone.end();
    // A view that stopped drawing paths lets go of their rasters.
    if (scene.paths.is_used and !path.Declared.drawsAny(tape.paths, tape.decors.items)) scene.paths.forget(&system.atlas, index);
    // The lines the last paint drew go with its records.
    if (tape.decorations) |declared| declared.drawn.clearRetainingCapacity();
    // While a view is mounted in a hidden element, each paint finds what it
    // inherits and hands on, as `visibility` says.
    if (scene.hiding.isInheriting()) {
        @branchHint(.unlikely);
        const inherited = try visibility.beginPaint(&scene.hiding, gpa, index);
        if (!inherited.isShown() or visibility.hasHidden(tape)) return paintHidden(scene, gpa, system, frame, tape, index, segments, inherited);
        visibility.endPaint(&scene.hiding);
    }
    // A tape with no decor tracks no group under an opacity and applies no
    // alpha, so it walks a copy of its own, and a tape with a plane walks a
    // third. A tape that positions an element has a list of transforms,
    // empty or not, so it passes over the first two.
    if (isReordered(tape) and tape.transforms == null) {
        @branchHint(.unlikely);
        if (tape.text_shadows != null) text_shadow.beginPaint(scene, tape, index);
        return paintReordered(scene, gpa, system, frame, tape, index, segments);
    }
    // The two walks are inlined by force: left to it, LLVM keeps one of them
    // out of line, which costs a frame whose root paints a hundred slots 400
    // instructions.
    // A tape whose texts cast shadows or have emphasis marks walks as a
    // decorated one does, whose walk paints them.
    if (tape.decors.items.len == 0 and tape.transforms == null and tape.text_shadows == null and !hasLinedTexts(tape)) return @call(.always_inline, paintTape, .{ false, false, false, false, scene, gpa, system, frame, tape, index, segments });
    // The shadows the last paint cast go with its records, which only the
    // walks after the inlined one cast, so that it pays no test for them.
    if (tape.text_shadows != null) text_shadow.beginPaint(scene, tape, index);
    if (tape.transforms) |transforms| {
        if (visibility.hasHidden(tape)) return paintHidden(scene, gpa, system, frame, tape, index, segments, .visible);
        if (transforms.items.len != 0) {
            forgetTops(tape);
            if (tape.columnScratch() != null) return paintSpatial(true, scene, gpa, system, frame, tape, index, segments);
            return paintSpatial(false, scene, gpa, system, frame, tape, index, segments);
        }
        return paintPositioned(scene, gpa, system, frame, tape, index, segments);
    }
    return paintDecoratedTape(scene, gpa, system, frame, tape, index, segments);
}

/// `paint` for a tape that hides elements, or whose first element inherits
/// `inherited` from a hidden slot, which `visibility` says how it paints:
/// the walk its layout asks for, with the hidden elements' own paint muted
/// around it. Out of line, so that a tape with transforms and no hidden
/// element pays one test of its records for it.
noinline fn paintHidden(
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    index: u32,
    segments: []const u32,
    inherited: visibility.Visibility,
) @TypeOf(system.*).Error!void {
    try visibility.mute(&scene.hiding, gpa, tape, inherited);
    defer {
        visibility.unmute(&scene.hiding, tape, &scene.segments.items[index], segments, index);
        forgetHiddenLooks(scene, tape, index);
    }
    if (tape.text_shadows != null) text_shadow.beginPaint(scene, tape, index);
    // A view that hides only what its slot hands it may have no list of
    // transforms.
    const transforms = tape.transforms orelse {
        if (isReordered(tape)) return paintReordered(scene, gpa, system, frame, tape, index, segments);
        return paintDecoratedTape(scene, gpa, system, frame, tape, index, segments);
    };
    if (transforms.items.len != 0) {
        forgetTops(tape);
        if (tape.columnScratch() != null) return paintSpatial(true, scene, gpa, system, frame, tape, index, segments);
        return paintSpatial(false, scene, gpa, system, frame, tape, index, segments);
    }
    return paintPositioned(scene, gpa, system, frame, tape, index, segments);
}

/// `paintTape` for a tape that hides elements, out of line for the reason
/// `paintDecoratedTape` is.
noinline fn paintHidingTape(
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    index: u32,
    segments: []const u32,
) @TypeOf(system.*).Error!void {
    return paintTape(true, true, false, false, scene, gpa, system, frame, tape, index, segments);
}

/// `paintTape` for a tape with a decor, out of line, so that what it does
/// for effect groups stays out of the walk of a tape with no decor, which
/// `paint` inlines: inlined too, it costs a frame that changes one cell
/// 0.36% more instructions.
noinline fn paintDecoratedTape(
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    index: u32,
    segments: []const u32,
) @TypeOf(system.*).Error!void {
    return paintTape(true, false, false, false, scene, gpa, system, frame, tape, index, segments);
}

/// Whether the last layout of `tape` found an element whose `display` is
/// `none`, whose subtree paint passes over. Layout leaves the list as it
/// was on a tape with no rare layout record, where no element declares a
/// `display`. A tape with a plane walks its planes and does not.
fn isHiding(tape: *const Tape) bool {
    const scratch = tape.layout_scratch orelse return false;
    return tape.rare_layouts.items.len != 0 and scratch.block.hidden.items.len != 0 and tape.declaredTransforms().len == 0;
}

/// `isHiding`, or whether `tape` has no plane and an element declares a
/// float or an `order`: what takes a tape with no list of transforms out of
/// the walk that `paint` inlines. A tape with no rare layout record pays what
/// it paid for `isHiding` alone. Inline, as every view painted asks.
inline fn isReordered(tape: *const Tape) bool {
    const scratch = tape.layout_scratch orelse return false;
    if (tape.rare_layouts.items.len == 0 or tape.declaredTransforms().len != 0) return false;
    return scratch.block.hidden.items.len != 0 or position.isLayeredInFlow(tape) or position.isOrdered(tape);
}

/// `paint` for a tape that `isReordered` takes out of the walk that `paint`
/// inlines.
noinline fn paintReordered(
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    index: u32,
    segments: []const u32,
) @TypeOf(system.*).Error!void {
    if (position.isLayeredInFlow(tape) or position.isOrdered(tape)) return paintFloated(scene, gpa, system, frame, tape, index, segments);
    return paintHidingTape(scene, gpa, system, frame, tape, index, segments);
}

/// `paint` for a tape with a float or an `order` and nothing positioned, in
/// the order of CSS 2.2 Appendix E, which paints a float above the
/// backgrounds of the blocks in flow around it (step 5), and flex and grid
/// items in the order their `order` gives (css-flexbox-1 section 5.4), by
/// the steps of `position.plan`. The
/// tape gets the scratch of positioning and an empty list of transforms, as
/// a tape that positions an element has them, so that each later paint and
/// hit test takes it to that order by the test it makes already.
fn paintFloated(
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    index: u32,
    segments: []const u32,
) @TypeOf(system.*).Error!void {
    _ = try readyPositions(tape);
    if (tape.transforms == null) {
        const made = try gpa.create(std.ArrayList(Tape.Transform));
        made.* = .empty;
        tape.transforms = made;
    }
    return paintOrdered(scene, gpa, system, frame, tape, index, segments);
}

/// `paint` for a tape whose walk in tree order came to an element with an effect
/// that goes over what comes after it, as `covering` says: anew, by the steps of
/// `position.plan`. Out of line, as few walks meet one.
noinline fn paintCovering(
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    index: u32,
    segments: []const u32,
) @TypeOf(system.*).Error!void {
    try tape.ensureLayoutScratch(gpa);
    forgetNotes(scene, tape, index);
    try paintFloated(scene, gpa, system, frame, tape, index, segments);
    tape.positionScratch().?.is_planned = true;
}

/// `paintCovering` for a tape with planes, whose walk `paintSpatial` began.
noinline fn paintCoveringPlanes(
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    index: u32,
    segments: []const u32,
) @TypeOf(system.*).Error!void {
    try tape.ensureLayoutScratch(gpa);
    forgetNotes(scene, tape, index);
    scene.spatial.items[index].beginPaint();
    const positions = try readyPositions(tape);
    try paintStacked(true, true, false, scene, gpa, system, frame, tape, index, segments);
    positions.is_planned = true;
}

/// Forgets what a walk of `tape` noted outside the records it wrote.
fn forgetNotes(scene: *Scene, tape: *Tape, index: u32) void {
    if (tape.decorations) |declared| declared.drawn.clearRetainingCapacity();
    if (tape.text_shadows != null) text_shadow.beginPaint(scene, tape, index);
}

/// `paint` for a tape in the order of CSS 2.2 Appendix E whose clips round no
/// edge. The walk that cuts by curves also takes the steps of a table, so
/// that the plain one asks nothing about them.
inline fn paintOrdered(
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    index: u32,
    segments: []const u32,
) @TypeOf(system.*).Error!void {
    if (position.hasTableSteps(tape)) return paintStacked(false, true, false, scene, gpa, system, frame, tape, index, segments);
    return paintStacked(false, false, false, scene, gpa, system, frame, tape, index, segments);
}

/// `paint` for a tape that `paintMarked` marked, in the order of CSS 2.2
/// Appendix E, as `paintFloated` paints, by the copy of the walk that cuts
/// what a clip holds by the curve of its padding edge. The hit test then
/// takes the tape to that order, where it cuts by the curves too, but for
/// a tape with a paragraph and no clip path, which `hit.findInline` hits
/// line by line. Out of line, as most tapes have no curve.
noinline fn paintRounded(
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    index: u32,
    segments: []const u32,
) @TypeOf(system.*).Error!void {
    const positions = try readyPositions(tape);
    try paintStacked(false, true, false, scene, gpa, system, frame, tape, index, segments);
    // `position.plan` says that the paint followed its order only for a
    // tape that floats an element or orders an item.
    if (positions.cuts_pointer or positions.met.has_open_context or tape.declaredParagraphs().len == 0) positions.is_planned = true;
}

/// `paint` for a tape that lays content out in columns, in the order of CSS
/// 2.2 Appendix E, as `paintFloated` paints, by the copy of the walk that
/// paints a broken box as its fragments. Out of line, as few tapes have one.
noinline fn paintBroken(
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    index: u32,
    segments: []const u32,
) @TypeOf(system.*).Error!void {
    const positions = try readyPositions(tape);
    try paintStacked(false, true, true, scene, gpa, system, frame, tape, index, segments);
    positions.is_planned = true;
}

/// The scratch of positioning of `tape`, which has a layout scratch, made
/// with that scratch's allocator when it has none, as a tape that
/// positions an element has it.
fn readyPositions(tape: *Tape) Allocator.Error!*position.Scratch {
    const scratch = tape.layout_scratch.?;
    if (scratch.position) |positions| return positions;
    const made = try scratch.gpa.create(position.Scratch);
    made.* = .{ .gpa = scratch.gpa };
    scratch.position = made;
    return made;
}

/// Says that segment `segment` was not painted in the order of stacking
/// contexts, so that a scroll moves its runs by their indices.
fn forgetStacking(segment: *Segment) void {
    segment.stacking.sources.clearRetainingCapacity();
    if (segment.stacking.stickies) |stickies| stickies.clearRetainingCapacity();
}

/// Says that no run of the segment of `tape` draws above every view, and
/// that no float took it to the order of `position.plan`, for a paint that
/// does not walk the steps of that plan.
fn forgetTops(tape: *Tape) void {
    if (tape.positionScratch()) |scratch| {
        scratch.tops.clearRetainingCapacity();
        scratch.is_planned = false;
    }
}

/// A rectangle past every edge, which cuts nothing.
pub const everywhere: Rect = .{ .x = -1e9, .y = -1e9, .w = 2e9, .h = 2e9 };

/// `paint` for a tape with an empty list of transforms, which is one that
/// positions an element, declares a `z-index` or floats one, or did: in the
/// order of its stacking contexts, or as `paint` paints any other once it
/// does none of them. Out of line, so that `paint` pays nothing for
/// positioning. It calls `paintTape` for the second case: with
/// `paintStacked` alone, LLVM gives `paint` and the walk it inlines other
/// registers, which costs a frame that rebuilds every cell about a
/// thousand instructions.
///
/// A tape with a paragraph then has the records of each paragraph whose
/// fragments reach into the line before their own put in the order of its
/// lines, by `orderParagraphLines`.
noinline fn paintPositioned(
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    index: u32,
    segments: []const u32,
) @TypeOf(system.*).Error!void {
    // A view that painted planes before and declares none now.
    if (index < scene.spatial.items.len) dropSpatial(scene, index);
    try paintPositionedTape(scene, gpa, system, frame, tape, index, segments);
    if (tape.bullets != null) try paintBullets(scene, gpa, system, tape, index);
    if (tape.declaredParagraphs().len != 0) try orderParagraphLines(tape, &scene.segments.items[index]);
}

/// Draws each bullet of `tape` as a shape in the place of the glyph that
/// its text painted, of the size and at the place WebKit's
/// `RenderListMarker` gives the bullet of disc, circle and square, which
/// css-counter-styles-3 §6.1 lets a user agent draw. A tape with bullets
/// has a list of transforms, so only `paintPositioned` and `paintSpatial`
/// call it.
noinline fn paintBullets(scene: *Scene, gpa: Allocator, system: anytype, tape: *Tape, index: u32) @TypeOf(system.*).Error!void {
    const bullets = tape.bullets orelse return;
    const segment = &scene.segments.items[index];
    for (bullets.items) |bullet| {
        const drawn = try paintBullet(scene, gpa, system, tape, segment.records.items, bullet) orelse continue;
        segment.bounds = hull(segment.bounds, drawn);
    }
}

/// Draws the text `n` of `tape`, whose records are in the plane segment
/// `held`, as the bullet it is, if it is one, before it forgets its records.
noinline fn paintHeldBullet(scene: *Scene, gpa: Allocator, system: anytype, tape: *Tape, held: *Segment, n: u32) @TypeOf(system.*).Error!void {
    const bullets = tape.bullets.?.items;
    const found = std.sort.binarySearch(Tape.Bullet, bullets, n, struct {
        fn order(node: u32, bullet: Tape.Bullet) std.math.Order {
            return std.math.order(node, bullet.node);
        }
    }.order) orelse return;
    _ = try paintBullet(scene, gpa, system, tape, held.records.items, bullets[found]);
}

/// Puts the shape of `bullet` in the place of its glyphs in `records`, and
/// returns what it draws, or null when its text painted none.
fn paintBullet(scene: *Scene, gpa: Allocator, system: anytype, tape: *Tape, records: []Record, bullet: Tape.Bullet) @TypeOf(system.*).Error!?Rect {
    const nodes = tape.nodes.slice();
    const n = bullet.node;
    if (n >= nodes.len or nodes.items(.kind)[n] != .text) return null;
    const run = tape.texts.items[nodes.items(.payload)[n]];
    if (run.first_record >= run.end_record or run.end_record > records.len) return null;
    const glyph = records[run.first_record];
    if (glyph.kind != .glyph) return null;
    const metrics = try text_element.alphabeticMetrics(system, gpa, tape, run, scene.scale);
    const box = nodes.items(.parent)[n];
    const lines: css_flows.Lines = .of(tape, n);
    const axes = vertical.axesOf(lines.mode);
    const reads_left = run.bidi.direction == .right_to_left;
    // One out of flow may stand in a later column than its item starts in.
    const is_out = tape.positionOf(box).isOutOfFlow();
    // The cascade displays an outside marker as an inline block. A float
    // beside its line may leave it inside its item's box.
    const is_inside = !is_out and !inline_layout.isAtomic(tape, box);
    const rect = axes.flowRect(nodes.items(.rect)[box], .{});
    const held = axes.flowRect(nodes.items(.rect)[n], .{});
    var off = if (is_inside) offInLine(tape, box) else lines.cornerFromTape(tape.cornerOf(n)).offset();
    // An outside one goes by the end and the middle of its line, which is as
    // large as its text before layout rounds it.
    if (!is_inside and run.has_content) {
        if (!reads_left) off.x += (run.content.w - rect.w) * scene.scale;
        off.y += (run.content.h - held.h) / 2 * scene.scale;
    }
    const drawn = bulletRecord(bullet.shape, .{
        .mode = lines.mode,
        .rect = rect,
        .text = held,
        .off = .{ .x = off.x / scene.scale, .y = off.y / scene.scale },
        .is_inside = is_inside,
        .reads_left = reads_left,
        .metrics = metrics,
        .scale = scene.scale,
    }, glyph.color);
    records[run.first_record] = drawn;
    for (records[run.first_record + 1 .. run.end_record]) |*record| record.* = .quad(.{ .rect = .{ .x = drawn.rect.x, .y = drawn.rect.y, .w = 0, .h = 0 } });
    return drawn.rect;
}

/// How far inline box `n` of `tape` starts from the device pixel its rectangle
/// is on, in device pixels in the flow of its line.
fn offInLine(tape: *const Tape, n: u32) geometry.Point {
    const scratch = tape.paragraphScratch() orelse return .{};
    const fragments = scratch.fragmentsOf(tape, n) orelse return .{};
    for (fragments.all) |fragment| {
        if (fragment.box != fragments.box) continue;
        const x = fragment.rect.x + fragments.at.x;
        const y = fragment.rect.y + fragments.at.y;
        return .{ .x = x - @floor(x + 0.5), .y = y - @floor(y + 0.5) };
    }
    return .{};
}

/// Where a bullet goes: the mode of its line, its `::marker` box and the
/// box's text in the flow of `vertical.axesOf` of that, how far the two stood
/// from there before layout rounded them, whether the marker is inside its
/// item, whether the item reads right to left, the metrics of the text's font
/// as a line rounds them in device pixels, and the scale they are at.
const BulletPlace = struct {
    mode: style.WritingMode,
    rect: Rect,
    text: Rect,
    off: geometry.Point,
    is_inside: bool,
    reads_left: bool,
    metrics: inline_layout.Box,
    scale: f32,
};

/// The record of a bullet of `shape` in `color` at `place`. WebKit sizes it
/// from the ascent of the marker's font in whole pixels, A: a square whose
/// side is half of two thirds of A and a pixel, (A×2/3+1)/2, 3×(A−A×2/3)/2
/// below the top of the marker's line box, both with their fractions, and
/// before the item by two thirds of A in whole pixels and seven more, or at
/// the start of the line for a marker inside its item. In an item that reads
/// right to left it is as far from the other edge.
fn bulletRecord(shape: Tape.Bullet.Shape, place: BulletPlace, color: Color) Record {
    const metrics = place.metrics;
    const ascent = @round(metrics.ascent / place.scale);
    const offset = ascent * 2 / 3;
    const side = (offset + 1) / 2;
    // The text of an outside marker is as high as its line, and that of an
    // inside one as its font.
    const leading = (place.text.h * place.scale - metrics.ascent - metrics.descent) / 2;
    const baseline = (place.text.y * place.scale + @floor(leading) + metrics.ascent) / place.scale;
    // WebKit rounds where text stands, and not where a shape does.
    const top = place.text.y + place.off.y + (leading + metrics.ascent) / place.scale - ascent + 3 * (ascent - offset) / 2;
    const hang: f32 = @floor(offset) + 7;
    const x = place.off.x + if (place.reads_left)
        (if (place.is_inside) place.rect.x + place.rect.w else place.rect.x + hang) - @floor(side)
    else if (place.is_inside) place.rect.x else place.rect.x + place.rect.w - hang;
    const rect = vertical.axesOf(place.mode).rectOf(.{ .x = x, .y = top, .w = side, .h = side }, .{});
    return switch (shape) {
        .disclosure_open => triangleRecord(.open, place, baseline, color),
        .disclosure_closed => triangleRecord(.closed, place, baseline, color),
        .square => .quad(.{ .rect = rect, .background = color }),
        // A ring stroked one pixel wide across the edge of the square.
        .circle => .quad(.{
            .rect = .{ .x = rect.x - 0.5, .y = rect.y - 0.5, .w = side + 1, .h = side + 1 },
            .border_color = color,
            .border_widths = .all(1),
            .corner_radii = .all((side + 1) / 2),
        }),
        .disc => .quad(.{ .rect = rect, .background = color, .corner_radii = .all(side / 2) }),
    };
}

/// The record of the triangle `disclosure` in `color` at `place`, whose
/// line has its baseline at `baseline`: the outline of WebKit's glyph,
/// which starts at the start of the line for a marker inside its item and
/// as far before the item as the marker's text advances for one outside, and
/// stands on the baseline, both rounded to device pixels as WebKit places
/// text. In an item that reads right to left it follows the space of that
/// text, and a closed one points left. In a vertical line a closed one points
/// along the line, and an open one to the block's end
/// (css-counter-styles-3 §6.1). It is a border with one side shown, in
/// a box twice the triangle's size toward its point, so that each slanted
/// edge is the mitre of a corner whose sides blend, antialiased as a glyph's
/// edge is. The left or the right side, where it is the shown one, comes
/// after the hidden ones, which mixes its coverage in a straight line.
fn triangleRecord(disclosure: inline_layout.Disclosure, place: BulletPlace, baseline: f32, color: Color) Record {
    const scale = place.scale;
    const size = place.metrics.size;
    const unit = size / inline_layout.Disclosure.em;
    const start = if (place.reads_left)
        place.rect.x * scale + inline_layout.Disclosure.space * unit
    else if (place.is_inside) place.rect.x * scale else (place.rect.x + place.rect.w) * scale - disclosure.width(size);
    const x = @round(start);
    const y = @round(baseline * scale);
    const width = (disclosure.right - disclosure.left) * unit / scale;
    const left = if (place.reads_left and !disclosure.is_open) (x + (disclosure.advance - disclosure.left) * unit) / scale - width else (x + disclosure.left * unit) / scale;
    const rect = vertical.axesOf(place.mode).rectOf(.{
        .x = left,
        .y = (y - disclosure.top * unit) / scale,
        .w = width,
        .h = (disclosure.top - disclosure.bottom) * unit / scale,
    }, .{});
    const flow: logical.Flow = .{ .mode = place.mode };
    const w = rect.w;
    const h = rect.h;
    switch (flow.sideOf(if (disclosure.is_open) .top else if (place.reads_left) .right else .left)) {
        inline else => |flat| {
            const is_level = flat == .top or flat == .bottom;
            var styles: style.BorderStyles = .{ .top = .none, .right = .none, .bottom = .none, .left = .none };
            @field(styles, @tagName(flat)) = .solid;
            var record: Record = .styledQuad(.{
                .rect = .{
                    .x = if (flat == .right) rect.x - w else rect.x,
                    .y = if (flat == .bottom) rect.y - h else rect.y,
                    .w = if (is_level) w else 2 * w,
                    .h = if (is_level) 2 * h else h,
                },
                .border_color = color,
                .border_widths = if (is_level) .{ .top = h, .right = w / 2, .bottom = h, .left = w / 2 } else .{ .top = h / 2, .right = w, .bottom = h / 2, .left = w },
            }, styles);
            record.padding = switch (flat) {
                .top => 0b0011,
                .right => 0b0110_0110,
                .bottom => 0b1100,
                .left => 0b1001_1001,
            };
            return record;
        },
    }
}

/// The paint of `paintPositioned`, in its line.
inline fn paintPositionedTape(
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    index: u32,
    segments: []const u32,
) @TypeOf(system.*).Error!void {
    // What the elements of its tables paint in place of what they declared.
    const tabled = if (tablesOf(tape)) |tables| try tables.preparePaint(tape, scene.scale) else false;
    if (isUnmarkedBroken(tape)) try tape.markStepped(gpa);
    if (tape.columnScratch() != null) return paintBroken(scene, gpa, system, frame, tape, index, segments);
    if (tape.hasRoundClip()) return paintRounded(scene, gpa, system, frame, tape, index, segments);
    if (tape.declaredPositions().len != 0 or hasLifts(scene, tape)) return paintOrdered(scene, gpa, system, frame, tape, index, segments);
    if (isOutOfTreeOrder(tape)) return paintFloated(scene, gpa, system, frame, tape, index, segments);
    forgetStacking(&scene.segments.items[index]);
    forgetTops(tape);
    try dropHands(scene, gpa, index);
    if (tabled) return paintTabled(scene, gpa, system, frame, tape, index, segments);
    // A tape with a paragraph has a list of transforms too, so it comes
    // here, and paints its runs and inline boxes as the lines placed them.
    if (tape.declaredParagraphs().len != 0) {
        if (isHiding(tape)) return paintTape(true, true, true, false, scene, gpa, system, frame, tape, index, segments);
        return paintTape(true, false, true, false, scene, gpa, system, frame, tape, index, segments);
    }
    if (isHiding(tape)) return paintHidingTape(scene, gpa, system, frame, tape, index, segments);
    return paintDecoratedTape(scene, gpa, system, frame, tape, index, segments);
}

/// Whether what `tape` has in flow paints in another order than its tree's,
/// which `position.plan` then gives: it paints in the layers of CSS 2.2
/// Appendix E, a paragraph holds a float or an atomic inline, or an item has
/// an `order`.
fn isOutOfTreeOrder(tape: *const Tape) bool {
    return position.isLayered(tape) or hasParagraphFloat(tape) or position.isOrdered(tape);
}

/// Whether lines cut an inline box of `tape` with a decor, whose pieces take
/// runs of their own, and `Tape.markStepped` has not marked the tape.
inline fn isUnmarkedBroken(tape: *const Tape) bool {
    return tape.decors.items.len != 0 and tape.declaredParagraphs().len != 0 and !tape.isStepped() and inline_fragments.hasBroken(tape);
}

/// Whether a view mounted in a slot of `tape` handed it something at its
/// last paint, as the window says. A scene in which no view ever handed
/// anything answers from one length.
inline fn hasLifts(scene: *const Scene, tape: *const Tape) bool {
    if (scene.lifted.items.len == 0) return false;
    const scratch = tape.positionScratch() orelse return false;
    return scratch.has_lifts;
}

/// What layout keeps for the tables of `tape`, or null for a tape that never
/// laid one out.
inline fn tablesOf(tape: *const Tape) ?*css_table.Scratch {
    const scratch = tape.layout_scratch orelse return null;
    return scratch.tables;
}

/// How many records element `n` of `tape` paints its background color with,
/// when it is a table or a part of one that paints a substitute, or null for
/// any other element and for one that paints its own box in each column that
/// breaks it.
/// Inlined, as few tapes have such a table.
pub inline fn tablePieces(tape: *const Tape, n: u32) ?u32 {
    const tables = substitutesOf(tape) orelse return null;
    return piecesOf(tables, tape, n);
}

/// `tablePieces` for a tape whose tables are `tables`.
fn piecesOf(tables: *const css_table.Scratch, tape: *const Tape, n: u32) ?u32 {
    const substitute = tables.substituteOf(n) orelse return null;
    if (substitute.kind == .background) if (tape.columnScratch()) |columns| {
        if (columns.cut.fragmentsOf(n).len != 0) return null;
    };
    return substitute.backgroundCount();
}

/// Whether a row, a column or a group of either on `tape` paints its
/// background under a cell, with the corners of the cell.
pub fn paintsUnderCells(tape: *const Tape) bool {
    const tables = substitutesOf(tape) orelse return false;
    return tables.pieces.items.len != 0;
}

/// What the elements of the tables of `tape` paint in place of what they
/// declared, once `preparePaint` found some, or null.
pub fn substitutesOf(tape: *const Tape) ?*const css_table.Scratch {
    const scratch = tape.layout_scratch orelse return null;
    const tables = scratch.tables orelse return null;
    return if (tables.substitutes.items.len != 0) tables else null;
}

/// `paintTape` for a tape whose tables' elements paint substitutes: the
/// collapsed borders of a collapsing table, and the empty cells that hide.
noinline fn paintTabled(
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    index: u32,
    segments: []const u32,
) @TypeOf(system.*).Error!void {
    const inlined = tape.declaredParagraphs().len != 0;
    if (isHiding(tape)) {
        if (inlined) return paintTape(true, true, true, true, scene, gpa, system, frame, tape, index, segments);
        return paintTape(true, true, false, true, scene, gpa, system, frame, tape, index, segments);
    }
    if (inlined) return paintTape(true, false, true, true, scene, gpa, system, frame, tape, index, segments);
    return paintTape(true, false, false, true, scene, gpa, system, frame, tape, index, segments);
}

/// Appends the records of an element of a table that paints `substitute`
/// in place of its declared background and border, with `look` its paint
/// columns, and makes room first for them and for `room` records more.
/// An element with a look has as many records first as
/// `Substitute.backgroundCount` says, which the look rewrites: one, or one
/// for each cell that a row, a group or a column paints its background
/// under. Returns a rectangle that holds what the records draw, or null.
fn paintSubstitute(
    gpa: Allocator,
    segment: *Segment,
    tables: *const css_table.Scratch,
    substitute: *const css_table.Substitute,
    look: Tape.Paint,
    has_look: bool,
    room: usize,
) Allocator.Error!?Rect {
    const borders = tables.bordersAfter(substitute);
    try segment.records.ensureTotalCapacity(gpa, segment.records.items.len + substitute.backgroundCount() + borders.len + room);
    var drawn: ?Rect = null;
    switch (substitute.kind) {
        .hidden => if (has_look) segment.records.appendAssumeCapacity(.quad(.{ .rect = .{} })),
        .background => if (has_look or look.background.a != 0) {
            segment.records.appendAssumeCapacity(.quad(.{ .rect = substitute.rect, .background = look.background, .corner_radii = look.radius }));
            drawn = substitute.rect;
        },
        .cells => if (has_look or look.background.a != 0) {
            const pieces = tables.pieces.items[substitute.first_piece..substitute.end_piece];
            if (pieces.len == 0) segment.records.appendAssumeCapacity(.quad(.{ .rect = .{} }));
            for (pieces) |piece| {
                segment.records.appendAssumeCapacity(.quad(.{ .rect = piece.rect, .background = look.background, .corner_radii = piece.radii }));
                drawn = if (drawn) |inside| hull(inside, piece.rect) else piece.rect;
            }
        },
    }
    for (borders) |border| {
        segment.records.appendAssumeCapacity(collapsedBorder(border));
        drawn = if (drawn) |inside| hull(inside, border.rect) else border.rect;
    }
    return drawn;
}

/// `paintSubstitute` for a part of a table with a cell whose edge a contour
/// gives, in segment `index`: the color under that cell ends at that edge. A
/// tape with a contour paints each element in a step of its own, so that only
/// the elements of `paintOwn` come here.
noinline fn paintUnderContours(
    scene: *Scene,
    gpa: Allocator,
    tape: *const Tape,
    segment: *Segment,
    index: u32,
    substitute: *const css_table.Substitute,
    look: Tape.Paint,
    has_look: bool,
    room: usize,
) Allocator.Error!?Rect {
    const tables = substitutesOf(tape).?;
    const borders = tables.bordersAfter(substitute);
    var drawn: ?Rect = null;
    if (has_look or look.background.a != 0) for (tables.pieces.items[substitute.first_piece..substitute.end_piece]) |piece| {
        const under: contoured.Under = try .open(scene, gpa, tape, segment, index, piece);
        try segment.records.ensureTotalCapacity(gpa, segment.records.items.len + 1);
        segment.records.appendAssumeCapacity(.quad(.{ .rect = under.rect, .background = look.background, .corner_radii = under.radii }));
        under.close(scene, segment);
        drawn = if (drawn) |inside| hull(inside, under.rect) else under.rect;
    };
    try segment.records.ensureTotalCapacity(gpa, segment.records.items.len + borders.len + room);
    for (borders) |border| {
        segment.records.appendAssumeCapacity(collapsedBorder(border));
        drawn = if (drawn) |inside| hull(inside, border.rect) else border.rect;
    }
    return drawn;
}

/// `paintSubstitute` for element `n` of `tape`, a table or a part of one with
/// `decor`, whose shadows, background images and outline it paints too. A
/// row, a group of rows, a column or a group of columns places its images in
/// its own rectangle and shows them under each cell it holds (CSS 2.2
/// §17.5.1), and one of the last two has no outline. A shadow goes around a
/// row or a table and around no part of a table whose borders collapse
/// (css-backgrounds-3 §box-shadow).
noinline fn paintSubstituteDecor(
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    segment: *Segment,
    index: u32,
    n: usize,
    substitute: *const css_table.Substitute,
    decor: Tape.Decor,
    has_look: bool,
    room: usize,
) @TypeOf(system.*).Error!?Rect {
    const tables = substitutesOf(tape).?;
    var look = tape.nodes.items(.paint)[n];
    if (substitute.kind == .hidden) return paintSubstitute(gpa, segment, tables, substitute, look, has_look, room);
    var bare = decor;
    bare.effect.border_styles = .solid;
    bare.effect.border_colors = null;
    var images: style.Images = undefined;
    if (decor.effect.images) |own| {
        images = own.*;
        images.border = null;
        bare.effect.images = &images;
    }
    if (substitute.part == .column or (substitute.is_collapsed and substitute.part == .row)) {
        bare.shadow = null;
        bare.effect.more_shadows_len = 0;
    }
    if (substitute.part == .column) bare.effect.outline = null;
    const is_shadowed = has_look and bare.effect.more_shadows_len != 0;
    look.border_color = .transparent;
    var drawn: ?Rect = null;
    if (substitute.kind == .background) {
        look.border_widths = substitute.halves;
        try segment.records.ensureTotalCapacity(gpa, segment.records.items.len + 2);
        drawn = if (hasOwnEffect(&bare.effect))
            try appendEffect(scene, gpa, system, frame, tape, segment, index, n, substitute.rect, look, tape.nodes.items(.layout)[n].padding, &bare, has_look)
        else
            appendDecorated(&segment.records, substitute.rect, look, bare.shadow, bare.gradient, has_look);
        if (is_shadowed) try keepShadowed(gpa, segment, tape, n, &bare, scene.scale);
        const borders = tables.bordersAfter(substitute);
        try segment.records.ensureTotalCapacity(gpa, segment.records.items.len + borders.len + room);
        for (borders) |border| {
            segment.records.appendAssumeCapacity(collapsedBorder(border));
            drawn = if (drawn) |inside| hull(inside, border.rect) else border.rect;
        }
        return drawn;
    }
    if (is_shadowed) passLaterShadows(tape, n, bare.effect);
    look.border_widths = .{};
    const rect = substitute.rect;
    const more = bare.effect.moreShadows();
    try segment.records.ensureTotalCapacity(gpa, segment.records.items.len + more.len + 1);
    var at = more.len;
    while (at > 0) {
        at -= 1;
        if (more[at].inset) continue;
        const shadow_rect = appendShadow(&segment.records, rect, look, more[at], true, false);
        drawn = if (drawn) |inside| hull(inside, shadow_rect) else shadow_rect;
    }
    if (bare.shadow) |cast| if (!cast.inset) {
        const shadow_rect = appendShadow(&segment.records, rect, look, cast, false, false);
        drawn = if (drawn) |inside| hull(inside, shadow_rect) else shadow_rect;
    };
    const backgrounds = bare.effect.backgrounds;
    const pictures: layers.Pictures = .{ .target = scene, .atlas = &system.atlas };
    const pieces = tables.pieces.items[substitute.first_piece..substitute.end_piece];
    // A bottom layer that clips to a shape takes the color with it.
    var plain = look;
    if (backgrounds.len != 0 and backgrounds[backgrounds.len - 1].clip.isShape()) plain.background = .transparent;
    const colored = if (substitute.has_contour)
        try paintUnderContours(scene, gpa, tape, segment, index, substitute, plain, has_look, 0)
    else
        try paintSubstitute(gpa, segment, tables, substitute, plain, has_look, 0);
    if (colored) |filled| {
        drawn = if (drawn) |inside| hull(inside, filled) else filled;
    }
    if (bare.gradient) |gradient| for (pieces) |piece| {
        const stops: [2]style.Stop = .{ .{ .color = gradient.from }, .{ .color = gradient.to } };
        const layer: style.Background = .{ .image = .{ .linear = .{ .angle = gradient.angle, .stops = &stops } } };
        const under: contoured.Under = try .open(scene, gpa, tape, segment, index, piece);
        _ = try layers.appendPlaced(gpa, &segment.records, pictures, layer, scene_fragments.areaAround(tape, substitute, piece.rect, scene.scale), under.rect, under.radii);
        under.close(scene, segment);
        drawn = if (drawn) |inside| hull(inside, under.rect) else under.rect;
    };
    var end = backgrounds.len;
    while (end > 0) {
        const layer = backgrounds[end - 1];
        if (layer.clip.isShape()) {
            var start = end - 1;
            while (start > 0 and isSameShape(backgrounds[start - 1].clip, layer.clip)) start -= 1;
            var bottom = look;
            if (end != backgrounds.len) bottom.background = .transparent;
            // The texts lie in the cells, so the layers need no piece each.
            const painted = try appendClippedToText(scene, gpa, system, frame, tape, segment, index, n, pictures, .of(rect, .{}, .{}, .{}), backgrounds[start..end], rect, bottom, .solid, null);
            if (painted) |inked| drawn = if (drawn) |inside| hull(inside, inked) else inked;
            end = start;
            continue;
        }
        for (pieces) |piece| {
            const under: contoured.Under = try .open(scene, gpa, tape, segment, index, piece);
            if (layer.attachment == .fixed) {
                // The window places it, so that a piece only cuts it.
                _ = try attached_layers.appendLayer(gpa, .{ .target = scene, .tape = tape, .segment = segment, .index = index, .node = @intCast(n), .pictures = pictures, .boxes = .of(under.rect, under.radii, .{}, .{}) }, layer);
            } else {
                _ = try layers.appendPlaced(gpa, &segment.records, pictures, layer, scene_fragments.areaAround(tape, substitute, piece.rect, scene.scale), under.rect, under.radii);
            }
            under.close(scene, segment);
            drawn = if (drawn) |inside| hull(inside, under.rect) else under.rect;
        }
        end -= 1;
    }
    try segment.records.ensureTotalCapacity(gpa, segment.records.items.len + 1 + room);
    if (bare.effect.outline) |outline| if (appendOutline(&segment.records, rect, look.radius, outline)) |outer| {
        drawn = if (drawn) |inside| hull(inside, outer) else outer;
    };
    return drawn;
}

/// Appends the collapsed borders of the table of element `n`, faded by
/// `alpha`, and returns a rectangle that holds them, or null for none.
noinline fn paintBorders(gpa: Allocator, tape: *const Tape, segment: *Segment, n: u32, alpha: f32) Allocator.Error!?Rect {
    const borders = (substitutesOf(tape) orelse return null).bordersOf(n) orelse return null;
    try segment.records.ensureTotalCapacity(gpa, segment.records.items.len + borders.len);
    var drawn: ?Rect = null;
    for (borders) |border| {
        if (!css_fragments.isShown(tape, border.rect)) continue;
        segment.records.appendAssumeCapacity(collapsedBorder(border).faded(alpha));
        drawn = if (drawn) |inside| hull(inside, border.rect) else border.rect;
    }
    try reserveAll(gpa, tape, segment);
    return drawn;
}

/// The record of a piece of a collapsed border: a quad that `border`
/// fills, or, of another style than `solid`, a quad with no background
/// whose top side, along a row line, or left side, down a column line, is
/// as thick as the quad and draws in that style, which `Record.styledQuad`
/// draws as css-backgrounds-3 §border-style draws a side.
fn collapsedBorder(border: css_table.Segment) Record {
    if (border.style == .solid) return .quad(.{ .rect = border.rect, .background = border.color });
    var styles: style.BorderStyles = .all(.hidden);
    var widths: geometry.Edges = .{};
    if (border.is_down) {
        styles.left = border.style;
        widths.left = border.rect.w;
    } else {
        styles.top = border.style;
        widths.top = border.rect.h;
    }
    return .styledQuad(.{ .rect = border.rect, .border_color = border.color, .border_widths = widths }, styles);
}

/// The substitutes of a tape's tables in the order of their elements, met
/// by a walk that goes through the elements in that order. With
/// `is_active` false, a walk of a tape with none, it meets none.
fn SubstituteCursor(comptime is_active: bool) type {
    return struct {
        tables: if (is_active) *const css_table.Scratch else void,
        at: usize = 0,

        const Self = @This();

        fn init(tape: *const Tape) Self {
            return .{ .tables = if (is_active) substitutesOf(tape).? else {} };
        }

        /// The substitute of element `n`, which is past every element
        /// asked before.
        inline fn find(cursor: *Self, n: usize) ?*const css_table.Substitute {
            if (!is_active) return null;
            const all = cursor.tables.substitutes.items;
            while (cursor.at < all.len and all[cursor.at].node < n) cursor.at += 1;
            if (cursor.at < all.len and all[cursor.at].node == n) return &all[cursor.at];
            return null;
        }
    };
}

/// `paintStacked` for a tape whose plan opens a group apart from its element's
/// own step, by the copy that takes such a group. The plan is made again,
/// since the outlines that the caller held go back first. Out of line, as few
/// tapes have one.
noinline fn paintGrouped(
    comptime planes: bool,
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    index: u32,
    segments: []const u32,
) @TypeOf(system.*).Error!void {
    late_outlines.release(tape.positionScratch().?, tape);
    return paintStacked(planes, true, true, scene, gpa, system, frame, tape, index, segments);
}

/// `paint` for a tape with an empty list of transforms: walks the steps
/// that `position.plan` writes, which paint each element in the order of
/// CSS 2.2 Appendix E, and opens and closes the runs they name. With nothing
/// positioned, that order is declaration order but for the floats, which
/// paint after the elements in flow around them. Each element paints as
/// `paintTape` paints it. A run's source goes into the segment's
/// `Stacking`, so that a scroll finds every run of its clip and each sticky
/// element's run. The run of each anchored element goes into the scratch's
/// `tops`, for `composeTop`.
///
/// What the views mounted in the tape's slots hand to it, which
/// `gatherProxies` finds, goes among its own elements as a child segment,
/// at the place `plan` gives it. What the view hands to the view around it
/// paints into segments of its own, which `Lifted` keeps, and when that
/// differs from what it handed before, `Scene.is_lift_changed` says so.
///
/// With `planes`, the tape has 3D records, and `paintSpatial` has readied
/// its `Spatial`: what the steps between a `plane_open` and its
/// `plane_close` write goes to the view's plane segment, as `paintPlanes`
/// writes what a plane holds, and each run they open there stands in the
/// view's segment as a run that holds nothing, whose origin a scroll moves
/// and the plane's run reads. With `curves`, a clip whose padding edge
/// curves starts each of its runs with its curve record, as
/// `openCurvedClip` says, for a tape that `paintMarked` marked. With
/// `broken`, a box that columns broke paints as its fragments, and the walk
/// takes a `group_open`, whose tape `paintGrouped` hands to it. A copy of
/// the walk for each, so that a tape with none of them pays nothing for
/// them.
fn paintStacked(
    comptime planes: bool,
    comptime curves: bool,
    comptime broken: bool,
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    index: u32,
    segments: []const u32,
) @TypeOf(system.*).Error!void {
    const scratch = tape.positionScratch().?;
    try gatherProxies(scene, gpa, tape, scratch, segments);
    scratch.is_nested = index != root_segment;
    scratch.hands = scratch.is_nested and position.rootLevel(tape) == null;
    if (scratch.is_nested and !scratch.hands) scene.mounted.is_used = true;
    if (tape.hasOutline()) try late_outlines.hold(scratch, tape);
    defer if (scratch.outlines.items.len != 0) late_outlines.release(scratch, tape);
    try position.plan(scratch, tape);
    if (!broken and scratch.met.has_group) return paintGrouped(planes, scene, gpa, system, frame, tape, index, segments);
    if (curves and tape.layout_scratch.?.gaps != null) try gap_rules.addSteps(scratch, tape);
    try readyLifts(scene, gpa, scratch, index);
    if (broken) if (tape.columnScratch()) |columns| {
        columns.cut.copies.clearRetainingCapacity();
        if (planes) try scene_fragments.repeatPlanes(gpa, tape, scratch, &scene.spatial.items[index]);
    };
    const view = &scene.segments.items[index];
    if (view.stacking.stickies == null) {
        const made = try gpa.create(std.ArrayList(Stacking.StickyRun));
        made.* = .empty;
        view.stacking.stickies = made;
    }
    const steps = scratch.steps.items;
    var runs: usize = 0;
    var tops: usize = 0;
    for (steps) |step| {
        // One `close` ends each run, whichever kind of step opens it, and a
        // test of each of those kinds keeps the loop out of vectors.
        runs += @intFromBool(step.kind == .close);
        tops += @intFromBool(step.kind == .top);
    }
    var stickies = scratch.stickies.items.len;
    if (scratch.has_cuts and (scratch.met.leaves_sticky or tape.anchors() != null)) stickies = measureFollowed(scene, tape, steps);
    const nodes = tape.nodes.slice();
    // A context's record in the view's segment stands for each plane.
    const contexts = if (planes) scene.spatial.items[index].contexts.capacity else 0;
    const reserve: Reserve = .{ .records = nodes.len + tape.decors.items.len + contexts, .runs = runs, .stickies = stickies };
    try reserve.ready(gpa, view);
    const spatial = if (planes) &scene.spatial.items[index] else {};
    const held = if (planes) &scene.segments.items[spatial.segment] else {};
    if (planes) {
        try reserve.ready(gpa, held);
        held.clearRetainingCapacity();
    }
    try scratch.pending.ensureTotalCapacity(gpa, runs);
    try scratch.tops.ensureTotalCapacity(gpa, tops);
    scratch.tops.clearRetainingCapacity();
    view.clearRetainingCapacity();
    scratch.pending.clearRetainingCapacity();
    if (isHiding(tape)) forgetHidden(tape, tape.layout_scratch.?.block.hidden.items);
    if (index < scene.effects.items.len) scene.effects.items[index].groups.clearRetainingCapacity();
    if (planes) if (spatial.segment < scene.effects.items.len) scene.effects.items[spatial.segment].groups.clearRetainingCapacity();
    if (planes) if (spatial.segment < scene.contours.items.len) scene.contours.items[spatial.segment].clearRetainingCapacity();
    if (curves and index < scene.contours.items.len) scene.contours.items[index].clearRetainingCapacity();

    // Where the steps write: the view's segment, or the segment of what it
    // hands that a `lift_open` started.
    var out = view;
    var out_index = index;
    var lifts_painted: u32 = 0;
    var open_lift: u32 = 0;
    var low: @Vector(2, f32) = @splat(std.math.inf(f32));
    var high: @Vector(2, f32) = @splat(-std.math.inf(f32));
    var view_low = low;
    var view_high = high;
    // The effect groups open, innermost last. A group's element is a
    // stacking context, so what it paints is the steps from its own to
    // where its context ends.
    var groups: [max_stacked_groups]StackedGroup = undefined;
    var open_groups: usize = 0;
    var isolated: [max_stacked_groups]u32 = undefined;
    const isolating: []const u32 = if (curves) isolatingContexts(tape, scratch, index, &isolated) else &.{};
    // The 3D record of the innermost plane open, whose segment the steps
    // write to.
    var inner_plane: u32 = Tape.Transform.none;
    // Such a tape opens no group, so that an `own` step only paints.
    const is_bare = !planes and !curves and !broken and tape.decors.items.len == 0;
    const has_isolating = if (curves) isolating.len != 0 else false;
    // Without one, `paintUndecorated` would hand each element on to
    // `paintAnyOwn`.
    const has_plain = tape.declaredParagraphs().len == 0 and substitutesOf(tape) == null;
    var at: usize = 0;
    while (at < steps.len) {
        // No group and no plane holds such a step.
        const is_free = !broken and steps[at].kind == .own and open_groups == 0 and !has_isolating and (!planes or inner_plane == Tape.Transform.none);
        if (is_free) {
            const run = if (is_bare)
                try paintOwnRun(scene, gpa, system, frame, tape, out, segments, steps[at..])
            else
                try paintAnyRun(curves, scene, gpa, system, frame, tape, out, segments, steps[at..], runs);
            at += run.len;
            low = @min(low, run.low);
            high = @max(high, run.high);
            if (run.len != 0) continue;
        }
        var step = steps[at];
        at += 1;
        const first_run = if (curves) out.clips.items.len else {};
        while (open_groups != 0 and groups[open_groups - 1].endsAt(broken, tape, scratch, step)) {
            open_groups -= 1;
            if (planes) if (groups[open_groups].is_held) {
                _ = try groups[open_groups].close(scene, gpa, system, tape, held, spatial.segment);
                try held.records.ensureTotalCapacity(gpa, held.records.items.len + nodes.len + tape.decors.items.len);
                continue;
            };
            const rect = try groups[open_groups].close(scene, gpa, system, tape, out, out_index);
            try out.records.ensureTotalCapacity(gpa, out.records.items.len + nodes.len + tape.decors.items.len);
            low = @min(low, @Vector(2, f32){ rect.x, rect.y });
            high = @max(high, @Vector(2, f32){ rect.x + rect.w, rect.y + rect.h });
        }
        const is_held = planes and inner_plane != Tape.Transform.none;
        // A group fades what it holds as one picture, so its steps start from
        // 1 again.
        if (open_groups != 0) {
            const around = groups[open_groups - 1].alpha;
            step.alpha = if (around > 0) step.alpha / around else 0;
        }
        // The decor of an element that paints of its own, looked for once.
        const found = if (step.kind == .own) tape.decorOf(step.index) orelse Tape.Decor.none else Tape.Decor.none;
        if (found != Tape.Decor.none and open_groups < groups.len and opensGroup(tape, found) and !(broken and isOpenApart(groups[0..open_groups], tape, step.index))) {
            const into = if (is_held) held else out;
            const into_index = if (is_held) spatial.segment else out_index;
            try openGroup(scene, gpa, tape, into, into_index, &tape.decors.items[found], step.alpha);
            try into.records.ensureTotalCapacity(gpa, into.records.items.len + nodes.len + tape.decors.items.len);
            groups[open_groups] = .{ .node = step.index, .decor = found, .depth = @intCast(scratch.pending.items.len), .is_held = is_held, .alpha = steps[at - 1].alpha };
            if (curves and !is_held) groups[open_groups].run = try openFilterRun(scene, gpa, tape, out, out_index, found);
            open_groups += 1;
            step.alpha = 1;
        }
        if (curves and isolating.len != 0 and step.kind == .own and open_groups < groups.len and std.mem.findScalar(u32, isolating, step.index) != null and !(broken and isOpenApart(groups[0..open_groups], tape, step.index))) {
            const into = if (is_held) held else out;
            const into_index = if (is_held) spatial.segment else out_index;
            const open = try openIsolated(scene, gpa, into, into_index, nodes.items(.rect)[step.index]);
            try into.records.ensureTotalCapacity(gpa, into.records.items.len + nodes.len + tape.decors.items.len);
            groups[open_groups] = .{ .node = step.index, .open = open, .depth = @intCast(scratch.pending.items.len), .is_held = is_held, .alpha = if (open_groups != 0) groups[open_groups - 1].alpha else 1 };
            open_groups += 1;
        }
        if (is_held) {
            try paintHeldStep(broken, scene, gpa, system, frame, tape, view, held, spatial, segments, step, found);
            if (broken) for ([2]*Segment{ view, held }) |segment| try reserve.readyMore(gpa, segment);
            if (step.kind == .plane_close) inner_plane = tape.declaredTransforms()[step.index].outer;
            if (broken and step.kind == .group_open) open_groups = try openApart(scene, gpa, tape, held, spatial.segment, &groups, open_groups, isolating, step, steps[at - 1].alpha, true);
            continue;
        }
        const drawn: ?Rect = switch (step.kind) {
            .own => drawn: {
                const rect = if (broken)
                    try scene_fragments.paintOwn(true, scene, gpa, system, frame, tape, .{ .segment = out }, segments, step.index, step.alpha)
                else if (has_plain and found == Tape.Decor.none)
                    try paintUndecorated(true, scene, gpa, system, frame, tape, out, segments, step.index, step.alpha)
                else
                    try paintAnyOwn(true, scene, gpa, system, frame, tape, out, segments, step.index, found, step.alpha);
                // A contoured element, the filter of a group and the cuts of a
                // broken element took runs that no step opened.
                if (curves and out.clips.items.len != first_run) try reserveRuns(gpa, out, runs);
                break :drawn rect;
            },
            .open => drawn: {
                const clip = scratch.clip_of.items[step.index];
                const rect = if (curves) try openCurvedClip(scene, gpa, tape, out, out_index, clip) else openClip(scene, tape, out, clip);
                out.stacking.sources.appendAssumeCapacity(clip);
                scratch.pending.appendAssumeCapacity(@intCast(out.clips.items.len - 1));
                break :drawn rect;
            },
            .copy => drawn: {
                const rect = measureClip(scene, tape, step.index);
                const placed = tape.clips.items[step.index].placed(scene.scale);
                scratch.pending.appendAssumeCapacity(@intCast(out.clips.items.len));
                openRun(out, .{ .x = -placed.x, .y = -placed.y }, rect);
                // A copy cuts what it holds as the clip does.
                if (curves) try curveRun(scene, gpa, tape, out, out_index, step.index);
                out.stacking.sources.appendAssumeCapacity(step.index);
                // What it holds shows inside it, wherever layout put that.
                break :drawn shownInCopy(scratch, tape, step.index);
            },
            .sticky => drawn: {
                const sticky = scratch.stickies.items[step.index];
                const port, _ = position.portOf(tape, sticky, scene.scale);
                const run: u32 = @intCast(out.clips.items.len);
                scratch.pending.appendAssumeCapacity(run);
                openRun(out, position.offsetOf(tape, sticky, scene.scale), everywhere);
                out.stacking.sources.appendAssumeCapacity(position.none);
                out.stacking.stickies.?.appendAssumeCapacity(.{ .run = run, .clip = sticky.clip, .first = @intCast(out.records.items.len), .sticky = sticky, .port = port, .scale = scene.scale });
                break :drawn null;
            },
            .floor => drawn: {
                scratch.pending.appendAssumeCapacity(@intCast(out.clips.items.len));
                openRun(out, .{}, css_clamp.shownOf(tape, step.index).?);
                out.stacking.sources.appendAssumeCapacity(position.none);
                break :drawn null;
            },
            .cut => drawn: {
                scratch.pending.appendAssumeCapacity(@intCast(out.clips.items.len));
                openRun(out, .{}, position.cutOf(tape, step.index).?);
                out.stacking.sources.appendAssumeCapacity(position.none);
                break :drawn null;
            },
            .top => drawn: {
                const run: u32 = @intCast(out.clips.items.len);
                scratch.pending.appendAssumeCapacity(run);
                // An empty cut, so that `compose` draws nothing of the run
                // where its view stands.
                openRun(out, .{}, .{});
                out.stacking.sources.appendAssumeCapacity(position.none);
                scratch.tops.appendAssumeCapacity(.{ .node = step.index, .run = run });
                break :drawn null;
            },
            .close => drawn: {
                const clip = &out.clips.items[scratch.pending.pop().?];
                clip.end = @intCast(out.records.items.len);
                clip.end_child = @intCast(out.children.items.len);
                clip.end_clip = @intCast(out.clips.items.len);
                break :drawn null;
            },
            .lift => try placeProxy(gpa, tape, out, scratch.proxies.items[step.index], step.alpha),
            .lift_open => drawn: {
                open_lift = step.index;
                view_low = low;
                view_high = high;
                low = @splat(std.math.inf(f32));
                high = @splat(-std.math.inf(f32));
                out_index = scene.lifted.items[index].segments.items[lifts_painted];
                lifts_painted += 1;
                out = &scene.segments.items[out_index];
                if (out_index < scene.drawn.items.len) try setLiftAside(scene, gpa, out_index, reserve);
                try reserve.ready(gpa, out);
                out.clearRetainingCapacity();
                if (out_index < scene.effects.items.len) scene.effects.items[out_index].groups.clearRetainingCapacity();
                if (curves and out_index < scene.contours.items.len) scene.contours.items[out_index].clearRetainingCapacity();
                break :drawn null;
            },
            .lift_close => drawn: {
                const is_empty = out.records.items.len == 0;
                out.bounds = if (is_empty) .{} else reachOfStuck(tape, out, 0, .{ .x = low[0], .y = low[1], .w = high[0] - low[0], .h = high[1] - low[1] });
                noteHand(scene, index, scratch, open_lift, .{ .segment = out_index, .z = 0, .origin = .{} });
                out = view;
                out_index = index;
                low = view_low;
                high = view_high;
                break :drawn null;
            },
            .forward => drawn: {
                const proxy = scratch.proxies.items[scratch.lifts.items[step.index].proxy];
                const origin = slotOrigin(tape, proxy.node);
                noteHand(scene, index, scratch, step.index, .{
                    .segment = proxy.segment,
                    .z = 0,
                    .origin = .{ .x = origin.x + proxy.origin.x, .y = origin.y + proxy.origin.y },
                });
                break :drawn null;
            },
            .plane_open => drawn: {
                if (!planes) unreachable;
                try (if (broken) scene_fragments.openPlane(gpa, tape, view, held, spatial, &scene.animations, step.index) else openPlane(gpa, tape, view, held, spatial, &scene.animations, step.index));
                inner_plane = step.index;
                break :drawn null;
            },
            // Only a plane that is open closes, and it holds the step.
            .plane_close => unreachable,
            .cell, .borders => if (curves) try paintTableStep(gpa, tape, out, &scratch.pending, step) else unreachable,
            .rules => if (curves) try gap_rules.paint(gpa, tape, out, step.index, step.alpha, scene.scale) else unreachable,
            .group_open => drawn: {
                if (!broken) unreachable;
                open_groups = try openApart(scene, gpa, tape, out, out_index, &groups, open_groups, isolating, step, steps[at - 1].alpha, false);
                break :drawn null;
            },
            // `endsAt` closed the group.
            .group_close => if (broken) null else unreachable,
            .outline => try late_outlines.paint(scene, gpa, tape, out, if (curves) out_index else null, scratch.outlines.items[step.index], step.alpha),
        };
        if (drawn) |rect| {
            low = @min(low, @Vector(2, f32){ rect.x, rect.y });
            high = @max(high, @Vector(2, f32){ rect.x + rect.w, rect.y + rect.h });
        }
    }
    while (open_groups != 0) {
        open_groups -= 1;
        const rect = try groups[open_groups].close(scene, gpa, system, tape, out, out_index);
        low = @min(low, @Vector(2, f32){ rect.x, rect.y });
        high = @max(high, @Vector(2, f32){ rect.x + rect.w, rect.y + rect.h });
    }
    const rects = nodes.items(.rect);
    for (tape.targets.items) |target| {
        const rect = rects[target.node];
        low = @min(low, @Vector(2, f32){ rect.x, rect.y });
        high = @max(high, @Vector(2, f32){ rect.x + rect.w, rect.y + rect.h });
    }
    const is_empty = view.records.items.len == 0 and tape.targets.items.len == 0;
    view.bounds = if (is_empty) .{} else reachOfStuck(tape, view, 0, .{ .x = low[0], .y = low[1], .w = high[0] - low[0], .h = high[1] - low[1] });
    if (scratch.is_nested and (scratch.met.is_layered or view.stacking.stickyRuns().len != 0 or standsOutside(tape.declaredPositions(), rects, view.bounds))) holdStrays(tape, view, is_empty);
    if (planes) {
        // An element inside a plane has no record in the view's segment for
        // a look to rewrite, and the plane segment's record goes to `looks`.
        try forgetPlanes(gpa, tape, spatial);
        spatial.flat_bounds = view.bounds;
        held.bounds = .{};
    }
    if (scratch.lifts.items.len != 0 or (index < scene.lifted.items.len and scene.lifted.items[index].hands.items.len != 0)) try endLifts(scene, gpa, tape, scratch, index);
    // A scroll finds the runs of the view's lifts through the view's own
    // sources, which hold at least one when its lifts hold a run. Its
    // capacity holds every run of the steps.
    if (view.stacking.sources.items.len == 0 and runs != 0) view.stacking.sources.appendAssumeCapacity(position.none);
}

/// The room one segment that `paintStacked` writes needs: records for every
/// element and decor, its runs and its sticky elements' runs.
const Reserve = struct {
    records: usize,
    runs: usize,
    stickies: usize,

    fn ready(reserve: Reserve, gpa: Allocator, segment: *Segment) Allocator.Error!void {
        try segment.records.ensureTotalCapacity(gpa, reserve.records);
        try segment.clips.ensureTotalCapacity(gpa, reserve.runs);
        try segment.stacking.sources.ensureTotalCapacity(gpa, reserve.runs);
        if (segment.stacking.stickies == null) {
            const made = try gpa.create(std.ArrayList(Stacking.StickyRun));
            made.* = .empty;
            segment.stacking.stickies = made;
        }
        try segment.stacking.stickies.?.ensureTotalCapacity(gpa, reserve.stickies);
    }

    /// Makes room in `segment` for the runs of every step again, once the cuts
    /// of a broken box took some of it.
    fn readyMore(reserve: Reserve, gpa: Allocator, segment: *Segment) Allocator.Error!void {
        try segment.clips.ensureUnusedCapacity(gpa, reserve.runs);
        try segment.stacking.sources.ensureUnusedCapacity(gpa, reserve.runs);
        try segment.stacking.stickies.?.ensureUnusedCapacity(gpa, reserve.stickies);
    }
};

/// Measures the clips that move an anchor of `tape`, which paint may come to
/// after what follows that anchor, and returns how many of `steps` open a run
/// that a sticky element or such a follower moves.
noinline fn measureFollowed(scene: *Scene, tape: *Tape, steps: []const position.Step) usize {
    if (tape.anchors()) |anchors| for (anchors.moves.items) |move| switch (move.of) {
        .clip => |clip| _ = measureClip(scene, tape, clip),
        .sticky, .outside => {},
    };
    var count: usize = 0;
    for (steps) |step| count += @intFromBool(step.kind == .sticky);
    return count;
}

/// Where the content box of slot `slot` of `tape` starts, which is where
/// the view it mounts has its origin.
pub fn slotOrigin(tape: *const Tape, slot: u32) Point {
    return originIn(tape.nodes.slice(), slot);
}

/// `slotOrigin` for the tape whose elements are `nodes`.
pub fn originIn(nodes: std.MultiArrayList(Tape.Element).Slice, slot: u32) Point {
    const rect = nodes.items(.rect)[slot];
    const padding = nodes.items(.layout)[slot].padding;
    return .{ .x = rect.x + padding.left, .y = rect.y + padding.top };
}

/// Writes to `scratch.proxies` what the views mounted in the slots of
/// `tape` hand to it, in declaration order, on a tape that the window says
/// has some, and says that it has none once it has none.
fn gatherProxies(scene: *const Scene, gpa: Allocator, tape: *const Tape, scratch: *position.Scratch, segments: []const u32) Allocator.Error!void {
    scratch.proxies.clearRetainingCapacity();
    if (!scratch.has_lifts) return;
    const nodes = tape.nodes.slice();
    for (nodes.items(.kind), nodes.items(.payload), 0..) |kind, payload, n| {
        if (kind != .slot) continue;
        const child = segments[payload];
        if (child >= scene.lifted.items.len) continue;
        for (scene.lifted.items[child].hands.items, 0..) |hand, i| try scratch.proxies.append(gpa, .{
            .node = @intCast(n),
            .z = hand.z,
            .is_fixed = hand.is_fixed,
            .segment = hand.segment,
            .origin = hand.origin,
            .is_static = hand.is_static,
            .hand = @intCast(i),
        });
    }
    if (scratch.proxies.items.len == 0) scratch.has_lifts = false;
}

/// Makes room for what view `index` hands, by the last `plan` of its tape:
/// a segment for each lift it paints, made once and kept, and its hands.
/// Called before a paint takes a pointer into `scene.segments`, which a new
/// segment moves.
fn readyLifts(scene: *Scene, gpa: Allocator, scratch: *const position.Scratch, index: u32) Allocator.Error!void {
    const lifts = scratch.lifts.items;
    if (lifts.len == 0 and index >= scene.lifted.items.len) return;
    try keepUnlifted(scene, gpa, index);
    if (scene.lifted.items.len <= index) try scene.lifted.appendNTimes(gpa, .{}, index + 1 - scene.lifted.items.len);
    var painted: usize = 0;
    for (lifts) |lift| painted += @intFromBool(!(lift.proxy != position.none and lift.is_fixed));
    const lifted = &scene.lifted.items[index];
    try lifted.hands.ensureTotalCapacity(gpa, lifts.len);
    while (lifted.segments.items.len < painted) {
        try lifted.segments.ensureUnusedCapacity(gpa, 1);
        lifted.segments.appendAssumeCapacity(try scene.addSegment(gpa));
    }
}

/// Keeps `hand`, with the level and the flags of lift `ordinal` of
/// `scratch`, as what view `index` hands at that place, and says so in
/// `scene.is_lift_changed` when it differs from what the view handed there
/// before.
fn noteHand(scene: *Scene, index: u32, scratch: *const position.Scratch, ordinal: u32, partial: Hand) void {
    const lift = scratch.lifts.items[ordinal];
    var hand = partial;
    hand.z = lift.z;
    hand.is_fixed = lift.is_fixed;
    hand.is_static = lift.is_static;
    const hands = &scene.lifted.items[index].hands;
    if (ordinal < hands.items.len) {
        if (!std.meta.eql(hands.items[ordinal], hand)) scene.is_lift_changed = true;
        hands.items[ordinal] = hand;
    } else {
        hands.appendAssumeCapacity(hand);
        scene.is_lift_changed = true;
    }
}

/// Ends what a paint of view `index` hands: lets go of what it handed past
/// its lifts now, and of the segments it painted nothing into, and keeps
/// where the records of the looks inside its own lifts are.
fn endLifts(scene: *Scene, gpa: Allocator, tape: *Tape, scratch: *const position.Scratch, index: u32) Allocator.Error!void {
    const lifted = &scene.lifted.items[index];
    const lifts = scratch.lifts.items;
    if (lifted.hands.items.len > lifts.len) {
        lifted.hands.shrinkRetainingCapacity(lifts.len);
        scene.is_lift_changed = true;
    }
    var painted: usize = 0;
    for (lifts) |lift| painted += @intFromBool(!(lift.proxy != position.none and lift.is_fixed));
    for (lifted.segments.items[painted..]) |unused| emptyLift(scene, unused);
    // An element inside a lift has its records in the lift's segment, which
    // a look rewrites there, and a text or an icon forgets where its
    // records are, as one inside a plane does. What an open anchored element
    // holds paints in the view's segment, wherever the element stands.
    lifted.looks.clearRetainingCapacity();
    try lifted.looks.ensureTotalCapacity(gpa, tape.targets.items.len);
    const ends = tape.nodes.items(.end);
    for (lifts) |lift| {
        if (lift.proxy != position.none) continue;
        for (lift.node..ends[lift.node]) |n| if (!isInTop(scratch.tops.items, ends, @intCast(n))) forgetHeld(tape, @intCast(n));
    }
    for (tape.targets.items, 0..) |*target, i| {
        const lift = scratch.liftOf(ends, target.node);
        if (lift == position.none or isInTop(scratch.tops.items, ends, target.node)) continue;
        if (target.flags.hasAny(.looks) and target.record != Tape.Target.no_record) {
            lifted.looks.appendAssumeCapacity(.{ .target = @intCast(i), .segment = lifted.hands.items[lift].segment, .record = target.record });
        }
        target.record = Tape.Target.no_record;
    }
}

/// Whether element `node` is one of the anchored elements `tops`, or
/// inside one.
fn isInTop(tops: []const position.Top, ends: []const u32, node: u32) bool {
    for (tops) |top| if (node >= top.node and node < ends[top.node]) return true;
    return false;
}

/// Sets aside what lift segment `index` was drawn with before a paint writes it
/// anew, and makes room for what `compose` keeps of its runs, as the window does
/// for the segment of a view. Out of line, as few views hand a lift.
noinline fn setLiftAside(scene: *Scene, gpa: Allocator, index: u32, reserve: Reserve) Allocator.Error!void {
    const segment = &scene.segments.items[index];
    const drawn = &scene.drawn.items[index];
    drawn.setAside(segment);
    if (segment.children.items.len != 0) try scene.setOrderAside(gpa, index);
    try drawn.origins.ensureTotalCapacity(gpa, reserve.runs);
    drawn.paints += 1;
}

/// Empties lift segment `index`, which nothing places any more, and damages
/// where it showed, since no `compose` reaches it to say so.
fn emptyLift(scene: *Scene, index: u32) void {
    const segment = &scene.segments.items[index];
    if (segment.records.items.len == 0 and segment.children.items.len == 0) return;
    segment.clearRetainingCapacity();
    segment.bounds = .{};
    if (scene.has_damage and index < scene.drawn.items.len) {
        const drawn = &scene.drawn.items[index];
        scene.damageRect(drawn.covered);
        // What a paint set aside is on the screen no more.
        drawn.covered = .{};
        drawn.placement = .{ .clip = .{} };
        drawn.generation = segment.generation;
    }
}

/// Says that view `index` hands nothing any more, for a paint that does not
/// walk the steps of `position.plan`.
inline fn dropHands(scene: *Scene, gpa: Allocator, index: u32) Allocator.Error!void {
    if (index < scene.lifted.items.len and scene.lifted.items[index].hands.items.len != 0) try handNothing(scene, gpa, index);
}

noinline fn handNothing(scene: *Scene, gpa: Allocator, index: u32) Allocator.Error!void {
    try keepUnlifted(scene, gpa, index);
    dropLifts(scene, index);
    scene.is_lift_changed = true;
}

/// Sets aside which views segment `index` holds, even none, before a paint of it. A view
/// that leaves a lift comes back among them, and its own records say nothing of that.
fn keepUnlifted(scene: *Scene, gpa: Allocator, index: u32) Allocator.Error!void {
    if (scene.has_damage and index < scene.drawn.items.len) try scene.setOrderAside(gpa, index);
}

/// Lets go of what the view whose segment is `index` hands, and empties the
/// segments it painted that into, which it keeps for the next view of its
/// row: for a view the window destroys, whose parent paints again.
pub fn dropLifts(scene: *Scene, index: u32) void {
    if (index >= scene.lifted.items.len) return;
    const lifted = &scene.lifted.items[index];
    lifted.hands.clearRetainingCapacity();
    lifted.looks.clearRetainingCapacity();
    for (lifted.segments.items) |unused| emptyLift(scene, unused);
}

/// Readies `tape` to place what a view mounted in one of its slots hands
/// it, as `Tape.appendPosition` readies a tape that positions an element:
/// a position scratch, and a list of transforms, empty or not, which takes
/// the tape to the paint that orders stacking contexts. The window calls it
/// on the parent of a view whose hands changed, and paints the parent.
pub fn readyHost(gpa: Allocator, tape: *Tape) Allocator.Error!void {
    const layout_scratch = tape.layout_scratch orelse made: {
        const made = try gpa.create(Tape.LayoutScratch);
        made.* = .{ .gpa = gpa };
        tape.layout_scratch = made;
        break :made made;
    };
    if (tape.transforms == null) {
        const made = try gpa.create(std.ArrayList(Tape.Transform));
        made.* = .empty;
        tape.transforms = made;
    }
    const positions = layout_scratch.position orelse made: {
        const made = try gpa.create(position.Scratch);
        made.* = .{ .gpa = gpa };
        layout_scratch.position = made;
        break :made made;
    };
    positions.has_lifts = true;
}

/// Places what `proxy` paints in `out` after its records so far, faded by
/// `alpha`: where the view of its slot has its origin, moved by what the
/// proxy's origin says. A `fixed` element, which only the root places,
/// stands against the window along each axis where it does not keep its
/// static position, and the root's origin is the window's.
fn placeProxy(gpa: Allocator, tape: *const Tape, out: *Segment, proxy: position.Proxy, alpha: f32) Allocator.Error!?Rect {
    const at = slotOrigin(tape, proxy.node);
    var origin: Point = .{ .x = at.x + proxy.origin.x, .y = at.y + proxy.origin.y };
    if (proxy.is_fixed) {
        if (!proxy.is_static[0]) origin.x = 0;
        if (!proxy.is_static[1]) origin.y = 0;
    }
    try out.children.ensureUnusedCapacity(gpa, 1);
    out.children.appendAssumeCapacity(.{ .segment = proxy.segment, .before = @intCast(out.records.items.len), .origin = origin, .opacity = alpha });
    return null;
}

/// Paints what the element of decor `index` of `tape`, that of view `view`, does
/// before its records where it fades or goes into a texture. It is in a walk in
/// tree order that writes to `segment`, whose index is `at`, and that gave the
/// element `alpha`, by which its records fade apart. One that paints whole opens
/// its group here, inside which `alpha` is 1. Returns whether it or a later one
/// goes over what comes after it, which only a walk of the steps of
/// `position.plan` paints. Out of line, as few elements fade.
noinline fn paintFade(scene: *Scene, gpa: Allocator, tape: *Tape, view: u32, segment: *Segment, at: u32, index: u32, has_look: bool, alpha: *f32) Allocator.Error!bool {
    const decor = &tape.decors.items[index];
    if (view != root_segment and decor.node == 0) scene.mounted.is_used = true;
    if (isFirstGroup(tape, index) and try covering.groupsCoverLater(scene, gpa, tape, view, index)) return true;
    if (!fade.isWhole(tape, decor)) return false;
    const faded = alpha.*;
    alpha.* = 1;
    decor.alpha = 1;
    if (has_look) {
        const target = &tape.targets.items[tape.targetOf(decor.node).?];
        // The record that opens a group comes before the element's.
        target.record += 1;
        target.alpha = 1;
    }
    try openGroup(scene, gpa, tape, segment, at, decor, faded);
    return false;
}

/// Whether the element of decor `index` of `tape` may be the first one that shows
/// in a group and that a walk meets.
inline fn isFirstGroup(tape: *const Tape, index: u32) bool {
    const decors = tape.decors.items;
    if (!decors[index].isShownInGroup()) return false;
    var at = index;
    while (at != 0) {
        at -= 1;
        if (!decors[at].isShownInGroup()) continue;
        // The walk passes over a hidden one.
        const scratch = tape.layout_scratch orelse return false;
        return scratch.block.hidden.items.len != 0;
    }
    return true;
}

/// Whether the element of decor `found` of `tape` opens a group for an effect
/// or to fade as one picture. Its decor says `apart` until the group opens.
inline fn opensGroup(tape: *Tape, found: u32) bool {
    const decor = &tape.decors.items[found];
    if (decor.opacity == 1 and !decor.isGroup()) return false;
    decor.opened = Tape.Decor.apart;
    return fade.isWhole(tape, decor);
}

/// How deep effect groups nest in a tape that positions an element. One
/// deeper paints its records with no effect of its own.
const max_stacked_groups = 16;

/// Whether a `group_open` opened one of `groups` for element `node`, whose own
/// step then opens none. Gives its decor back the record of the group, which
/// `opensGroup` forgets. Out of line, as few elements have a group.
noinline fn isOpenApart(groups: []const StackedGroup, tape: *Tape, node: u32) bool {
    var is_open = false;
    for (groups) |group| {
        if (!group.is_apart or group.node != node) continue;
        if (group.decor != Tape.Decor.none) tape.decors.items[group.decor].opened = group.open;
        is_open = true;
    }
    return is_open;
}

/// Opens in segment `index` the groups of the element of `step`, a `group_open`
/// with the plan's `alpha`, past the first `count` of `groups`, and returns how
/// many are then open. `isolating` is as `paintStacked` has it.
noinline fn openApart(
    scene: *Scene,
    gpa: Allocator,
    tape: *Tape,
    segment: *Segment,
    index: u32,
    groups: *[max_stacked_groups]StackedGroup,
    count: usize,
    isolating: []const u32,
    step: position.Step,
    alpha: f32,
    is_held: bool,
) Allocator.Error!usize {
    const node = step.index;
    const depth: u32 = @intCast(tape.positionScratch().?.pending.items.len);
    var open_groups = count;
    if (tape.decorOf(node)) |found| if (open_groups < groups.len and opensGroup(tape, found)) {
        try openGroup(scene, gpa, tape, segment, index, &tape.decors.items[found], step.alpha);
        try reserveAll(gpa, tape, segment);
        groups[open_groups] = .{ .node = node, .decor = found, .open = tape.decors.items[found].opened, .depth = depth, .is_held = is_held, .is_apart = true, .alpha = alpha };
        if (!is_held) groups[open_groups].run = try openFilterRun(scene, gpa, tape, segment, index, found);
        open_groups += 1;
    };
    if (open_groups < groups.len and std.mem.findScalar(u32, isolating, node) != null) {
        const open = try openIsolated(scene, gpa, segment, index, tape.nodes.items(.rect)[node]);
        try reserveAll(gpa, tape, segment);
        groups[open_groups] = .{ .node = node, .open = open, .depth = depth, .is_held = is_held, .is_apart = true, .alpha = if (open_groups != 0) groups[open_groups - 1].alpha else 1 };
        open_groups += 1;
    }
    return open_groups;
}

/// An effect group that `paintStacked` has opened.
const StackedGroup = struct {
    node: u32,
    /// Its element's decor, as an index into the tape's `decors`, or
    /// `Tape.Decor.none` for a group that isolates alone.
    decor: u32 = Tape.Decor.none,
    /// The record of its segment that opens it, for one that isolates alone or
    /// `is_apart`.
    open: u32 = undefined,
    /// The product of its alpha and that of each group around it.
    alpha: f32,
    /// How many runs were open when it opened, which a step that closes a
    /// run opened before it ends it at.
    depth: u32,
    /// Whether a plane holds it, so that its records are in the view's plane
    /// segment.
    is_held: bool = false,
    /// Whether a `group_open` opened it, so that a `group_close` ends it, and
    /// clips from outside of its element open inside it.
    is_apart: bool = false,
    /// The run of what a filter of its element spreads, or `Tape.Clip.none`.
    run: u32 = Tape.Clip.none,

    /// Whether the group's stacking context ends before `step`: a step
    /// that paints an element outside the group's element, opens a run for
    /// one, closes a run that was open before the group, starts the top
    /// layer, or starts or ends what the view hands on.
    /// `may_be_apart` says that a `group_open` may have opened it.
    fn endsAt(group: StackedGroup, comptime may_be_apart: bool, tape: *const Tape, scratch: *const position.Scratch, step: position.Step) bool {
        const node = group.node;
        const end = tape.nodes.items(.end)[node];
        const element: u32 = switch (step.kind) {
            .own, .floor, .cut, .cell, .borders, .rules => step.index,
            .copy => tape.clips.items[step.index].node,
            .sticky => scratch.stickies.items[step.index].node,
            .outline => scratch.outlines.items[step.index].node,
            .open => return false,
            // A lift's segment, the top layer and what is handed on stand
            // outside every group of the view's segment.
            .top, .lift_open, .lift_close, .forward => return true,
            .close => return scratch.pending.items.len == group.depth,
            .lift => scratch.proxies.items[step.index].node,
            .plane_open => tape.declaredTransforms()[step.index].node,
            // A plane that closes ends the groups that opened in it.
            .plane_close => return group.is_held and node >= tape.declaredTransforms()[step.index].node,
            .group_open => if (may_be_apart) step.index else unreachable,
            .group_close => return if (may_be_apart) step.index <= node else unreachable,
        };
        // The clips from outside of its element open inside a group apart.
        if (may_be_apart and group.is_apart) return false;
        return element < node or element >= end;
    }

    /// Closes the group and returns a rectangle that holds what it draws.
    fn close(stacked: StackedGroup, scene: *Scene, gpa: Allocator, system: anytype, tape: *Tape, segment: *Segment, index: u32) Allocator.Error!Rect {
        if (stacked.run != Tape.Clip.none) filter_reach.close(segment, stacked.run);
        if (stacked.decor != Tape.Decor.none) return closeGroup(scene, gpa, system, tape, segment, index, !stacked.is_held, &tape.decors.items[stacked.decor]);
        const bounds = boundsOfGroup(tape, segment, stacked.open, stacked.node);
        const group = segment.records.items[stacked.open].groupOf().?.index;
        try segment.records.append(gpa, .group(group, tape.nodes.items(.rect)[stacked.node], .close));
        segment.records.items[stacked.open].rect = bounds;
        scene.effects.items[index].groups.items[group].bounds = bounds;
        holdViews(scene, segment, index, group, bounds, null);
        return bounds;
    }
};

/// Finds the stacking contexts of `tape`, painted into segment `index`,
/// whose descendants blend with what is behind them, and which draw into a
/// group so that nothing outside mixes (compositing-1 §csscompositingrules_CSS).
/// Those whose effects make a group anyway are left out, and so are those
/// whose blended descendants lie on an opaque background, over which they
/// mix to the same colors. Finds too the elements whose `will-change` roots
/// what a backdrop filter inside them sees. Returns the part of `out` it
/// filled, with no more than fit.
fn isolatingContexts(tape: *const Tape, scratch: *const position.Scratch, index: u32, out: *[max_stacked_groups]u32) []const u32 {
    var len: usize = 0;
    for (tape.decors.items) |*decor| {
        if (!decor.effect.blend.mixes() or decor.node == 0) continue;
        const member = scratch.member.items[decor.node];
        if (member == position.none) continue;
        const context = scratch.stacked.items[member].context;
        if (context == position.none) continue;
        if (context == 0 and index != root_segment and position.rootLevel(tape) == null) continue;
        if (tape.decorOf(context)) |found| if (fade.isWhole(tape, &tape.decors.items[found])) continue;
        if (std.mem.findScalar(u32, out[0..len], context) != null or isOnOpaque(tape, decor.node, context)) continue;
        if (len == out.len) break;
        out[len] = context;
        len += 1;
    }
    if (mayRootBackdrops(tape)) for (tape.decors.items) |*decor| {
        if (decor.effect.backdrop_filter.len == 0) continue;
        const root = backdropRootOf(tape, decor.node) orelse continue;
        if (std.mem.findScalar(u32, out[0..len], root) != null) continue;
        if (len == out.len) break;
        out[len] = root;
        len += 1;
    };
    return out[0..len];
}

/// Whether `tape` holds a filter and an element whose `will-change` roots what
/// a backdrop filter inside it sees.
fn mayRootBackdrops(tape: *const Tape) bool {
    if (!tape.hasFilter()) return false;
    return for (tape.declaredTransforms()) |*declared| {
        if (declared.individual.will_change.roots_backdrop) break true;
    } else false;
}

/// The nearest element around element `n` of `tape` whose `will-change` roots
/// what the backdrop filter of `n` sees, or null when none does or an element
/// between them draws into a texture, which does so too.
fn backdropRootOf(tape: *const Tape, n: u32) ?u32 {
    const parents = tape.nodes.items(.parent);
    var at = n;
    while (parents[at] != at) {
        at = parents[at];
        if (tape.decorOf(at)) |found| if (fade.isWhole(tape, &tape.decors.items[found])) return null;
        const declared = tape.transformOf(at) orelse continue;
        if (tape.declaredTransforms()[declared].individual.will_change.roots_backdrop) return at;
    }
    return null;
}

/// Whether an opaque background, of `context` or of an element between it
/// and `node` inside it, covers `node` and what is inside `node`.
fn isOnOpaque(tape: *const Tape, node: u32, context: u32) bool {
    const nodes = tape.nodes.slice();
    const rects = nodes.items(.rect);
    var covered = rects[node];
    for (rects[node..nodes.items(.end)[node]]) |rect| covered = hull(covered, rect);
    var at = node;
    while (at != context) {
        at = nodes.items(.parent)[at];
        const look = nodes.items(.paint)[at];
        if (look.background.a != 255 or !std.meta.eql(look.radius, .{})) continue;
        const rect = rects[at];
        if (covered.x < rect.x or covered.y < rect.y or covered.x + covered.w > rect.x + rect.w or covered.y + covered.h > rect.y + rect.h) continue;
        const decor = tape.decors.items[tape.decorOf(at) orelse return true];
        const layers_below = decor.effect.backgrounds;
        if (decor.opacity >= 1 and (layers_below.len == 0 or layers_below[layers_below.len - 1].clip == .border_box)) return true;
    }
    return false;
}

/// Opens the run of `filter_reach.open` for the group that decor `decor` of `tape`
/// just opened in `segment`, segment `index`, and returns it, or
/// `Tape.Clip.none` when the filter of its element spreads nothing.
fn openFilterRun(scene: *Scene, gpa: Allocator, tape: *const Tape, segment: *Segment, index: u32, decor: u32) Allocator.Error!u32 {
    const opened = &tape.decors.items[decor];
    if (opened.effect.filter.len == 0) return Tape.Clip.none;
    const reach = style.Filter.reachOf(opened.effect.filter, scene.filters);
    if (!(reach > 0)) return Tape.Clip.none;
    const groups = scene.effects.items[index].groups.items;
    groups[groups.len - 1].reach = reach;
    const run = try filter_reach.open(scene, gpa, segment, tape.nodes.items(.rect)[opened.node], reach);
    try segment.records.ensureTotalCapacity(gpa, segment.records.items.len + tape.nodes.len + tape.decors.items.len);
    return run;
}

/// Opens a group of no effect in segment `index`, for a stacking context
/// whose border box is `rect`, and returns the record that opens it.
fn openIsolated(scene: *Scene, gpa: Allocator, segment: *Segment, index: u32, rect: Rect) Allocator.Error!u32 {
    if (scene.effects.items.len <= index) try growEffects(scene, gpa, index);
    const groups = &scene.effects.items[index].groups;
    try groups.append(gpa, .{ .box = rect, .radii = .{}, .opened = @intCast(segment.records.items.len), .first_child = @intCast(segment.children.items.len) });
    try segment.records.append(gpa, .group(@intCast(groups.items.len - 1), rect, .open));
    return @intCast(segment.records.items.len - 1);
}

/// Opens a run of `segment` that moves what it holds by `origin` and cuts
/// it by `rect`, at the records and children painted so far.
pub fn openRun(segment: *Segment, origin: Point, rect: Rect) void {
    segment.clips.appendAssumeCapacity(.{
        .first = @intCast(segment.records.items.len),
        .end = 0,
        .first_child = @intCast(segment.children.items.len),
        .end_child = 0,
        .end_clip = 0,
        .origin = origin,
        .rect = rect,
    });
}

/// Carries out `step`, a `cell` or a `borders` of `position.plan`, and returns a
/// rectangle that holds what it paints, or null for nothing. Out of line, so
/// that `paintStacked` holds nothing for a table in its registers.
noinline fn paintTableStep(gpa: Allocator, tape: *const Tape, out: *Segment, pending: *std.ArrayList(u32), step: position.Step) Allocator.Error!?Rect {
    if (step.kind == .borders) return paintBorders(gpa, tape, out, step.index, step.alpha);
    const rect = tape.nodes.items(.rect)[step.index];
    pending.appendAssumeCapacity(@intCast(out.clips.items.len));
    openRun(out, .{}, rect);
    out.stacking.sources.appendAssumeCapacity(position.none);
    return rect;
}

/// Marks an index in `position.Scratch.pending` as a run of the plane
/// segment, in `Spatial.runs`, rather than a run of the segment written to.
const held_mark: u32 = 1 << 31;

/// Carries out `step` of `position.plan` inside a plane, for `paintStacked`
/// with planes: what it paints goes to `held`, the view's plane segment,
/// where it moves nothing of the view's bounds and forgets where its
/// records are, as `paintPlanes` has an element inside a plane do. A run it
/// opens is a run of `spatial` that reads its origin from a run of `view`
/// that holds nothing, which a scroll moves by the run's source as it
/// moves any other, and `pending` keeps the plane's run, marked by
/// `held_mark`. Nothing that a view hands, and no top layer, stands inside
/// a plane. `found` is the decor of the element of an `own` step, as
/// `paintAnyOwn` takes it.
fn paintHeldStep(
    comptime broken: bool,
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    view: *Segment,
    held: *Segment,
    spatial: *Spatial,
    segments: []const u32,
    step: position.Step,
    found: u32,
) @TypeOf(system.*).Error!void {
    const scratch = tape.positionScratch().?;
    switch (step.kind) {
        .own => {
            _ = if (broken)
                try scene_fragments.paintOwn(false, scene, gpa, system, frame, tape, .{ .segment = held, .view = view, .spatial = spatial }, segments, step.index, step.alpha)
            else if (found == Tape.Decor.none)
                try paintUndecorated(false, scene, gpa, system, frame, tape, held, segments, step.index, step.alpha)
            else
                try paintAnyOwn(false, scene, gpa, system, frame, tape, held, segments, step.index, found, step.alpha);
            if (tape.bullets != null) try paintHeldBullet(scene, gpa, system, tape, held, step.index);
            forgetHeld(tape, step.index);
        },
        .borders => _ = try paintBorders(gpa, tape, held, step.index, step.alpha),
        .rules => _ = try gap_rules.paint(gpa, tape, held, step.index, step.alpha, scene.scale),
        .outline => _ = try late_outlines.paint(scene, gpa, tape, held, spatial.segment, scratch.outlines.items[step.index], step.alpha),
        .cell => try openHeldRun(gpa, view, held, spatial, &scratch.pending, .clip, .{}, tape.nodes.items(.rect)[step.index], position.none, false),
        .open => {
            const clip = scratch.clip_of.items[step.index];
            const rect = measureClip(scene, tape, clip);
            const placed = tape.clips.items[clip].placed(scene.scale);
            const is_slot = tape.nodes.items(.kind)[step.index] == .slot;
            const group = try plane_clip.open(scene, gpa, tape, held, spatial.segment, &tape.clips.items[clip], is_slot);
            try openHeldRun(gpa, view, held, spatial, &scratch.pending, .clip, .{ .x = -placed.x, .y = -placed.y }, rect, clip, is_slot);
            spatial.runs.items[spatial.runs.items.len - 1].group = group;
        },
        .copy => {
            const rect = measureClip(scene, tape, step.index);
            const placed = tape.clips.items[step.index].placed(scene.scale);
            const group = try plane_clip.open(scene, gpa, tape, held, spatial.segment, &tape.clips.items[step.index], false);
            try openHeldRun(gpa, view, held, spatial, &scratch.pending, .clip, .{ .x = -placed.x, .y = -placed.y }, rect, step.index, false);
            spatial.runs.items[spatial.runs.items.len - 1].group = group;
        },
        .sticky => {
            const sticky = scratch.stickies.items[step.index];
            const port, _ = position.portOf(tape, sticky, scene.scale);
            const run: u32 = @intCast(view.clips.items.len);
            try openHeldRun(gpa, view, held, spatial, &scratch.pending, .sticky, position.offsetOf(tape, sticky, scene.scale), everywhere, position.none, false);
            for ([2]*Segment{ view, held }) |segment| {
                segment.stacking.stickies.?.appendAssumeCapacity(.{ .run = run, .clip = sticky.clip, .first = @intCast(segment.records.items.len), .sticky = sticky, .port = port, .scale = scene.scale });
            }
        },
        .floor => try openHeldRun(gpa, view, held, spatial, &scratch.pending, .clip, .{}, css_clamp.shownOf(tape, step.index).?, position.none, false),
        .cut => try openHeldRun(gpa, view, held, spatial, &scratch.pending, .clip, .{}, position.cutOf(tape, step.index).?, position.none, false),
        .close => {
            const run = scratch.pending.pop().? & ~held_mark;
            const closed = &spatial.runs.items[run];
            closed.end = @intCast(held.records.items.len);
            closed.end_child = @intCast(held.children.items.len);
            closed.end_run = @intCast(spatial.runs.items.len);
            if (closed.group != plane_clip.none) try plane_clip.close(scene, gpa, tape, held, spatial.segment, run, closed.group);
        },
        .lift => _ = try placeProxy(gpa, tape, held, scratch.proxies.items[step.index], step.alpha),
        .plane_open => if (broken) try scene_fragments.openPlane(gpa, tape, view, held, spatial, &scene.animations, step.index) else try openPlane(gpa, tape, view, held, spatial, &scene.animations, step.index),
        .plane_close => {
            if (broken) scene_fragments.closePlane(tape, held, spatial, step.index) else closePlane(tape, held, spatial, step.index);
            // Here and not in `closePlane`, which a tape that sticks nothing
            // calls too.
            const plane = &spatial.planes.items[tape.declaredTransforms()[step.index].plane];
            if (plane.outline.w > 0) plane.outline = reachOfStuck(tape, held, spatial.runs.items[plane.run].first, plane.outline);
        },
        .group_open, .group_close => {},
        .top, .lift_open, .lift_close, .forward => unreachable,
    }
}

/// Opens a run of kind `kind` inside a plane, for `paintHeldStep`: in
/// `view`, a run that holds nothing, at `origin`, whose source for a scroll
/// is `source`, and in `spatial`, a run of `held` cut by `rect` that reads
/// that run's origin. With `is_slot`, the run is the clip of a slot, whose
/// view is the child just added to `held`. The run in `view` reaches
/// `everywhere`, as `paintPlanes` makes one.
fn openHeldRun(gpa: Allocator, view: *Segment, held: *Segment, spatial: *Spatial, pending: *std.ArrayList(u32), kind: PlaneRun.Kind, origin: Point, rect: Rect, source: u32, is_slot: bool) Allocator.Error!void {
    const run: u32 = @intCast(view.clips.items.len);
    const records: u32 = @intCast(view.records.items.len);
    const children: u32 = @intCast(view.children.items.len);
    view.clips.appendAssumeCapacity(.{ .first = records, .end = records, .first_child = children, .end_child = children, .end_clip = run + 1, .origin = origin, .rect = everywhere });
    view.stacking.sources.appendAssumeCapacity(source);
    pending.appendAssumeCapacity(held_mark | @as(u32, @intCast(spatial.runs.items.len)));
    try spatial.runs.append(gpa, .{
        .first = @intCast(held.records.items.len),
        .end = 0,
        .first_child = @intCast(held.children.items.len - @intFromBool(is_slot)),
        .end_child = 0,
        .end_run = 0,
        .kind = kind,
        .index = run,
        .rect = rect,
    });
}

/// Gives `segment` room for a record of each element and each decor of `tape`
/// again, after an element took more than its own. What paints it leaves room
/// for the elements after it alone, and paint by the steps of `position.plan`
/// may take one before it next.
pub fn reserveAll(gpa: Allocator, tape: *const Tape, segment: *Segment) Allocator.Error!void {
    try segment.records.ensureTotalCapacity(gpa, segment.records.items.len + tape.nodes.len + tape.decors.items.len);
}

/// Paints element `n` of `tape` alone, faded by `alpha`, as `paintTape`
/// paints it in its run, and returns a rectangle that holds what it drew, or
/// null when it drew nothing. An element with a look always has a record,
/// and its target learns where. `segment` is one of the scene's, and
/// `has_runs` says that it holds the element's runs, as the segment of a
/// plane does not.
pub fn paintOwn(
    comptime has_runs: bool,
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    segment: *Segment,
    segments: []const u32,
    n: u32,
    alpha: f32,
) @TypeOf(system.*).Error!?Rect {
    if (tape.decorOf(n)) |found| return paintAnyOwn(has_runs, scene, gpa, system, frame, tape, segment, segments, n, found, alpha);
    return paintUndecorated(has_runs, scene, gpa, system, frame, tape, segment, segments, n, alpha);
}

/// `paintOwn` for an element with no decor. Each argument that every box
/// passes costs it two instructions.
fn paintUndecorated(
    comptime has_runs: bool,
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    segment: *Segment,
    segments: []const u32,
    n: u32,
    alpha: f32,
) @TypeOf(system.*).Error!?Rect {
    // Most elements with a step of their own are boxes with a look alone.
    const is_plain = tape.nodes.items(.kind)[n] == .box and alpha == 1 and tape.targetOf(n) == null and
        tape.declaredParagraphs().len == 0 and substitutesOf(tape) == null;
    if (!is_plain) return paintAnyOwn(has_runs, scene, gpa, system, frame, tape, segment, segments, n, Tape.Decor.none, alpha);
    const look = &tape.nodes.items(.paint)[n];
    const rect = tape.nodes.items(.rect)[n];
    if (!showsLook(look)) return null;
    segment.records.appendAssumeCapacity(lookQuad(look, rect));
    return rect;
}

/// What `paintOwnRun` painted: how many steps, and the corners of a rectangle
/// that holds what they drew, inside out for nothing.
const OwnRun = struct { len: usize, low: @Vector(2, f32), high: @Vector(2, f32) };

/// Paints the `own` steps that `steps` starts with, for a tape with no decor,
/// as `paintOwn` paints each. Out of line, so that nothing else `paintStacked`
/// holds takes a register in its loop.
noinline fn paintOwnRun(
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    segment: *Segment,
    segments: []const u32,
    steps: []const position.Step,
) @TypeOf(system.*).Error!OwnRun {
    var low: @Vector(2, f32) = @splat(std.math.inf(f32));
    var high: @Vector(2, f32) = @splat(-std.math.inf(f32));
    const len = for (steps, 0..) |step, i| {
        if (step.kind != .own) break i;
        const rect = try @call(.always_inline, paintUndecorated, .{ true, scene, gpa, system, frame, tape, segment, segments, step.index, step.alpha }) orelse continue;
        low = @min(low, @Vector(2, f32){ rect.x, rect.y });
        high = @max(high, @Vector(2, f32){ rect.x + rect.w, rect.y + rect.h });
    } else steps.len;
    return .{ .len = len, .low = low, .high = high };
}

/// `paintOwnRun` for a tape with decors, up to the first element that opens a
/// group. `runs` is how many runs of clips the steps of the tape open.
noinline fn paintAnyRun(
    comptime curves: bool,
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    segment: *Segment,
    segments: []const u32,
    steps: []const position.Step,
    runs: usize,
) @TypeOf(system.*).Error!OwnRun {
    var low: @Vector(2, f32) = @splat(std.math.inf(f32));
    var high: @Vector(2, f32) = @splat(-std.math.inf(f32));
    const has_plain = tape.declaredParagraphs().len == 0 and substitutesOf(tape) == null;
    const len = for (steps, 0..) |*step, i| {
        if (step.kind != .own) break i;
        const found = tape.decorOf(step.index) orelse Tape.Decor.none;
        if (found != Tape.Decor.none and opensGroup(tape, found)) break i;
        const first_run = if (curves) segment.clips.items.len else {};
        const drawn = if (has_plain and found == Tape.Decor.none)
            try paintUndecorated(true, scene, gpa, system, frame, tape, segment, segments, step.index, step.alpha)
        else
            try paintAnyOwn(true, scene, gpa, system, frame, tape, segment, segments, step.index, found, step.alpha);
        if (curves and segment.clips.items.len != first_run) try reserveRuns(gpa, segment, runs);
        const rect = drawn orelse continue;
        low = @min(low, @Vector(2, f32){ rect.x, rect.y });
        high = @max(high, @Vector(2, f32){ rect.x + rect.w, rect.y + rect.h });
    } else steps.len;
    return .{ .len = len, .low = low, .high = high };
}

/// Makes room for `runs` more runs of clips in `segment`, after an element that
/// took some which no step opened, as a contoured one does.
noinline fn reserveRuns(gpa: Allocator, segment: *Segment, runs: usize) Allocator.Error!void {
    try segment.clips.ensureTotalCapacity(gpa, segment.clips.items.len + runs);
    try segment.stacking.sources.ensureTotalCapacity(gpa, segment.stacking.sources.items.len + runs);
}

/// Whether an element of `look` shows its background or a border.
inline fn showsLook(look: *const Tape.Paint) bool {
    return look.background.a != 0 or (look.border_color.a != 0 and hasBorder(look.border_widths));
}

/// The quad of an element of `look` whose border box is `rect`.
inline fn lookQuad(look: *const Tape.Paint, rect: Rect) Record {
    return .quad(.{
        .rect = rect,
        .background = look.background,
        .border_color = look.border_color,
        .border_widths = look.border_widths,
        .corner_radii = look.radius,
    });
}

/// `paintOwn` for an element that may be more than a box with a look, whose
/// decor is `found`, as an index into `decors`, or `Tape.Decor.none`. Out of
/// line, so that `paintUndecorated` saves no register for it.
noinline fn paintAnyOwn(
    comptime has_runs: bool,
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    segment: *Segment,
    segments: []const u32,
    n: u32,
    found: u32,
    alpha: f32,
) @TypeOf(system.*).Error!?Rect {
    const nodes = tape.nodes.slice();
    const first = segment.records.items.len;
    const target: ?*Tape.Target = if (tape.targetOf(n)) |at| &tape.targets.items[at] else null;
    const has_look = if (target) |pointed| pointed.flags.hasAny(.looks) else false;
    var drawn: ?Rect = null;
    const substitute = if (substitutesOf(tape)) |tables| tables.substituteOf(n) else null;
    if (substitute != null and (found == Tape.Decor.none or !tape.decors.items[found].isGroup())) {
        if (found != Tape.Decor.none) {
            tape.decors.items[found].alpha = alpha;
            drawn = try paintSubstituteDecor(scene, gpa, system, frame, tape, segment, indexOf(scene, segment), n, substitute.?, tape.decors.items[found], has_look, 0);
            try reserveAll(gpa, tape, segment);
        } else if (substitute.?.has_contour) {
            drawn = try paintUnderContours(scene, gpa, tape, segment, indexOf(scene, segment), substitute.?, nodes.items(.paint)[n], has_look, nodes.len + tape.decors.items.len);
        } else drawn = try paintSubstitute(gpa, segment, substitutesOf(tape).?, substitute.?, nodes.items(.paint)[n], has_look, nodes.len + tape.decors.items.len);
    } else if (found != Tape.Decor.none) {
        const decor = &tape.decors.items[found];
        if (decor.opacity != 1) decor.alpha = alpha;
        const own: Runs.Run = .{ .kind = .decor, .start = n, .end = n + 1, .decor = found, .has_look = has_look };
        const index = indexOf(scene, segment);
        drawn = if (inline_fragments.iterate(tape, n, scene.scale)) |pieces|
            try paintPieces(scene, gpa, system, frame, tape, segment, index, has_runs, segments, own, alpha, pieces)
        else if (Tape.paintedContourOf(nodes.items(.paint), decor)) |declared|
            try paintContoured(scene, gpa, system, frame, tape, segment, index, segments, own, declared, alpha)
        else
            try paintDecorated(scene, gpa, system, frame, tape, segment, index, segments, own, alpha);
        try reserveAll(gpa, tape, segment);
    } else if (inlineBoxOf(tape, n)) |p| {
        drawn = try paintInlineBox(scene, gpa, tape, segment, p, n, has_look);
        try reserveAll(gpa, tape, segment);
    } else {
        const look = &nodes.items(.paint)[n];
        const rect = nodes.items(.rect)[n];
        if (has_look or showsLook(look)) {
            segment.records.appendAssumeCapacity(lookQuad(look, rect));
            drawn = rect;
        }
        switch (nodes.items(.kind)[n]) {
            .box => {},
            .slot => try appendChild(gpa, &nodes, segment, segments, n, rect, alpha),
            .text => {
                // A text that layout cut around floats is cut so again for
                // its paint, and its line is put back for other texts after.
                const around = text_element.aroundOf(tape, n);
                const payload = nodes.items(.payload)[n];
                if (around) |areas| try text_element.cutAround(system, gpa, tape, payload, rect, frame, scene.scale, areas);
                defer if (around != null) text_element.forgetAround(system, tape, payload);
                var paragraphs: InlineCursor = .{ .declared = tape.declaredParagraphs(), .ends = nodes.items(.end) };
                const holder = lineHolderOf(tape, n);
                const in_float = holder == .none;
                // A run of a paragraph inside a float or an atomic inline
                // paints from that paragraph's lines, where the cursor
                // starts.
                if (holder == .paragraph) paragraphs.next = holder.paragraph;
                const start = segment.records.items.len;
                var text_rect = if (tape.decorations != null or tape.text_shadows != null or hasLinedTexts(tape))
                    try paintLinedText(scene, gpa, system, frame, tape, segment, if (in_float) null else &paragraphs, n)
                else if (in_float)
                    try paintText(scene, gpa, system, frame, tape, segment, n)
                else
                    try paintInlineText(scene, gpa, system, frame, tape, segment, &paragraphs, n);
                if (!in_float and position.hasShift(tape)) text_rect = moveRun(tape, segment, &paragraphs, n, start, text_rect);
                drawn = if (drawn) |inside| hull(inside, text_rect) else text_rect;
                try reserveAll(gpa, tape, segment);
            },
            .icon => if (try paintIcon(scene, gpa, system, tape, segment, n)) |icon_rect| {
                drawn = if (drawn) |inside| hull(inside, icon_rect) else icon_rect;
            },
        }
    }
    if (has_look) {
        const is_drawn = segment.records.items.len != first;
        target.?.record = if (is_drawn) @intCast(lookRecord(segment, tape, n) orelse (first + laterShadows(segment.records.items[first..]))) else Tape.Target.no_record;
        target.?.alpha = alpha;
    }
    if (alpha != 1) {
        for (segment.records.items[first..]) |*record| record.* = record.faded(alpha);
    }
    return drawn;
}

/// Paints text element `n` of `tape` where layout put it, for the walk of
/// `paintPlanes`, which takes its elements one by one: a run of a
/// paragraph from its paragraph's lines, a text that layout cut around
/// floats cut so again, and any other text as a text paints, each with the
/// lines of the elements around it. Returns a rectangle that holds what it
/// drew. `paintOwn` keeps its own copy of this code: a call from it, in
/// line or not, costs each positioned box five to eight instructions.
inline fn paintLaidText(
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    segment: *Segment,
    n: u32,
) @TypeOf(system.*).Error!Rect {
    const nodes = tape.nodes.slice();
    const rect = nodes.items(.rect)[n];
    // A text that layout cut around floats is cut so again for its paint,
    // and its line is put back for other texts after.
    const around = text_element.aroundOf(tape, n);
    const index = nodes.items(.payload)[n];
    if (around) |areas| try text_element.cutAround(system, gpa, tape, index, rect, frame, scene.scale, areas);
    defer if (around != null) text_element.forgetAround(system, tape, index);
    var paragraphs: InlineCursor = .{ .declared = tape.declaredParagraphs(), .ends = nodes.items(.end) };
    const holder = lineHolderOf(tape, n);
    const in_float = holder == .none;
    // A run of a paragraph inside a float or an atomic inline paints from
    // that paragraph's lines, where the cursor starts.
    if (holder == .paragraph) paragraphs.next = holder.paragraph;
    const start = segment.records.items.len;
    const drawn = if (tape.decorations != null or tape.text_shadows != null or hasLinedTexts(tape))
        try paintLinedText(scene, gpa, system, frame, tape, segment, if (in_float) null else &paragraphs, n)
    else if (in_float)
        try paintText(scene, gpa, system, frame, tape, segment, n)
    else
        try paintInlineText(scene, gpa, system, frame, tape, segment, &paragraphs, n);
    return if (!in_float and position.hasShift(tape)) moveRun(tape, segment, &paragraphs, n, start, drawn) else drawn;
}

/// Forgets where the records of every element inside an element whose
/// `display` is `none` are, since paint passes over them: those of a look,
/// of a text and of an icon, which a look or a tint would otherwise rewrite
/// in the view's segment.
fn forgetHidden(tape: *Tape, hidden: []const u32) void {
    const ends = tape.nodes.items(.end);
    var targets = tape.targets.items;
    for (hidden) |first| {
        for (first..ends[first]) |n| switch (tape.nodes.items(.kind)[n]) {
            .text => {
                const run = &tape.texts.items[tape.nodes.items(.payload)[n]];
                run.first_record = 0;
                run.end_record = 0;
            },
            .icon => tape.icons.items[tape.nodes.items(.payload)[n]].record = Tape.Target.no_record,
            .box, .slot => {},
        };
        while (targets.len != 0 and targets[0].node < first) targets = targets[1..];
        while (targets.len != 0 and targets[0].node < ends[first]) : (targets = targets[1..]) targets[0].record = Tape.Target.no_record;
    }
}

/// `paint` for a tape that has a decor when `decorated` is true, and has
/// none otherwise. With `hiding`, the tape has elements whose `display` is
/// `none`, and the walk passes over each with everything inside it. With
/// `inlined`, the tape declares a paragraph, whose runs and inline boxes
/// paint where its lines put them.
fn paintTape(
    comptime decorated: bool,
    comptime hiding: bool,
    comptime inlined: bool,
    comptime tabled: bool,
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    index: u32,
    segments: []const u32,
) @TypeOf(system.*).Error!void {
    const segment = &scene.segments.items[index];
    const nodes = tape.nodes.slice();
    // Room for a quad for each element and a shadow for each decor. A text
    // takes more and gives the elements after it their room back.
    try segment.records.ensureTotalCapacity(gpa, nodes.len + tape.decors.items.len);
    try segment.clips.ensureTotalCapacity(gpa, tape.clips.items.len);
    segment.records.clearRetainingCapacity();
    segment.children.clearRetainingCapacity();
    segment.clips.clearRetainingCapacity();
    if (decorated) segment.effect_looks.clearRetainingCapacity();
    segment.generation +%= 1;

    var low: @Vector(2, f32) = @splat(std.math.inf(f32));
    var high: @Vector(2, f32) = @splat(-std.math.inf(f32));
    const kinds = nodes.items(.kind);
    const looks = nodes.items(.paint);
    const rects = nodes.items(.rect);
    var runs: Runs = .{
        .targets = tape.targets.items,
        .decors = tape.decors.items,
        .clips = tape.clips.items,
        .ends = nodes.items(.end),
        .kinds = if (decorated) kinds else &.{},
        .len = nodes.len,
        // Every text of a tape whose texts cast shadows or have emphasis marks
        // paints as one inside an element that decorates text does, so
        // that a walk of any other tape pays nothing at its texts.
        .lines = if (decorated) @intFromBool(tape.text_shadows != null or hasLinedTexts(tape)) else 0,
    };
    if (hiding) {
        runs.hidden = tape.layout_scratch.?.block.hidden.items;
        forgetHidden(tape, runs.hidden);
    }
    if (decorated and index < scene.effects.items.len) scene.effects.items[index].groups.clearRetainingCapacity();
    var paragraphs: InlineCursor = if (inlined) .{ .declared = tape.declaredParagraphs(), .ends = nodes.items(.end) } else undefined;
    var substitutes: SubstituteCursor(tabled) = .init(tape);
    // The walk of a tape with no decor calls `next` out of line: inlined into
    // `paint`, it costs a frame that changes one cell 0.36% more
    // instructions. `nextPlain` finds the last run of a tape inline, which
    // spares most tapes both calls.
    while (if (decorated) runs.next(segment.records.items.len, decorated, hiding) else runs.nextPlain(segment.records.items.len)) |run| {
        const first = segment.records.items.len;
        paint: switch (run.kind) {
            // Each case is a loop of its own, so that the loop over elements
            // with no look does not ask about one.
            inline .elements, .look => |kind| for (kinds[run.start..run.end], looks[run.start..run.end], rects[run.start..run.end], run.start..) |element, *look, rect, n| {
                if (tabled and element == .box) {
                    if (substitutes.find(n)) |substitute| {
                        if (try paintSubstitute(gpa, segment, substitutes.tables, substitute, look.*, kind == .look, nodes.len - n + tape.decors.items.len)) |drawn| {
                            low = @min(low, @Vector(2, f32){ drawn.x, drawn.y });
                            high = @max(high, @Vector(2, f32){ drawn.x + drawn.w, drawn.y + drawn.h });
                        }
                        continue;
                    }
                }
                if (inlined and element == .box) {
                    if (paragraphs.find(n)) |p| {
                        if (try paintInlineBox(scene, gpa, tape, segment, p, n, kind == .look)) |drawn| {
                            low = @min(low, @Vector(2, f32){ drawn.x, drawn.y });
                            high = @max(high, @Vector(2, f32){ drawn.x + drawn.w, drawn.y + drawn.h });
                        }
                        continue;
                    }
                }
                if (kind == .look or look.background.a != 0 or (look.border_color.a != 0 and hasBorder(look.border_widths))) {
                    segment.records.appendAssumeCapacity(.quad(.{
                        .rect = rect,
                        .background = look.background,
                        .border_color = look.border_color,
                        .border_widths = look.border_widths,
                        .corner_radii = look.radius,
                    }));
                    low = @min(low, @Vector(2, f32){ rect.x, rect.y });
                    high = @max(high, @Vector(2, f32){ rect.x + rect.w, rect.y + rect.h });
                }
                switch (element) {
                    .box => {},
                    .slot => try appendChild(gpa, &nodes, segment, segments, n, rect, if (decorated) runs.alpha else 1),
                    .text => {
                        // A text inside an element that decorates text has a
                        // run of its own, `lined`, unless it has a look.
                        const drawn = if (decorated and kind == .look and runs.lines != 0)
                            try paintLinedText(scene, gpa, system, frame, tape, segment, if (inlined) &paragraphs else null, n)
                        else if (inlined)
                            try paintInlineText(scene, gpa, system, frame, tape, segment, &paragraphs, n)
                        else
                            try paintText(scene, gpa, system, frame, tape, segment, n);
                        low = @min(low, @Vector(2, f32){ drawn.x, drawn.y });
                        high = @max(high, @Vector(2, f32){ drawn.x + drawn.w, drawn.y + drawn.h });
                    },
                    .icon => if (try paintIcon(scene, gpa, system, tape, segment, n)) |drawn| {
                        low = @min(low, @Vector(2, f32){ drawn.x, drawn.y });
                        high = @max(high, @Vector(2, f32){ drawn.x + drawn.w, drawn.y + drawn.h });
                    },
                }
            },
            .lined => if (decorated) {
                if (try paintLinedRun(scene, gpa, system, frame, tape, segment, if (inlined) &paragraphs else null, run.start)) |drawn| {
                    low = @min(low, @Vector(2, f32){ drawn.x, drawn.y });
                    high = @max(high, @Vector(2, f32){ drawn.x + drawn.w, drawn.y + drawn.h });
                }
            } else unreachable,
            .group => if (decorated) {
                if (try paintFade(scene, gpa, tape, index, segment, index, run.decor, run.has_look, &runs.alpha)) {
                    @branchHint(.cold);
                    return paintCovering(scene, gpa, system, frame, tape, index, segments);
                }
                continue :paint .decor;
            } else unreachable,
            .decor => if (decorated) {
                const substitute = if (tabled and !tape.decors.items[run.decor].isGroup()) substitutes.find(run.start) else null;
                const drawn = if (substitute) |found|
                    try paintSubstituteDecor(scene, gpa, system, frame, tape, segment, index, run.start, found, tape.decors.items[run.decor], run.has_look, nodes.len - run.start + tape.decors.items.len)
                else
                    try paintDecorated(scene, gpa, system, frame, tape, segment, index, segments, run, runs.alpha);
                if (drawn) |rect| {
                    low = @min(low, @Vector(2, f32){ rect.x, rect.y });
                    high = @max(high, @Vector(2, f32){ rect.x + rect.w, rect.y + rect.h });
                }
            } else unreachable,
            .open => {
                const rect = openClip(scene, tape, segment, @intCast(run.start));
                low = @min(low, @Vector(2, f32){ rect.x, rect.y });
                high = @max(high, @Vector(2, f32){ rect.x + rect.w, rect.y + rect.h });
            },
            .close => {
                const clip = &segment.clips.items[run.start];
                clip.end = @intCast(segment.records.items.len);
                clip.end_child = @intCast(segment.children.items.len);
                clip.end_clip = @intCast(segment.clips.items.len);
            },
            .hidden => if (hiding) keepHiddenClips(segment, run.end - run.start) else unreachable,
            .ungroup => if (decorated) {
                const decor = &tape.decors.items[run.start];
                if (decor.effect.text_decoration != 0) runs.lines -= 1;
                if (decor.hasOpened()) {
                    const drawn = try closeGroup(scene, gpa, system, tape, segment, index, false, decor);
                    low = @min(low, @Vector(2, f32){ drawn.x, drawn.y });
                    high = @max(high, @Vector(2, f32){ drawn.x + drawn.w, drawn.y + drawn.h });
                }
            },
        }
        // A run paints inside one set of elements with an opacity, so every
        // record it painted takes the same alpha, once. What closes a group
        // takes none, since its mask is not faded.
        if (decorated and runs.alpha != 1 and run.kind != .ungroup) fadeRecords(segment.records.items[first..], runs.alpha);
    }
    // The hit test passes over a view whose bounds leave a point out.
    for (tape.targets.items) |target| {
        const rect = rects[target.node];
        low = @min(low, @Vector(2, f32){ rect.x, rect.y });
        high = @max(high, @Vector(2, f32){ rect.x + rect.w, rect.y + rect.h });
    }
    const is_empty = segment.records.items.len == 0 and tape.targets.items.len == 0;
    segment.bounds = if (is_empty) .{} else .{ .x = low[0], .y = low[1], .w = high[0] - low[0], .h = high[1] - low[1] };
}

/// Adds to `segment` an empty run for each of `count` clips that elements
/// whose `display` is `none` hold, which paint none of their records
/// (css-display-3 §box-generation), so that the runs of the clips after
/// them keep their clips' indices, as the walk of planes keeps them.
noinline fn keepHiddenClips(segment: *Segment, count: usize) void {
    @branchHint(.cold);
    for (0..count) |_| {
        const records_len: u32 = @intCast(segment.records.items.len);
        const children_len: u32 = @intCast(segment.children.items.len);
        segment.clips.appendAssumeCapacity(.{ .first = records_len, .end = records_len, .first_child = children_len, .end_child = children_len, .end_clip = @intCast(segment.clips.items.len + 1), .origin = .{}, .rect = .{} });
    }
}

/// Adds the view that slot `n` of `nodes` mounts, whose rectangle is
/// `rect`, to a segment's children, faded by `alpha`, and makes room first.
inline fn appendChild(gpa: Allocator, nodes: *const std.MultiArrayList(Tape.Element).Slice, segment: *Segment, segments: []const u32, n: usize, rect: Rect, alpha: f32) Allocator.Error!void {
    if (segment.children.items.len == segment.children.capacity) try growChildren(gpa, segment);
    appendChildAssumeCapacity(nodes, segment, segments, n, rect, alpha);
}

noinline fn growChildren(gpa: Allocator, segment: *Segment) Allocator.Error!void {
    @branchHint(.cold);
    try segment.children.ensureUnusedCapacity(gpa, 1);
}

/// `appendChild` once there is room. Out of line, and it calls nothing, so
/// that it saves no register. The columns come by pointer, so that each
/// costs one load: inline, the slot's code makes the loop over elements
/// spill, and finding the columns again from the tape, or growing the
/// list in here, costs a slot about 50 instructions.
noinline fn appendChildAssumeCapacity(nodes: *const std.MultiArrayList(Tape.Element).Slice, segment: *Segment, segments: []const u32, n: usize, rect: Rect, alpha: f32) void {
    const padding = nodes.items(.layout)[n].padding;
    segment.children.appendAssumeCapacity(.{
        .segment = segments[nodes.items(.payload)[n]],
        .before = @intCast(segment.records.items.len),
        .origin = .{ .x = rect.x + padding.left, .y = rect.y + padding.top },
        .opacity = alpha,
    });
}

/// Paints the video whose slot `picture` is, when it is one, and returns
/// `drawn` grown by where it drew. A picture that drew nothing may be the
/// slot of a video. Out of line, so that `paintDecorated` holds none of
/// its code: inlined there, it costs each element with a decor eight
/// instructions of saved registers, whether or not a window shows a video.
noinline fn paintVideo(scene: *Scene, gpa: Allocator, picture: Tape.Image, tape: *Tape, segment: *Segment, n: usize, look: ?*const style.Images, drawn: ?Rect) Allocator.Error!?Rect {
    const video_rect = try video.element.paint(scene, gpa, picture, tape, segment, n, look) orelse return drawn;
    return if (drawn) |inside| hull(inside, video_rect) else video_rect;
}

/// Paints the element of a run of kind `decor`: its shadow, its quad or
/// gradient, and what a slot or a text holds, or the picture or the path of a box. Returns a rectangle that
/// holds what it drew, or null when it drew nothing. Out of line, as
/// `paintText` is, so that a tape with no decor does not pay for its code.
noinline fn paintDecorated(
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    segment: *Segment,
    index: u32,
    segments: []const u32,
    run: Runs.Run,
    alpha: f32,
) @TypeOf(system.*).Error!?Rect {
    const nodes = tape.nodes.slice();
    const n = run.start;
    const decor = &tape.decors.items[run.decor];
    const rect = nodes.items(.rect)[n];
    var drawn: ?Rect = undefined;
    if (hasOwnEffect(&decor.effect)) {
        drawn = try appendEffect(scene, gpa, system, frame, tape, segment, index, n, rect, nodes.items(.paint)[n], nodes.items(.layout)[n].padding, decor, run.has_look);
        try segment.records.ensureTotalCapacity(gpa, segment.records.items.len + nodes.len - n + tape.decors.items.len);
        if (run.has_look and decor.effect.more_shadows_len != 0) try keepShadowed(gpa, segment, tape, n, decor, scene.scale);
    } else {
        drawn = appendDecorated(&segment.records, rect, nodes.items(.paint)[n], decor.shadow, decor.gradient, run.has_look);
    }
    return paintHeld(scene, gpa, system, frame, tape, segment, segments, n, rect, decor, drawn, alpha);
}

/// What `paintDecorated` paints over the background of element `n`: what a
/// slot or a text holds, or the picture or the path of a box. Returns
/// `painted` grown by it.
inline fn paintHeld(
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    segment: *Segment,
    segments: []const u32,
    n: usize,
    rect: Rect,
    decor: *const Tape.Decor,
    painted: ?Rect,
    alpha: f32,
) @TypeOf(system.*).Error!?Rect {
    const nodes = tape.nodes.slice();
    var drawn = painted;
    switch (nodes.items(.kind)[n]) {
        .box => if (decor.image) |picture| {
            const look = if (decor.effect.images) |images| (if (images.placesPicture()) images else null) else null;
            if (try image_element.paint(scene, gpa, &system.atlas, picture, tape, segment, n, look)) |image_rect| {
                drawn = if (drawn) |inside| hull(inside, image_rect) else image_rect;
            } else if (scene.videos.entries.items.len != 0) {
                @branchHint(.cold);
                drawn = try paintVideo(scene, gpa, picture, tape, segment, n, look, drawn);
            }
        } else if (decor.path != Tape.Decor.none) {
            if (try path.element.paint(scene, gpa, system, tape, decor.path, segment, n)) |path_rect| {
                drawn = if (drawn) |inside| hull(inside, path_rect) else path_rect;
            }
        },
        .slot => try appendChild(gpa, &nodes, segment, segments, n, rect, alpha),
        .text => {
            const text_rect = if (tape.decorations != null or tape.text_shadows != null or hasLinedTexts(tape)) try paintLinedText(scene, gpa, system, frame, tape, segment, null, n) else try paintText(scene, gpa, system, frame, tape, segment, n);
            drawn = if (drawn) |inside| hull(inside, text_rect) else text_rect;
        },
        .icon => if (try paintIcon(scene, gpa, system, tape, segment, n)) |icon_rect| {
            drawn = if (drawn) |inside| hull(inside, icon_rect) else icon_rect;
        },
    }
    return drawn;
}

/// `paintDecorated` for an element whose corners `declared` gives. Radii
/// that are equal across and down paint as `Box.radius` does. Any others
/// cut what the element draws in runs, as `contoured.paint` paints it. Out
/// of line, as few elements have a contour.
noinline fn paintContoured(
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    segment: *Segment,
    index: u32,
    segments: []const u32,
    run: Runs.Run,
    declared: style.paint.Contour,
    alpha: f32,
) @TypeOf(system.*).Error!?Rect {
    const nodes = tape.nodes.slice();
    const n = run.start;
    const decor = tape.decors.items[run.decor];
    const rect = nodes.items(.rect)[n];
    const insets = nodes.items(.layout)[n].padding;
    const widths = borderWidthsOf(nodes.items(.paint)[n].border_widths, decor.effect.border_styles);
    const edge = contoured.edgeOf(tape, @intCast(n), declared, widths);
    const first = segment.records.items.len;
    const plain = if (edge.shaped == null or contoured.Element.drawsAsBox(decor.effect, widths)) edge.plainOf(rect, widths) else null;
    // An outline that the box of these corners does not draw follows it.
    const outline: ?style.Outline = if (plain != null and decor.effect.outline != null and contoured.isOutlineApart(&edge, decor.effect.outline.?)) decor.effect.outline else null;
    if (plain) |radii| {
        const radius = &nodes.items(.paint)[n].radius;
        const kept = radius.*;
        radius.* = radii;
        defer radius.* = kept;
        const effect = &tape.decors.items[run.decor].effect;
        if (edge.shaped) |*shaped| effect.* = contoured.Element.boxed(decor.effect, nodes.items(.paint)[n].border_color, shaped, run.has_look);
        defer effect.* = decor.effect;
        const looks = segment.effect_looks.items.len;
        if (outline != null) effect.outline = null;
        var drawn = try paintDecorated(scene, gpa, system, frame, tape, segment, index, segments, run, alpha);
        if (outline) |around| {
            if (try contoured.paintOutline(scene, gpa, segment, index, &edge, around)) |outer| drawn = if (drawn) |inside| hull(inside, outer) else outer;
            try segment.records.ensureTotalCapacity(gpa, segment.records.items.len + nodes.len - n + tape.decors.items.len);
        }
        if (!run.has_look) return drawn;
        // A look paints the quad again with the radii that no column of the
        // tape holds.
        if (segment.effect_looks.items.len == looks) try keepLook(gpa, segment, tape, n, decor, first, scene.scale);
        segment.effect_looks.items[looks].radii = radii;
        return drawn;
    }
    const element: contoured.Element = .{
        .edge = edge,
        .rect = rect,
        .look = nodes.items(.paint)[n],
        .insets = insets,
        .decor = decor,
        .has_look = run.has_look,
    };
    const painted = try contoured.paint(scene, gpa, system, frame, tape, segment, index, n, &element);
    if (run.has_look) try segment.effect_looks.append(gpa, .{
        .quad = painted.quad,
        .sides = painted.sides,
        .sides_len = painted.sides_len,
        .geometry = .contoured(decor.effect, element.insets, scene.scale),
        .painted = segment.records.items[painted.quad],
        .background = element.look.background,
        .border = element.look.border_color,
        .shadow = painted.shadow,
        .ring = painted.ring,
    });
    try segment.records.ensureTotalCapacity(gpa, segment.records.items.len + nodes.len - n + tape.decors.items.len);
    if (decor.image == null) return paintHeld(scene, gpa, system, frame, tape, segment, segments, n, rect, &decor, painted.drawn, alpha);
    // The run cuts the picture, whose own cut by the radius would be another.
    const content: ?u32 = if (image_element.isOpen(decor.effect.images)) null else try contoured.openContent(scene, gpa, segment, index, &element);
    const radius = &nodes.items(.paint)[n].radius;
    const kept = radius.*;
    radius.* = .{};
    defer radius.* = kept;
    const drawn = try paintHeld(scene, gpa, system, frame, tape, segment, segments, n, rect, &decor, painted.drawn, alpha);
    if (content) |opened| contoured.closeRun(scene, segment, opened);
    try segment.records.ensureTotalCapacity(gpa, segment.records.items.len + nodes.len - n + tape.decors.items.len);
    return drawn;
}

/// `paintDecorated` for an inline box that lines cut into `pieces`, each with
/// an outline closed on every side, as css-ui-4 §outline-props has it fully
/// connected. Out of line, as few boxes are.
noinline fn paintPieces(
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    segment: *Segment,
    index: u32,
    has_runs: bool,
    segments: []const u32,
    run: Runs.Run,
    alpha: f32,
    pieces: inline_fragments.Iterator,
) @TypeOf(system.*).Error!?Rect {
    const Painter = struct {
        scene: *Scene,
        gpa: Allocator,
        system: @TypeOf(system),
        frame: u32,
        tape: *Tape,
        segment: *Segment,
        index: u32,
        has_runs: bool,
        segments: []const u32,
        run: Runs.Run,
        alpha: f32,

        pub fn paint(painter: @This()) @TypeOf(system.*).Error!?Rect {
            const decor = painter.tape.decors.items[painter.run.decor];
            if (Tape.paintedContourOf(painter.tape.nodes.items(.paint), &decor)) |declared| return paintContoured(painter.scene, painter.gpa, painter.system, painter.frame, painter.tape, painter.segment, painter.index, painter.segments, painter.run, declared, painter.alpha);
            const first = painter.segment.records.items.len;
            const looks = painter.segment.effect_looks.items.len;
            const drawn = try paintDecorated(painter.scene, painter.gpa, painter.system, painter.frame, painter.tape, painter.segment, painter.index, painter.segments, painter.run, painter.alpha);
            // A look finds each piece by the look kept for it.
            if (painter.run.has_look and painter.segment.effect_looks.items.len == looks) try keepLook(painter.gpa, painter.segment, painter.tape, painter.run.start, decor, first, painter.scene.scale);
            return drawn;
        }
    };
    const n: u32 = @intCast(run.start);
    const target: ?*Tape.Target = if (tape.targetOf(n)) |found| &tape.targets.items[found] else null;
    // `passLaterShadows` moves the record of the look on for each piece.
    const record = if (target) |found| found.record else 0;
    defer if (target) |found| {
        found.record = record;
    };
    const effect = &tape.decors.items[run.decor].effect;
    const outline = effect.outline;
    effect.outline = null;
    defer effect.outline = outline;
    var drawn = try inline_fragments.paint(gpa, tape, segment, n, pieces, has_runs, Painter{
        .scene = scene,
        .gpa = gpa,
        .system = system,
        .frame = frame,
        .tape = tape,
        .segment = segment,
        .index = index,
        .has_runs = has_runs,
        .segments = segments,
        .run = run,
        .alpha = alpha,
    });
    if (outline) |ring| if (try late_outlines.paintPieces(gpa, tape, segment, n, ring, pieces)) |outer| {
        drawn = if (drawn) |inside| hull(inside, outer) else outer;
    };
    return drawn;
}

/// Keeps a look for element `n`, whose records start at `first` of
/// `segment` and whose decor `paintDecorated` just painted there without
/// one.
fn keepLook(gpa: Allocator, segment: *Segment, tape: *const Tape, n: usize, decor: Tape.Decor, first: usize, scale: f32) Allocator.Error!void {
    const quad = first + laterShadows(segment.records.items[first..]) + @intFromBool(decor.shadow != null and !decor.shadow.?.inset);
    try keepQuad(gpa, segment, tape, n, &decor, quad, scale);
}

/// `passLaterShadows` and `keepLook` for element `n`, which has `decor`, casts more
/// than one shadow and was just painted by `appendEffect`, unless that kept a look:
/// `repaintEffect` cuts its later shadows anew. Out of line, as few elements cast two.
noinline fn keepShadowed(gpa: Allocator, segment: *Segment, tape: *Tape, n: usize, decor: *const Tape.Decor, scale: f32) Allocator.Error!void {
    @branchHint(.cold);
    passLaterShadows(tape, n, decor.effect);
    // A border over layers or an inset shadow goes apart, which keeps a look.
    if (decor.effect.backgrounds.len != 0) return;
    if (decor.shadow) |cast| if (cast.inset) return;
    for (decor.effect.moreShadows()) |cast| if (cast.inset) return;
    // The quad comes right after the shadows.
    const records = segment.records.items;
    var quad = records.len;
    while (records[quad - 1].kind != .shadow) quad -= 1;
    if (segment.effect_looks.last()) |kept| if (kept.quad == quad) return;
    try keepQuad(gpa, segment, tape, n, decor, quad, scale);
}

/// Adds `made`, the look of an element that `appendEffect` painted in the colors of
/// `look`, to those of `segment`, and the colors with it. Out of line, and `made` comes
/// by pointer, since `appendEffect` runs for elements with no look, and a read of the
/// colors or a copy of the look in it costs those too.
noinline fn appendLook(gpa: Allocator, segment: *Segment, made: *const EffectLook, look: *const Tape.Paint) Allocator.Error!void {
    try segment.effect_looks.ensureUnusedCapacity(gpa, 1);
    const kept = segment.effect_looks.addOneAssumeCapacity();
    kept.* = made.*;
    kept.background = look.background;
    kept.border = look.border_color;
}

/// Keeps a look for element `n`, which has `decor` and whose quad, the record
/// `quad` of `segment`, draws its border.
fn keepQuad(gpa: Allocator, segment: *Segment, tape: *const Tape, n: usize, decor: *const Tape.Decor, quad: usize, scale: f32) Allocator.Error!void {
    const look = &tape.nodes.items(.paint)[n];
    try segment.effect_looks.append(gpa, .{
        .quad = @intCast(quad),
        .geometry = .of(decor.effect, false, tape.nodes.items(.layout)[n].padding, scale),
        .painted = segment.records.items[quad],
        .background = look.background,
        .border = look.border_color,
    });
}

/// Appends the records of an element with a decor to `out`, which has room
/// for two: an outer shadow, when `shadow` is one, and then a quad, or a
/// gradient when `gradient` is not null, when it shows anything or when
/// `always` is true. An inset shadow paints over the background, as
/// css-backgrounds-3 §shadow-layers orders them, so its element always has
/// its quad first, and then the shadow. An element with a look always has
/// the quad, so that the look has a record to rewrite. Returns a rectangle
/// that holds what the records draw, or null when there are none.
pub fn appendDecorated(
    out: *std.ArrayList(Record),
    rect: Rect,
    look: Tape.Paint,
    shadow: ?style.Shadow,
    gradient: ?style.Gradient,
    always: bool,
) ?Rect {
    var drawn: ?Rect = null;
    if (shadow) |cast| {
        if (cast.inset) return appendInsetDecorated(out, rect, look, cast, gradient);
        drawn = appendOuterShadow(out, rect, look, cast, gradient);
    }
    const shows = gradient != null or look.background.a != 0 or (look.border_color.a != 0 and hasBorder(look.border_widths));
    if (always or shows) {
        const quad: Record.Quad = .{
            .rect = rect,
            .background = look.background,
            .border_color = look.border_color,
            .border_widths = look.border_widths,
            .corner_radii = look.radius,
        };
        out.appendAssumeCapacity(if (gradient) |linear| .gradient(quad, linear) else .quad(quad));
        drawn = if (drawn) |inside| hull(inside, rect) else rect;
    }
    return drawn;
}

/// `appendDecorated` for an element whose shadow is an inset one: its quad,
/// always, and the shadow over it. Out of line, so that an element with an
/// outer shadow or none pays nothing for it.
noinline fn appendInsetDecorated(out: *std.ArrayList(Record), rect: Rect, look: Tape.Paint, cast: style.Shadow, gradient: ?style.Gradient) Rect {
    const quad: Record.Quad = .{
        .rect = rect,
        .background = look.background,
        .border_color = look.border_color,
        .border_widths = look.border_widths,
        .corner_radii = look.radius,
    };
    out.appendAssumeCapacity(if (gradient) |linear| .gradient(quad, linear) else .quad(quad));
    appendInset(out, rect, look, cast, false);
    return rect;
}

/// Whether an effect paints records of the element's own, past its shadow
/// and its quad: a border that is not solid or has a color for each side,
/// an outline, background layers, or more shadows.
fn hasOwnEffect(effect: *const Tape.Effect) bool {
    if (effect.outline) |outline| if (!outline.style.isNone()) return true;
    return !effect.border_styles.isSolid() or effect.border_colors != null or effect.backgrounds.len != 0 or effect.more_shadows_len != 0 or (effect.images != null and effect.images.?.border != null);
}

/// Appends the records of an element with a decor whose effect paints
/// records of its own, in the order of css-backgrounds-3 §shadow-layers and
/// CSS 2's appendix E: its outer shadows, its background color or
/// gradient, its background layers, its inset shadows, its border, and its
/// outline. Of the shadows, the first of the list paints on top, so each
/// kind goes from the last to the first. An element with no layers and no
/// inset shadow draws its border in its quad, with the styles of its sides,
/// so that a look that rewrites the quad recolors it. One with either draws
/// its border in a quad of its own over them. A side whose color differs
/// from the border's draws in a quad of its own for that color, in which
/// every other side is hidden. With `always`, the quad is there even when
/// it shows nothing, for a look to rewrite. The shadows past the first are
/// marked with `Record.later_flag`, so that a look finds its element's own
/// records past them, as `repaint` does. The element is `n` of `tape`, in
/// the segment `index`, whose texts `system` paints into the mask of the
/// layers that clip to them.
/// Returns a rectangle that holds what the records draw, or null when
/// there are none.
fn appendEffect(
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    segment: *Segment,
    index: u32,
    n: usize,
    rect: Rect,
    look: Tape.Paint,
    insets: geometry.Edges,
    decor: *const Tape.Decor,
    always: bool,
) @TypeOf(system.*).Error!?Rect {
    const effect = &decor.effect;
    const records = &segment.records;
    const more = effect.moreShadows();
    try records.ensureTotalCapacity(gpa, records.items.len + 4 + more.len);
    var drawn: ?Rect = null;
    var has_inset = false;
    var at = more.len;
    while (at > 0) {
        at -= 1;
        has_inset = has_inset or more[at].inset;
        if (more[at].inset) continue;
        const shadow_rect = appendShadow(records, rect, look, more[at], true, isOpaqueUnder(look, decor));
        drawn = if (drawn) |inside| hull(inside, shadow_rect) else shadow_rect;
    }
    if (decor.shadow) |cast| {
        has_inset = has_inset or cast.inset;
        if (!cast.inset) {
            const shadow_rect = appendShadow(records, rect, look, cast, false, isOpaqueUnder(look, decor));
            drawn = if (drawn) |inside| hull(inside, shadow_rect) else shadow_rect;
        }
    }
    const has_layers = effect.backgrounds.len != 0;
    var quad: EffectQuad = .of(effect.*, has_inset, insets, scene.scale);
    const layer_paint: LayerPaint = if (has_layers) .of(effect.backgrounds) else .plain;
    quad.is_blended = layer_paint == .blended or layer_paint == .clipped_and_blended;
    if (layer_paint == .attached) quad.clip = attached_layers.colorBox(tape, @intCast(n), effect.backgrounds[effect.backgrounds.len - 1]);
    const pictures: layers.Pictures = .{ .target = scene, .atlas = &system.atlas, .decor = decor, .tape = tape };
    if (effect.images) |images| if (images.border) |*border| {
        quad.is_imaged = border_image.isReady(pictures, border.*);
    };
    const has_border = quad.showsBorder(look);
    const border_apart = quad.isBorderApart(decor.gradient);
    const shows = decor.gradient != null or look.background.a != 0 or (has_border and !border_apart);
    const boxes: layers.Boxes = if (has_layers) quad.boxesOf(rect, look) else undefined;
    // A look rewrites the quad of an element whose border goes apart in
    // the boxes this paint drew it in, and leaves out the border that an
    // image draws in place of, as `repaint` reads this.
    // A flag beside it, since an optional clears all of itself to be null.
    const is_looked = always and (border_apart or quad.is_imaged);
    var looked: EffectLook = undefined;
    if (is_looked) looked = .{ .quad = @intCast(records.items.len), .geometry = quad, .painted = undefined };
    if (always or shows) {
        const record = quad.record(rect, look, decor.gradient);
        records.appendAssumeCapacity(record);
        if (is_looked) looked.painted = record;
        drawn = if (drawn) |inside| hull(inside, rect) else rect;
    }
    if (has_border and !border_apart and effect.border_colors != null) {
        try records.ensureTotalCapacity(gpa, records.items.len + 4);
        appendSides(records, rect, look, effect.*, false);
    }
    if (has_layers) {
        const painted = if (layer_paint == .plain)
            try layers.append(gpa, records, pictures, boxes, effect.backgrounds)
        else
            try appendRareLayers(scene, gpa, system, frame, tape, segment, index, n, pictures, boxes, effect.backgrounds, rect, look, quad.border_styles, layer_paint);
        if (painted) |layer_rect| {
            drawn = if (drawn) |inside| hull(inside, layer_rect) else layer_rect;
        }
    }
    try records.ensureTotalCapacity(gpa, records.items.len + 6 + more.len);
    if (has_inset) {
        at = more.len;
        while (at > 0) {
            at -= 1;
            if (more[at].inset) appendInset(records, rect, look, more[at], true);
        }
        if (decor.shadow) |cast| if (cast.inset) appendInset(records, rect, look, cast, false);
        drawn = if (drawn) |inside| hull(inside, rect) else rect;
    }
    if (has_border and border_apart) {
        if (is_looked) looked.sides = @intCast(records.items.len);
        appendSides(records, rect, look, effect.*, true);
        if (is_looked) looked.sides_len = @intCast(records.items.len - looked.sides);
        drawn = if (drawn) |inside| hull(inside, rect) else rect;
    }
    if (quad.is_imaged) {
        const unshrunk: layers.Boxes = .of(rect, look.radius, borderWidthsOf(look.border_widths, effect.border_styles), insets);
        if (try border_image.append(gpa, records, pictures, unshrunk, effect.images.?.border.?)) |image_rect| {
            drawn = if (drawn) |inside| hull(inside, image_rect) else image_rect;
        }
        try records.ensureTotalCapacity(gpa, records.items.len + 2);
    }
    if (is_looked) try appendLook(gpa, segment, &looked, &look);
    if (effect.outline) |outline| if (appendOutline(records, rect, look.radius, outline)) |outer| {
        drawn = if (drawn) |inside| hull(inside, outer) else outer;
    };
    return drawn;
}

/// Whether `outline` draws anything.
pub fn showsOutline(outline: style.Outline) bool {
    return outline.width > 0 and !outline.style.isNone() and outline.color.a != 0;
}

/// Appends `outline` around the border box `rect`, whose corners `radii`
/// round, and returns its outer edge, or null when it shows nothing.
pub fn appendOutline(out: *std.ArrayList(Record), rect: Rect, radii: geometry.Corners, outline: style.Outline) ?Rect {
    if (!showsOutline(outline)) return null;
    // css-ui-4 §outline-props: the outline follows the border box's corners,
    // out by its offset.
    const reach = outline.reach(.{ .w = rect.w, .h = rect.h });
    const outer: Rect = .{ .x = rect.x - reach.w, .y = rect.y - reach.h, .w = rect.w + 2 * reach.w, .h = rect.h + 2 * reach.h };
    out.appendAssumeCapacity(.styledQuad(.{
        .rect = outer,
        .border_color = outline.color,
        .border_widths = .all(outline.width),
        .corner_radii = grownCorners(radii, rect, @max(reach.w, reach.h)),
    }, .all(outline.style)));
    return outer;
}

/// How paint draws an element's background layers, which one walk of them
/// finds.
pub const LayerPaint = enum {
    /// Each over the ones under it, as `layers.append` draws them.
    plain,
    /// A layer clips to the text or to the border's area, as
    /// css-backgrounds-4 §background-clip's `text` and `border-area` do,
    /// and `appendClippedToText` draws them, each layer normally.
    clipped_to_text,
    /// `clipped_to_text` where a layer blends too.
    clipped_and_blended,
    /// A layer blends with the layers and the color under it, as
    /// compositing-1 §background-blend-mode says, and `appendBlended` draws
    /// them.
    blended,
    /// A layer is fixed to the window or to what the element scrolls, and
    /// `attached_layers.append` draws them.
    attached,

    pub fn of(backgrounds: []const style.Background) LayerPaint {
        for (backgrounds) |*layer| {
            if (layer.clip.isShape() or layer.blend != .normal or layer.attachment != .scroll) return ofRare(backgrounds);
        }
        return .plain;
    }

    /// `of` for layers of which one is not plain. Out of line, as few
    /// elements have any.
    noinline fn ofRare(backgrounds: []const style.Background) LayerPaint {
        var is_clipped = false;
        var is_attached = false;
        for (backgrounds) |layer| {
            is_clipped = is_clipped or layer.clip.isShape();
            is_attached = is_attached or layer.attachment != .scroll;
        }
        const is_blended = mixes(backgrounds);
        if (is_clipped) return if (is_blended) .clipped_and_blended else .clipped_to_text;
        if (is_blended) return .blended;
        return if (is_attached) .attached else .plain;
    }
};

/// `layers.append` for layers that are not plain, each kind as `LayerPaint`
/// says. Out of line, so that an element whose layers are plain does not pay
/// for the code.
noinline fn appendRareLayers(
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    segment: *Segment,
    index: u32,
    n: usize,
    pictures: layers.Pictures,
    boxes: layers.Boxes,
    backgrounds: []const style.Background,
    rect: Rect,
    look: Tape.Paint,
    border_styles: style.BorderStyles,
    layer_paint: LayerPaint,
) @TypeOf(system.*).Error!?Rect {
    return switch (layer_paint) {
        .plain => layers.append(gpa, &segment.records, pictures, boxes, backgrounds),
        .clipped_to_text, .clipped_and_blended => appendClippedToText(scene, gpa, system, frame, tape, segment, index, n, pictures, boxes, backgrounds, rect, look, border_styles, null),
        .blended => appendBlended(scene, gpa, segment, index, pictures, boxes, backgrounds, look.background),
        .attached => attached_layers.append(gpa, .{ .target = scene, .tape = tape, .segment = segment, .index = index, .node = @intCast(n), .pictures = pictures, .boxes = boxes }, backgrounds, look.background),
    };
}

/// Appends the layers `backgrounds` of an element, painted in `boxes`, from
/// the last to the first, as compositing-1 §background-blend-mode blends
/// them: in an effect group whose texture starts clear, so that they blend
/// with the element's background color `color` and with each other and
/// not with what lies behind the element, with the color at the bottom,
/// clipped as the bottom layer is, and each layer of an image whose blend
/// mode is not `normal` in a group of its own that blends with what the color and the
/// layers under it drew. `index` is the segment's index among the scene's
/// segments, as `appendClippedToText` takes it. Returns a rectangle that
/// holds what the records draw, or null. Out of line, as few elements
/// blend their layers.
pub noinline fn appendBlended(
    scene: *Scene,
    gpa: Allocator,
    segment: *Segment,
    index: u32,
    pictures: layers.Pictures,
    boxes: layers.Boxes,
    backgrounds: []const style.Background,
    color: Color,
) Allocator.Error!?Rect {
    const records = &segment.records;
    if (scene.effects.items.len <= index) try growEffects(scene, gpa, index);
    const groups = &scene.effects.items[index].groups;
    const box = boxes.border;
    try groups.append(gpa, .{ .box = box, .radii = .{} });
    const outer: u32 = @intCast(groups.items.len - 1);
    try records.ensureUnusedCapacity(gpa, 2);
    records.appendAssumeCapacity(.group(outer, box, .open));
    var drawn: ?Rect = null;
    const bottom = backgrounds[backgrounds.len - 1].clip;
    if (color.a != 0) {
        const painted = boxes.clipOf(bottom);
        records.appendAssumeCapacity(.quad(.{ .rect = painted, .background = color, .corner_radii = boxes.radiiOf(bottom) }));
        drawn = painted;
    }
    var i = backgrounds.len;
    while (i > 0) {
        i -= 1;
        if (try appendMixed(gpa, records, groups, pictures, boxes, box, backgrounds[i])) |rect| drawn = if (drawn) |inside| hull(inside, rect) else rect;
    }
    try records.append(gpa, .group(outer, box, .close));
    return drawn;
}

/// Appends `layer` as `layers.appendLayer` does, in a group of its own among
/// `groups`, those of the segment, that mixes with what is under it when its
/// blend mode is not `normal`. `box` holds what it draws.
fn appendMixed(gpa: Allocator, records: *std.ArrayList(Record), groups: *std.ArrayList(Group), pictures: layers.Pictures, boxes: layers.Boxes, box: Rect, layer: style.Background) Allocator.Error!?Rect {
    // A layer of `none` draws nothing to blend.
    if (layer.blend == .normal or layer.image == .none) return layers.appendLayer(gpa, records, pictures, boxes, layer);
    try groups.append(gpa, .{ .box = box, .radii = .{}, .blend = layer.blend });
    const group: u32 = @intCast(groups.items.len - 1);
    try records.append(gpa, .group(group, box, .open));
    const drawn = try layers.appendLayer(gpa, records, pictures, boxes, layer);
    try records.append(gpa, .group(group, box, .close));
    return drawn;
}

/// Whether a layer mixes with those under it.
fn mixes(backgrounds: []const style.Background) bool {
    for (backgrounds) |layer| {
        if (layer.blend != .normal) return true;
    }
    return false;
}

/// Appends the layers `backgrounds` of element `n` of `tape`, painted in
/// `boxes`, from the last to the first, as `layers.append` does, but each
/// run of layers that clip to one shape that is no box in an effect group
/// of its own, whose mask is that shape, as css-backgrounds-4
/// §background-clip clips them: for `text` the glyphs of the texts of the
/// element and its descendants, the "geometry of the text", for
/// `border-area` the border as its widths and `styles` draw it, "ignoring
/// any transparency introduced by border-color", and for both the two
/// together. `rect` is the element's border box and `look` its paint. The
/// element's background color, of `look`, paints in the group of the
/// bottom layer when that one clips to a shape, as css-backgrounds-3
/// §background-color clips it. Where a layer mixes with those under it, all
/// of them and the color paint in one group, as `appendBlended` says, in
/// which the last layer of a run mixes the whole run with what is under it.
/// `contoured_painter` draws the border of an element with a contour.
/// Returns a rectangle that holds what the records draw, or null.
pub noinline fn appendClippedToText(
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    segment: *Segment,
    index: u32,
    n: usize,
    pictures: layers.Pictures,
    boxes: layers.Boxes,
    backgrounds: []const style.Background,
    rect: Rect,
    look: Tape.Paint,
    styles: style.BorderStyles,
    contoured_painter: ?*contoured.Painter,
) @TypeOf(system.*).Error!?Rect {
    const records = &segment.records;
    const nodes = tape.nodes.slice();
    // The marks of a group, the color, the border's mask, and the glyphs.
    const room = 7 + nodes.len - n + tape.decors.items.len;
    const color = look.background;
    // The area of a border shape may reach out of the border box.
    const area = if (contoured_painter != null) hull(boxes.border, boxes.border_clip) else boxes.border;
    var drawn: ?Rect = null;
    const has_mix = mixes(backgrounds);
    var outer: ?u32 = null;
    if (has_mix) {
        if (scene.effects.items.len <= index) try growEffects(scene, gpa, index);
        const groups = &scene.effects.items[index].groups;
        try groups.append(gpa, .{ .box = area, .radii = .{} });
        outer = @intCast(groups.items.len - 1);
        try records.ensureTotalCapacity(gpa, records.items.len + room);
        records.appendAssumeCapacity(.group(outer.?, area, .open));
        const bottom = backgrounds[backgrounds.len - 1].clip;
        if (color.a != 0 and !bottom.isShape()) {
            drawn = boxes.clipOf(bottom);
            records.appendAssumeCapacity(.quad(.{ .rect = drawn.?, .background = color, .corner_radii = boxes.radiiOf(bottom) }));
        }
    }
    var end = backgrounds.len;
    while (end > 0) {
        const clip = backgrounds[end - 1].clip;
        var start = end - 1;
        while (start > 0 and isSameShape(backgrounds[start - 1].clip, clip)) start -= 1;
        const run = backgrounds[start..end];
        defer end = start;
        if (!clip.isShape()) {
            if (!has_mix) {
                if (try layers.append(gpa, records, pictures, boxes, run)) |painted| drawn = if (drawn) |inside| hull(inside, painted) else painted;
                continue;
            }
            const groups = &scene.effects.items[index].groups;
            var at = run.len;
            while (at > 0) {
                at -= 1;
                if (try appendMixed(gpa, records, groups, pictures, boxes, area, run[at])) |painted| drawn = if (drawn) |inside| hull(inside, painted) else painted;
            }
            continue;
        }
        if (scene.effects.items.len <= index) try growEffects(scene, gpa, index);
        const groups = &scene.effects.items[index].groups;
        const box = if (clip.isBorderArea()) area else boxes.border;
        const is_over = end != backgrounds.len;
        try groups.append(gpa, .{ .box = box, .radii = .{}, .blend = if (is_over) run[run.len - 1].blend else .normal });
        const group: u32 = @intCast(groups.items.len - 1);
        try records.ensureTotalCapacity(gpa, records.items.len + room);
        const open = records.items.len;
        records.appendAssumeCapacity(.group(group, box, .open));
        // A layer in the border's area reaches the edge of the border
        // box, where one under a border stops short of it. `layers.Boxes`
        // knows no clip that is the border's area, so each layer goes to
        // it as one clipped to the text, the last first as `layers.append`
        // paints them, with the whole border box as the border's clip.
        var shaped = boxes;
        if (clip.isBorderArea()) shaped.border_clip = box;
        // The border alone has the corners of the box, which would else cut
        // the pixels on them twice.
        if (clip == .border_area) shaped.radii = .{};
        if (end == backgrounds.len and color.a != 0) {
            records.appendAssumeCapacity(.quad(.{ .rect = shaped.clipOf(.text), .background = color, .corner_radii = shaped.radiiOf(.text) }));
        }
        var at = run.len;
        while (at > 0) {
            at -= 1;
            var layer = run[at];
            layer.clip = .text;
            // The run's group mixes the last layer of one over others.
            if (is_over and at == run.len - 1) layer.blend = .normal;
            _ = try appendMixed(gpa, records, groups, pictures, shaped, box, layer);
        }
        try records.ensureTotalCapacity(gpa, records.items.len + room);
        records.appendAssumeCapacity(.maskLayer(group, box, .{}));
        const masked = records.items.len;
        if (clip.isBorderArea()) {
            if (contoured_painter) |painter|
                try painter.maskBorder(look.border_widths, styles)
            else
                appendBorderMask(records, rect, look, styles);
        }
        if (clip.isText()) try appendTextMask(scene, gpa, system, frame, tape, segment, n, layers.tintOf(run, if (end == backgrounds.len) color else .transparent));
        try records.ensureTotalCapacity(gpa, records.items.len + room);
        records.appendAssumeCapacity(.group(group, box, .close));
        // The text cuts the layers to the border box and to itself, and a
        // border reaches every side of its box.
        var bounds: ?Rect = if (clip.isBorderArea()) box else null;
        if (bounds == null) for (records.items[masked..]) |record| {
            if (record.groupOf() != null) continue;
            const mark = intersect(drawnRect(record), box);
            if (mark.w > 0 and mark.h > 0) bounds = if (bounds) |inside| hull(inside, mark) else mark;
        };
        records.items[open].rect = bounds orelse .{ .x = box.x, .y = box.y, .w = 0, .h = 0 };
        if (bounds) |painted| drawn = if (drawn) |inside| hull(inside, painted) else painted;
    }
    try records.ensureTotalCapacity(gpa, records.items.len + room);
    if (outer) |group| records.appendAssumeCapacity(.group(group, area, .close));
    return drawn;
}

/// Whether two layers whose clips are `a` and `b` paint in one group: both
/// in boxes, or both cut by the same shape.
fn isSameShape(a: style.paint.BoxEdge, b: style.paint.BoxEdge) bool {
    return if (a.isShape() or b.isShape()) a == b else true;
}

/// Appends the border of the element at `rect`, whose paint is `look`, as
/// its widths and `styles` draw it, opaque in every color, as the mask
/// that cuts a layer clipped to the border's area: css-backgrounds-4
/// §background-clip takes the area "ignoring any transparency introduced
/// by border-color". The list has room for the four quads of its sides.
fn appendBorderMask(out: *std.ArrayList(Record), rect: Rect, look: Tape.Paint, styles: style.BorderStyles) void {
    if (!hasBorder(look.border_widths) or allNone(styles)) return;
    var drawn = look;
    drawn.border_color = .{ .r = 255, .g = 255, .b = 255, .a = 255 };
    appendSides(out, rect, drawn, .{ .border_styles = styles }, true);
}

/// Appends the glyphs of the texts of element `n` of `tape` and its
/// descendants that layout shows, with their emphasis marks and the lines
/// across them, opaque, as the mask that cuts a layer clipped to the text:
/// as `paintText` and `paintInlineText` paint them, but in `color`, the
/// opaque color of the layer, since a text of `color: transparent` shows its
/// layer all the same. A renderer corrects their coverage by it, and leaves
/// it with null. The texts keep the records their own paint gives them.
fn appendTextMask(scene: *Scene, gpa: Allocator, system: anytype, frame: u32, tape: *Tape, segment: *Segment, n: usize, color: ?Color) @TypeOf(system.*).Error!void {
    const nodes = tape.nodes.slice();
    const kinds = nodes.items(.kind);
    const ends = nodes.items(.end);
    const hidden: []const u32 = if (tape.layout_scratch) |scratch| scratch.block.hidden.items else &.{};
    var next_hidden: usize = 0;
    const paragraphs: InlineCursor = .{ .declared = tape.declaredParagraphs(), .ends = ends };
    const first = segment.records.items.len;
    const white: Color = .{ .r = 255, .g = 255, .b = 255, .a = 255 };
    var m = n;
    while (m < ends[n]) {
        while (next_hidden < hidden.len and hidden[next_hidden] < m) next_hidden += 1;
        if (next_hidden < hidden.len and hidden[next_hidden] == m) {
            m = ends[m];
            continue;
        }
        defer m += 1;
        // Through the calls the walk makes, since a second caller of
        // `text_element.paint` keeps LLVM from inlining it into `paintText`,
        // which costs a grid of small texts 2.8%. What they note of the text's
        // records the text's own paint later writes again.
        if (kinds[m] != .text) continue;
        // A text inside a float or an atomic inline is on the lines of the
        // paragraph inside that box, or on none, where the cursor finds
        // no paragraph and the text paints as any text does.
        var own = paragraphs;
        const holder = lineHolderOf(tape, m);
        own.next = switch (holder) {
            .outside => 0,
            .paragraph => |p| p,
            .none => own.declared.len,
        };
        const start = segment.records.items.len;
        const has_lines = tape.decorations != null;
        if (has_lines) _ = try text_decoration.paintAround(scene, gpa, system, frame, tape, segment, @intCast(m), .under, color orelse white);
        const is_vertical = hasLinedTexts(tape) and text_element.writingOf(tape, tape.texts.items[nodes.items(.payload)[m]]).mode.isVertical();
        _ = if (is_vertical) try paintVerticalText(scene, gpa, system, frame, tape, segment, &own, m) else try paintInlineText(scene, gpa, system, frame, tape, segment, &own, m);
        if (marks.isOn(tape)) _ = try emphasis.paint(scene, gpa, system, tape, segment, own.find(m), @intCast(m));
        if (has_lines) _ = try text_decoration.paintAround(scene, gpa, system, frame, tape, segment, @intCast(m), .over, color orelse white);
        if (position.hasShift(tape)) _ = moveRun(tape, segment, &own, m, start, nodes.items(.rect)[m]);
        if (holder == .paragraph) if (scene_fragments.LineMover.of(tape, holder.paragraph, scene.scale)) |lines| {
            _ = scene_fragments.moveLines(tape, segment, lines, @intCast(m), start, null);
        };
    }
    for (segment.records.items[first..]) |*record| {
        if (record.kind != .glyph and record.kind != .image) continue;
        record.color = color orelse white;
        if (record.kind == .glyph and color == null) record.padding &= ~Record.corrected_flag;
    }
}

/// Fades each record of `records` by `alpha`, as a run inside elements
/// with an opacity paints, but those that draw a layer of a group's mask,
/// from its mask record to its close: the group's layers take the alpha,
/// and a mask that took it too would count it twice.
fn fadeRecords(records: []Record, alpha: f32) void {
    var is_mask = false;
    for (records) |*record| {
        if (record.groupOf()) |mark| {
            is_mask = mark.part == .mask;
            continue;
        }
        if (!is_mask) record.* = record.faded(alpha);
    }
}

/// What decides the boxes of the quad of an element with an effect that
/// paints records of its own, past its look: the parts of its effect that
/// a look does not change, whether it has an inset shadow, its layout
/// padding and the scale. `appendEffect` paints the quad from it, and
/// `repaint` paints it again from the same, for a look.
pub const EffectQuad = struct {
    border_styles: style.BorderStyles,
    border_colors: ?style.BorderColors,
    /// The `background-clip` of the bottom layer, or null for an element
    /// with no layers.
    clip: ?style.paint.BoxEdge,
    has_inset: bool,
    /// Whether a border image draws in place of the border's styles.
    is_imaged: bool = false,
    /// Whether a layer blends with those under it, so that the color
    /// paints in the group of the layers, as `appendBlended` draws it.
    is_blended: bool = false,
    /// The element's layout padding, which holds its border.
    insets: geometry.Edges,
    scale: f32,

    fn of(effect: Tape.Effect, has_inset: bool, insets: geometry.Edges, scale: f32) EffectQuad {
        const all = effect.backgrounds;
        return .{
            .border_styles = effect.border_styles,
            .border_colors = effect.border_colors,
            .clip = if (all.len != 0) all[all.len - 1].clip else null,
            .has_inset = has_inset,
            .insets = insets,
            .scale = scale,
        };
    }

    /// The quad of an element that `contoured.paint` paints, whose border
    /// always goes apart.
    pub fn contoured(effect: Tape.Effect, insets: geometry.Edges, scale: f32) EffectQuad {
        return .of(effect, true, insets, scale);
    }

    /// The parts of an effect that the border's records read.
    fn borderEffect(quad: EffectQuad) Tape.Effect {
        return .{ .border_styles = quad.border_styles, .border_colors = quad.border_colors };
    }

    /// Whether the element draws a border that shows.
    fn showsBorder(quad: EffectQuad, look: Tape.Paint) bool {
        return !quad.is_imaged and hasColor(look.border_color, quad.border_colors) and hasBorder(look.border_widths) and !allNone(quad.border_styles);
    }

    /// Whether the border goes in quads of its own over what the element
    /// paints. A gradient record draws its border solid in one color, so a
    /// border of other styles or colors goes apart from it. Layers and an
    /// inset shadow paint under the border, so it goes over them.
    fn isBorderApart(quad: EffectQuad, gradient: ?style.Gradient) bool {
        return quad.clip != null or quad.has_inset or (gradient != null and (!quad.border_styles.isSolid() or quad.border_colors != null));
    }

    /// The element's boxes, as its layers paint in them.
    fn boxesOf(quad: EffectQuad, rect: Rect, look: Tape.Paint) layers.Boxes {
        return layers.Boxes.of(rect, look.radius, look.border_widths, quad.insets).shrunk(bleedInset(look, quad.borderEffect(), quad.scale));
    }

    /// The record of the quad of the element at `rect` that paints `look`,
    /// or `gradient` where it is not null: its color or gradient, and its
    /// border where that does not go apart.
    pub fn record(quad: EffectQuad, rect: Rect, look: Tape.Paint, gradient: ?style.Gradient) Record {
        const border = quad.borderEffect();
        const border_apart = quad.isBorderApart(gradient);
        var drawn: Record.Quad = .{
            .rect = rect,
            // A color clipped to the text or to the border's area paints
            // in the group of the layers that are, as
            // `appendClippedToText` draws it, and so does a color that
            // layers blend with. One that scrolls paints in a run of its own.
            .background = if ((quad.clip != null and quad.clip.?.isShape()) or quad.is_blended) .transparent else look.background,
            .border_color = if (border_apart or quad.is_imaged) .transparent else look.border_color,
            .border_widths = if (quad.clip != null) .{} else look.border_widths,
            .corner_radii = look.radius,
        };
        if (quad.clip) |clip| {
            // css-backgrounds-3 §background-color: the color is clipped
            // as the bottom layer is.
            const boxes = quad.boxesOf(rect, look);
            // A color cut by a shape paints in that shape's group, and
            // this quad, which is transparent then, keeps the border box.
            const box: style.paint.BoxEdge = if (clip.isShape()) .border_box else clip;
            drawn.rect = boxes.clipOf(box);
            drawn.corner_radii = boxes.radiiOf(box);
        }
        var made: Record = if (gradient) |linear| .gradient(drawn, linear) else styled: {
            // A side of no style is none wide, so the sides beside it end
            // square and not at a miter. A gradient's quad draws a border
            // only when every side is solid.
            drawn.border_widths = borderWidthsOf(drawn.border_widths, quad.border_styles);
            break :styled .styledQuad(drawn, ownStyles(border, look.border_color));
        };
        if (made.kind == .quad and made.page != 0 and quad.showsBorder(look) and !border_apart) {
            made.padding = cornerFlags(sideOwners(look, border, true), 0, quad.border_styles, look.radius);
        }
        return made;
    }
};

/// An element with a look whose border paint draws apart from its quad, or
/// not at all, as `Segment.effect_looks` keeps it.
pub const EffectLook = struct {
    /// The quad's record.
    quad: u32,
    /// The first record of the quads that draw the border's sides, and how
    /// many there are, or `none` where its paint drew none.
    sides: u32 = none,
    sides_len: u8 = 0,
    geometry: EffectQuad,
    /// The quad as the last paint or `repaint` wrote it, which tells it
    /// from a record that a later paint wrote in its place.
    painted: Record,
    /// The colors that paint drew it in, before what fades them. The ones that
    /// `repaint` wrote since show the same past the quad, or paint would run.
    background: Color = undefined,
    border: Color = undefined,
    /// The radii of an element whose contour paints as `Box.radius` does.
    radii: ?geometry.Corners = null,
    /// What draws the border of an element whose contour cuts it into runs,
    /// and the record of its first shadow, or `none`.
    ring: ?contoured.Ring = null,
    shadow: u32 = none,
    /// The box that one piece of an inline box paints, and whether the next
    /// look is that of the box's next piece.
    piece: ?Rect = null,
    is_followed: bool = false,

    pub const none = std.math.maxInt(u32);

    fn orderQuad(quad: u32, look: EffectLook) std.math.Order {
        return std.math.order(quad, look.quad);
    }
};

/// How far the background of an element with layers keeps inside its
/// border box: one device pixel when its corners are round and its border
/// hides the background's edge, and nothing otherwise, as WebKit's
/// `BorderEdge::obscuresBackgroundEdge` and `shrinkRectByOneDevicePixel`
/// decide. A side hides it when it is opaque, drawn whole, and two device
/// pixels wide or more, five for a double line, at a scale of one or
/// less. The layers then do not show through the smoothed outer edge of
/// the border, which a quad that draws its background and its border
/// together never lets them.
pub inline fn bleedInset(look: Tape.Paint, effect: Tape.Effect, scale: f32) f32 {
    const r = look.radius;
    if (!(r.top_left > 0 or r.top_right > 0 or r.bottom_right > 0 or r.bottom_left > 0)) return 0;
    const least = 2 / (scale * @min(scale, 1));
    const widths = look.border_widths;
    const colors = (effect.border_colors orelse style.BorderColors.all(look.border_color)).sides();
    const styles = effect.border_styles;
    const sides = [4]style.BorderStyle{ styles.top, styles.right, styles.bottom, styles.left };
    for ([4]f32{ widths.top, widths.right, widths.bottom, widths.left }, colors, sides) |width, color, side| {
        if (width < least or color.a != 255) return 0;
        switch (side) {
            .solid, .groove, .ridge, .inset, .outset => {},
            .double => if (width < least * 2.5) return 0,
            .none, .hidden, .dashed, .dotted => return 0,
        }
    }
    return 1 / scale;
}

/// The styles of the sides whose color is `color`, the border's own, with
/// every other side hidden, which a quad of its own draws.
fn ownStyles(effect: Tape.Effect, color: Color) style.BorderStyles {
    const colors = effect.border_colors orelse return effect.border_styles;
    var styles = effect.border_styles;
    inline for (.{ "top", "right", "bottom", "left" }) |side| {
        if (!std.meta.eql(@field(colors, side), color)) @field(styles, side) = .hidden;
    }
    return styles;
}

/// Whether a border of color `color`, or of a color for each side, shows
/// any color.
pub fn hasColor(color: Color, colors: ?style.BorderColors) bool {
    const sides = colors orelse return color.a != 0;
    for (sides.sides()) |side| if (side.a != 0) return true;
    return false;
}

/// Appends a styled quad with no background for each color of the sides
/// of an element's border, which has room for four, that draws the sides
/// of that color in their styles and hides the rest, and leaves out the
/// sides whose color is the border's own unless `with_own` is true. Each
/// marks the corners it blends, as `cornerFlags` says.
pub fn appendSides(out: *std.ArrayList(Record), rect: Rect, look: Tape.Paint, effect: Tape.Effect, with_own: bool) void {
    const colors = (effect.border_colors orelse style.BorderColors.all(look.border_color)).sides();
    const styles: [4]style.BorderStyle = .{ effect.border_styles.top, effect.border_styles.right, effect.border_styles.bottom, effect.border_styles.left };
    const owners = sideOwners(look, effect, !with_own);
    var index: u8 = if (with_own) 0 else 1;
    var done: [4]bool = @splat(false);
    for (colors, 0..) |color, side| {
        if (done[side]) continue;
        var picked: [4]style.BorderStyle = @splat(.hidden);
        for (colors, 0..) |other, at| {
            if (!std.meta.eql(other, color)) continue;
            done[at] = true;
            picked[at] = styles[at];
        }
        if (color.a == 0 or (!with_own and std.meta.eql(color, look.border_color))) continue;
        var record: Record = .styledQuad(.{
            .rect = rect,
            .border_color = color,
            .border_widths = borderWidthsOf(look.border_widths, effect.border_styles),
            .corner_radii = look.radius,
        }, .{ .top = picked[0], .right = picked[1], .bottom = picked[2], .left = picked[3] });
        record.padding = cornerFlags(owners, index, effect.border_styles, look.radius);
        out.appendAssumeCapacity(record);
        index += 1;
    }
}

/// A side that no record of its border draws, since it has no width or no
/// style.
const no_owner = std.math.maxInt(u8);

/// A side with a width and a style that no record draws, since its color is
/// transparent.
const clear_owner = no_owner - 1;

/// Which record of an element's border draws each side, top, right, bottom
/// and left, numbered in the order they paint, or `clear_owner` or `no_owner`
/// for a side that shows nothing. With `in_quad`, the element's quad draws the sides
/// of the border's own color, as record 0, and `appendSides` the other
/// colors after it, in the order it meets them.
fn sideOwners(look: Tape.Paint, effect: Tape.Effect, in_quad: bool) [4]u8 {
    const colors = (effect.border_colors orelse style.BorderColors.all(look.border_color)).sides();
    const styles: [4]style.BorderStyle = .{ effect.border_styles.top, effect.border_styles.right, effect.border_styles.bottom, effect.border_styles.left };
    const widths: [4]f32 = .{ look.border_widths.top, look.border_widths.right, look.border_widths.bottom, look.border_widths.left };
    var owners: [4]u8 = @splat(no_owner);
    var next: u8 = if (in_quad) 1 else 0;
    var done: [4]bool = @splat(false);
    for (colors, 0..) |color, side| {
        if (done[side]) continue;
        const owner = if (color.a == 0) clear_owner else if (in_quad and std.meta.eql(color, look.border_color)) 0 else owner: {
            next += 1;
            break :owner next - 1;
        };
        for (colors, 0..) |other, at| {
            if (!std.meta.eql(other, color)) continue;
            done[at] = true;
            if (!styles[at].isNone() and widths[at] > 0) owners[at] = owner;
        }
    }
    return owners;
}

/// The bits of `Record.corner_blend` and `Record.corner_after` for record
/// `record` of a border whose sides `owners` draw, as WebKit's
/// `BorderPainter` draws its corners. At a rounded corner, the line between
/// two sides is antialiased where their colors there differ: two colors,
/// or the two shades of a groove, a ridge, an inset or an outset at its
/// top-right and bottom-left corners. A border of more than one color
/// draws each side on its own, so every rounded corner of it is
/// antialiased, even between two sides of one color, which leaves a seam
/// that WebKit's picture shows. A square corner stays hard, as `sideAt`
/// gives each pixel to one side: WebKit draws one so between solid sides.
/// The line beside a transparent side is antialiased at every corner, unlike
/// WebKit's, as it is the edge of the triangle that such a border draws.
/// Between sides of two styles WebKit draws a seam at some corners, by a
/// rule this does not follow.
fn cornerFlags(owners: [4]u8, record: u8, styles: style.BorderStyles, radii: geometry.Corners) u8 {
    const sides: [4]style.BorderStyle = .{ styles.top, styles.right, styles.bottom, styles.left };
    const rounded: [4]bool = .{ radii.top_left > 0, radii.top_right > 0, radii.bottom_right > 0, radii.bottom_left > 0 };
    // The two sides at each corner: the top or the bottom, and the left or
    // the right.
    const pairs: [4][2]usize = .{ .{ 0, 3 }, .{ 0, 1 }, .{ 2, 1 }, .{ 2, 3 } };
    // Whether the border's visible sides take more than one record.
    var first_owner: u8 = no_owner;
    var several = false;
    for (owners) |owner| {
        if (owner >= clear_owner) continue;
        if (first_owner == no_owner) first_owner = owner else if (owner != first_owner) several = true;
    }
    var flags: u8 = 0;
    for (pairs, 0..) |pair, corner| {
        const h, const v = pair;
        const owner_h = owners[h];
        const owner_v = owners[v];
        if (owner_h == no_owner or owner_v == no_owner) continue;
        if (owner_h != record and owner_v != record) continue;
        const is_apart = owner_h != owner_v;
        const shades_differ = !is_apart and sides[h] == sides[v] and isShaded(sides[h]) and corner % 2 == 1;
        const is_edge = owner_h == clear_owner or owner_v == clear_owner;
        const blends = is_edge or (rounded[corner] and (is_apart or shades_differ or several));
        if (!blends) continue;
        const bit = @as(u8, 1) << @intCast(corner);
        flags |= bit;
        const other = if (owner_h == record) owner_v else owner_h;
        // Beside a transparent side, each draws its own share of the pixel:
        // the top or the bottom as if it came first, the others last.
        if (if (is_edge) owner_v == record else is_apart and other < record) flags |= bit << 4;
    }
    return flags;
}

/// Whether a side of this style is shaded darker on one side of the box
/// and lighter on the other.
fn isShaded(border_style: style.BorderStyle) bool {
    return switch (border_style) {
        .groove, .ridge, .inset, .outset => true,
        else => false,
    };
}

fn allNone(styles: style.BorderStyles) bool {
    return styles.top.isNone() and styles.right.isNone() and styles.bottom.isNone() and styles.left.isNone();
}

/// Whether the background of an element, `gradient` or else the color of
/// `look`, hides what is under its border box.
pub inline fn isOpaque(look: Tape.Paint, gradient: ?style.Gradient) bool {
    if (look.background.a == 255) return true;
    const linear = gradient orelse return false;
    return linear.from.a == 255 and linear.to.a == 255;
}

/// The colors of the box of an element.
pub const BoxColors = struct { background: Color, border: Color };

/// Whether an element of the layers `backgrounds` shows the change of its colors
/// from `from` to `to` in more than the records that `repaint` rewrites.
pub noinline fn recolorsMore(backgrounds: []const style.Background, from: BoxColors, to: BoxColors) bool {
    if (backgrounds.len == 0) return false;
    // Layers keep inside an opaque border, as `bleedInset` says.
    if ((from.border.a == 255) != (to.border.a == 255)) return true;
    return switch (LayerPaint.of(backgrounds)) {
        .plain => false,
        // The color may be in a run of its own.
        .attached => attached_layers.mayScrollColor(backgrounds[backgrounds.len - 1]) and !std.meta.eql(from.background, to.background),
        // The color is in the group of the layers.
        .blended, .clipped_to_text, .clipped_and_blended => !std.meta.eql(from.background, to.background),
    };
}

/// `isOpaque` for an element with an effect, a layer of which may cut the
/// color to its own box.
inline fn isOpaqueUnder(look: Tape.Paint, decor: *const Tape.Decor) bool {
    return decor.effect.backgrounds.len == 0 and isOpaque(look, decor.gradient);
}

/// `appendShadow` for the first shadow of an element whose background is
/// `gradient` or else the color of `look`. Out of line, so that an element
/// with no shadow saves no register for it.
noinline fn appendOuterShadow(out: *std.ArrayList(Record), rect: Rect, look: Tape.Paint, cast: style.Shadow, gradient: ?style.Gradient) Rect {
    return appendShadow(out, rect, look, cast, false, isOpaque(look, gradient));
}

/// Appends an element's outer shadow `cast`, the element's border box
/// moved, grown by the spread and blurred, as css-backgrounds-3
/// §shadow-shape draws one, to `out`, which has room, and returns a
/// rectangle that holds it. With `later`, it is a shadow past the first of
/// its element's list. It is cut inside the border box unless the element's
/// background is opaque there and hides it.
fn appendShadow(out: *std.ArrayList(Record), rect: Rect, look: Tape.Paint, cast: style.Shadow, later: bool, is_opaque: bool) Rect {
    const spread = cast.spread;
    // The spread grows the radii the border box is drawn with.
    const radii = fitCorners(look.radius, .{ .w = rect.w, .h = rect.h });
    const shape: Rect = .{
        .x = rect.x + cast.offset.x - spread,
        .y = rect.y + cast.offset.y - spread,
        .w = @max(rect.w + 2 * spread, 0),
        .h = @max(rect.h + 2 * spread, 0),
    };
    const blur = @max(cast.blur, 0);
    var record: Record = .shadow(.{
        .rect = shape,
        .corner_radii = if (spread == 0) radii else grownCorners(radii, rect, spread),
        .blur = blur,
        .color = cast.color,
    });
    if (later) record.padding = Record.later_flag;
    if (!is_opaque) record = record.cutByCaster(cast.offset, spread, radii);
    out.appendAssumeCapacity(record);
    // Three standard deviations, as the renderers draw it.
    const reach = 1.5 * blur;
    return .{ .x = shape.x - reach, .y = shape.y - reach, .w = shape.w + 2 * reach, .h = shape.h + 2 * reach };
}

/// Appends an element's inset shadow `cast` to `out`, which has room. It
/// draws inside the element's padding box, which `Record.insetShadow`
/// takes from its border box and its border's widths. With `later`, it is
/// a shadow past the first of its element's list.
fn appendInset(out: *std.ArrayList(Record), rect: Rect, look: Tape.Paint, cast: style.Shadow, later: bool) void {
    var record: Record = .insetShadow(.{
        .rect = rect,
        .corner_radii = look.radius,
        .border_widths = look.border_widths,
        .offset = cast.offset,
        .blur = @max(cast.blur, 0),
        .spread = cast.spread,
        .color = cast.color,
    });
    if (later) record.padding |= Record.later_flag;
    out.appendAssumeCapacity(record);
}

/// The index of `segment`, one of the scene's.
fn indexOf(scene: *const Scene, segment: *Segment) u32 {
    const first: [*]Segment = segment[0..1];
    return @intCast(first - scene.segments.items.ptr);
}

/// Makes room for the effect groups of segment `index`.
pub noinline fn growEffects(scene: *Scene, gpa: Allocator, index: u32) Allocator.Error!void {
    try scene.effects.appendNTimes(gpa, .{}, index + 1 - scene.effects.items.len);
}

/// Opens the effect group of `decor`, an element of `tape` painted into
/// segment `index`: adds the group to the segment's `Effects`, faded by
/// `alpha`, and appends the record that opens it, whose rectangle
/// `closeGroup` sets.
noinline fn openGroup(scene: *Scene, gpa: Allocator, tape: *Tape, segment: *Segment, index: u32, decor: *Tape.Decor, alpha: f32) Allocator.Error!void {
    if (scene.effects.items.len <= index) try growEffects(scene, gpa, index);
    const groups = &scene.effects.items[index].groups;
    const nodes = tape.nodes.slice();
    const effect = decor.effect;
    var radii = nodes.items(.paint)[decor.node].radius;
    var backdrop_filter = effect.backdrop_filter;
    if (effect.backdrop_filter.len != 0) if (tape.contourOf(decor.node)) |declared| {
        const rect = nodes.items(.rect)[decor.node];
        const widths = nodes.items(.paint)[decor.node].border_widths;
        const edge = contoured.edgeOf(tape, decor.node, declared, widths);
        if (edge.plainOf(rect, widths)) |plain| {
            radii = plain;
        } else {
            backdrop_filter = &.{};
            try contoured.paintBackdrop(scene, gpa, segment, index, &edge, rect, effect.backdrop_filter, alpha);
        }
    };
    try groups.append(gpa, .{
        .node = decor.node,
        .box = nodes.items(.rect)[decor.node],
        .radii = radii,
        .filter = effect.filter,
        .backdrop_filter = backdrop_filter,
        .clip_path = if (effect.clip_path) |clip| clipOf(tape, decor.node, clip) else null,
        .blend = if (effect.blend.mixes()) effect.blend else .normal,
        .alpha = alphaStep(alpha),
        .has_mask = if (effect.images) |images| images.hasMask() else false,
        .opened = @intCast(segment.records.items.len),
        .first_child = @intCast(segment.children.items.len),
    });
    try segment.records.ensureTotalCapacity(gpa, segment.records.items.len + 1 + nodes.len - decor.node + tape.decors.items.len);
    decor.opened = @intCast(segment.records.items.len);
    segment.records.appendAssumeCapacity(.group(@intCast(groups.items.len - 1), nodes.items(.rect)[decor.node], .open));
}

/// The alpha of a color nearest to `alpha`, so that a group fades as far as a
/// record faded alone does.
fn alphaStep(alpha: f32) f32 {
    return @round(std.math.clamp(alpha, 0, 1) * 255) / 255;
}

/// Fades the group that the element of `decor` opened in segment `index` by
/// `opacity`, which changes no record, and adds where it shows to the damage.
/// Returns false, and changes nothing, where no group stands for the element
/// there or a part of it is drawn from a copy.
pub fn fadeGroup(scene: *Scene, index: u32, decor: *const Tape.Decor, opacity: f32) bool {
    const alpha = alphaStep(opacity);
    if (index >= scene.effects.items.len or scene.extras.plane_groups) return false;
    const records = scene.segments.items[index].records.items;
    if (decor.opened >= records.len) return false;
    const mark = records[decor.opened].groupOf() orelse return false;
    const group = &scene.effects.items[index].groups.items[mark.index];
    if (group.node != decor.node) return false;
    if (group.alpha == alpha) return true;
    group.alpha = alpha;
    // `compose` damages all of a segment that it has not drawn yet.
    if (scene.has_damage and index < scene.drawn.items.len and scene.drawn.items[index].state != .painted) scene.damageRect(shownRecord(scene, index, decor.opened));
    return true;
}

/// Grows the effect groups around element `node` of `tape`, which segment
/// `index` draws, to hold its shadow `shadow`, which moved since they were
/// painted. Returns false where only a paint finds what one draws, or what a
/// plane that draws the segment does, or what the view around it goes over.
pub noinline fn holdShadow(scene: *Scene, index: u32, tape: *const Tape, node: u32, shadow: style.Shadow) bool {
    if (shadow.inset) return true;
    const nodes = tape.nodes.slice();
    var buffer: [1]Record = undefined;
    var drawn: std.ArrayList(Record) = .initBuffer(&buffer);
    const cast = appendOuterShadow(&drawn, nodes.items(.rect)[node], nodes.items(.paint)[node], shadow, null);
    const bounds_held = &scene.segments.items[index].bounds;
    const grown = hull(bounds_held.*, cast);
    if (!std.meta.eql(grown, bounds_held.*)) {
        if (scene.isMounted(index) or !scene.mounted.holds(index, grown)) return false;
        if (scene.has_view_groups) {
            bounds_held.* = grown;
            scene.extras.view_groups = true;
        }
    }
    if (index >= scene.effects.items.len) return true;
    const records = scene.segments.items[index].records.items;
    for (scene.effects.items[index].groups.items) |*group| {
        const from = group.node orelse continue;
        if (node < from or node >= nodes.items(.end)[from]) continue;
        const bounds = group.bounds orelse continue;
        const reach = if (group.clip_path) |*figure| intersect(cast, figure.bounds()) else cast;
        if (reach.w <= 0 or reach.h <= 0 or std.meta.eql(hull(bounds, reach), bounds)) continue;
        const opened = tape.decors.items[tape.decorOf(from).?].opened;
        if (group.has_mask or scene.extras.plane_groups or opened >= records.len or style.Filter.reachOf(group.filter, scene.filters) != 0) return false;
        group.bounds = hull(bounds, reach);
        group.source = hull(group.source, reach);
        group.own = hull(group.own, cast);
        records[opened].rect = hull(records[opened].rect, reach);
    }
    return true;
}

/// Closes the effect group of `decor` after its element's last descendant
/// painted: appends its mask's records after a mask record, if it has a
/// mask, and the record that closes it, and gives the record that opens it
/// a rectangle that holds everything the group draws. `has_runs` says that
/// the segment holds the element's runs, as for `paintOwn`. Returns that
/// rectangle.
noinline fn closeGroup(scene: *Scene, gpa: Allocator, system: anytype, tape: *Tape, segment: *Segment, index: u32, has_runs: bool, decor: *const Tape.Decor) Allocator.Error!Rect {
    const open = decor.opened;
    const group = segment.records.items[open].groupOf().?.index;
    const nodes = tape.nodes.slice();
    const n = decor.node;
    const rect = nodes.items(.rect)[n];
    const records = &segment.records;
    var bounds = boundsOfGroup(tape, segment, open, n);
    const own = bounds;
    var limit: ?Rect = null;
    const effect = decor.effect;
    scene.effects.items[index].groups.items[group].source = filter_reach.grown(bounds, style.Filter.innerReachOf(effect.filter, scene.filters));
    bounds = filter_reach.grown(bounds, style.Filter.reachOf(effect.filter, scene.filters));
    const mask: ?*const style.Images = if (effect.images) |images| (if (images.hasMask()) images else null) else null;
    // A clip path paints nothing outside its shape, nor does a mask outside
    // the border box unless a layer of it paints past it.
    if (scene.effects.items[index].groups.items[group].clip_path) |*figure| {
        limit = figure.bounds();
        bounds = intersect(bounds, limit.?);
    }
    if (mask) |images| {
        var reached = maskReach(images, rect, nodes.items(.paint)[n].border_widths, bounds);
        if (inline_fragments.iterateMask(tape, n, scene.scale)) |pieces| {
            var it = pieces;
            while (it.next()) |piece| reached = hull(reached, maskReach(images, piece.rect, nodes.items(.paint)[n].border_widths, bounds));
        }
        bounds = intersect(bounds, reached);
        limit = if (limit) |cut| intersect(cut, reached) else reached;
    }
    try records.ensureTotalCapacity(gpa, records.items.len + 2 + nodes.len - n + tape.decors.items.len);
    if (mask) |images| try appendMask(scene, gpa, system, tape, segment, group, decor, has_runs, images, bounds);
    records.appendAssumeCapacity(.group(group, rect, .close));
    records.items[open].rect = bounds;
    const closed = &scene.effects.items[index].groups.items[group];
    closed.box = rect;
    closed.bounds = bounds;
    holdViews(scene, segment, index, group, own, limit);
    return bounds;
}

/// Notes the views painted into group `group` of `segment` since it opened, for
/// `view_groups.hold`. The group draws `own` besides them before its effects,
/// which cut it to `limit`.
noinline fn holdViews(scene: *Scene, segment: *const Segment, index: u32, group: u32, own: Rect, limit: ?Rect) void {
    const closed = &scene.effects.items[index].groups.items[group];
    closed.end_child = @intCast(segment.children.items.len);
    if (closed.end_child == closed.first_child) return;
    closed.own = own;
    closed.limit = limit;
    scene.has_view_groups = true;
    scene.extras.view_groups = true;
}

/// Returns a rectangle that holds what the records of `segment` past `open`,
/// which opens the group of element `n`, and the elements inside `n` draw.
fn boundsOfGroup(tape: *const Tape, segment: *const Segment, open: u32, n: usize) Rect {
    const records = segment.records.items;
    const nodes = tape.nodes.slice();
    const rects = nodes.items(.rect);
    var bounds = rects[n];
    for (records[open + 1 ..]) |record| {
        if (record.contextIndex() != null) continue;
        // A group inside has closed, so its open record holds what its
        // filter draws around it too.
        if (record.groupOf()) |mark| {
            if (mark.part == .open) bounds = hull(bounds, record.rect);
            continue;
        }
        bounds = hull(bounds, drawnRect(record));
    }
    for (rects[n..nodes.items(.end)[n]]) |inside| bounds = hull(bounds, inside);
    return reachOfStuck(tape, segment, open, bounds);
}

/// Grows the bounds of `segment`, which hold nothing where it `is_empty`, to hold
/// each element of `position.Strays`: the pointer on one is on the element around
/// it, though it may paint nothing. The hit test reads the bounds of the views
/// inside another, so the root view needs none of this. Out of line, since inlined
/// it takes registers from the loop that paints each element.
noinline fn holdStrays(tape: *const Tape, segment: *Segment, is_empty: bool) void {
    const rects = tape.nodes.items(.rect);
    const hides = visibility.hasHidden(tape);
    // A sticky run may move an element out of the bounds that hold it.
    const is_stuck = segment.stacking.stickyRuns().len != 0;
    var strays: position.Strays = .init(tape);
    var held: ?Rect = null;
    while (strays.next()) |node| {
        const rect = rects[node];
        if (!is_empty and !is_stuck and isWithin(rect, segment.bounds)) continue;
        if (!(rect.w > 0 and rect.h > 0) or (hides and visibility.isHidden(tape, node))) continue;
        held = if (held) |around| hull(around, rect) else rect;
    }
    const reached = reachOfStuck(tape, segment, 0, held orelse return);
    segment.bounds = if (is_empty) reached else hull(segment.bounds, reached);
}

/// Whether one of the elements that `positions` place stands outside `bounds`.
/// Most views that position one have none, and pay this in place of `holdStrays`.
noinline fn standsOutside(positions: []const Tape.Position, rects: []const Rect, bounds: Rect) bool {
    return for (positions) |placed| {
        if (!isWithin(rects[placed.node], bounds)) break true;
    } else false;
}

/// Whether `outer` holds all of `rect`.
fn isWithin(rect: Rect, outer: Rect) bool {
    return rect.x >= outer.x and rect.y >= outer.y and rect.x + rect.w <= outer.x + outer.w and rect.y + rect.h <= outer.y + outer.h;
}

/// Returns `rect`, which holds what the records of `segment` from `first` on
/// draw where layout put them, grown to hold it where the runs of sticky
/// elements among them move it too.
inline fn reachOfStuck(tape: *const Tape, segment: *const Segment, first: u32, rect: Rect) Rect {
    if (segment.stacking.stickyRuns().len == 0) return rect;
    return grownByStuck(tape, segment, first, rect);
}

noinline fn grownByStuck(tape: *const Tape, segment: *const Segment, first: u32, rect: Rect) Rect {
    var reach: [2]Point = @splat(.{});
    for (segment.stacking.stickyRuns()) |*stuck| {
        if (stuck.first < first) continue;
        const ends = stuck.extremes(tape) orelse continue;
        for (&reach, ends) |*sum, end| sum.* = .{ .x = sum.x + end.x, .y = sum.y + end.y };
    }
    return grownBy(rect, reach);
}

/// `rect` grown to hold it wherever a move from `reach[0]` to `reach[1]` puts
/// it.
fn grownBy(rect: Rect, reach: [2]Point) Rect {
    const least, const most = reach;
    return .{ .x = rect.x + least.x, .y = rect.y + least.y, .w = rect.w + most.x - least.x, .h = rect.h + most.y - least.y };
}

/// Notes how far each run of a sticky element in the view whose segment is
/// `index` may move the contexts it holds, for `withInner`, and moves the
/// perspective of each plane that sticks.
noinline fn noteStuckContexts(gpa: Allocator, scene: *Scene, tape: *const Tape, index: u32) Allocator.Error!void {
    const view = &scene.segments.items[index];
    const spatial = &scene.spatial.items[index];
    try scrolled_perspective.note(gpa, scene, tape, index);
    const stickies = view.stacking.stickies orelse return;
    for (stickies.items) |*stuck| {
        stuck.reach = stuck.extremes(tape) orelse continue;
        const run = view.clips.items[stuck.run];
        for (spatial.contexts.items) |context| {
            if (context.record < run.first or context.record >= run.end) continue;
            spatial.may_reach_out = true;
            spatial.reaches_out = true;
        }
    }
}

/// Appends the layers of the mask of an effect group, `group` of the element
/// of `decor`, each after the mask record that begins it, from the last layer
/// up to the first and the border of the mask over them, as css-masking-1
/// §the-mask composites them, and leaves room for the close. `images` is the
/// group of `decor` that holds the mask, and `bounds` what the effect group
/// draws, where a layer of `no-clip` paints.
noinline fn appendMask(scene: *Scene, gpa: Allocator, system: anytype, tape: *Tape, segment: *Segment, group: u32, decor: *const Tape.Decor, has_runs: bool, images: *const style.Images, bounds: Rect) Allocator.Error!void {
    const nodes = tape.nodes.slice();
    const n = decor.node;
    const rect = nodes.items(.rect)[n];
    const records = &segment.records;
    var is_folded = images.mask.len + @intFromBool(images.mask_border != null) > 1;
    for (images.mask) |layer| is_folded = is_folded or layer.mode == .luminance;
    if (images.mask_border) |border| is_folded = is_folded or border.mode == .luminance;
    const room = 1 + nodes.len - n + tape.decors.items.len;
    const pieces = inline_fragments.iterateMask(tape, n, scene.scale);
    var painter: MaskPainter = .{ .gpa = gpa, .tape = tape, .records = records, .n = n, .pictures = .{ .target = scene, .atlas = &system.atlas, .decor = decor, .tape = tape }, .bounds = bounds, .image = undefined };
    var i = images.mask.len;
    while (i > 0) {
        i -= 1;
        const layer = images.mask[i];
        try records.ensureTotalCapacity(gpa, records.items.len + 1 + room);
        records.appendAssumeCapacity(.maskLayer(group, rect, .{ .composite = layer.composite, .is_luminance = layer.mode == .luminance, .is_folded = is_folded }));
        painter.image = .{ .layer = layer };
        _ = if (pieces) |it| try inline_fragments.paint(gpa, tape, segment, n, it, has_runs, painter) else try painter.paint();
    }
    if (images.mask_border) |border| {
        try records.ensureTotalCapacity(gpa, records.items.len + 1 + room);
        records.appendAssumeCapacity(.maskLayer(group, rect, .{ .is_luminance = border.mode == .luminance, .is_folded = is_folded }));
        painter.image = .{ .border = border };
        _ = if (pieces) |it| try inline_fragments.paint(gpa, tape, segment, n, it, has_runs, painter) else try painter.paint();
    }
    try records.ensureTotalCapacity(gpa, records.items.len + room);
}

/// Where `clip` cuts element `n`.
noinline fn clipOf(tape: *const Tape, n: u32, clip: *const style.ClipPath) Figure {
    return clip.figureIn(position.boxesOf(tape, n));
}

/// Paints one image of the mask of element `n` where its rectangle is.
const MaskPainter = struct {
    gpa: Allocator,
    tape: *const Tape,
    records: *std.ArrayList(Record),
    n: u32,
    pictures: layers.Pictures,
    bounds: Rect,
    image: union(enum) { layer: style.Background, border: style.BorderImage },

    pub fn paint(painter: MaskPainter) Allocator.Error!?Rect {
        const nodes = painter.tape.nodes.slice();
        const look = nodes.items(.paint)[painter.n];
        var boxes: layers.Boxes = .of(nodes.items(.rect)[painter.n], look.radius, look.border_widths, nodes.items(.layout)[painter.n].padding);
        boxes.unclipped = painter.bounds;
        return switch (painter.image) {
            .layer => |layer| layers.appendLayer(painter.gpa, painter.records, painter.pictures, boxes, layer),
            .border => |border| border_image.append(painter.gpa, painter.records, painter.pictures, boxes, border),
        };
    }
};

/// Where a mask paints, of an element whose border box is `rect` and whose
/// border is `widths` wide: the border box, `bounds` where a layer of
/// `no-clip` paints past it, and the border image area where the border of
/// the mask reaches past it.
fn maskReach(images: *const style.Images, rect: Rect, widths: geometry.Edges, bounds: Rect) Rect {
    for (images.mask) |layer| {
        if (layer.clip == .no_clip) return bounds;
    }
    const border = images.mask_border orelse return rect;
    return border_image.areaOf(border, rect, widths);
}

/// The widths of a border whose sides have `styles`, with a side of no
/// style none wide, as CSS computes `border-width` and as a border image
/// scales by them. zui keeps such a side's width in layout.
pub fn borderWidthsOf(widths: geometry.Edges, styles: style.BorderStyles) geometry.Edges {
    return .{
        .top = if (styles.top.isNone()) 0 else widths.top,
        .right = if (styles.right.isNone()) 0 else widths.right,
        .bottom = if (styles.bottom.isNone()) 0 else widths.bottom,
        .left = if (styles.left.isNone()) 0 else widths.left,
    };
}

/// The radii `radii` of the box `rect` moved `distance` out of it, or into it
/// below zero.
pub noinline fn grownCorners(radii: geometry.Corners, rect: Rect, distance: f32) geometry.Corners {
    const edge = @min(rect.w, rect.h);
    return .{
        .top_left = grownRadius(radii.top_left, edge, distance),
        .top_right = grownRadius(radii.top_right, edge, distance),
        .bottom_right = grownRadius(radii.bottom_right, edge, distance),
        .bottom_left = grownRadius(radii.bottom_left, edge, distance),
    };
}

/// The radius of a corner of `radius` moved `distance` out of a box whose
/// shorter side is `edge`, or into it below zero. A small radius grows by less
/// than the distance and a square corner stays square, the "outset-adjusted
/// border radius" of css-borders-4 §corner-shaping.
pub fn grownRadius(radius: f32, edge: f32, distance: f32) f32 {
    if (radius <= 0) return 0;
    if (distance <= 0) return @max(radius + distance, 0);
    const coverage = 2 * radius / edge;
    if (radius > distance or coverage > 1) return radius + distance;
    const short = 1 - (radius / distance);
    return radius + distance * (1 - (short * short * short * (1 - (coverage * coverage * coverage))));
}

/// Asks a renderer to draw each of the image records `records` by the
/// texel nearest to each pixel, as `image-rendering: pixelated` and
/// `crisp-edges` ask of a picture.
pub fn sampleNearest(records: []Record) void {
    for (records) |*record| record.* = record.sampled(true);
}

/// The smallest rectangle that holds both.
pub fn hull(a: Rect, b: Rect) Rect {
    const x = @min(a.x, b.x);
    const y = @min(a.y, b.y);
    return .{ .x = x, .y = y, .w = @max(a.x + a.w, b.x + b.w) - x, .h = @max(a.y + a.h, b.y + b.h) - y };
}

/// Moves the record of element `n`'s look past the outer shadows after the
/// first of its list, which paint before its own records and which a look
/// does not rewrite, so that `repaint` finds the element's own records at
/// it. The runs of `paintTape` set the record before they paint. `paintOwn`
/// sets it after, from `laterShadows`, so a stacked element's target holds
/// `no_record` here and is left to it.
noinline fn passLaterShadows(tape: *Tape, n: usize, effect: Tape.Effect) void {
    @branchHint(.cold);
    const found = tape.targetOf(@intCast(n)) orelse return;
    const target = &tape.targets.items[found];
    if (target.record == Tape.Target.no_record) return;
    var outer: u32 = 0;
    for (effect.moreShadows()) |cast| outer += @intFromBool(!cast.inset);
    target.record += outer;
}

/// How many of `records` from the first are outer shadows after the first
/// of their element's list, as `passLaterShadows` counts them.
pub fn laterShadows(records: []const Record) usize {
    var count: usize = 0;
    while (count < records.len and records[count].kind == .shadow and records[count].padding & Record.later_flag != 0) count += 1;
    return count;
}

/// Cuts the outer shadows after the first of an element, whose own records start
/// at `first` in `segment`, where its background does not hide them, as
/// `appendShadow` cuts them, and leaves them whole where it does. Its border box is
/// `rect` with corners of `radii`. Such a change comes with one of the box's own
/// record, and moves the generation on once more, as for the border's sides in
/// `repaintEffect`, since they lie before the element's first record.
noinline fn recutLaterShadows(segment: *Segment, first: u32, rect: Rect, radii: geometry.Corners, is_opaque: bool) void {
    @branchHint(.cold);
    const records = segment.records.items;
    const corners = fitCorners(radii, .{ .w = rect.w, .h = rect.h });
    var is_changed = false;
    var at = first;
    while (at > 0) {
        at -= 1;
        const record = &records[at];
        if (record.kind != .shadow or record.isInset() or record.padding & Record.later_flag == 0) break;
        if ((record.padding & Record.outside_flag == 0) == is_opaque) continue;
        const spread = (record.rect.w - rect.w) / 2;
        const offset: Point = .{ .x = record.rect.x - rect.x + spread, .y = record.rect.y - rect.y + spread };
        record.* = if (is_opaque) record.uncut() else record.cutByCaster(offset, spread, corners);
        is_changed = true;
    }
    if (is_changed) segment.generation +%= 1;
}

/// The first record that a look rewrites of contoured element `n`, which
/// `paintContoured` just painted into `segment`, or null for any other
/// element: the one before its quad where it casts a shadow, as `repaint`
/// finds the quad of every element from there.
fn lookRecord(segment: *const Segment, tape: *const Tape, n: u32) ?usize {
    const found = tape.decorOf(n) orelse return null;
    const decor = &tape.decors.items[found];
    const images = decor.effect.images orelse return null;
    if (images.contour == null) return null;
    const looks = segment.effect_looks.items;
    var at = looks.len - 1;
    while (at > 0 and looks[at - 1].is_followed) at -= 1;
    const last = looks[at];
    if (last.ring == null) return null;
    return last.quad - @intFromBool(decor.shadow != null and !decor.shadow.?.inset);
}

/// Rewrites the records of an element with a look, which start at `first`
/// in `segment`, to what `look`, `shadow` and `gradient` paint, faded by
/// `alpha`, and returns whether that changed them. An element whose records
/// are not there, as after a paint that failed before it reached them, is
/// left as it is.
pub fn repaint(
    segment: *Segment,
    first: u32,
    rect: Rect,
    look: Tape.Paint,
    shadow: ?style.Shadow,
    gradient: ?style.Gradient,
    alpha: f32,
) bool {
    if (segment.effect_looks.items.len != 0) return repaintAmongEffects(segment, first, rect, look, shadow, gradient, alpha);
    return repaintDecorated(segment, first, rect, look, shadow, gradient, alpha);
}

/// `repaint` in a segment that holds effect looks: that of an element with
/// one as `repaintEffect` paints it, and any other as `repaintDecorated`
/// does. Out of line, so that `repaint` in a segment that holds none pays
/// one test for them: the search inside `repaint` costs a hover frame
/// about 20 instructions.
noinline fn repaintAmongEffects(
    segment: *Segment,
    first: u32,
    rect: Rect,
    look: Tape.Paint,
    shadow: ?style.Shadow,
    gradient: ?style.Gradient,
    alpha: f32,
) bool {
    const at = effectLookOf(segment, first, shadow) orelse return repaintDecorated(segment, first, rect, look, shadow, gradient, alpha);
    const looks = segment.effect_looks.items[at..];
    if (looks[0].piece == null) return repaintLook(segment, first, &looks[0], rect, look, shadow, gradient, alpha);
    const before = looks[0].quad - first;
    var is_changed = false;
    for (looks) |*piece| {
        if (piece.quad >= segment.records.items.len or !std.meta.eql(segment.records.items[piece.quad], piece.painted)) break;
        if (repaintLook(segment, piece.quad - before, piece, piece.piece.?, look, shadow, gradient, alpha)) is_changed = true;
        if (!piece.is_followed) break;
    }
    // The pieces do not follow one another, so the generation moves on once
    // more, which has `Window.damageLooks` damage the segment whole.
    if (is_changed) segment.generation +%= 1;
    return is_changed;
}

/// `repaint` for an element, or a piece of one, whose look `found` keeps,
/// and whose records start at `first`.
fn repaintLook(
    segment: *Segment,
    first: u32,
    found: *EffectLook,
    rect: Rect,
    look: Tape.Paint,
    shadow: ?style.Shadow,
    gradient: ?style.Gradient,
    alpha: f32,
) bool {
    if (found.ring != null) return repaintContoured(segment, found, rect, look, shadow, gradient, alpha);
    var shown = look;
    if (found.radii) |radii| shown.radius = radii;
    var buffer: [2]Record = undefined;
    var next: std.ArrayList(Record) = .initBuffer(&buffer);
    _ = appendDecorated(&next, rect, shown, shadow, gradient, true);
    if (first >= segment.records.items.len or segment.records.items.len - first < next.items.len) return false;
    return repaintEffect(segment, first, found, next.items, rect, shown, shadow, gradient, alpha);
}

/// `repaint` for an element whose records `appendDecorated` painted.
inline fn repaintDecorated(
    segment: *Segment,
    first: u32,
    rect: Rect,
    look: Tape.Paint,
    shadow: ?style.Shadow,
    gradient: ?style.Gradient,
    alpha: f32,
) bool {
    var buffer: [2]Record = undefined;
    var next: std.ArrayList(Record) = .initBuffer(&buffer);
    _ = appendDecorated(&next, rect, look, shadow, gradient, true);
    if (first >= segment.records.items.len or segment.records.items.len - first < next.items.len) return false;
    if (shadow) |cast| if (cast.inset) return repaintApart(segment, first, next.items, alpha);
    const records = segment.records.items[first..][0..next.items.len];
    var is_changed = false;
    for (records, next.items) |*record, painted| {
        if (rewrite(record, painted, alpha)) is_changed = true;
    }
    if (is_changed) segment.generation +%= 1;
    return is_changed;
}

/// The index of the effect look of the element whose records start at
/// `first` in `segment` and whose shadow is `shadow`, when the record of its
/// quad is still the one that look last wrote, or null.
inline fn effectLookOf(segment: *const Segment, first: u32, shadow: ?style.Shadow) ?usize {
    const outer = if (shadow) |cast| !cast.inset else false;
    const quad = first + @intFromBool(outer);
    const looks = segment.effect_looks.items;
    const found = std.sort.binarySearch(EffectLook, looks, quad, EffectLook.orderQuad) orelse return null;
    if (quad >= segment.records.items.len or !std.meta.eql(segment.records.items[quad], looks[found].painted)) return null;
    return found;
}

/// Whether element `n` of `tape`, whose records start at `first` in `segment` and
/// whose first shadow is `shadow`, shows the colors of `look` in more than the
/// records that `repaint` rewrites.
pub noinline fn recolorsPast(segment: *const Segment, first: u32, tape: *const Tape, n: u32, look: *const Tape.Paint, shadow: ?style.Shadow) bool {
    const held = &segment.effect_looks.items[effectLookOf(segment, first, shadow) orelse return false];
    const decor = &tape.decors.items[tape.decorOf(n) orelse return false];
    return recolorsMore(
        decor.effect.backgrounds,
        .{ .background = held.background, .border = held.border },
        .{ .background = look.background, .border = look.border_color },
    );
}

/// Cuts the outer shadows of element `found` for the color of `look`: the first,
/// which is `cast` and which `appendShadow` made as `painted`, where the element has
/// background layers, and those after it. The bottom layer may clip the color, so
/// that an opaque color hides no shadow. Out of line, so that an element with no
/// shadow pays nothing for it.
noinline fn cutShadows(segment: *Segment, first: u32, painted: *Record, found: *const EffectLook, rect: Rect, look: Tape.Paint, cast: style.Shadow, gradient: ?style.Gradient) void {
    const quad = &found.geometry;
    if (quad.clip != null and !cast.inset) painted.* = painted.cutByCaster(cast.offset, cast.spread, fitCorners(look.radius, .{ .w = rect.w, .h = rect.h }));
    recutLaterShadows(segment, first, rect, look.radius, quad.clip == null and isOpaque(look, gradient));
}

/// `repaint` for an element whose border its effect paints apart from its
/// quad, as `found` keeps it: its quad in the boxes its first paint drew it
/// in, as `appendEffect` draws it, and the quads of its border in the
/// color of `look`, where they are as many as its paint drew. `next` holds
/// what `appendDecorated` would write. Out of line, so that an element of a
/// segment with no such look pays one test for it.
noinline fn repaintEffect(
    segment: *Segment,
    first: u32,
    found: *EffectLook,
    next: []Record,
    rect: Rect,
    look: Tape.Paint,
    shadow: ?style.Shadow,
    gradient: ?style.Gradient,
    alpha: f32,
) bool {
    @branchHint(.cold);
    const at = found.quad - first;
    next[at] = found.geometry.record(rect, look, gradient);
    const is_inset = if (shadow) |cast| cast.inset else false;
    var is_changed = false;
    if (shadow) |cast| cutShadows(segment, first, &next[0], found, rect, look, cast, gradient);
    if (is_inset) {
        is_changed = repaintApart(segment, first, next, alpha);
    } else {
        for (segment.records.items[first..][0..next.len], next) |*record, painted| {
            if (rewrite(record, painted, alpha)) is_changed = true;
        }
        if (is_changed) segment.generation +%= 1;
    }
    found.painted = segment.records.items[found.quad];
    if (found.sides == EffectLook.none) return is_changed;
    var sides_buffer: [4]Record = undefined;
    var sides: std.ArrayList(Record) = .initBuffer(&sides_buffer);
    if (found.geometry.showsBorder(look)) appendSides(&sides, rect, look, found.geometry.borderEffect(), true);
    const records = segment.records.items;
    if (sides.items.len != found.sides_len or found.sides + found.sides_len > records.len) return is_changed;
    var sides_changed = false;
    for (records[found.sides..][0..found.sides_len], sides.items) |*record, painted| {
        if (rewrite(record, painted, alpha)) sides_changed = true;
    }
    // `Window.damageLooks` damages the two records at the element's first
    // for a look, which the border's quads lie past. The generation moves
    // on once more than the rewrites, which tells it that more changed, so
    // that it damages the segment whole.
    if (sides_changed) segment.generation +%= if (is_changed) 1 else 2;
    return is_changed or sides_changed;
}

/// `repaint` for an element that `contoured.paint` painted: its background,
/// its first shadow and the ring of its border take the colors of the look
/// where they stand, and the runs around them stay.
fn repaintContoured(
    segment: *Segment,
    found: *EffectLook,
    rect: Rect,
    look: Tape.Paint,
    shadow: ?style.Shadow,
    gradient: ?style.Gradient,
    alpha: f32,
) bool {
    const records = segment.records.items;
    const ring = found.ring.?;
    var is_changed = rewrite(&records[found.quad], contoured.backgroundQuad(found.geometry, rect, records[found.quad].rect, ring.relevant != null, look, gradient), alpha);
    found.painted = records[found.quad];
    if (shadow) |cast| if (found.shadow < records.len) {
        var painted = records[found.shadow];
        painted.color = cast.color;
        if (rewrite(&records[found.shadow], painted, alpha)) is_changed = true;
    };
    if (found.sides != EffectLook.none and found.sides + found.sides_len <= records.len) {
        var buffer: [4]Record = undefined;
        var sides: std.ArrayList(Record) = .initBuffer(&buffer);
        contoured.appendRing(&sides, ring, found.geometry.borderEffect(), look.border_color);
        if (sides.items.len == found.sides_len) {
            for (records[found.sides..][0..found.sides_len], sides.items) |*record, painted| {
                if (rewrite(record, painted, alpha)) is_changed = true;
            }
        }
    }
    // The records do not follow one another, so the generation moves on
    // twice, which has `Window.damageLooks` damage the segment whole.
    if (is_changed) segment.generation +%= 2;
    return is_changed;
}

/// Rewrites `record` to `painted` faded by `alpha`, and returns whether
/// that changed it. A look never changes the styles of a border's sides,
/// nor the corners they blend.
inline fn rewrite(record: *Record, painted: Record, alpha: f32) bool {
    var faded = painted.faded(alpha);
    if (record.kind == .quad and faded.kind == .quad) {
        faded.page = record.page;
        faded.padding = record.padding;
    }
    if (std.meta.eql(record.*, faded)) return false;
    record.* = faded;
    return true;
}

/// `repaint` for an element whose shadow is an inset one, which paints
/// after its background layers and its later inset shadows, so that its
/// records do not follow one another. Out of line, so that an element with
/// an outer shadow or none pays nothing for it.
noinline fn repaintApart(segment: *Segment, first: u32, next: []const Record, alpha: f32) bool {
    @branchHint(.cold);
    const all = segment.records.items;
    var is_changed = false;
    for (next, 0..) |painted, i| {
        var at = first + i;
        if (painted.isInset()) {
            while (at < all.len and !(all[at].isInset() and all[at].padding & Record.later_flag == 0)) at += 1;
            if (at == all.len) break;
        }
        if (rewrite(&all[at], painted, alpha)) is_changed = true;
    }
    if (is_changed) segment.generation +%= 1;
    return is_changed;
}

/// Appends the glyphs of text element `n` of `tape` to a segment, leaves
/// room for a quad for each element after it, and returns a rectangle that
/// holds the element and its text. The text learns where its glyphs are,
/// which a look that colors it rewrites.
///
/// Never inline, and it reads the element itself: with the code of a text
/// in the loop of `paint`, or the loop handing it the element's columns, a
/// tape with no text pays for it, up to 29% more instructions in the loop.
noinline fn paintText(
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    segment: *Segment,
    n: usize,
) @TypeOf(system.*).Error!Rect {
    const nodes = tape.nodes.slice();
    const rect = nodes.items(.rect)[n];
    const index = nodes.items(.payload)[n];
    const first = segment.records.items.len;
    const size = try text_element.paint(system, gpa, tape, index, rect, tape.cornerOf(n), frame, scene, &segment.records);
    const run = &tape.texts.items[index];
    run.first_record = @intCast(first);
    run.end_record = @intCast(segment.records.items.len);
    try ensureUnusedRecords(&segment.records, gpa, nodes.len - n + tape.decors.items.len);
    return .{ .x = rect.x, .y = rect.y, .w = @max(rect.w, size.w), .h = @max(rect.h, size.h) };
}

/// Paints the run of kind `lined` at text element `n` of `tape`: its quad,
/// where it shows one, as the walk of elements paints it, and its text
/// with its lines, as `paintLinedText` paints them. Returns a rectangle
/// that holds what it drew, or null when it drew nothing.
noinline fn paintLinedRun(
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    segment: *Segment,
    paragraphs: ?*InlineCursor,
    n: usize,
) @TypeOf(system.*).Error!?Rect {
    const nodes = tape.nodes.slice();
    const look = nodes.items(.paint)[n];
    const rect = nodes.items(.rect)[n];
    var drawn: ?Rect = null;
    if (look.background.a != 0 or (look.border_color.a != 0 and hasBorder(look.border_widths))) {
        segment.records.appendAssumeCapacity(.quad(.{
            .rect = rect,
            .background = look.background,
            .border_color = look.border_color,
            .border_widths = look.border_widths,
            .corner_radii = look.radius,
        }));
        drawn = rect;
    }
    const text_rect = try paintLinedText(scene, gpa, system, frame, tape, segment, paragraphs, n);
    return if (drawn) |inside| hull(inside, text_rect) else text_rect;
}

/// Paints text element `n` of `tape` with the lines that the elements
/// around it draw: their underlines and overlines, then its glyphs, as
/// `paintInlineText` paints them with `paragraphs` and `paintText` without,
/// and its emphasis marks, then their lines through, as
/// `text_decoration.paintAround` says, with the shadows of the glyphs, the
/// marks and the lines under all of them, as `text_shadow.cast` says. Returns a
/// rectangle that holds them all. Out of line, as `paintText` is, so that a
/// text with no decoration around it pays one test for it.
noinline fn paintLinedText(
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    segment: *Segment,
    paragraphs: ?*InlineCursor,
    n: usize,
) @TypeOf(system.*).Error!Rect {
    const element: u32 = @intCast(n);
    if (tape.text_shadows != null) if (paragraphs) |cursor| if (cursor.find(n)) |p| {
        if (tape.paragraphScratch().?.kept.items[p].raising_run == element) try text_element.raiseMarks(gpa, tape, p, &segment.records);
    };
    if (if (paragraphs) |cursor| cursor.find(n) == null else true) try text_element.alignRows(system, gpa, tape, element, scene.scale, frame);
    const lines: u32 = @intCast(segment.records.items.len);
    const under = try text_decoration.paintAround(scene, gpa, system, frame, tape, segment, element, .under, null);
    var drawn = if (text_element.writingOf(tape, tape.texts.items[tape.nodes.items(.payload)[n]]).mode.isVertical())
        try paintVerticalText(scene, gpa, system, frame, tape, segment, paragraphs, n)
    else if (paragraphs) |cursor|
        try paintInlineText(scene, gpa, system, frame, tape, segment, cursor, n)
    else
        try paintText(scene, gpa, system, frame, tape, segment, n);
    // The marks paint with the glyphs, before the lines through them.
    if (marks.isOn(tape)) {
        const p = if (paragraphs) |cursor| cursor.find(n) else null;
        if (try emphasis.paint(scene, gpa, system, tape, segment, p, element)) |rect| drawn = hull(drawn, rect);
    }
    const over = try text_decoration.paintAround(scene, gpa, system, frame, tape, segment, element, .over, null);
    // The shadows go under all of it, the lines among what they copy.
    if (tape.text_shadows != null) if (try text_shadow.cast(scene, gpa, tape, segment, element, lines)) |shadows| {
        drawn = hull(drawn, shadows.rect);
        text_decoration.moveDrawn(tape, element, lines, shadows.room);
    };
    if (under) |rect| drawn = hull(drawn, rect);
    if (over) |rect| drawn = hull(drawn, rect);
    return drawn;
}

/// Whether a text of the tape's window may have marks beside it, stand in a
/// vertical line, have an alignment of its own or start with a first line or
/// first letter that draws lines, which `paintLinedText` paints, so that a tape
/// of any other window asks no text for them.
pub fn hasLinedTexts(tape: *const Tape) bool {
    return if (tape.spacings) |table| table.has_lined else false;
}

/// `paintInlineText`, or `paintText` without `paragraphs`, for a text that
/// stands in a vertical line. What layout keeps of a paragraph is in its flow.
noinline fn paintVerticalText(
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    segment: *Segment,
    paragraphs: ?*InlineCursor,
    n: usize,
) @TypeOf(system.*).Error!Rect {
    const nodes = tape.nodes.slice();
    const rect = nodes.items(.rect)[n];
    const index = nodes.items(.payload)[n];
    const first = segment.records.items.len;
    const run = &tape.texts.items[index];
    const mode = text_element.writingOf(tape, run.*).mode;
    var drawn = rect;
    const found = if (paragraphs) |cursor| cursor.find(n) else null;
    if (found) |p| {
        const paragraph = tape.declaredParagraphs()[p].node;
        if (n != paragraph + 1) {
            const inset = tape.paragraphScratch().?.kept.items[p].inset;
            const corner = vertical.cornerOf(mode, nodes.items(.rect)[paragraph]);
            const start = vertical.penOf(mode, inset.x, inset.y, 0);
            try text_element.paintRun(system, gpa, tape, p, @intCast(n), mode, true, .{ .x = corner.x + start.x, .y = corner.y + start.y }, scene, &segment.records);
        } else if (tape.paragraphScratch().?.paints_anchors) {
            return paintAnchor(scene, gpa, system, tape, segment, p, n);
        } else {
            run.first_record = @intCast(first);
            run.end_record = @intCast(first);
        }
    } else {
        drawn = hull(rect, try text_element.paintVertical(system, gpa, tape, index, mode, rect, tape.cornerOf(n), frame, scene, &segment.records));
        run.first_record = @intCast(first);
        run.end_record = @intCast(segment.records.items.len);
    }
    try ensureUnusedRecords(&segment.records, gpa, nodes.len - n + tape.decors.items.len);
    return drawn;
}

/// Moves the records from `start` on, which text element `n` of `tape` drew
/// where its line stands, as far as the `relative` inline boxes around it
/// move it (CSS 2.2 §9.4.3). Returns a rectangle that holds them, where
/// `drawn` held them before. Paint does it and not the text, since only a
/// tape with positions has such a box, and each run of text would ask.
noinline fn moveRun(tape: *const Tape, segment: *Segment, paragraphs: *InlineCursor, n: usize, start: usize, drawn: Rect) Rect {
    const p = paragraphs.find(n) orelse return drawn;
    const by = position.shiftAround(tape, paragraphs.declared[p].node, @intCast(n));
    if (by.x == 0 and by.y == 0) return drawn;
    for (segment.records.items[start..]) |*record| {
        record.rect.x += by.x;
        record.rect.y += by.y;
    }
    return hull(drawn, .{ .x = drawn.x + by.x, .y = drawn.y + by.y, .w = drawn.w, .h = drawn.h });
}

/// Which paragraph of a tape the elements of a walk in declaration order
/// are inside.
const InlineCursor = struct {
    declared: []const Tape.Paragraph,
    ends: []const u32,
    next: usize = 0,

    /// The paragraph that element `n` is inside, as an index into
    /// `declared`, or null. Each call names an element after the last.
    fn find(cursor: *InlineCursor, n: usize) ?u32 {
        while (cursor.next < cursor.declared.len and cursor.ends[cursor.declared[cursor.next].node] <= n) cursor.next += 1;
        if (cursor.next == cursor.declared.len) return null;
        const node = cursor.declared[cursor.next].node;
        return if (node < n) @intCast(cursor.next) else null;
    }
};

/// What holds element `n` of `tape` on its lines, for the walk of
/// `position.plan`, which `paintTape` leaves a tape with a float or an
/// atomic inline among a paragraph's runs to.
pub const LineHolder = union(enum) {
    /// No paragraph is around it.
    outside,
    /// A paragraph, as an index into the tape's declared paragraphs: the
    /// one around it, or one inside a float or an atomic inline, which is a
    /// block container of its own (CSS 2.2 §9.2.4).
    paragraph: u32,
    /// It is a float or an atomic inline among a paragraph's runs, or an
    /// element inside one that no paragraph there holds, and paints as any
    /// element does.
    none,
};

pub fn lineHolderOf(tape: *const Tape, n: usize) LineHolder {
    const declared = tape.declaredParagraphs();
    if (declared.len == 0) return .outside;
    var paragraphs: InlineCursor = .{ .declared = declared, .ends = tape.nodes.items(.end) };
    const p = paragraphs.find(n) orelse return .outside;
    const holder = tape.paragraphScratch().?.holderOf(tape, p, n) orelse return .none;
    return .{ .paragraph = holder };
}

/// Whether a paragraph of `tape` declares a float or an atomic inline among
/// its runs, which takes the tape to the steps of `position.plan`, whose
/// walk asks of each element whether it is in one, which `paintTape` asks
/// of none.
fn hasParagraphFloat(tape: *const Tape) bool {
    const declared = tape.declaredParagraphs();
    if (declared.len == 0) return false;
    for (tape.paragraphScratch().?.kept.items[0..declared.len]) |*kept| {
        if (kept.floats.items.len != 0 or kept.atomics.items.len != 0) return true;
    }
    return false;
}

/// The paragraph that element `n` of `tape` is an inline box of, as an
/// index into its declared paragraphs, or null. For `paintOwn`, which takes
/// the elements of a tape that positions one in the order of its stacking
/// contexts. Inlined, as a call costs each positioned box about twenty
/// instructions.
pub inline fn inlineBoxOf(tape: *const Tape, n: usize) ?u32 {
    const declared = tape.declaredParagraphs();
    if (declared.len == 0 or tape.nodes.items(.kind)[n] != .box) return null;
    var paragraphs: InlineCursor = .{ .declared = declared, .ends = tape.nodes.items(.end) };
    const p = paragraphs.find(n) orelse return null;
    // A float among the paragraph's runs paints as any element does, and
    // an inline box of a paragraph inside it is that paragraph's.
    return tape.paragraphScratch().?.holderOf(tape, p, n);
}

/// `paintInlineText` for anchor `n` of a paragraph that may give its first
/// line a look or end a line in a mark: what that look paints under the line,
/// the marks, and the rectangle of them all.
noinline fn paintAnchor(
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    tape: *Tape,
    segment: *Segment,
    p: u32,
    n: usize,
) @TypeOf(system.*).Error!Rect {
    const nodes = tape.nodes.slice();
    const room = nodes.len + tape.decors.items.len;
    const line = try typographic.paintLine(gpa, tape, p, .{ .target = scene, .atlas = &system.atlas }, room, &segment.records);
    const anchor = &tape.texts.items[nodes.items(.payload)[n]];
    anchor.first_record = @intCast(segment.records.items.len);
    anchor.end_record = anchor.first_record;
    var rect = nodes.items(.rect)[n];
    if (line.w != 0) rect = hull(rect, line);
    const paragraphs = tape.paragraphScratch().?;
    const kept = &paragraphs.kept.items[p];
    kept.raising_run = inline_layout.Typographic.none;
    kept.raised_from = inline_layout.Typographic.none;
    if (!kept.marks.cutsOff()) return rect;
    const origin = position.lineOrigin(tape, paragraphs.declared.items[p].node, kept.inset, @intCast(n));
    try text_element.paintMarks(system, gpa, tape, p, @intCast(n), origin, scene, &segment.records);
    for (segment.records.items[anchor.first_record..anchor.end_record]) |record| rect = hull(rect, record.rect);
    try segment.records.ensureTotalCapacity(gpa, segment.records.items.len + room);
    return rect;
}

/// `paintText` for a tape with a paragraph: the anchor of a paragraph draws
/// nothing, a run draws its part of the paragraph's lines, and any other
/// text paints as a text does. Where a `relative` inline box around the run
/// moves it, `moveRun` moves what it drew.
noinline fn paintInlineText(
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    segment: *Segment,
    paragraphs: *InlineCursor,
    n: usize,
) @TypeOf(system.*).Error!Rect {
    const p = paragraphs.find(n) orelse return paintText(scene, gpa, system, frame, tape, segment, n);
    const nodes = tape.nodes.slice();
    const rect = nodes.items(.rect)[n];
    const paragraph = paragraphs.declared[p].node;
    if (n == paragraph + 1) {
        const scratch = tape.paragraphScratch().?;
        if (scratch.paints_anchors) return paintAnchor(scene, gpa, system, tape, segment, p, n);
        const anchor = &tape.texts.items[nodes.items(.payload)[n]];
        anchor.first_record = @intCast(segment.records.items.len);
        anchor.end_record = anchor.first_record;
        return rect;
    }
    const box = nodes.items(.rect)[paragraph];
    const inset = tape.paragraphScratch().?.kept.items[p].inset;
    const origin: Point = .{ .x = box.x + inset.x, .y = box.y + inset.y };
    try text_element.paintRun(system, gpa, tape, p, @intCast(n), .horizontal_tb, false, origin, scene, &segment.records);
    try ensureUnusedRecords(&segment.records, gpa, nodes.len - n + tape.decors.items.len);
    return rect;
}

/// The quad of one fragment of an inline box that `look` paints, at `rect`,
/// with the border and the corners of the edges it has, as css-break-3 §5.4
/// slices a box.
fn fragmentQuad(look: Tape.Paint, rect: Rect, has_left: bool, has_right: bool) Record {
    var widths = look.border_widths;
    var radii = look.radius;
    if (!has_left) {
        widths.left = 0;
        radii.top_left = 0;
        radii.bottom_left = 0;
    }
    if (!has_right) {
        widths.right = 0;
        radii.top_right = 0;
        radii.bottom_right = 0;
    }
    return .quad(.{
        .rect = rect,
        .background = look.background,
        .border_color = look.border_color,
        .border_widths = widths,
        .corner_radii = radii,
    });
}

/// `fragmentQuad` for a line of `mode`, whose left and right are the sides
/// where it starts and ends on screen.
noinline fn turnedQuad(look: Tape.Paint, rect: Rect, mode: style.WritingMode, has_left: bool, has_right: bool) Record {
    var cut = look;
    if (!has_left) scene_fragments.squareOff(&cut.border_widths, &cut.radius, scene_fragments.sideOf(mode, .left));
    if (!has_right) scene_fragments.squareOff(&cut.border_widths, &cut.radius, scene_fragments.sideOf(mode, .right));
    return fragmentQuad(cut, rect, true, true);
}

/// Appends a quad for each fragment of inline box `n` of paragraph `p`, as
/// css-break-3 §5.4 slices a box across lines: the border and the corners of
/// an edge only on the fragment that has it, unless `box-decoration-break`
/// clones the box. With `always`, the box has a look, and its first fragment has a record
/// even when it shows nothing, which the look rewrites. Returns a rectangle
/// that holds the quads, or null when there are none.
noinline fn paintInlineBox(
    scene: *Scene,
    gpa: Allocator,
    tape: *Tape,
    segment: *Segment,
    p: u32,
    n: usize,
    always: bool,
) Allocator.Error!?Rect {
    const nodes = tape.nodes.slice();
    const look = nodes.items(.paint)[n];
    const shows = look.background.a != 0 or (look.border_color.a != 0 and hasBorder(look.border_widths));
    if (!shows and !always) return null;
    const paragraphs = tape.paragraphScratch().?;
    const paragraph = paragraphs.declared.items[p].node;
    const kept = &paragraphs.kept.items[p];
    const element: u32 = @intCast(n - paragraph);
    const b = (if (kept.is_shaped) kept.boxOf(element) else null) orelse {
        if (always) forgetLook(tape, element + paragraph);
        return null;
    };
    const lines: css_flows.Lines = .of(tape, paragraph);
    const origin = position.lineOrigin(tape, paragraph, kept.inset, @intCast(n));
    const at = kept.corner.offset();
    const scale = scene.scale;

    const fragments = kept.lines.fragments.items;
    const start, const end = try kept.fragmentsOf(paragraphs.gpa, b);
    var count: usize = 0;
    for (fragments[start..end]) |fragment| count += @intFromBool(fragment.box == b);
    try segment.records.ensureTotalCapacity(gpa, segment.records.items.len + count + nodes.len - n + tape.decors.items.len);
    // Where each quad goes, for `orderLines`.
    try kept.fragment_records.resize(paragraphs.gpa, fragments.len);
    var drawn: ?Rect = null;
    var seen: usize = 0;
    for (fragments[start..end], kept.fragment_records.items[start..end]) |fragment, *record| {
        if (fragment.box != b) continue;
        const is_first = seen == 0;
        seen += 1;
        // The record of a look comes first, at its element's rectangle.
        const rect: Rect = if (is_first) nodes.items(.rect)[n] else inline_layout.Fragments.rectIn(lines, fragment, origin, at, scale);
        record.* = @intCast(segment.records.items.len);
        segment.records.appendAssumeCapacity(if (lines.isPlain())
            fragmentQuad(look, rect, fragment.has_left, fragment.has_right)
        else
            turnedQuad(look, rect, lines.mode, fragment.has_left, fragment.has_right));
        drawn = if (drawn) |inside| hull(inside, rect) else rect;
    }
    if (always and drawn == null) forgetLook(tape, element + paragraph);
    return drawn;
}

/// Leaves the look of element `n`, which has just drawn nothing, with no
/// record, since the one it was given is that of what paint draws next.
noinline fn forgetLook(tape: *Tape, n: u32) void {
    @branchHint(.cold);
    const found = tape.targetOf(n) orelse return;
    tape.targets.items[found].record = Tape.Target.no_record;
}

/// Puts the records of each paragraph of `tape` whose fragment reaches into
/// the line before its own, as `Lines.isOverlapping` asks, into the order of
/// its lines, once paint has drawn every element. Out of line, so that a
/// tape whose paragraphs have no inline box pays a test for each.
noinline fn orderParagraphLines(tape: *Tape, segment: *Segment) Allocator.Error!void {
    const paragraphs = tape.paragraphScratch().?;
    for (paragraphs.kept.items[0..paragraphs.declared.items.len], 0..) |*kept, p| {
        kept.line_paint = .none;
        if (kept.lines.fragments.items.len == 0 or !kept.is_shaped or std.math.isNan(kept.limit)) continue;
        if (!kept.lines.isOverlapping(kept.shaped.boxes.items)) continue;
        try orderLines(tape, segment, @intCast(p));
    }
}

/// Puts the records that paint drew for paragraph `p` of `tape` into the
/// order of CSS 2.2 Appendix E's step 7.2: on each line the quads of the
/// fragments on it, then the glyphs of the runs on it, so that a fragment
/// that reaches into the line before paints over that line's glyphs. Paint
/// draws each inline box's fragments together and each run's glyphs
/// together, and this moves them, so that `paintRun`, on the path of every
/// run, keeps its one caller: a second costs a frame of paragraphs about
/// 6,600 instructions.
///
/// A box's look learns where its first quad went, the paragraph where each
/// quad went, and a run where its records start on its first line and end
/// on its last. The records between are those of the lines between and the
/// quads of their fragments, which a look that colors the run passes over,
/// since it rewrites glyphs alone. A paragraph whose records hold anything
/// else, such as an icon, keeps the order paint gave them.
fn orderLines(tape: *Tape, segment: *Segment, p: u32) Allocator.Error!void {
    const paragraphs = tape.paragraphScratch().?;
    const kept = &paragraphs.kept.items[p];
    const paragraph = paragraphs.declared.items[p].node;
    const nodes = tape.nodes.slice();
    const payloads = nodes.items(.payload);
    const fragments = kept.lines.fragments.items;
    const boxes = kept.shaped.boxes.items;
    const units = kept.shaped.units.items;
    const firsts = kept.glyph_records.items;
    if (kept.fragment_records.items.len != fragments.len or kept.records_layouts != kept.layouts) return;
    const records = segment.records.items;
    const anchor = &tape.texts.items[payloads[paragraph + 1]];
    // A plane or what the view hands holds them.
    if (anchor.end_record > records.len) return;
    // The marks drawn again stand among the records of the runs.
    const is_raised = kept.raised_from != inline_layout.Typographic.none;
    const start = if (is_raised) kept.raised_from else anchor.end_record;
    const marks_drawn = if (is_raised) records[anchor.first_record..anchor.end_record] else records[0..0];
    // The records paint drew for the paragraph: its quads and its runs'.
    var end = anchor.end_record;
    var count = marks_drawn.len;
    for (fragments, kept.fragment_records.items) |fragment, *record| {
        if (record.* < start or record.* >= records.len or records[record.*].kind != .quad or
            !std.meta.eql(records[record.*].rect.w > 0, fragment.rect.w > 0))
        {
            record.* = Tape.Target.no_record;
            continue;
        }
        end = @max(end, record.* + 1);
        count += 1;
    }
    for (units, kept.unit_records.items) |unit, range| {
        if (unit.is_atomic) continue;
        const run = tape.texts.items[payloads[paragraph + unit.element]];
        if (run.end_record - run.first_record != range[1] - range[0]) return;
        end = @max(end, run.end_record);
        count += run.end_record - run.first_record;
    }
    if (end - start != count) return;

    // Both lists are scratch between two makings of the records, which
    // empty them first: the records in their new order, and where paint put
    // each run's records.
    const ordered = &kept.spare_records;
    ordered.clearRetainingCapacity();
    try ordered.ensureTotalCapacity(paragraphs.gpa, count);
    const painted = &kept.spare_glyph_records;
    try painted.resize(paragraphs.gpa, units.len);
    for (units, painted.items) |unit, *at| at.* = if (unit.is_atomic) 0 else tape.texts.items[payloads[paragraph + unit.element]].first_record;
    var f: usize = 0;
    var on: inline_layout.OnLine = .start;
    for (kept.lines.lines.items) |line| {
        // A fragment's content area lies within its line box.
        while (f < fragments.len) : (f += 1) {
            const fragment = fragments[f];
            if (fragment.rect.y + boxes[fragment.box].padding.top >= line.top + line.height) break;
            const record = &kept.fragment_records.items[f];
            if (record.* == Tape.Target.no_record) continue;
            ordered.appendAssumeCapacity(records[record.*]);
            record.* = start + @as(u32, @intCast(ordered.items.len - 1));
        }
        on.advance(units, line);
        for (units[on.first..on.end], kept.unit_records.items[on.first..on.end], painted.items[on.first..on.end]) |unit, range, at| {
            if (unit.is_atomic) continue;
            const first = @max(unit.first, line.first);
            const glyph_end = @min(unit.end, line.end);
            if (first >= glyph_end) continue;
            const run = &tape.texts.items[payloads[paragraph + unit.element]];
            if (unit.first >= line.first) run.first_record = start + @as(u32, @intCast(ordered.items.len));
            ordered.appendSliceAssumeCapacity(records[at + firsts[first] - range[0] .. at + firsts[glyph_end] - range[0]]);
            if (unit.end <= line.end) run.end_record = start + @as(u32, @intCast(ordered.items.len));
        }
    }
    if (ordered.items.len + marks_drawn.len != count) return;
    if (is_raised) {
        anchor.first_record = start + @as(u32, @intCast(ordered.items.len));
        ordered.appendSliceAssumeCapacity(marks_drawn);
        anchor.end_record = start + @as(u32, @intCast(ordered.items.len));
    }
    @memcpy(records[start..end], ordered.items);
    segment.generation +%= 1;
    for (boxes[1..], 1..) |box, b| {
        const target = tape.targetOf(paragraph + box.element) orelse continue;
        const range = try kept.fragmentsOf(paragraphs.gpa, @intCast(b));
        for (fragments[range[0]..range[1]], kept.fragment_records.items[range[0]..range[1]]) |fragment, record| {
            if (fragment.box != b or record == Tape.Target.no_record) continue;
            tape.targets.items[target].record = record;
            break;
        }
    }
    kept.line_paint = .done;
}

/// Appends the glyph record of icon element `n` of `tape` to a segment, and
/// returns its rectangle, or null when it draws nothing. The icon learns
/// where its record is. An icon at a size the atlas lacks is rasterized by
/// the text stack of `system`, and its texels go to `scene.uploads`. A stack that declares no
/// `rasterizeIcon`, which `text.check` does not ask for, draws no icon.
/// Never inline, as `paintText` is not, so that a tape with no icon does
/// not pay for its code.
noinline fn paintIcon(
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    tape: *Tape,
    segment: *Segment,
    n: usize,
) Allocator.Error!?Rect {
    const nodes = tape.nodes.slice();
    const entry = &tape.icons.items[nodes.items(.payload)[n]];
    entry.record = Tape.Target.no_record;
    if (comptime !@hasDecl(@TypeOf(system.stack), "rasterizeIcon")) return null;
    const rasterizer: IconRasterizer(@TypeOf(system.stack)) = .{ .stack = &system.stack };
    const record = try icon.record(&system.atlas, gpa, rasterizer, entry.drawn, nodes.items(.rect)[n], entry.color, scene) orelse return null;
    entry.record = @intCast(segment.records.items.len);
    try segment.records.append(gpa, record);
    return record.rect;
}

const log = std.log.scoped(.icon);

/// Hands an icon to a text stack to rasterize, as `icon.record` asks of a
/// backend. An icon that the stack fails to draw, for any reason but
/// memory, draws nothing: its raster in the atlas is empty, so the failure
/// is logged once for each size. A broken document then costs its own
/// pixels and not every frame, and a `text.System.Error` names the errors
/// of glyphs and not of icons.
fn IconRasterizer(comptime Stack: type) type {
    return struct {
        stack: *Stack,

        pub fn rasterizeIcon(rasterizer: @This(), gpa: Allocator, drawn: icon.Icon, width: u16, height: u16, out: *std.ArrayList(u8)) Allocator.Error!void {
            const start = out.items.len;
            rasterizer.stack.rasterizeIcon(gpa, drawn, width, height, out) catch |err| {
                if (err == error.OutOfMemory) return error.OutOfMemory;
                log.warn("an icon {d} by {d} pixels drew nothing: {t}", .{ width, height, err });
                out.shrinkRetainingCapacity(start);
                try out.appendNTimes(gpa, 0, @as(usize, width) * height);
            };
        }
    };
}

/// Opens the run of clip `index` of `tape` in `segment`, right after paint
/// wrote the clip's element. Measures the element's content, keeps its
/// offset within it, and returns the rectangle the run is cut by.
fn openClip(scene: *Scene, tape: *Tape, segment: *Segment, index: u32) Rect {
    const rect = measureClip(scene, tape, index);
    const clip = &tape.clips.items[index];
    const placed = clip.placed(scene.scale);
    // A slot's view is the child that paint added for the slot just now.
    const is_slot = tape.nodes.items(.kind)[clip.node] == .slot;
    segment.clips.appendAssumeCapacity(.{
        .first = @intCast(segment.records.items.len),
        .end = 0,
        .first_child = @intCast(segment.children.items.len - @intFromBool(is_slot)),
        .end_child = 0,
        .end_clip = 0,
        .origin = .{ .x = -placed.x, .y = -placed.y },
        .rect = rect,
    });
    return rect;
}

/// `openClip` for a tape that `paintMarked` marked: notes whether the
/// clip's padding edge curves, and when it does, starts the run with the
/// curve record of its element. An inline box clips nothing
/// (css-overflow-3 §overflow-properties).
fn openCurvedClip(scene: *Scene, gpa: Allocator, tape: *Tape, segment: *Segment, segment_index: u32, index: u32) Allocator.Error!Rect {
    const rect = openClip(scene, tape, segment, index);
    const clip = &tape.clips.items[index];
    const shape: ClipShape = .of(tape, clip);
    clip.is_round = inlineBoxOf(tape, clip.node) == null and (shape.edge != null or hasPaddingCurve(shape.radii, shape.widths));
    if (clip.is_round and !scene_fragments.hasBrokenCurve(tape, clip)) try appendCurveRecord(scene, gpa, tape, segment, segment_index, shape);
    return rect;
}

/// Starts the run that copies clip `index` of `tape`, which paint just
/// opened in `segment`, with the curve record of the clip's element, when
/// its padding edge curves, which `openCurvedClip` noted when it opened the
/// clip's own run.
fn curveRun(scene: *Scene, gpa: Allocator, tape: *Tape, segment: *Segment, segment_index: u32, index: u32) Allocator.Error!void {
    const clip = &tape.clips.items[index];
    if (clip.is_round and !scene_fragments.hasBrokenCurve(tape, clip)) try appendCurveRecord(scene, gpa, tape, segment, segment_index, .of(tape, clip));
}

/// Adds the curve record of a clip of `tape` that cuts along `shape` to
/// `segment`, which is segment `index`, and makes room for the records of
/// the elements after it as the paint reserved it.
fn appendCurveRecord(scene: *Scene, gpa: Allocator, tape: *Tape, segment: *Segment, index: u32, shape: ClipShape) Allocator.Error!void {
    try segment.records.ensureTotalCapacity(gpa, segment.records.items.len + 1 + tape.nodes.len + tape.decors.items.len);
    segment.records.appendAssumeCapacity(if (shape.edge) |*edge|
        try contoured.cut(scene, gpa, index, edge, .{}, false, contoured.inside(shape.rect, shape.widths))
    else
        .curve(shape.rect, shape.radii, shape.widths));
    scene.extras.curves = true;
}

/// The box along whose padding edge a clip cuts: its element's own, or one
/// that `overflow-clip-margin` moves (css-overflow-4 §overflow-clip-margin).
pub const ClipShape = struct {
    rect: Rect,
    radii: geometry.Corners,
    widths: geometry.Edges,
    /// The edge of a contour that the clip cuts along, where `radii` cannot
    /// say it.
    edge: ?contour.Side = null,

    pub fn of(tape: *const Tape, clip: *const Tape.Clip) ClipShape {
        const nodes = tape.nodes.slice();
        const look = &nodes.items(.paint)[clip.node];
        var shape: ClipShape = .{ .rect = nodes.items(.rect)[clip.node], .radii = look.radius, .widths = look.border_widths };
        if (tape.contourOf(clip.node)) |declared| {
            const edge = contoured.edgeOf(tape, clip.node, declared, shape.widths);
            if (edge.plainOf(shape.rect, shape.widths)) |radii| shape.radii = radii else shape.edge = edge.inner;
        }
        return if (clip.edge.isPlain()) shape else shape.moved(tape, clip);
    }

    /// The shape that `clip` cuts along, whose element's own is `shape`.
    noinline fn moved(shape: ClipShape, tape: *const Tape, clip: *const Tape.Clip) ClipShape {
        var result = shape;
        // A clip along one axis has no corners (css-overflow-3 §corner-clipping).
        if (clip.edge.isOpen()) {
            result.radii = .{};
            result.edge = null;
        }
        if (clip.edge.kind == .table) return .{ .rect = position.tableWrapperOf(tape, clip.node), .radii = .{}, .widths = .{} };
        if (clip.edge.kind != .margin) return result;
        const margin = position.clipMarginOf(tape, clip.node);
        // How far each side cuts inside the border edge, or out of it.
        // The layout's padding holds the border.
        const padding = tape.nodes.items(.layout)[clip.node].padding;
        var inset: geometry.Edges = .{};
        inline for (.{ "top", "right", "bottom", "left" }) |side| {
            const at: style.ClipMargin.Side = @field(margin, side);
            @field(inset, side) = switch (at.box) {
                .padding => @field(shape.widths, side),
                .content => @field(padding, side),
                .border => 0,
            } - at.length;
            @field(result.widths, side) = @max(@field(inset, side), 0);
        }
        if (tape.contourOf(clip.node)) |declared| {
            if (declared.border_shape) |border_shape| {
                // The shape in boxes that the margin moves out from the
                // padding edge, and never in, as Chromium has it.
                const widths = shape.widths;
                result.edge = contoured.shapedEdgeOf(tape, clip.node, border_shape, .{
                    .top = @max(widths.top - inset.top, 0),
                    .right = @max(widths.right - inset.right, 0),
                    .bottom = @max(widths.bottom - inset.bottom, 0),
                    .left = @max(widths.left - inset.left, 0),
                }).inner;
            } else if (result.edge) |*edge| edge.box.insets = inset;
        }
        const out: geometry.Edges = .{ .top = @max(-inset.top, 0), .right = @max(-inset.right, 0), .bottom = @max(-inset.bottom, 0), .left = @max(-inset.left, 0) };
        const rect = shape.rect;
        result.rect = .{ .x = rect.x - out.left, .y = rect.y - out.top, .w = rect.w + out.left + out.right, .h = rect.h + out.top + out.bottom };
        const radii = fitCorners(result.radii, .{ .w = rect.w, .h = rect.h });
        const edge = @min(rect.w, rect.h);
        result.radii = .{
            .top_left = grownRadius(radii.top_left, edge, @max(out.left, out.top)),
            .top_right = grownRadius(radii.top_right, edge, @max(out.right, out.top)),
            .bottom_right = grownRadius(radii.bottom_right, edge, @max(out.right, out.bottom)),
            .bottom_left = grownRadius(radii.bottom_left, edge, @max(out.left, out.bottom)),
        };
        return result;
    }

    /// Whether `point`, which the clip's rectangle holds, is inside the
    /// curve.
    pub fn holds(shape: ClipShape, point: geometry.Point) bool {
        if (shape.edge) |*edge| return edge.contains(point);
        return PaddingCurve.ofBox(shape.rect, shape.radii, shape.widths).holds(point);
    }
};

/// Whether the padding edge of a clip of `tape` curves, and `Tape.markRoundClip`
/// has not marked the tape. A tape stays marked. Inlined, as it calls
/// nothing, so that a paint keeps its arguments where they are across it.
inline fn hasUnmarkedCurve(tape: *const Tape) bool {
    if (tape.hasRoundClip()) return false;
    const looks = tape.nodes.items(.paint);
    for (tape.clips.items) |clip| {
        const look = &looks[clip.node];
        // Most clips have square corners, which one test of their radii together
        // passes over.
        const radii = look.radius;
        const corners: @Vector(4, f32) = .{ radii.top_left, radii.top_right, radii.bottom_right, radii.bottom_left };
        if (!@reduce(.Or, corners != @as(@Vector(4, f32), @splat(0)))) continue;
        // A margin moves the edge, and the clip finds its curve as it opens.
        if (clip.edge.kind == .margin or hasPaddingCurve(look.radius, look.border_widths)) return true;
    }
    return false;
}

/// `paint` for a tape one of whose clips curves, which `hasUnmarkedCurve`
/// found before it is marked: marks the tape with `Tape.markRoundClip`,
/// before any paint walks it, so that the walk that every other tape
/// takes, which opens a clip with `openClip`, never meets a curve, and
/// paints it as `paint` paints a marked tape. Out of line, as a tape is
/// marked once.
noinline fn paintMarked(
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    index: u32,
    segments: []const u32,
) @TypeOf(system.*).Error!void {
    try tape.markRoundClip(gpa);
    return paint(scene, gpa, system, frame, tape, index, segments);
}

/// Whether the padding edge of a box with corners `radii` and a border of
/// `widths` curves: whether the radius of a corner passes both widths that
/// meet there, as css-backgrounds-3 §corner-shaping takes the inner radius
/// to be the outer one less the border's width, and no less than zero.
pub fn hasPaddingCurve(radii: geometry.Corners, widths: geometry.Edges) bool {
    return (radii.top_left > widths.left and radii.top_left > widths.top) or
        (radii.top_right > widths.right and radii.top_right > widths.top) or
        (radii.bottom_right > widths.right and radii.bottom_right > widths.bottom) or
        (radii.bottom_left > widths.left and radii.bottom_left > widths.bottom);
}

/// The curve of the padding edge of a box with rounded corners: its padding
/// box and the radii of each corner across and down, as the renderers cut
/// a rounded clip by it and draw a background's inner edge with it.
pub const PaddingCurve = struct {
    box: Rect,
    /// The radius of each corner across and down, top-left, top-right,
    /// bottom-right and bottom-left, as `fitRadii` orders them.
    across: [4]f32,
    down: [4]f32,

    /// The curve of a box at `rect` with corners `radii` and a border of
    /// `widths`, top, right, bottom and left: the radii that `fitRadii`
    /// leaves, less the widths that meet at each corner across and down,
    /// and scaled together where they overlap along a side, as WebKit's
    /// `RoundedRect::adjustRadii` scales them.
    pub fn init(rect: Rect, radii: [4]f32, widths: [4]f32) PaddingCurve {
        const top, const right, const bottom, const left = widths;
        const outer: Radii = fitRadii(radii, rect.w, rect.h);
        const zero: Radii = @splat(0);
        var across = @max(outer - Radii{ left, right, right, left }, zero);
        var down = @max(outer - Radii{ top, top, bottom, bottom }, zero);
        const box: Rect = .{ .x = rect.x + left, .y = rect.y + top, .w = rect.w - left - right, .h = rect.h - top - bottom };
        const sums: Radii = .{ across[0] + across[1], down[1] + down[2], across[2] + across[3], down[3] + down[0] };
        const lengths = lengthsOf(box.w, box.h);
        if (!@reduce(.And, sums <= lengths)) {
            const factor: Radii = @splat(@reduce(.Min, @select(f32, sums > lengths, lengths / sums, @as(Radii, @splat(1)))));
            across *= factor;
            down *= factor;
        }
        return .{ .box = box, .across = across, .down = down };
    }

    /// `init` for an element's corners and border.
    pub fn ofBox(rect: Rect, radii: geometry.Corners, widths: geometry.Edges) PaddingCurve {
        return .init(rect, .{ radii.top_left, radii.top_right, radii.bottom_right, radii.bottom_left }, .{ widths.top, widths.right, widths.bottom, widths.left });
    }

    /// Whether `point` is inside the curve near a corner it rounds, and
    /// anywhere else: what a rounded clip lets through beside its
    /// rectangle, which cuts its straight edges.
    pub fn holds(curve: PaddingCurve, point: Point) bool {
        const box = curve.box;
        const across: Radii = curve.across;
        const down: Radii = curve.down;
        const zero: Radii = @splat(0);
        // How far past the center of each corner's arc the point is, toward
        // that corner, along each axis.
        const past_x: Radii = .{ box.x + across[0] - point.x, point.x - (box.x + box.w - across[1]), point.x - (box.x + box.w - across[2]), box.x + across[3] - point.x };
        const past_y: Radii = .{ box.y + down[0] - point.y, box.y + down[1] - point.y, point.y - (box.y + box.h - down[2]), point.y - (box.y + box.h - down[3]) };
        const is_near = (past_x > zero) & (past_y > zero) & (across > zero) & (down > zero);
        if (!@reduce(.Or, is_near)) return true;
        const ones: Radii = @splat(1);
        const x = past_x / @select(f32, is_near, across, ones);
        const y = past_y / @select(f32, is_near, down, ones);
        return !@reduce(.Or, is_near & (x * x + y * y > ones));
    }

    /// Whether no part of `rect` is within `margin` of the rectangle that a
    /// corner's arc spans, so that the curve cuts none of it.
    pub fn clears(curve: PaddingCurve, rect: Rect, margin: f32) bool {
        const box = curve.box;
        const across: Radii = curve.across;
        const down: Radii = curve.down;
        const zero: Radii = @splat(0);
        const left = rect.x - margin;
        const top = rect.y - margin;
        const right = rect.x + rect.w + margin;
        const bottom = rect.y + rect.h + margin;
        const past_x: Radii = .{ box.x + across[0] - left, right - (box.x + box.w - across[1]), right - (box.x + box.w - across[2]), box.x + across[3] - left };
        const past_y: Radii = .{ box.y + down[0] - top, box.y + down[1] - top, bottom - (box.y + box.h - down[2]), bottom - (box.y + box.h - down[3]) };
        return !@reduce(.Or, (past_x > zero) & (past_y > zero) & (across > zero) & (down > zero));
    }

    /// The curve with every length times `scale`, as `fitRadii` scales
    /// along with the box it fits.
    pub fn scaled(curve: PaddingCurve, scale: f32) PaddingCurve {
        const by: Radii = @splat(scale);
        const box = curve.box;
        return .{
            .box = .{ .x = box.x * scale, .y = box.y * scale, .w = box.w * scale, .h = box.h * scale },
            .across = @as(Radii, curve.across) * by,
            .down = @as(Radii, curve.down) * by,
        };
    }
};

/// Measures clip `index` of `tape` from the last layout: the rectangle its
/// run is cut by, which it returns, and for a scroll container, its
/// content, within which it keeps its offset, and notes in `scene` that a
/// view scrolls.
pub inline fn measureClip(scene: *Scene, tape: *Tape, index: u32) Rect {
    const nodes = tape.nodes.slice();
    const clip = &tape.clips.items[index];
    const n = clip.node;
    const rect = nodes.items(.rect)[n];
    const widths = nodes.items(.paint)[n].border_widths;
    clip.rect = .{
        .x = rect.x + widths.left,
        .y = rect.y + widths.top,
        .w = @max(rect.w - widths.left - widths.right, 0),
        .h = @max(rect.h - widths.top - widths.bottom, 0),
    };
    if (clip.scroll != .none) {
        scene.has_scroller = true;
        clip.content = scrollable_overflow.contentOf(tape, index, clip.rect, scene.scale);
    } else if (!clip.edge.isPlain() or tape.columnScratch() != null) moveEdge(tape, clip);
    clip.offset = clip.clamp(clip.offset);
    return clip.rect;
}

/// The rectangle of clip `index` of `tape`, measured, where what it holds may
/// show elsewhere than layout put it, by a scroll or by the inset of a sticky
/// element, and null where it may not. Out of line, so that `paintStacked`
/// keeps its registers.
noinline fn shownInCopy(scratch: *const position.Scratch, tape: *const Tape, index: u32) ?Rect {
    const clip = &tape.clips.items[index];
    const limit = clip.limit();
    if (limit.x != 0 or limit.y != 0) return clip.rect;
    return for (scratch.stickies.items) |*sticky| {
        if (sticky.clip == index) break clip.rect;
    } else null;
}

/// The rectangle that clip `index` of `tape` cuts at after the last layout,
/// which `measureClip` writes when paint comes to it.
pub noinline fn clipRectOf(tape: *const Tape, index: u32) Rect {
    var clip = tape.clips.items[index];
    clip.rect = position.paddingBoxOf(tape, clip.node);
    if (clip.scroll == .none and (clip.edge != Tape.Clip.Edge{} or tape.columnScratch() != null)) moveEdge(tape, &clip);
    return clip.rect;
}

/// Writes the rectangle of a clip of `tape` that cuts at another edge than
/// its element's padding edge, or whose element may be broken over columns.
noinline fn moveEdge(tape: *const Tape, clip: *Tape.Clip) void {
    if (scene_fragments.hullOfClip(tape, clip)) |rect| {
        clip.rect = rect;
        return;
    }
    switch (clip.edge.kind) {
        .padding => {},
        .nothing => {
            clip.rect.w = 0;
            clip.rect.h = 0;
            return;
        },
        .margin, .table => {
            const shape: ClipShape = .of(tape, clip);
            clip.rect = .{
                .x = shape.rect.x + shape.widths.left,
                .y = shape.rect.y + shape.widths.top,
                .w = @max(shape.rect.w - shape.widths.left - shape.widths.right, 0),
                .h = @max(shape.rect.h - shape.widths.top - shape.widths.bottom, 0),
            };
        },
    }
    if (clip.edge.is_open_across) {
        clip.rect.x = everywhere.x;
        clip.rect.w = everywhere.w;
    }
    if (clip.edge.is_open_down) {
        clip.rect.y = everywhere.y;
        clip.rect.h = everywhere.h;
    }
}

pub fn hasBorder(widths: geometry.Edges) bool {
    return widths.top > 0 or widths.right > 0 or widths.bottom > 0 or widths.left > 0;
}

/// The elements of a tape as paint walks them: the elements between two
/// targets or decors in one run, and an element with a look or a decor in a
/// run of its own. An element with neither then costs nothing for the
/// targets and decors of others. Where the descendants of an element that
/// clips start and end, a run opens or closes the clip instead, and where
/// the descendants of an element with an opacity under one end, a run says
/// so.
const Runs = struct {
    /// The targets no run has reached, in the order of their elements.
    targets: []Tape.Target,
    decors: []Tape.Decor,
    clips: []const Tape.Clip,
    ends: []const u32,
    /// The kind of each element, by which a walk inside an element that
    /// decorates text finds each text, or empty for a walk with no decor.
    kinds: []const Tape.Kind = &.{},
    /// How many elements the tape has.
    len: usize,
    /// The first element no run has covered.
    start: usize = 0,
    /// The next clip to open.
    next_clip: u32 = 0,
    /// The innermost open clip, or `Tape.Clip.none`.
    innermost: u32 = Tape.Clip.none,
    /// The next decor to reach.
    next_decor: u32 = 0,
    /// The innermost element whose opacity is under one, whose run has been
    /// reached and the run of whose last descendant has not, as an index
    /// into `decors`, or `Tape.Decor.none`.
    group: u32 = Tape.Decor.none,
    /// What multiplies the alpha of what the next run paints: the opacity
    /// of `group` and of every such element around it, up to the innermost
    /// that opened a group, which fades what it holds as one picture.
    alpha: f32 = 1,
    /// How many elements that decorate text the walk is inside: those of
    /// the groups it has reached whose decor has a `text_decoration`, which
    /// the walk leaves at their `ungroup`, and one more in a tape whose
    /// texts cast shadows. A text paints its lines and its shadows while it
    /// is not 0.
    lines: u32 = 0,
    /// The elements whose `display` is `none` that no run has reached, in
    /// the order of their elements, each inside no other.
    hidden: []const u32 = &.{},

    const Run = struct {
        kind: Kind,
        /// For elements, the first of them and one past the last. For a
        /// clip, `start` is its index.
        start: usize,
        end: usize,
        /// For a decor, its index in `decors`.
        decor: u32 = 0,
        /// For a decor, whether its element has a look too.
        has_look: bool = false,
    };

    const Kind = enum {
        elements,
        /// One element that has a look. It paints a record even when it
        /// shows nothing, because the look rewrites that record.
        look,
        /// One element that has a decor, and perhaps a look.
        decor,
        /// As `decor`, of an element with an effect or an opacity, for which
        /// `paintFade` says whether it opens a group.
        group,
        /// One text with no decor and no look inside an element that
        /// decorates text, or in a tape whose texts cast shadows, which
        /// paints the lines that reach it and its shadows before and after
        /// its glyphs.
        lined,
        /// The descendants of a clip's element start here.
        open,
        /// The descendants of the innermost open clip's element end here.
        close,
        /// The descendants of the element of `group` end here, and `alpha`
        /// is back to what it was before them.
        ungroup,
        /// The walk passed over elements whose `display` is `none` that
        /// hold the clips from `start` up to `end`, before a clip that
        /// opens later. Each keeps an empty run in the segment, so that the
        /// later run's index is still its clip's, as `PlaneRuns` keeps them.
        /// Clips that no clip follows keep no run.
        hidden,
    };

    /// Returns the next run. `record` is where the first record that the
    /// run paints will be, which an element with a look is told. With
    /// `decorated` false, the tape has no decor, and the walk passes over
    /// groups and decors: every alpha is 1, as declaring the targets left
    /// them, since nothing but a decor changes one. With `hiding`, it
    /// passes over each element of `hidden` and its descendants.
    fn next(runs: *Runs, record: usize, comptime decorated: bool, comptime hiding: bool) ?Run {
        if (hiding) {
            const first_clip = runs.next_clip;
            runs.skipHidden(decorated);
            if (runs.next_clip != first_clip and runs.next_clip < runs.clips.len) return .{ .kind = .hidden, .start = first_clip, .end = runs.next_clip };
        }
        const start = runs.start;
        // Where the innermost clip closes, or where the next one opens if
        // its element comes first, or where the innermost group ends if
        // that comes first.
        var stop = if (runs.innermost == Tape.Clip.none) runs.len else runs.ends[runs.clips[runs.innermost].node];
        if (hiding and runs.hidden.len != 0) stop = @min(stop, runs.hidden[0]);
        var opens = false;
        if (runs.next_clip < runs.clips.len and runs.clips[runs.next_clip].node < stop) {
            stop = runs.clips[runs.next_clip].node + 1;
            opens = true;
        }
        if (decorated and runs.group != Tape.Decor.none and runs.ends[runs.decors[runs.group].node] < stop) {
            stop = runs.ends[runs.decors[runs.group].node];
            opens = false;
        }
        if (start == stop) {
            if (opens) {
                const clip = runs.next_clip;
                runs.next_clip += 1;
                runs.innermost = clip;
                return .{ .kind = .open, .start = clip, .end = clip };
            }
            // Of a group and a clip that end together, the one inside the
            // other ends first, so that the clip does not cut the record that
            // closes the group.
            if (decorated and runs.group != Tape.Decor.none and runs.ends[runs.decors[runs.group].node] == start and
                (runs.innermost == Tape.Clip.none or runs.clips[runs.innermost].node < runs.decors[runs.group].node))
            {
                const group = runs.group;
                runs.group = runs.decors[group].parent;
                runs.alpha = if (runs.group == Tape.Decor.none) 1 else runs.decors[runs.group].alpha;
                return .{ .kind = .ungroup, .start = group, .end = group };
            }
            if (runs.innermost == Tape.Clip.none) return null;
            const clip = runs.innermost;
            runs.innermost = runs.clips[clip].parent;
            return .{ .kind = .close, .start = clip, .end = clip };
        }
        if (!decorated) {
            while (runs.targets.len != 0) {
                const target = &runs.targets[0];
                // A target with no look needs nothing of paint, so the run
                // of elements goes on past it, as one does past a slot.
                if (!target.flags.hasAny(.looks)) {
                    runs.targets = runs.targets[1..];
                    continue;
                }
                if (target.node > start) {
                    runs.start = @min(target.node, stop);
                    return .{ .kind = .elements, .start = start, .end = runs.start };
                }
                runs.targets = runs.targets[1..];
                target.record = @intCast(record);
                runs.start = start + 1;
                return .{ .kind = .look, .start = start, .end = start + 1 };
            }
            runs.start = stop;
            return .{ .kind = .elements, .start = start, .end = stop };
        }
        while (true) {
            const target_node: usize = if (runs.targets.len != 0) runs.targets[0].node else runs.len;
            const decor_node: usize = if (runs.next_decor < runs.decors.len) runs.decors[runs.next_decor].node else runs.len;
            const node = @min(target_node, decor_node);
            if (node > start) {
                const end = @min(node, stop);
                if (runs.lines != 0) return runs.cutAtText(start, end);
                runs.start = end;
                return .{ .kind = .elements, .start = start, .end = end };
            }
            var looked: ?*Tape.Target = null;
            if (target_node == start) {
                const target = &runs.targets[0];
                runs.targets = runs.targets[1..];
                if (target.flags.hasAny(.looks)) looked = target;
            }
            var run: Run = .{ .kind = .look, .start = start, .end = start + 1 };
            if (decor_node == start) {
                const index = runs.next_decor;
                runs.next_decor += 1;
                const decor = &runs.decors[index];
                // The element's own records take its opacity. A group ends
                // where its descendants end, as an opacity does, and so
                // does an element that decorates the texts inside it, for
                // `lines`.
                const is_group = decor.opacity != 1 or decor.isGroup();
                if (is_group or decor.effect.text_decoration != 0) {
                    decor.parent = runs.group;
                    runs.group = index;
                    runs.alpha *= std.math.clamp(decor.opacity, 0, 1);
                    decor.alpha = runs.alpha;
                    decor.opened = Tape.Decor.apart;
                    if (decor.effect.text_decoration != 0) runs.lines += 1;
                }
                // An element that shows nothing needs no picture.
                run = .{ .kind = if (is_group and (decor.opacity != 0 or decor.isGroup())) .group else .decor, .start = start, .end = start + 1, .decor = index, .has_look = looked != null };
            } else if (looked == null) continue;
            if (looked) |target| {
                target.record = @intCast(record);
                target.alpha = runs.alpha;
            }
            runs.start = start + 1;
            return run;
        }
    }

    /// The run of elements from `start` up to `end`, inside an element that
    /// decorates text: a text at `start` alone, of kind `lined`, or the
    /// elements up to the next text. Out of line, so that a walk outside
    /// every such element pays one test for it.
    noinline fn cutAtText(runs: *Runs, start: usize, end: usize) Run {
        if (runs.kinds[start] == .text) {
            runs.start = start + 1;
            return .{ .kind = .lined, .start = start, .end = start + 1 };
        }
        var at = start + 1;
        while (at < end and runs.kinds[at] != .text) at += 1;
        runs.start = at;
        return .{ .kind = .elements, .start = start, .end = at };
    }

    /// `next` for a tape with no decor and nothing hidden: inline when
    /// what is left is one run of elements with no target and no clip, or
    /// nothing, and out of line otherwise.
    inline fn nextPlain(runs: *Runs, record: usize) ?Run {
        if (runs.targets.len == 0 and runs.next_clip == runs.clips.len and runs.innermost == Tape.Clip.none) {
            const start = runs.start;
            if (start == runs.len) return null;
            runs.start = runs.len;
            return .{ .kind = .elements, .start = start, .end = runs.len };
        }
        return @call(.never_inline, next, .{ runs, record, false, false });
    }

    /// Passes over each element of `hidden` that starts where the walk
    /// stands, with everything inside it, once no open clip or group ends
    /// there and no clip opens there: such an element follows the first and
    /// is inside the second, so they close and open first, as
    /// `PlaneRuns.next` has them before it passes over one.
    fn skipHidden(runs: *Runs, comptime decorated: bool) void {
        if (runs.next_clip < runs.clips.len and runs.clips[runs.next_clip].node + 1 == runs.start) return;
        while (runs.hidden.len != 0 and runs.hidden[0] == runs.start and !runs.closesAt(runs.start, decorated)) {
            const end = runs.ends[runs.hidden[0]];
            runs.hidden = runs.hidden[1..];
            while (runs.targets.len != 0 and runs.targets[0].node < end) runs.targets = runs.targets[1..];
            while (runs.next_decor < runs.decors.len and runs.decors[runs.next_decor].node < end) runs.next_decor += 1;
            while (runs.next_clip < runs.clips.len and runs.clips[runs.next_clip].node < end) runs.next_clip += 1;
            runs.start = end;
        }
    }

    /// Whether the innermost open clip or, with `decorated`, the innermost
    /// group ends at element `at`.
    fn closesAt(runs: *const Runs, at: usize, comptime decorated: bool) bool {
        if (runs.innermost != Tape.Clip.none and runs.ends[runs.clips[runs.innermost].node] == at) return true;
        return decorated and runs.group != Tape.Decor.none and runs.ends[runs.decors[runs.group].node] == at;
    }
};

/// Fills `placements` and `items` for the segments that show in the
/// viewport, walking down from the segment `root`. A segment gets one
/// placement, and each run that clips one more, and one item for each run
/// of records between two children or clips, so the cost follows the
/// segments and their clips and not the records in them.
///
/// With `has_damage`, which the core passes as `scene.has_damage`, each
/// segment adds what changed of it to the damage.
pub fn compose(scene: *Scene, gpa: Allocator, root: u32, comptime has_damage: bool) Allocator.Error!void {
    const zone = trace.Zone.begin(.{ .src = @src(), .name = "compose" });
    defer zone.end();
    scene.placements.clearRetainingCapacity();
    scene.items.clearRetainingCapacity();
    // A segment or a clip is reached once and has one placement. Its items
    // are one more than the children and clips directly inside it, and
    // every segment but the root is one child and every clip is inside one
    // segment or clip, so twice the sum bounds the items.
    var count = scene.segments.items.len;
    for (scene.segments.items) |*segment| count += segment.clips.items.len;
    try scene.placements.ensureTotalCapacity(gpa, count);
    try scene.items.ensureTotalCapacity(gpa, 2 * count);
    const whole: Rect = .{ .w = scene.viewport.w, .h = scene.viewport.h };
    // A frame with no scrollbar showing, in a scene with no rounded clip,
    // composes as it would with neither, and pays this one test for them.
    if (@as(u8, @bitCast(scene.extras)) != 0) return composeExtras(has_damage, scene, gpa, root, count, whole);
    if (!has_damage) return composeSegment(false, .{}, scene, root, .{}, whole, 1, {}, {});
    // A scene made by hand may lack them.
    if (scene.drawn.items.len < scene.segments.items.len) {
        try scene.drawn.appendNTimes(gpa, .{}, scene.segments.items.len - scene.drawn.items.len);
    }
    composeSegment(true, .{}, scene, root, .{}, whole, 1, scene.damage.holds(.of(whole, scene.scale, scene.pixelSize())), {});
}

/// `compose` for a frame that shows a scrollbar, or in a scene that painted
/// a rounded clip, which `count` placements bound. Out of line, so that a
/// frame with neither pays nothing for them.
noinline fn composeExtras(comptime has_damage: bool, scene: *Scene, gpa: Allocator, root: u32, count: usize, whole: Rect) Allocator.Error!void {
    if (scene.extras.curves) {
        scene.curves.clearRetainingCapacity();
        scene.placement_curves.clearRetainingCapacity();
        try scene.curves.ensureTotalCapacity(gpa, count);
        // A bar's placement has a curve too, and `setBars` made the room
        // for the bars' placements.
        try scene.placement_curves.ensureTotalCapacity(gpa, scene.placements.capacity);
    }
    if (has_damage) while (scene.drawn.items.len < scene.segments.items.len) {
        try scene.drawn.append(gpa, .{ .state = if (scene.segments.items[scene.drawn.items.len].planes_of != Plane.none) .held else .composed });
    };
    // One test for the three, since most scenes have none of them, and one more
    // for the two that are rarer than the third.
    const extras = scene.extras;
    if (extras.perspectives or extras.view_groups or extras.plane_groups) {
        if (extras.perspectives or extras.view_groups) {
            if (extras.perspectives) try scrolled_perspective.follow(scene);
            if (extras.view_groups) view_groups.hold(scene);
        }
        if (scene.extras.plane_groups) try plane_views.measure(scene, gpa);
    }
    const is_damaged = if (has_damage) scene.damage.holds(.of(whole, scene.scale, scene.pixelSize())) else {};
    switch (scene.extras.bars) {
        inline else => |bars| switch (scene.extras.curves) {
            inline else => |curves| composeSegment(has_damage, .{ .bars = bars, .curves = curves }, scene, root, .{}, whole, 1, is_damaged, if (curves) Curve.none else {}),
        },
    }
    if (scene.extras.highlight) try Highlight.splice(scene, gpa, 0);
    if (!scene.extras.plane_groups) return;
    if (has_damage) plane_views.place(scene);
    if (scene.effects.items.len != 0 or scene.contours.items.len != 0) try PlaneGroups.spread(scene, gpa, 0, .compose);
}

/// Draws the runs of `scene.top_layer` after what `compose` drew, in order:
/// each where its segment's origin is, cut by the window alone and faded by
/// nothing, with the views painted in it. `compose` drew nothing of them,
/// since a top run has an empty cut, and nothing of the views in them,
/// which it reached through that cut.
///
/// With `has_damage`, each view in a top run adds what it changed to the
/// damage, as `compose` has it add it. The records of a top run's own view
/// add theirs where `compose` reached them, and `placeRecord` finds where
/// they show.
pub fn composeTop(scene: *Scene, gpa: Allocator, comptime has_damage: bool) Allocator.Error!void {
    // What `compose` passed over is all a top run can draw, so its bound
    // holds again for the top runs together.
    var count = scene.segments.items.len;
    for (scene.segments.items) |*segment| count += segment.clips.items.len;
    try scene.placements.ensureUnusedCapacity(gpa, count);
    try scene.items.ensureUnusedCapacity(gpa, 2 * count);
    const whole: Rect = .{ .w = scene.viewport.w, .h = scene.viewport.h };
    const extras = scene.extras;
    const first_item = scene.items.items.len;
    if (extras.curves) {
        try scene.curves.ensureUnusedCapacity(gpa, count);
        try scene.placement_curves.ensureTotalCapacity(gpa, scene.placements.capacity);
    }
    for (scene.top_layer.items) |top| {
        const clips = scene.segments.items[top.segment].clips.items;
        // A paint that failed may have left the run out.
        if (top.run >= clips.len) continue;
        const run = clips[top.run];
        const span: Span = .{
            .first = run.first,
            .end = run.end,
            .first_child = run.first_child,
            .end_child = run.end_child,
            .first_clip = top.run + 1,
            .end_clip = run.end_clip,
        };
        const offset: Point = .{ .x = top.offset.x + run.origin.x, .y = top.offset.y + run.origin.y };
        // A top run stands in no clip, and the window alone cuts it.
        switch (extras.bars) {
            inline else => |bars| switch (extras.curves) {
                inline else => |curves| composeSpan(has_damage, .{ .bars = bars, .curves = curves }, scene, top.segment, span, offset, whole, 1, run.end > run.first, if (has_damage) false else {}, if (curves) Curve.none else {}),
            },
        }
    }
    if (extras.highlight) try Highlight.splice(scene, gpa, first_item);
    if (extras.plane_groups and (scene.effects.items.len != 0 or scene.contours.items.len != 0)) try PlaneGroups.spread(scene, gpa, first_item, .top);
}

/// The top run that run `run` of segment `index` is, or null when it is
/// none.
fn topOf(scene: *const Scene, index: u32, run: u32) ?Top {
    for (scene.top_layer.items) |top| {
        if (top.segment == index and top.run == run) return top;
    }
    return null;
}

/// A rectangle that holds everything top run `top` draws, in window
/// coordinates: its records and the views painted in it, where
/// `composeTop` draws them. Empty when the run draws nothing.
pub fn topCovered(scene: *const Scene, top: Top) Rect {
    const segment = &scene.segments.items[top.segment];
    if (top.run >= segment.clips.items.len) return .{};
    const run = segment.clips.items[top.run];
    var covered: ?Rect = null;
    for (segment.records.items[run.first..run.end]) |record| {
        const rect = drawnRect(record);
        covered = if (covered) |so_far| hull(so_far, rect) else rect;
    }
    for (segment.children.items[run.first_child..run.end_child]) |child| {
        const bounds = scene.segments.items[child.segment].bounds;
        const rect: Rect = .{ .x = child.origin.x + bounds.x, .y = child.origin.y + bounds.y, .w = bounds.w, .h = bounds.h };
        covered = if (covered) |so_far| hull(so_far, rect) else rect;
    }
    const inside = covered orelse return .{};
    const whole: Rect = .{ .w = scene.viewport.w, .h = scene.viewport.h };
    return intersect(whole, .{ .x = top.offset.x + run.origin.x + inside.x, .y = top.offset.y + run.origin.y + inside.y, .w = inside.w, .h = inside.h });
}

/// What `compose` hands down about the damage: whether it holds all of a
/// segment's clip, and nothing when it works out no damage.
fn Damaged(comptime has_damage: bool) type {
    return if (has_damage) bool else void;
}

/// What `compose` hands down of the curves that cut a placement: the index
/// of the innermost one in `Scene.curves`, or `Curve.none`, and nothing in
/// a scene that never painted a rounded clip.
fn CurveIndex(comptime extras: Extras) type {
    return if (extras.curves) u32 else void;
}

/// Adds `placement` to the scene's placements, and with `extras.curves`
/// the curve `curve` that cuts it beside it.
inline fn appendPlacement(comptime extras: Extras, scene: *Scene, placement: Placement, curve: CurveIndex(extras)) void {
    scene.placements.appendAssumeCapacity(placement);
    if (extras.curves) scene.placement_curves.appendAssumeCapacity(curve);
}

/// Adds to the scene's curves the one that curve record `record` of
/// segment `segment` says, placed at `offset`, inside curve `parent`, and
/// returns its index. The list has room for it.
pub fn appendCurve(scene: *Scene, segment: u32, record: Record, offset: Point, parent: u32) u32 {
    const index: u32 = @intCast(scene.curves.items.len);
    const rect: Rect = .{ .x = offset.x + record.rect.x, .y = offset.y + record.rect.y, .w = record.rect.w, .h = record.rect.h };
    if (record.padding == Record.contour_flag) {
        scene.curves.appendAssumeCapacity(.ofContour(segment, record, offset, parent));
        return index;
    }
    scene.curves.appendAssumeCapacity(.{
        .rect = rect,
        .radii = record.a,
        .widths = record.b,
        .parent = parent,
    });
    return index;
}

/// Whether run `index` of `segment` starts with a curve record of its own,
/// and not with that of a run inside it that starts where it does.
fn hasCurve(segment: *const Segment, index: usize) bool {
    const runs = segment.clips.items;
    const run = runs[index];
    if (run.end <= run.first or !segment.records.items[run.first].isCurve()) return false;
    return index + 1 >= run.end_clip or runs[index + 1].first != run.first;
}

/// What one placement of a segment draws: a range of its records, and the
/// children and clips painted among them.
const Span = struct {
    first: u32,
    end: u32,
    first_child: u32,
    end_child: u32,
    first_clip: u32,
    end_clip: u32,
};

/// `opacity` multiplies the alpha of everything the segment draws, and is
/// what the opacity of the elements around it in the views above comes to.
/// With `has_damage`, the segment adds what it changed to the damage, and
/// `is_damaged` says that the damage holds all of `clip`, so that it adds
/// nothing but what it covered inside another clip. Without, compose does
/// no damage work at all. `curve` is the innermost curve of a rounded clip
/// around the segment.
fn composeSegment(comptime has_damage: bool, comptime extras: Extras, scene: *Scene, index: u32, offset: Point, clip: Rect, opacity: f32, is_damaged: Damaged(has_damage), curve: CurveIndex(extras)) void {
    const segment = &scene.segments.items[index];
    const len: u32 = @intCast(segment.records.items.len);
    const bounds = segment.bounds;
    const is_visible = len > 0 and clip.w > 0 and clip.h > 0 and
        offset.x + bounds.x < clip.x + clip.w and offset.x + bounds.x + bounds.w > clip.x and
        offset.y + bounds.y < clip.y + clip.h and offset.y + bounds.y + bounds.h > clip.y;
    // Most segments did nothing: a frame that changes one cell of a large
    // grid passes a hundred of them. Bounds change only when a segment is
    // painted, which moves its generation on.
    if (has_damage) {
        const placed: Placement = .{ .offset = offset, .clip = clip, .opacity = opacity };
        const drawn = &scene.drawn.items[index];
        if (segment.generation != drawn.generation or !std.mem.eql(u8, std.mem.asBytes(&placed), std.mem.asBytes(&drawn.placement))) {
            damageSegment(scene, index, placed, is_visible, is_damaged);
        } else if (segment.clips.items.len != 0) {
            damageScrolls(scene, index, is_damaged);
        }
    }
    if (segment.clips.items.len != 0) return composeSpan(has_damage, extras, scene, index, .{
        .first = 0,
        .end = len,
        .first_child = 0,
        .end_child = @intCast(segment.children.items.len),
        .first_clip = 0,
        .end_clip = @intCast(segment.clips.items.len),
    }, offset, clip, opacity, is_visible, is_damaged, curve);

    // Most segments clip nothing, and a frame that changes one cell of a
    // large grid spends a tenth of its time here.
    const placement: u32 = @intCast(scene.placements.items.len);
    if (is_visible) appendPlacement(extras, scene, .{ .offset = offset, .clip = clip, .opacity = opacity }, curve);
    var first: u32 = 0;
    for (segment.children.items) |child| {
        if (is_visible and child.before > first) {
            scene.items.appendAssumeCapacity(.{ .segment = index, .first = first, .len = child.before - first, .placement = placement });
            first = child.before;
        }
        composeSegment(has_damage, extras, scene, child.segment, .{ .x = offset.x + child.origin.x, .y = offset.y + child.origin.y }, clip, opacity * child.opacity, is_damaged, curve);
    }
    if (is_visible and len > first) {
        scene.items.appendAssumeCapacity(.{ .segment = index, .first = first, .len = len - first, .placement = placement });
    }
}

fn composeSpan(comptime has_damage: bool, comptime extras: Extras, scene: *Scene, index: u32, span: Span, offset: Point, clip: Rect, opacity: f32, is_visible: bool, is_damaged: Damaged(has_damage), curve: CurveIndex(extras)) void {
    const segment = &scene.segments.items[index];
    const placement: u32 = @intCast(scene.placements.items.len);
    if (is_visible) appendPlacement(extras, scene, .{ .offset = offset, .clip = clip, .opacity = opacity }, curve);

    var first = span.first;
    var child = span.first_child;
    var next_clip = span.first_clip;
    while (true) {
        const children_end = if (next_clip < span.end_clip) segment.clips.items[next_clip].first_child else span.end_child;
        while (child < children_end) : (child += 1) {
            const inner = segment.children.items[child];
            if (is_visible and inner.before > first) {
                scene.items.appendAssumeCapacity(.{ .segment = index, .first = first, .len = inner.before - first, .placement = placement });
                first = inner.before;
            }
            composeSegment(has_damage, extras, scene, inner.segment, .{ .x = offset.x + inner.origin.x, .y = offset.y + inner.origin.y }, clip, opacity * inner.opacity, is_damaged, curve);
        }
        if (next_clip == span.end_clip) break;
        const run = segment.clips.items[next_clip];
        if (is_visible and run.first > first) {
            scene.items.appendAssumeCapacity(.{ .segment = index, .first = first, .len = run.first - first, .placement = placement });
        }
        const cut = intersect(clip, .{ .x = offset.x + run.rect.x, .y = offset.y + run.rect.y, .w = run.rect.w, .h = run.rect.h });
        // When the damage holds the cut, as a scroll's does, it holds all
        // that the run's children cover, and all that they covered inside
        // the same cut.
        // Asked only of a run that holds children, which are what it spares.
        const has_children = run.end_child > run.first_child or run.end_clip > next_clip + 1;
        const is_cut_damaged = if (has_damage) is_damaged or (has_children and scene.damage.holds(.of(cut, scene.scale, scene.pixelSize()))) else {};
        // The run of a rounded clip starts with its curve record, which
        // cuts what the run holds and is no record a renderer draws. The
        // record stands where the clip's element is, which its own scroll
        // does not move.
        var inner_first = run.first;
        var inner_curve = curve;
        var is_in_window = false;
        if (extras.curves and hasCurve(segment, next_clip)) {
            const record = segment.records.items[run.first];
            inner_first += 1;
            if (record.filterReach()) |reach| {
                composeFilterRun(has_damage, extras, scene, index, next_clip, offset, filter_reach.grown(clip, reach), opacity, is_cut_damaged);
                first = run.end;
                child = run.end_child;
                next_clip = run.end_clip;
                continue;
            }
            inner_curve = appendCurve(scene, index, record, offset, curve);
            is_in_window = record.isInWindow();
        }
        composeSpan(has_damage, extras, scene, index, .{
            .first = inner_first,
            .end = run.end,
            .first_child = run.first_child,
            .end_child = run.end_child,
            .first_clip = next_clip + 1,
            .end_clip = run.end_clip,
        }, if (extras.curves and is_in_window) .{} else .{ .x = offset.x + run.origin.x, .y = offset.y + run.origin.y }, cut, opacity, run.end > inner_first and cut.w > 0 and cut.h > 0, is_cut_damaged, inner_curve);
        if (extras.bars) composeBars(has_damage, extras, scene, index, next_clip, offset, cut, opacity, inner_curve);
        first = run.end;
        child = run.end_child;
        next_clip = run.end_clip;
    }
    if (is_visible and span.end > first) {
        scene.items.appendAssumeCapacity(.{ .segment = index, .first = first, .len = span.end - first, .placement = placement });
    }
}

/// Composes run `run` of segment `index`, which `filter_reach.open` opened,
/// inside `clip`, which reaches past the clip around it. No curve around the
/// run cuts what the group draws, only what it composites.
fn composeFilterRun(comptime has_damage: bool, comptime extras: Extras, scene: *Scene, index: u32, run: u32, offset: Point, clip: Rect, opacity: f32, is_damaged: Damaged(has_damage)) void {
    const segment = &scene.segments.items[index];
    const opened = segment.clips.items[run];
    const passed_over = scene.damage.passed_over;
    if (has_damage) scene.damage.passed_over = false;
    composeSpan(has_damage, extras, scene, index, .{
        .first = opened.first + 1,
        .end = opened.end,
        .first_child = opened.first_child,
        .end_child = opened.end_child,
        .first_clip = run + 1,
        .end_clip = opened.end_clip,
    }, offset, clip, opacity, opened.end > opened.first + 1 and clip.w > 0 and clip.h > 0, is_damaged, if (extras.curves) Curve.none else {});
    if (!has_damage) return;
    // A change that damaged no pixel may still show through the filter, and
    // the record before the run, which opens the group, holds what it shows.
    if (scene.damage.passed_over) scene.damageRect(placeComposed(scene, index, opened.first - 1, segment.records.items[opened.first - 1].rect));
    if (passed_over) scene.damage.passed_over = true;
}

/// The most records of a painted segment that damage names one by one, past
/// which it takes the rectangle around them.
pub const max_damaged_records = 16;

/// Adds to the damage what segment `index` changed since `compose` last
/// placed it, and keeps where it is placed now. A segment that moved, whose
/// clip shows another part of it, whose opacity changed, or whose records
/// something other than paint rewrote, damages all it covered and all it
/// covers. A painted one damages the records that differ from those it was
/// drawn with, or all of it where `changes.damage` cannot tell them apart.
/// Everything a segment draws is inside its bounds, so one that did none of
/// these draws the same pixels.
inline fn damageSegment(scene: *Scene, index: u32, placement: Placement, is_visible: bool, is_damaged: bool) void {
    const segment = &scene.segments.items[index];
    const drawn = &scene.drawn.items[index];
    const offset = placement.offset;
    const clip = placement.clip;
    const opacity = placement.opacity;
    const covered: Rect = if (is_visible) intersect(.{
        .x = offset.x + segment.bounds.x,
        .y = offset.y + segment.bounds.y,
        .w = segment.bounds.w,
        .h = segment.bounds.h,
    }, clip) else .{};
    if (is_damaged) {
        if (!std.meta.eql(clip, drawn.placement.clip)) scene.damageRect(drawn.covered);
    }
    // A paint may let the segment reach farther or less far, and the records
    // that do are among those that differ.
    const is_moved = !std.meta.eql(offset, drawn.placement.offset) or opacity != drawn.placement.opacity or
        (!std.meta.eql(covered, drawn.covered) and (drawn.state != .painted or !std.meta.eql(clip, drawn.placement.clip)));
    // A painted segment's records are compared with those it was drawn
    // with, which finds a rewrite of a look as well.
    const is_whole = !is_damaged and (is_moved or if (drawn.state == .painted)
        !damageRecords(scene, index, covered)
    else
        segment.generation != drawn.generation);
    if (is_whole) {
        scene.damageRect(drawn.covered);
        scene.damageRect(covered);
        if (drawn.state == .painted and drawn.has_order) changes.damageReordered(scene, index, null);
    }
    drawn.placement = placement;
    drawn.covered = covered;
    drawn.generation = segment.generation;
    drawn.paints = 0;
    drawn.state = .composed;
    // A scroll moves a run without a paint, and with one, when the
    // segment's records were set aside after the scroll had moved them.
    damageScrolls(scene, index, is_damaged or is_whole);
}

/// Grows the bounds that a paint of the view whose segment is `index` left
/// by `overhang`, the farthest that a text draws past its own rectangle:
/// those of its segment and of each segment it hands on. Only a window that
/// keeps damage asks, before `compose`, once after each paint.
pub noinline fn holdInk(scene: *Scene, index: u32, overhang: f32) void {
    const segments = scene.segments.items;
    const segment = &segments[index];
    segment.bounds = withInk(segment.bounds, segment.records.items.len, overhang);
    if (index < scene.lifted.items.len) for (scene.lifted.items[index].segments.items) |lifted| {
        segments[lifted].bounds = withInk(segments[lifted].bounds, segments[lifted].records.items.len, overhang);
    };
    // A plane that moves without a paint starts from these again.
    if (index < scene.spatial.items.len) {
        const spatial = &scene.spatial.items[index];
        if (spatial.gpa != null) spatial.flat_bounds = withInk(spatial.flat_bounds, segment.records.items.len, overhang);
    }
}

/// `bounds`, which hold the rectangles of the texts among `count` records,
/// grown to hold their glyphs.
fn withInk(bounds: Rect, count: usize, overhang: f32) Rect {
    if (count == 0) return bounds;
    return .{ .x = bounds.x - overhang, .y = bounds.y - overhang, .w = bounds.w + 2 * overhang, .h = bounds.h + 2 * overhang };
}

/// How far `records`, the glyphs of a text, reach out of `rect` at most.
pub fn overhangOf(records: []const Record, rect: Rect) f32 {
    const Sides = @Vector(4, f32);
    // The right and the bottom edges negated, so that the least of each lane is
    // the farthest out.
    var ink: Sides = .{ rect.x, rect.y, -rect.x - rect.w, -rect.y - rect.h };
    const inside = ink;
    for (records) |record| {
        const glyph: Sides = .{ record.rect.x, record.rect.y, -record.rect.x - record.rect.w, -record.rect.y - record.rect.h };
        ink = @select(f32, glyph < ink, glyph, ink);
    }
    return @reduce(.Max, inside - ink);
}

/// Adds to the damage the part of the window that each run of segment
/// `index` shows when a scroll moved the run since `compose` last placed
/// it. The segment itself stands where it was, so its runs' cuts do too,
/// and a run's records and children move inside its cut. Runs are walked
/// outer before inner, so the cut of a run that a scroll of the run around
/// it moved is added where it is now, inside the cut of the outer one.
fn damageScrolls(scene: *Scene, index: u32, is_damaged: bool) void {
    if (scene.segments.items[index].clips.items.len == 0 and scene.drawn.items[index].origins.items.len == 0) return;
    const segment = &scene.segments.items[index];
    const drawn = &scene.drawn.items[index];
    // A paint that failed for want of memory may have left less room than
    // runs, and the runs it could not keep are found by damaging it whole.
    if (drawn.origins.items.len != segment.clips.items.len) {
        if (!is_damaged) scene.damageRect(drawn.covered);
        return keepOrigins(segment, drawn);
    }
    for (segment.clips.items, drawn.origins.items, 0..) |run, *origin, run_index| {
        if (run.origin.x == origin.x and run.origin.y == origin.y) continue;
        if (!is_damaged) scene.damageRect(shownClip(scene, index, @intCast(run_index)));
        origin.* = run.origin;
    }
}

/// Keeps where each run of a segment is moved to now, as far as the room
/// that its last paint gave reaches.
pub fn keepOrigins(segment: *const Segment, drawn: *Drawn) void {
    const len = @min(segment.clips.items.len, drawn.origins.capacity);
    drawn.origins.items.len = len;
    for (drawn.origins.items, segment.clips.items[0..len]) |*origin, run| origin.* = run.origin;
}

/// Adds to the damage each record of painted segment `index` that differs
/// from the record it was drawn with, where it was and where it is, and
/// returns true. Returns false and adds nothing when the two cannot be
/// compared one by one, when too many differ, or when `changes.damage` does. The
/// segment shows the part `covered` of the window.
noinline fn damageRecords(scene: *Scene, index: u32, covered: Rect) bool {
    const segment = &scene.segments.items[index];
    const drawn = &scene.drawn.items[index];
    if (segment.records.items.len != drawn.records.items.len) return changes.damage(scene, index, covered);
    return damageEachRecord(scene, index, covered, segment, drawn);
}

/// `damageRecords` for `segment`, which has as many records as `drawn`. Out of
/// line, so that a segment with more or fewer saves no register for it.
noinline fn damageEachRecord(scene: *Scene, index: u32, covered: Rect, segment: *const Segment, drawn: *const Drawn) bool {
    const records = segment.records.items;
    const before = drawn.records.items;
    if (segment.clips.items.len != drawn.clips.items.len) return changes.damage(scene, index, covered);
    for (segment.clips.items, drawn.clips.items) |a, b| {
        if (!std.meta.eql(a, b)) return changes.damage(scene, index, covered);
    }
    // A text that wraps elsewhere moves the edge of what the segment covers and
    // most of its glyphs, of which the search below would find too many.
    if (!std.meta.eql(covered, drawn.covered) and isMostlyChanged(records, before)) return false;
    // A repaint that changed nothing is the common case, a body that ran
    // because its parent did, and finds no record.
    var changed: [max_damaged_records]u32 = undefined;
    var count: usize = 0;
    var next: usize = 0;
    while (findChanged(records, before, next)) |record| {
        if (count == changed.len) return false;
        changed[count] = @intCast(record);
        count += 1;
        next = record + 1;
    }
    if (drawn.has_order) changes.damageReordered(scene, index, .{});
    for (changed[0..count]) |record| {
        scene.damageRect(intersect(covered, placeComposed(scene, index, record, drawnRect(records[record]))));
        scene.damageRect(intersect(drawn.covered, placeComposed(scene, index, record, drawnRect(before[record]))));
    }
    if (count != 0 and index < scene.effects.items.len) changes.damageRegrouped(scene, index, covered, .{}, changed[0..count]);
    return true;
}

/// Whether most of a few records spread over `a` differ from those in their
/// places in `b`, where `a` is so long that then more than `max_damaged_records`
/// do.
noinline fn isMostlyChanged(a: []const Record, b: []const Record) bool {
    const looks = 8;
    const step = a.len / looks;
    if (step < max_damaged_records / 2) return false;
    var count: u32 = 0;
    for (0..looks) |look| {
        const at = (look * step) + (step / 2);
        count += @intFromBool(!std.mem.eql(u8, std.mem.asBytes(&a[at]), std.mem.asBytes(&b[at])));
    }
    return count > looks / 2;
}

/// The first record from `start` on where `a` and `b` differ, or null when
/// none does. Compares runs of records as bytes, as `std.mem.eql` does, and
/// looks record by record only inside a run that differs.
pub fn findChanged(a: []const Record, b: []const Record, start: usize) ?usize {
    const run = 16;
    var at = start;
    while (at < a.len) : (at += run) {
        const end = @min(at + run, a.len);
        if (std.mem.eql(u8, std.mem.sliceAsBytes(a[at..end]), std.mem.sliceAsBytes(b[at..end]))) continue;
        for (a[at..end], b[at..end], at..) |x, y, record| {
            if (!std.mem.eql(u8, std.mem.asBytes(&x), std.mem.asBytes(&y))) return record;
        }
    }
    return null;
}

/// Where record `record` of segment `index` showed when `compose` last
/// placed the segment, in window coordinates: its rectangle moved by the
/// segment's offset and by the runs around it, and cut by their clips.
pub fn shownRecord(scene: *const Scene, index: u32, record: u32) Rect {
    return placeRecord(scene, index, record, drawnRect(scene.segments.items[index].records.items[record]));
}

/// `shownRecord` for a segment that no plane draws.
pub fn shownComposed(scene: *const Scene, index: u32, record: u32) Rect {
    return placeComposed(scene, index, record, drawnRect(scene.segments.items[index].records.items[record]));
}

/// The rectangle around where the records of segment `index` from `first` up
/// to `end` showed, each as `shownRecord` places it.
pub fn shownRecords(scene: *const Scene, index: u32, first: u32, end: u32) Rect {
    const segment = &scene.segments.items[index];
    // A run that holds only some of them cuts and moves those alone.
    const is_split = for (segment.clips.items) |run| {
        if (run.first < end and run.end > first and (run.first > first or run.end < end)) break true;
    } else false;
    var shown: ?Rect = null;
    for (segment.records.items[first..end], first..) |record, at| {
        const rect = if (is_split) shownRecord(scene, index, @intCast(at)) else drawnRect(record);
        if (rect.w <= 0 or rect.h <= 0) continue;
        shown = if (shown) |held| hull(held, rect) else rect;
    }
    const rect = shown orelse return .{};
    return if (is_split) rect else placeRecord(scene, index, first, rect);
}

/// A rectangle that holds every pixel `record` draws, in its segment's
/// coordinates. An outer shadow draws three standard deviations of its blur
/// past its rectangle, as `appendDecorated` measures it.
pub fn drawnRect(record: Record) Rect {
    if (record.kind != .shadow or record.isInset()) return record.rect;
    const blur = @as(f32, @floatFromInt(record.b[0])) / Record.fixed_steps;
    const reach = 1.5 * blur;
    return .{ .x = record.rect.x - reach, .y = record.rect.y - reach, .w = record.rect.w + 2 * reach, .h = record.rect.h + 2 * reach };
}

/// Where `rect` shows when it is the rectangle of record `record` of
/// segment `index`, placed as `compose` last placed the segment, or in a
/// top run, as `composeTop` last placed it.
pub inline fn placeRecord(scene: *const Scene, index: u32, record: u32, rect: Rect) Rect {
    if (scene.drawn.items[index].state == .held) return placeHeld(scene, index, record);
    return placeComposed(scene, index, record, rect);
}

/// `placeRecord` for a segment that no plane draws.
fn placeComposed(scene: *const Scene, index: u32, record: u32, rect: Rect) Rect {
    const drawn = scene.drawn.items[index];
    var offset = drawn.placement.offset;
    var clip = drawn.placement.clip;
    var at: u32 = 0;
    const clips = scene.segments.items[index].clips.items;
    while (at < clips.len) {
        const run = clips[at];
        if (record < run.first or record >= run.end) {
            at = run.end_clip;
            continue;
        }
        if (enterRun(scene, index, at, &offset, &clip) != 0) return throughFilters(scene, index, .{ .record = record }, rect);
        at += 1;
    }
    return intersect(clip, .{ .x = offset.x + rect.x, .y = offset.y + rect.y, .w = rect.w, .h = rect.h });
}

/// `placeRecord` for a record that a plane draws: where the 3D context
/// around it shows.
noinline fn placeHeld(scene: *const Scene, index: u32, record: u32) Rect {
    const view = scene.segments.items[index].planes_of;
    if (view == Plane.none) return scene.drawn.items[index].covered;
    const spatial = &scene.spatial.items[view];
    for (spatial.contexts.items) |context| {
        const run = spatial.runs.items[spatial.planes.items[context.root].run];
        if (record >= run.first and record < run.end) return placeRecord(scene, view, context.record, context.box);
    }
    return .{};
}

/// What the runs of a segment hold: a record, or another run.
const Held = union(enum) {
    record: u32,
    run: u32,

    fn isIn(held: Held, run: Segment.Clip) bool {
        return switch (held) {
            .record => |record| record >= run.first and record < run.end,
            .run => |inner| inner < run.end_clip,
        };
    }
};

/// Where `rect`, the rectangle of `held` in segment `index`, shows once the
/// filters of the groups around it spread it and what is around each group
/// clips it. For what a run of `filter_reach.open` holds, which few scenes
/// have.
noinline fn throughFilters(scene: *const Scene, index: u32, held: Held, rect: Rect) Rect {
    const segment = &scene.segments.items[index];
    const drawn = scene.drawn.items[index];
    var offset = drawn.placement.offset;
    var clip = drawn.placement.clip;
    var around: [max_stacked_groups]struct { clip: Rect, reach: f32 } = undefined;
    var depth: usize = 0;
    var at: u32 = 0;
    const end = switch (held) {
        .record => segment.clips.items.len,
        .run => |run| run,
    };
    while (at < end) {
        const run = segment.clips.items[at];
        if (!held.isIn(run)) {
            at = run.end_clip;
            continue;
        }
        const outside = clip;
        const reach = enterRun(scene, index, at, &offset, &clip);
        if (reach != 0 and depth < around.len) {
            around[depth] = .{ .clip = outside, .reach = reach };
            depth += 1;
        }
        at += 1;
    }
    var shown = intersect(clip, .{ .x = offset.x + rect.x, .y = offset.y + rect.y, .w = rect.w, .h = rect.h });
    while (depth != 0) {
        depth -= 1;
        shown = intersect(around[depth].clip, filter_reach.grown(shown, around[depth].reach));
    }
    return shown;
}

/// Moves `offset` and cuts `clip` as run `run` of segment `index` moves and
/// cuts what it holds, where the runs around it moved and cut them to. A
/// top run starts afresh where `composeTop` placed it, cut by the window.
/// Returns how far past that the filter of a run of `filter_reach.open`
/// reaches, and 0 for any other run.
fn enterRun(scene: *const Scene, index: u32, run: u32, offset: *Point, clip: *Rect) f32 {
    const entered = scene.segments.items[index].clips.items[run];
    if (scene.top_layer.items.len != 0) if (topOf(scene, index, run)) |top| {
        offset.* = .{ .x = top.offset.x + entered.origin.x, .y = top.offset.y + entered.origin.y };
        clip.* = .{ .w = scene.viewport.w, .h = scene.viewport.h };
        return 0;
    };
    clip.* = intersect(clip.*, .{ .x = offset.x + entered.rect.x, .y = offset.y + entered.rect.y, .w = entered.rect.w, .h = entered.rect.h });
    offset.* = .{ .x = offset.x + entered.origin.x, .y = offset.y + entered.origin.y };
    if (!scene.extras.curves or !hasCurve(&scene.segments.items[index], run)) return 0;
    const record = scene.segments.items[index].records.items[entered.first];
    if (record.isInWindow()) offset.* = .{};
    const reach = record.filterReach() orelse return 0;
    clip.* = filter_reach.grown(clip.*, reach);
    return reach;
}

/// Where the run of clip `run_index` of segment `index` showed when
/// `compose` last placed the segment, in window coordinates: the part of
/// the window its records and children could draw in.
pub fn shownClip(scene: *const Scene, index: u32, run_index: u32) Rect {
    const drawn = scene.drawn.items[index];
    var offset = drawn.placement.offset;
    var clip = drawn.placement.clip;
    var outer: u32 = 0;
    const clips = scene.segments.items[index].clips.items;
    const rect = clips[run_index].rect;
    while (outer < run_index) {
        const run = clips[outer];
        if (run_index >= run.end_clip) {
            outer = run.end_clip;
            continue;
        }
        if (enterRun(scene, index, outer, &offset, &clip) != 0) return throughFilters(scene, index, .{ .run = run_index }, rect);
        outer += 1;
    }
    return intersect(clip, .{ .x = offset.x + rect.x, .y = offset.y + rect.y, .w = rect.w, .h = rect.h });
}

/// The part of `a` that is inside `b`, which is empty where they do not
/// meet.
pub fn intersect(a: Rect, b: Rect) Rect {
    const x = @max(a.x, b.x);
    const y = @max(a.y, b.y);
    return .{ .x = x, .y = y, .w = @max(@min(a.x + a.w, b.x + b.w) - x, 0), .h = @max(@min(a.y + a.h, b.y + b.h) - y, 0) };
}

/// Moves the run of clip `index` of segment `view` to show `placed`, the
/// scroll offset on device pixels. The records stay as they are, so a
/// renderer uploads nothing, and the next `compose` places the run anew.
pub inline fn moveClip(scene: *Scene, view: u32, index: u32, placed: Point) void {
    const segment = &scene.segments.items[view];
    if (segment.stacking.sources.items.len != 0) return moveStackedView(scene, view, index, placed.x, placed.y);
    // A paint that failed may have left the run out.
    if (index >= segment.clips.items.len) return;
    segment.clips.items[index].origin = .{ .x = -placed.x, .y = -placed.y };
}

/// `moveClip` for the segment of view `view` painted in the order of
/// stacking contexts, and for each segment of what the view hands to the
/// view around it, whose runs of the view's clips a scroll moves too. Two
/// numbers for the place cross the call in registers.
noinline fn moveStackedView(scene: *Scene, view: u32, index: u32, x: f32, y: f32) void {
    const placed: Point = .{ .x = x, .y = y };
    // A sticky element may take a view along.
    if (scene.has_view_groups) scene.extras.view_groups = true;
    moveStacked(&scene.segments.items[view], index, placed);
    if (view >= scene.lifted.items.len) return;
    for (scene.lifted.items[view].segments.items) |lift| moveStacked(&scene.segments.items[lift], index, placed);
}

/// Moves the runs of segment `view` that hold an element which follows its
/// anchor to where the scrolls of `tape`, its view's, put that anchor now.
pub noinline fn moveFollowers(scene: *Scene, view: u32, tape: *const Tape) void {
    if (scene.has_view_groups) scene.extras.view_groups = true;
    followIn(&scene.segments.items[view], tape);
    if (view >= scene.lifted.items.len) return;
    for (scene.lifted.items[view].segments.items) |lift| followIn(&scene.segments.items[lift], tape);
}

fn followIn(segment: *Segment, tape: *const Tape) void {
    const runs = segment.clips.items;
    for (segment.stacking.stickyRuns()) |sticky| {
        const follow = sticky.sticky.follow orelse continue;
        // A paint that failed may have left runs out.
        if (sticky.run < runs.len) runs[sticky.run].origin = follow.offset(tape, sticky.scale);
    }
}

/// Moves every run of clip `index` in a segment painted in the order of
/// stacking contexts, and the run of each sticky element that the clip's
/// scroll moves to where css-position-3 section 3.4 keeps it.
fn moveStacked(segment: *Segment, index: u32, placed: Point) void {
    const runs = segment.clips.items;
    const stacking = &segment.stacking;
    // A paint that failed may have left runs out.
    const len = @min(runs.len, stacking.sources.items.len);
    for (stacking.sources.items[0..len], runs[0..len]) |source, *run| {
        if (source == index) run.origin = .{ .x = -placed.x, .y = -placed.y };
    }
    const stickies = stacking.stickyRuns();
    for (stickies, 0..) |*sticky, i| {
        if (sticky.clip != index or sticky.run >= len) continue;
        runs[sticky.run].origin = sticky.originAt(placed, stickies[0..i], runs[0..len]);
    }
}

/// A plane of a 3D rendering context: an element whose records, and what
/// is painted inside it, draw through a matrix, as css-transforms-2 draws
/// the element that establishes a context and each 3D transformed element
/// in it into a plane of its own.
pub const Plane = struct {
    /// The plane's run in `Spatial.runs`.
    run: u32,
    /// The innermost plane around it, as an index into `Spatial.planes`, or
    /// `none`.
    outer: u32,
    role: Tape.Transform.Role,
    /// The element's transform, as it declared it or as `movePlane` last
    /// set it, and the point it turns about, in the view's coordinates.
    transform: space.Mat4,
    origin: space.Vec3,
    /// What the plane is seen through: the perspective of each element from
    /// the plane around it down to the plane's parent, each about its
    /// origin, multiplied in that order, as css-transforms-2 accumulates
    /// them. A plane with no plane around it takes its parent's alone.
    perspective: space.Mat4,
    /// A rectangle that holds what the plane draws of its own, in the view's
    /// coordinates, which the sort takes for its outline. Empty when the
    /// plane draws nothing of its own.
    outline: Rect,
    /// A rectangle that holds what the views in the plane draw where they
    /// reach past `outline`, and otherwise empty.
    mounted: Rect = .{},
    /// The context that sorts it, as an index into `Spatial.contexts`, or
    /// `none` for a plane drawn in paint order inside the plane around it.
    context: u32,
    /// Whether the plane is drawn and hit while its back faces the viewer.
    backface: style.BackfaceVisibility = .visible,
    /// Written by the sort: takes a point of the plane, with z = 0, to
    /// device pixels from the view's origin, once divided by its w.
    placed: space.Mat4 = .identity,
    /// Written by the sort: whether its matrix, or that of a plane around
    /// it, has no inverse, so that it and what is inside it show nothing
    /// (css-transforms-1 §transform-rendering).
    is_collapsed: bool = false,
    /// Whether an animation or a transition moves it now.
    is_moving: bool = false,
    /// Written by the sort: whether one moves it or a plane around it.
    is_carried: bool = false,

    pub const none = std.math.maxInt(u32);
    /// Marks in `Tape.Transform.plane` the plane of the last fragment of an
    /// element that has more than one, once they are painted.
    pub const broken_mark: u32 = 1 << 31;

    /// The matrix that takes a point of the plane's records, with z = 0, to
    /// the coordinates of the plane around it, or for a plane with none
    /// around it, to the view's own: its perspective after its transform
    /// about its origin.
    pub fn matrix(plane: Plane) space.Mat4 {
        return plane.perspective.times(plane.transform.about(plane.origin));
    }

    /// `matrix`, flattened onto the plane around it when the plane is drawn
    /// there in paint order, as CSS flattens a transformed element whose
    /// parent is flat.
    fn step(plane: Plane) space.Mat4 {
        const own = plane.matrix();
        return if (plane.role == .flattened) own.flattened() else own;
    }

    /// The outline by which its context sorts the plane, or null when the
    /// context has nothing of it to draw. A plane that hides its back is not
    /// drawn while it shows it, and splits nothing.
    fn sortedOutline(plane: *const Plane) ?Rect {
        const outline = if (plane.outline.w > 0 and plane.outline.h > 0) plane.outline else plane.mounted;
        if (!(outline.w > 0 and outline.h > 0) or plane.isHidden()) return null;
        return outline;
    }

    /// Whether a plane its context sorts hides, for it is collapsed or its
    /// back faces the viewer, by the test of css-transforms-2 on its
    /// accumulated 3D transformation matrix. The sort has placed it: `placed` is that
    /// matrix, from the root of the plane's context down, times the window's
    /// scale, which keeps the test's answer.
    pub fn isHidden(plane: Plane) bool {
        return plane.is_collapsed or (plane.backface == .hidden and plane.placed.showsBack());
    }
};

/// A run of what the planes of a view hold, in the view's plane segment:
/// a plane's records and the children painted among them, or those of a
/// clip inside a plane. Runs nest as `Segment.Clip` runs do.
pub const PlaneRun = struct {
    /// The run's records and children in the plane segment.
    first: u32,
    end: u32,
    first_child: u32,
    end_child: u32,
    /// One past the last run inside this one.
    end_run: u32,
    kind: Kind,
    /// For a plane's run, the plane, and for a clip's or a sticky
    /// element's, the run of the view's segment that holds nothing, whose
    /// origin a scroll moves: in a view painted in declaration order, at
    /// the clip's index among the view's clips.
    index: u32,
    /// For a clip's run or a curve's, nothing in it draws outside this, in
    /// the plane's coordinates before the scroll moves anything.
    rect: Rect,
    /// For a clip's run, what `plane_clip.open` returned for it.
    group: u32 = plane_clip.none,

    /// A plane's run, a clip's, or a sticky element's, which moves what it
    /// holds by the origin of its run in the view's segment, as a clip's
    /// does, and cuts nothing. A curve's run starts with the curve record
    /// that cuts it, and moves with nothing.
    pub const Kind = enum(u8) { plane, clip, sticky, curve };

    /// A run of `held` that a curve record, the next of its records, and
    /// `rect` cut.
    pub fn ofCurve(held: *const Segment, rect: Rect) PlaneRun {
        return .{ .first = @intCast(held.records.items.len), .end = 0, .first_child = @intCast(held.children.items.len), .end_child = 0, .end_run = 0, .kind = .curve, .index = Plane.none, .rect = rect };
    }
};

/// One 3D rendering context of a view, sorted.
pub const Context = struct {
    /// The plane of the element that establishes it.
    root: u32,
    /// The view's record that stands for it, a `context` record.
    record: u32,
    /// Its pieces back to front, from `first_piece` in `Spatial.pieces`.
    first_piece: u32 = 0,
    end_piece: u32 = 0,
    /// A rectangle that holds what it draws, in the view's coordinates.
    box: Rect = .{},
    /// Moves on with each sort.
    stamp: u32 = 0,
    /// Written by `plane_views.measure`: whether a view in its planes changed
    /// since the last `compose`.
    is_changed: bool = false,
    /// Written by `openPlane`: whether its root is its only plane.
    is_lone: bool = true,
};

/// One piece of a plane, after the sort: the half-planes that cut it from
/// its plane, in the plane's coordinates.
pub const Piece = struct {
    plane: u32,
    first_half_plane: u32,
    half_plane_len: u32,
};

/// A run of one segment's records drawn through a matrix inside
/// half-planes, as `emitContext` hands it to a renderer.
pub const PlaneItem = struct {
    segment: u32,
    first: u32,
    len: u32,
    /// Takes a point of the records, with z = 0, to device pixels in the
    /// window, once divided by its w.
    matrix: space.Mat4,
    /// The half-planes that a point of the records must be inside, in the
    /// records' coordinates. Each cuts hard, so that the two pieces of a
    /// split plane meet with no seam and draw no pixel twice.
    half_planes: []const space.HalfPlane,
    /// Multiplies the alpha of every record, with the placement's.
    opacity: f32,
    /// What to add to the place of each letter among the records, in their
    /// coordinates, so that it stands on whole device pixels.
    letter_shift: Point = .{},
};

/// What one view holds of CSS's shared 3D space. `Scene.spatial` keeps it
/// by the index of the view's segment, beside `segments` and not in them,
/// so that a frame with no 3D context reads nothing more for it.
pub const Spatial = struct {
    /// The segment that holds what the planes draw, which paint adds to
    /// `Scene.segments` the first time the view paints a plane, and keeps.
    /// The walk of `compose` never reaches it: the view's segment holds a
    /// `context` record for each context in its place.
    segment: u32 = Plane.none,
    /// The planes in paint order, and the runs of what they hold.
    planes: std.ArrayList(Plane) = .empty,
    runs: std.ArrayList(PlaneRun) = .empty,
    contexts: std.ArrayList(Context) = .empty,
    pieces: std.ArrayList(Piece) = .empty,
    half_planes: std.ArrayList(space.HalfPlane) = .empty,
    /// For each clip of the view's tape, its run in `runs` when it is inside
    /// a plane, or `Plane.none`.
    clip_runs: std.ArrayList(u32) = .empty,
    /// Where the record of each element with a look that a plane holds is,
    /// in the plane segment, by the element's target, in the order of the
    /// tape's targets. Its target keeps `Tape.Target.no_record`, so that
    /// whatever reads a record in the view's segment leaves it alone, and
    /// `looks.apply` finds it here.
    looks: std.ArrayList(HeldLook) = .empty,
    /// For a tape with columns, what fragment each plane draws, by the index
    /// of the plane.
    fragments: std.ArrayList(PlaneFragment) = .empty,
    /// The planes whose perspective a scroll moves, which each paint finds.
    seen: std.ArrayList(scrolled_perspective.Seen) = .empty,
    /// The bounds of the view's segment less its contexts.
    flat_bounds: Rect = .{},
    order: space.Order = .empty,
    /// Whether a sort has changed the contexts since the last pass of
    /// `plane_views.measure`, and what that pass, the last to reach the view,
    /// found of its planes: whether what they draw changed, and whether one may
    /// draw past its outline, as a view in it or a plane drawn flat in it does.
    is_sorted: bool = false,
    pass: u32 = 0,
    is_changed: bool = false,
    reaches_out: bool = false,
    /// Whether the last paint made a plane drawn flat in another, or a context
    /// that a sticky element moves, so that `reaches_out` holds whatever a pass
    /// finds.
    may_reach_out: bool = false,
    /// Whether a paint found an element with a transform that draws over one
    /// after it.
    is_covering: bool = false,
    /// The allocator that grows these lists, which paint hands over, so
    /// that `movePlane` sorts again with it.
    gpa: ?Allocator = null,

    /// Clears what the last paint wrote, for one that writes all of it anew.
    inline fn beginPaint(spatial: *Spatial) void {
        spatial.planes.clearRetainingCapacity();
        spatial.may_reach_out = false;
        spatial.seen.clearRetainingCapacity();
        spatial.runs.clearRetainingCapacity();
        spatial.contexts.clearRetainingCapacity();
        spatial.fragments.clearRetainingCapacity();
        @memset(spatial.clip_runs.items, Plane.none);
    }

    pub fn deinit(spatial: *Spatial, gpa: Allocator) void {
        spatial.planes.deinit(gpa);
        spatial.runs.deinit(gpa);
        spatial.contexts.deinit(gpa);
        spatial.pieces.deinit(gpa);
        spatial.half_planes.deinit(gpa);
        spatial.clip_runs.deinit(gpa);
        spatial.looks.deinit(gpa);
        spatial.fragments.deinit(gpa);
        spatial.seen.deinit(gpa);
        spatial.order.deinit(gpa);
        spatial.* = undefined;
    }
};

/// What a plane of a tape with columns draws of its element.
pub const PlaneFragment = struct {
    /// The plane of the element's fragment before this one, or `none`.
    before: u32 = Plane.none,
    /// The column that it draws, or null for all of them.
    spot: ?css_fragments.Spot = null,

    /// The planes of the element whose 3D record names `plane`, from that of
    /// its last fragment back.
    pub fn of(fragments: []const PlaneFragment, plane: u32) Iterator {
        return .{ .fragments = fragments, .at = if (plane == Plane.none) Plane.none else plane & ~Plane.broken_mark };
    }

    pub const Iterator = struct {
        fragments: []const PlaneFragment,
        at: u32,

        pub fn next(planes: *Iterator) ?u32 {
            const at = planes.at;
            if (at == Plane.none) return null;
            planes.at = if (at < planes.fragments.len) planes.fragments[at].before else Plane.none;
            return at;
        }
    };
};

/// The record of an element with a look inside a plane.
pub const HeldLook = struct {
    /// The element's target, as an index into its tape's `targets`.
    target: u32,
    /// Its first record in the plane segment.
    record: u32,
};

fn orderHeldLook(target: u32, look: HeldLook) std.math.Order {
    return std.math.order(target, look.target);
}

/// The segment that holds the record of target `target` of the view whose
/// segment is `index`, when a plane of the view or what the view hands to
/// the view around it holds the target's element, as an index into
/// `Scene.segments`, and where in that segment the record is. Null when
/// neither holds it.
pub fn heldLook(scene: *const Scene, index: u32, target: u32) ?struct { u32, u32 } {
    if (index < scene.spatial.items.len) {
        const spatial = &scene.spatial.items[index];
        if (spatial.segment != Plane.none) {
            const looks = spatial.looks.items;
            if (std.sort.binarySearch(HeldLook, looks, target, orderHeldLook)) |found| {
                if (looks[found].record >= scene.segments.items[spatial.segment].records.items.len) return null;
                return .{ spatial.segment, looks[found].record };
            }
        }
    }
    if (index < scene.lifted.items.len) {
        const looks = scene.lifted.items[index].looks.items;
        const found = std.sort.binarySearch(LiftedLook, looks, target, orderLiftedLook) orelse return null;
        const look = looks[found];
        if (look.record >= scene.segments.items[look.segment].records.items.len) return null;
        return .{ look.segment, look.record };
    }
    return null;
}

/// The segment that holds the records of text or icon `n` of `tape`, whose own
/// segment is `index` and which are not there: that of the view's planes, or of
/// what the view hands to the view around it. Null where the last paint left no
/// note of it.
pub fn heldSegment(scene: *const Scene, tape: *const Tape, index: u32, n: u32) ?u32 {
    const ends = tape.nodes.items(.end);
    if (position.planeAround(tape.declaredTransforms(), ends, n) != Tape.Transform.none) {
        return if (index < scene.spatial.items.len) scene.spatial.items[index].segment else null;
    }
    const scratch = tape.positionScratch() orelse return null;
    if (index >= scene.lifted.items.len) return null;
    const hands = scene.lifted.items[index].hands.items;
    const lift = scratch.liftOf(ends, n);
    return if (lift < hands.len) hands[lift].segment else null;
}

/// Whether the records of text `n` of `tape`, and those of the lines and the
/// shadows across it, are in the segment that `heldSegment` finds.
pub fn isHeld(tape: *const Tape, n: u32) bool {
    return tape.texts.items[tape.nodes.items(.payload)[n]].end_record & Tape.Text.held_flag != 0;
}

/// Forgets where the held records of the elements that `visibility.mute`
/// found hidden in `tape` are, so that no look shows on one. `index` is the
/// segment of the view of `tape`.
fn forgetHiddenLooks(scene: *Scene, tape: *const Tape, index: u32) void {
    const hidden = scene.hiding.hidden.items;
    if (index < scene.spatial.items.len) dropLooks(HeldLook, &scene.spatial.items[index].looks, tape, hidden);
    if (index < scene.lifted.items.len) dropLooks(LiftedLook, &scene.lifted.items[index].looks, tape, hidden);
}

/// Takes the looks of the elements `hidden`, which are in declaration order,
/// out of `looks`.
fn dropLooks(comptime Look: type, looks: *std.ArrayList(Look), tape: *const Tape, hidden: []const u32) void {
    var kept: usize = 0;
    for (looks.items) |look| {
        if (std.sort.binarySearch(u32, hidden, tape.targets.items[look.target].node, orderNode) != null) continue;
        looks.items[kept] = look;
        kept += 1;
    }
    looks.shrinkRetainingCapacity(kept);
}

fn orderNode(sought: u32, node: u32) std.math.Order {
    return std.math.order(sought, node);
}

/// Whether a plane of the view whose segment is `index`, or what the view
/// hands to the view around it, holds records of it.
pub fn holdsElsewhere(scene: *const Scene, index: u32) bool {
    if (index < scene.spatial.items.len and scene.spatial.items[index].segment != Plane.none) return true;
    return index < scene.lifted.items.len and scene.lifted.items[index].hands.items.len != 0;
}

fn orderLiftedLook(target: u32, look: LiftedLook) std.math.Order {
    return std.math.order(target, look.target);
}

/// Adds to the damage what segment `held`, which `heldLook` found for the
/// view whose segment is `index`, showed, after a look rewrote its record
/// `record`: where the 3D context that draws the record shows, for the view's
/// plane segment, and where the segment showed and the record shows, for one of
/// what the view hands, whose records a paint to come sets aside as they are
/// now. The context takes a new stamp, by which a renderer finds that the
/// texture of an effect group around it is out of date. A null `record` stands
/// for one in each context, as an element that columns break may have.
pub fn damageHeld(scene: *Scene, index: u32, held: u32, record: ?u32) void {
    if (index < scene.spatial.items.len and scene.spatial.items[index].segment == held) return stampContext(scene, index, record);
    if (!scene.has_damage or held >= scene.drawn.items.len) return;
    scene.damageRect(scene.drawn.items[held].covered);
    const len: u32 = @intCast(scene.segments.items[held].records.items.len);
    scene.damageRect(if (record) |at| shownComposed(scene, held, at) else shownRecords(scene, held, 0, len));
}

/// Gives the 3D context of the view whose segment is `index` that draws
/// record `record` of its plane segment a new stamp, or each context for
/// null, and adds to the damage where it shows.
fn stampContext(scene: *Scene, index: u32, record: ?u32) void {
    const spatial = &scene.spatial.items[index];
    const records = scene.segments.items[index].records.items;
    for (spatial.contexts.items, 0..) |*context, which| {
        const run = spatial.runs.items[spatial.planes.items[context.root].run];
        if (context.record >= records.len) continue;
        if (record) |at| if (at < run.first or at >= run.end) continue;
        context.stamp +%= 1;
        records[context.record] = .context(@intCast(which), context.box, context.stamp);
        if (scene.has_damage and index < scene.drawn.items.len) scene.damageRect(placeRecord(scene, index, context.record, context.box));
        if (record != null) return;
    }
}

/// Notes whether the first element of `tape`, that of a mounted view, makes a stacking
/// context by what it declares of 3D space. `paintStacked` and `paintFade` note the rest.
noinline fn noteFirst(scene: *Scene, tape: *const Tape) void {
    const declared = tape.declaredTransforms();
    if (declared.len != 0 and declared[0].node == 0 and position.makesContext(tape, &declared[0])) scene.mounted.is_used = true;
}

/// `paint` for a tape that declares something of CSS's 3D space. What its
/// planes hold goes to the view's plane segment, and the view's own segment
/// keeps a `context` record where each context draws, and a run that holds
/// nothing for each clip inside a plane, so that a clip's run stands at its
/// index among the tape's clips, where a scroll moves it. Out of line, as
/// `paintText` is, so that a tape with no plane does not pay for its code.
/// `broken` is as `paintStacked` has it: a tape that lays content out in
/// columns has a copy of its own, which always walks the steps of the plan.
noinline fn paintSpatial(
    comptime broken: bool,
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    index: u32,
    segments: []const u32,
) @TypeOf(system.*).Error!void {
    // A tape that positions or floats an element, or that a view mounted in
    // it hands something, walks the steps of `position.plan`, and so does one
    // that `Tape.markStepped` marked. The rest walk in declaration order,
    // where a scroll moves this segment's runs by their indices again.
    if (isUnmarkedBroken(tape)) try tape.markStepped(gpa);
    // Before `isLayered`, which reads what the tables of this paint need.
    const tabled = if (tablesOf(tape)) |tables| try tables.preparePaint(tape, scene.scale) else false;
    const is_covering = placePlanes(&scene.animations, tape) and try covering.coversLater(scene, gpa, tape, index);
    var is_stacked = broken or tape.declaredPositions().len != 0 or tape.isStepped() or hasLifts(scene, tape);
    if (is_covering or (!is_stacked and (isOutOfTreeOrder(tape) or mayRootBackdrops(tape)))) {
        if (!is_stacked) try tape.markStepped(gpa);
        is_stacked = true;
    }
    if (is_stacked) {
        _ = try readyPositions(tape);
    } else {
        forgetStacking(&scene.segments.items[index]);
        try dropHands(scene, gpa, index);
        if (index != root_segment) noteFirst(scene, tape);
    }
    // What its contexts showed goes, wherever the paint puts them now.
    if (scene.has_damage and index < scene.spatial.items.len) damageContexts(scene, index);
    if (scene.spatial.items.len <= index) try scene.spatial.appendNTimes(gpa, .{}, index + 1 - scene.spatial.items.len);
    if (scene.spatial.items[index].segment == Plane.none) {
        try scene.segments.ensureUnusedCapacity(gpa, 1);
        try scene.drawn.ensureUnusedCapacity(gpa, 1);
        scene.spatial.items[index].segment = @intCast(scene.segments.items.len);
        scene.segments.appendAssumeCapacity(.{ .planes_of = index });
        // `drawn` keeps one for each segment, as the window keeps it.
        if (scene.drawn.items.len + 1 == scene.segments.items.len) scene.drawn.appendAssumeCapacity(.{ .state = .held });
    }
    const spatial = &scene.spatial.items[index];
    spatial.gpa = gpa;
    const declared = tape.declaredTransforms();
    const clips = tape.clips.items.len;
    try spatial.planes.ensureTotalCapacity(gpa, declared.len);
    try spatial.runs.ensureTotalCapacity(gpa, declared.len + clips);
    try spatial.contexts.ensureTotalCapacity(gpa, declared.len);
    try spatial.clip_runs.resize(gpa, clips);
    spatial.beginPaint();
    if (broken) {
        const positions = try readyPositions(tape);
        try paintStacked(true, true, true, scene, gpa, system, frame, tape, index, segments);
        positions.is_planned = true;
        scene_fragments.endPlanes(tape, spatial);
        if (scene.segments.items[index].stacking.stickyRuns().len != 0) try noteStuckContexts(gpa, scene, tape, index);
    } else if (is_stacked) {
        const positions = tape.positionScratch().?;
        if (is_covering) spatial.is_covering = true;
        try paintStacked(true, true, false, scene, gpa, system, frame, tape, index, segments);
        // As `paintRounded` says.
        if (positions.cuts_pointer or is_covering) positions.is_planned = true;
        if (scene.segments.items[index].stacking.stickyRuns().len != 0) try noteStuckContexts(gpa, scene, tape, index);
    } else if (tabled) {
        try paintTabledPlanes(scene, gpa, system, frame, tape, index, segments);
    } else if (try paintPlanes(false, scene, gpa, system, frame, tape, index, segments)) {
        try paintCoveringPlanes(scene, gpa, system, frame, tape, index, segments);
    }
    if (tape.bullets != null) {
        try paintBullets(scene, gpa, system, tape, index);
        scene.spatial.items[index].flat_bounds = scene.segments.items[index].bounds;
    }
    try animation.takeIn(scene, gpa, tape, index);
    const held = scene.spatial.items[index].segment;
    if (scene.segments.items[held].children.items.len != 0 or PlaneGroups.hasMarks(scene, held)) scene.extras.plane_groups = true;
    if (scrolled_perspective.mayScroll(tape)) try scrolled_perspective.note(gpa, scene, tape, index);
    try sortContexts(scene, index);
    if (scene.has_damage) damageContexts(scene, index);
}

/// Works out which elements of `tape` that declare something of CSS's 3D
/// space have a plane of their own, and how each plane meets the ones
/// around it, as section 3.1 of css-transforms-2 says: an element
/// participates in a 3D rendering context when its parent establishes or
/// extends one, which a `preserve_3d` element does, and the element that
/// establishes a context, and each transformed element in it, draws into a
/// plane of its own. A transformed element in no context draws through its
/// transform alone, and a context inside a plane it is not part of draws
/// flat into that plane. An element that an effect draws as a group
/// flattens what is inside it, whatever its `transform-style` ("Grouping
/// property values").
///
/// An element inside an element whose `display` is `none`, or that is one,
/// has no plane, since paint passes over it (css-display-3 section 2.4).
/// Returns whether an element comes after one with a transform, which it may
/// then lie under.
/// Inline, since each copy of `paintSpatial` calls it and a frame with a
/// plane pays for the call.
inline fn placePlanes(motions: *const animation.Table, tape: *Tape) bool {
    const transforms = tape.declaredTransforms();
    const parents = tape.nodes.items(.parent);
    const ends = tape.nodes.items(.end);
    const none = Tape.Transform.none;
    var hidden = hiddenOf(tape);
    const lacks_boxes = if (tape.layout_scratch) |scratch| scratch.lacks_boxes else false;
    var innermost: u32 = none;
    // The last plane that joined a context.
    var joined: u32 = none;
    const count: u32 = @intCast(ends.len);
    // Not 0 once a plane ends before the tape does.
    var ends_early: u32 = 0;
    for (transforms, 0..) |*declared, i| {
        while (innermost != none and ends[transforms[innermost].node] <= declared.node) innermost = transforms[innermost].outer;
        while (hidden.len != 0 and ends[hidden[0]] <= declared.node) hidden = hidden[1..];
        if (hidden.len != 0 and hidden[0] <= declared.node) {
            declared.outer = innermost;
            declared.plane = none;
            declared.role = .none;
            declared.rests = false;
            continue;
        }
        if (isUntransformable(tape, declared.node)) {
            declared.outer = innermost;
            declared.plane = none;
            declared.role = .none;
            declared.rests = false;
            continue;
        }
        const parent = if (lacks_boxes) boxAround(tape, declared.node) else parents[declared.node];
        const is_participant = parent != declared.node and if (tape.transformOf(parent)) |found|
            transforms[found].style == .preserve_3d and !isGrouping(tape, parent) and !isUntransformable(tape, parent)
        else
            false;
        // An element that moves its transform has a plane from the paint that
        // starts the motion on, so that each step paints nothing. One that
        // declares a transform beside other planes is ordered among them
        // (css-transforms-2 §3d-rendering-contexts), even where it moves
        // nothing.
        const has_transform = declared.matrix != null or declared.individual.isSet();
        // At rest it makes a stacking context too, though it has no plane.
        if (has_transform) ends_early |= ends[declared.node] ^ count;
        const moves = has_transform or declared.movesTransform();
        declared.rests = moves and !(is_participant and has_transform) and animation.restsFlat(motions, tape, declared);
        const is_transformed = moves and !declared.rests;
        declared.outer = innermost;
        declared.plane = none;
        declared.role = if (is_participant)
            (if (is_transformed or declared.backface == .hidden or declared.individual.will_change.transforms or (declared.style == .preserve_3d and isAfterPlane(transforms, joined, innermost))) .participant else .none)
        else if (is_transformed or (declared.style == .preserve_3d and !isGrouping(tape, declared.node))) apart: {
            ends_early |= ends[declared.node] ^ count;
            break :apart if (innermost == none) .root else .flattened;
        } else .none;
        if (declared.role != .none) innermost = @intCast(i);
        if (declared.role == .participant) joined = @intCast(i);
    }
    return ends_early != 0 or endsContext(transforms, ends);
}

/// Whether an element that what it declares beside a transform may make a stacking
/// context, as `covering` then finds, ends before the last of `ends` does. Out of
/// line, since in the loop of `placePlanes` it costs each transform seven
/// instructions.
noinline fn endsContext(transforms: []const Tape.Transform, ends: []const u32) bool {
    for (transforms) |*declared| {
        const will = declared.individual.will_change;
        if ((declared.is_contained or declared.perspective != null or will.transforms or will.makes_context) and ends[declared.node] != ends.len) return true;
    }
    return false;
}

/// The parent of element `node` in the box tree, which has no box of an element
/// whose `display` is `contents`, or `node` for the first of its view.
noinline fn boxAround(tape: *const Tape, node: u32) u32 {
    const parents = tape.nodes.items(.parent);
    var parent = parents[node];
    while (parents[parent] != parent and displayOf(tape, parent) == .contents) parent = parents[parent];
    return parent;
}

/// Whether `joined`, the last plane that joined a context, or a plane around
/// it, joined the context of the plane `around`. What its element paints
/// after such a plane and at the same depth goes over it, so an element with
/// no transform there needs a plane for the sort to place.
fn isAfterPlane(transforms: []const Tape.Transform, joined: u32, around: u32) bool {
    var plane = joined;
    while (plane != Tape.Transform.none) : (plane = transforms[plane].outer) {
        if (transforms[plane].outer == around) return transforms[plane].role == .participant;
    }
    return false;
}

/// Whether no transform applies to the element at `node`: an inline box of
/// a paragraph or a ruby annotation (css-transforms-1 §terminology), or an
/// element that makes no box, whose `display` is `contents`.
pub fn isUntransformable(tape: *const Tape, node: u32) bool {
    const scratch = tape.layout_scratch orelse return false;
    if (!scratch.lacks_boxes and tape.declaredParagraphs().len == 0) return false;
    const display = displayOf(tape, node);
    return display == .contents or display == .ruby_text or (display.isInlineBox() and lineHolderOf(tape, node) == .paragraph);
}

fn displayOf(tape: *const Tape, node: u32) style.Display {
    const found = std.sort.binarySearch(Tape.RareLayout, tape.rare_layouts.items, node, orderRareLayout) orelse return .flex;
    return tape.rare_layouts.items[found].display;
}

fn orderRareLayout(node: u32, record: Tape.RareLayout) std.math.Order {
    return std.math.order(node, record.node);
}

/// Whether an effect draws the element at `node` as one picture.
fn isGrouping(tape: *const Tape, node: u32) bool {
    const found = tape.decorOf(node) orelse return false;
    return tape.decors.items[found].effect.isContext();
}

/// The elements of `tape` whose `display` is `none` and that are inside no
/// other such element, by its last layout, which keeps the list only for a
/// tape with a rare layout record.
pub fn hiddenOf(tape: *const Tape) []const u32 {
    const scratch = tape.layout_scratch orelse return &.{};
    if (tape.rare_layouts.items.len == 0) return &.{};
    return scratch.block.hidden.items;
}

/// `paintPlanes` for a tape whose tables' elements paint substitutes, as
/// `paintTabled` is to `paintTape`.
noinline fn paintTabledPlanes(
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    index: u32,
    segments: []const u32,
) @TypeOf(system.*).Error!void {
    if (try paintPlanes(true, scene, gpa, system, frame, tape, index, segments)) try paintCoveringPlanes(scene, gpa, system, frame, tape, index, segments);
}

/// Moves clip `clip` of `tape`, which `paintPlanes` just opened in the view's
/// segment `index` for an element inside a plane and which cuts to `rect`, to
/// the view's plane segment. Out of line, as `closeHeldClip` is.
noinline fn holdClip(scene: *Scene, gpa: Allocator, tape: *const Tape, index: u32, clip: u32, rect: Rect) Allocator.Error!void {
    const spatial = &scene.spatial.items[index];
    const view = &scene.segments.items[index];
    const held = &scene.segments.items[spatial.segment];
    // The run that stays in the view's segment holds nothing and reaches
    // everywhere, so that a scroll, which moves it, damages all the view
    // shows: a transition moves the plane with no paint.
    const kept = &view.clips.items[view.clips.items.len - 1];
    // Only a run of the view's own takes its curve.
    view.records.shrinkRetainingCapacity(kept.first);
    const is_slot = tape.nodes.items(.kind)[tape.clips.items[clip].node] == .slot;
    const group = try plane_clip.open(scene, gpa, tape, held, spatial.segment, &tape.clips.items[clip], is_slot);
    spatial.clip_runs.items[clip] = @intCast(spatial.runs.items.len);
    try spatial.runs.append(gpa, .{
        .first = @intCast(held.records.items.len),
        .end = 0,
        .first_child = @intCast(held.children.items.len - @intFromBool(is_slot)),
        .end_child = 0,
        .end_run = 0,
        .kind = .clip,
        .index = clip,
        .rect = rect,
        .group = group,
    });
    kept.* = .{
        .first = kept.first,
        .end = kept.first,
        .first_child = @intCast(view.children.items.len),
        .end_child = @intCast(view.children.items.len),
        .end_clip = @intCast(view.clips.items.len),
        .origin = kept.origin,
        .rect = everywhere,
    };
}

/// Ends what clip `clip` of `tape`, which `holdClip` moved, holds.
noinline fn closeHeldClip(scene: *Scene, gpa: Allocator, tape: *const Tape, index: u32, clip: u32) Allocator.Error!void {
    const spatial = &scene.spatial.items[index];
    const held = &scene.segments.items[spatial.segment];
    const run = spatial.clip_runs.items[clip];
    const closed = &spatial.runs.items[run];
    closed.end = @intCast(held.records.items.len);
    closed.end_child = @intCast(held.children.items.len);
    closed.end_run = @intCast(spatial.runs.items.len);
    if (closed.group != plane_clip.none) try plane_clip.close(scene, gpa, tape, held, spatial.segment, run, closed.group);
}

/// The walk of `paint` for a tape with planes: `paintTape`'s walk of a tape
/// with decors, which writes what is inside a plane to the view's plane
/// segment. A copy of its own, so that the walk of a tape with no plane
/// pays nothing for planes: two more kinds of run in that walk's switch
/// cost an instruction for each element. Returns whether it ended at an element
/// that goes over what comes after it, which `paintCoveringPlanes` paints.
fn paintPlanes(
    comptime tabled: bool,
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    index: u32,
    segments: []const u32,
) @TypeOf(system.*).Error!bool {
    const spatial = &scene.spatial.items[index];
    const view = &scene.segments.items[index];
    const held = &scene.segments.items[spatial.segment];
    const nodes = tape.nodes.slice();
    const declared = tape.declaredTransforms();
    try view.records.ensureTotalCapacity(gpa, nodes.len + tape.decors.items.len);
    try held.records.ensureTotalCapacity(gpa, nodes.len + tape.decors.items.len);
    try view.clips.ensureTotalCapacity(gpa, tape.clips.items.len);
    for ([2]u32{ index, spatial.segment }) |segment| {
        if (segment < scene.effects.items.len) scene.effects.items[segment].groups.clearRetainingCapacity();
    }
    if (spatial.segment < scene.contours.items.len) scene.contours.items[spatial.segment].clearRetainingCapacity();
    for ([2]*Segment{ view, held }) |segment| {
        segment.records.clearRetainingCapacity();
        segment.children.clearRetainingCapacity();
        segment.clips.clearRetainingCapacity();
        segment.effect_looks.clearRetainingCapacity();
        segment.generation +%= 1;
    }

    var low: @Vector(2, f32) = @splat(std.math.inf(f32));
    var high: @Vector(2, f32) = @splat(-std.math.inf(f32));
    const kinds = nodes.items(.kind);
    const looks = nodes.items(.paint);
    const rects = nodes.items(.rect);
    const hidden = hiddenOf(tape);
    if (hidden.len != 0) forgetHidden(tape, hidden);
    // The walk names the elements in declaration order, so a cursor finds
    // each one's paragraph, as in `paintTape`.
    const has_paragraphs = tape.declaredParagraphs().len != 0;
    var paragraphs: InlineCursor = .{ .declared = tape.declaredParagraphs(), .ends = nodes.items(.end) };
    const tables = if (tabled) substitutesOf(tape).? else {};
    var runs: PlaneRuns = .{
        .targets = tape.targets.items,
        .decors = tape.decors.items,
        .clips = tape.clips.items,
        .transforms = declared,
        .hidden = hidden,
        .ends = nodes.items(.end),
        .len = nodes.len,
    };
    // A look's record inside a plane is in the plane segment, and a run
    // that opens or closes a plane leaves `inner_plane` as it finds it for
    // the element runs that name a record.
    while (runs.next(if (runs.inner_plane != Tape.Transform.none) held.records.items.len else view.records.items.len)) |run| {
        const is_held = runs.inner_plane != Tape.Transform.none and run.kind != .open_plane;
        const out = if (is_held or run.kind == .close_plane) held else view;
        const first = out.records.items.len;
        paint: switch (run.kind) {
            inline .elements, .look => |kind| for (looks[run.start..run.end], rects[run.start..run.end], run.start..) |*look, rect, n| {
                if (tabled) if (tables.substituteOf(@intCast(n))) |substitute| {
                    if (try paintSubstitute(gpa, out, tables, substitute, look.*, kind == .look, nodes.len - n + tape.decors.items.len)) |drawn| if (!is_held) {
                        low = @min(low, @Vector(2, f32){ drawn.x, drawn.y });
                        high = @max(high, @Vector(2, f32){ drawn.x + drawn.w, drawn.y + drawn.h });
                    };
                    continue;
                };
                // An inline box paints a quad for each line it is on, as
                // `paintOwn` paints one.
                if (has_paragraphs and kinds[n] == .box) if (paragraphs.find(n)) |around| if (tape.paragraphScratch().?.holderOf(tape, around, n)) |p| {
                    if (try paintInlineBox(scene, gpa, tape, out, p, n, kind == .look)) |drawn| if (!is_held) {
                        low = @min(low, @Vector(2, f32){ drawn.x, drawn.y });
                        high = @max(high, @Vector(2, f32){ drawn.x + drawn.w, drawn.y + drawn.h });
                    };
                    continue;
                };
                if (kind == .look or look.background.a != 0 or (look.border_color.a != 0 and hasBorder(look.border_widths))) {
                    try out.records.append(gpa, .quad(.{
                        .rect = rect,
                        .background = look.background,
                        .border_color = look.border_color,
                        .border_widths = look.border_widths,
                        .corner_radii = look.radius,
                    }));
                    if (!is_held) {
                        low = @min(low, @Vector(2, f32){ rect.x, rect.y });
                        high = @max(high, @Vector(2, f32){ rect.x + rect.w, rect.y + rect.h });
                    }
                }
                try paintContent(scene, gpa, system, frame, tape, &nodes, out, segments, n, runs.alpha, is_held, &low, &high);
            },
            .group => {
                var alpha = runs.alpha;
                if (try paintFade(scene, gpa, tape, index, out, if (is_held) spatial.segment else index, run.decor, run.has_look, &alpha)) {
                    @branchHint(.cold);
                    return true;
                }
                runs.alpha = alpha;
                continue :paint .decor;
            },
            .decor => {
                const decorated: Runs.Run = .{ .kind = .decor, .start = run.start, .end = run.end, .decor = run.decor, .has_look = run.has_look };
                const holder = if (is_held) spatial.segment else index;
                const substitute = if (!tabled or tape.decors.items[run.decor].isGroup()) null else tables.substituteOf(@intCast(run.start));
                const pieces = if (has_paragraphs and substitute == null) inline_fragments.iterate(tape, @intCast(run.start), scene.scale) else null;
                const drawn = if (substitute) |found|
                    try paintSubstituteDecor(scene, gpa, system, frame, tape, out, holder, run.start, found, tape.decors.items[run.decor], run.has_look, nodes.len - run.start + tape.decors.items.len)
                else if (pieces) |cut|
                    try paintPieces(scene, gpa, system, frame, tape, out, holder, false, segments, decorated, runs.alpha, cut)
                else
                    try paintDecorated(scene, gpa, system, frame, tape, out, holder, segments, decorated, runs.alpha);
                if (drawn) |rect| if (!is_held) {
                    low = @min(low, @Vector(2, f32){ rect.x, rect.y });
                    high = @max(high, @Vector(2, f32){ rect.x + rect.w, rect.y + rect.h });
                };
                if (is_held) forgetHeld(tape, @intCast(run.start));
            },
            .open => {
                const clip: u32 = @intCast(run.start);
                const rect = try openCurvedClip(scene, gpa, tape, view, index, clip);
                if (is_held) {
                    try holdClip(scene, gpa, tape, index, clip, rect);
                } else {
                    low = @min(low, @Vector(2, f32){ rect.x, rect.y });
                    high = @max(high, @Vector(2, f32){ rect.x + rect.w, rect.y + rect.h });
                }
            },
            .close => {
                const clip: u32 = @intCast(run.start);
                if (spatial.clip_runs.items[clip] != Plane.none) {
                    try closeHeldClip(scene, gpa, tape, index, clip);
                } else {
                    const closed = &view.clips.items[clip];
                    closed.end = @intCast(view.records.items.len);
                    closed.end_child = @intCast(view.children.items.len);
                    closed.end_clip = @intCast(view.clips.items.len);
                }
            },
            .ungroup => {
                const decor = &tape.decors.items[run.start];
                if (decor.hasOpened()) {
                    const rect = try closeGroup(scene, gpa, system, tape, out, if (is_held) spatial.segment else index, false, decor);
                    if (!is_held) {
                        low = @min(low, @Vector(2, f32){ rect.x, rect.y });
                        high = @max(high, @Vector(2, f32){ rect.x + rect.w, rect.y + rect.h });
                    }
                }
            },
            .hidden => for (run.start..run.end) |_| {
                const records_len: u32 = @intCast(view.records.items.len);
                const children_len: u32 = @intCast(view.children.items.len);
                view.clips.appendAssumeCapacity(.{ .first = records_len, .end = records_len, .first_child = children_len, .end_child = children_len, .end_clip = @intCast(view.clips.items.len + 1), .origin = .{}, .rect = .{} });
            },
            .open_plane => try openPlane(gpa, tape, view, held, spatial, &scene.animations, @intCast(run.start)),
            .close_plane => closePlane(tape, held, spatial, @intCast(run.start)),
        }
        if (runs.alpha != 1 and run.kind != .ungroup) {
            for (out.records.items[first..]) |*record| record.* = record.faded(runs.alpha);
        }
    }
    // A paragraph in the view's segment takes the order of its lines, as
    // `paintPositioned` gives it. One held in a plane keeps paint's order:
    // its runs forgot where their records are, and `orderLines` leaves a
    // paragraph whose runs' records it cannot find.
    if (tape.declaredParagraphs().len != 0) try orderParagraphLines(tape, view);
    // An element inside a plane has no record in the view's segment for a
    // look to rewrite, and the plane segment's record goes to `looks`.
    try forgetPlanes(gpa, tape, spatial);
    for (tape.targets.items) |target| {
        const rect = rects[target.node];
        low = @min(low, @Vector(2, f32){ rect.x, rect.y });
        high = @max(high, @Vector(2, f32){ rect.x + rect.w, rect.y + rect.h });
    }
    const is_empty = view.records.items.len == 0 and tape.targets.items.len == 0;
    spatial.flat_bounds = if (is_empty) .{} else .{ .x = low[0], .y = low[1], .w = high[0] - low[0], .h = high[1] - low[1] };
    view.bounds = spatial.flat_bounds;
    held.bounds = .{};
    return false;
}

/// What an element of kind `n` of `tape` holds past its quad: the child of
/// a slot, the glyphs of a text, or the record of an icon, written to `out`.
/// What it draws widens `low` and `high` unless it is held in a plane, and
/// an element held in a plane forgets where its records are, since they are
/// not in the view's segment.
inline fn paintContent(
    scene: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    nodes: *const std.MultiArrayList(Tape.Element).Slice,
    out: *Segment,
    segments: []const u32,
    n: usize,
    alpha: f32,
    is_held: bool,
    low: *@Vector(2, f32),
    high: *@Vector(2, f32),
) @TypeOf(system.*).Error!void {
    switch (nodes.items(.kind)[n]) {
        .box => {},
        .slot => try appendChild(gpa, nodes, out, segments, n, nodes.items(.rect)[n], alpha),
        .text => {
            const drawn = try paintLaidText(scene, gpa, system, frame, tape, out, @intCast(n));
            if (is_held) {
                if (tape.bullets != null) try paintHeldBullet(scene, gpa, system, tape, out, @intCast(n));
                forgetHeld(tape, @intCast(n));
            } else {
                low.* = @min(low.*, @Vector(2, f32){ drawn.x, drawn.y });
                high.* = @max(high.*, @Vector(2, f32){ drawn.x + drawn.w, drawn.y + drawn.h });
            }
        },
        .icon => if (try paintIcon(scene, gpa, system, tape, out, n)) |drawn| {
            if (is_held) {
                tape.icons.items[nodes.items(.payload)[n]].record |= Tape.Text.held_flag;
            } else {
                low.* = @min(low.*, @Vector(2, f32){ drawn.x, drawn.y });
                high.* = @max(high.*, @Vector(2, f32){ drawn.x + drawn.w, drawn.y + drawn.h });
            }
        },
    }
}

/// Marks where the records of the decorated element `n` are as a place in the
/// segment of a plane or of what the view hands, which `heldSegment` finds.
fn forgetHeld(tape: *Tape, n: u32) void {
    const nodes = tape.nodes.slice();
    switch (nodes.items(.kind)[n]) {
        .text => {
            const run = &tape.texts.items[nodes.items(.payload)[n]];
            run.first_record |= Tape.Text.held_flag;
            run.end_record |= Tape.Text.held_flag;
        },
        .icon => tape.icons.items[nodes.items(.payload)[n]].record |= Tape.Text.held_flag,
        .box, .slot => {},
    }
}

/// Forgets the records of the targets inside planes, which a look would
/// otherwise rewrite in the view's segment, and keeps where those with a
/// look are in the plane segment, in `spatial.looks`.
fn forgetPlanes(gpa: Allocator, tape: *Tape, spatial: *Spatial) Allocator.Error!void {
    const ends = tape.nodes.items(.end);
    const declared = tape.declaredTransforms();
    spatial.looks.clearRetainingCapacity();
    try spatial.looks.ensureTotalCapacity(gpa, tape.targets.items.len);
    var root: usize = 0;
    for (tape.targets.items, 0..) |*target, i| {
        while (root < declared.len and (declared[root].role != .root or ends[declared[root].node] <= target.node)) root += 1;
        if (root == declared.len) return;
        if (target.node < declared[root].node) continue;
        if (target.flags.hasAny(.looks) and target.record != Tape.Target.no_record) {
            spatial.looks.appendAssumeCapacity(.{ .target = @intCast(i), .record = target.record });
        }
        target.record = Tape.Target.no_record;
    }
}

/// Opens the run of the plane of 3D record `index` of `tape`, before paint
/// writes the plane's element, and adds the plane to `spatial`. A context's
/// root adds the context too, and its `context` record to the view's
/// segment, which the sort fills in. The plane's origin and perspective are
/// in the view's coordinates, from the rectangles layout gave the element
/// and the elements around it, and its transform is the one `animations`
/// says the element shows.
pub fn openPlane(gpa: Allocator, tape: *Tape, view: *Segment, held: *Segment, spatial: *Spatial, animations: *const animation.Table, index: u32) Allocator.Error!void {
    const declared = &tape.declaredTransforms()[index];
    const rect = animation.referenceBox(tape, declared);
    const plane: u32 = @intCast(spatial.planes.items.len);
    const outer = if (declared.outer == Tape.Transform.none) Plane.none else tape.declaredTransforms()[declared.outer].plane;
    var context: u32 = Plane.none;
    switch (declared.role) {
        .root => {
            context = @intCast(spatial.contexts.items.len);
            spatial.contexts.appendAssumeCapacity(.{ .root = plane, .record = @intCast(view.records.items.len) });
            try view.records.append(gpa, .context(context, .{}, 0));
        },
        .participant => {
            context = spatial.planes.items[outer].context;
            // The planes of a context drawn flat into a plane have none.
            if (context != Plane.none) spatial.contexts.items[context].is_lone = false;
        },
        .flattened => {
            spatial.may_reach_out = true;
            spatial.reaches_out = true;
        },
        .none => {},
    }
    declared.plane = plane;
    const transform = animation.shownOf(animations, tape, declared);
    spatial.planes.appendAssumeCapacity(.{
        .run = @intCast(spatial.runs.items.len),
        .outer = outer,
        .role = declared.role,
        .transform = transform,
        .is_moving = animation.isGliding(animations, tape, declared, transform),
        .origin = declared.origin.in(rect),
        .perspective = perspectiveOf(true, tape, index),
        .outline = .{},
        .context = context,
        .backface = declared.backface,
    });
    try spatial.runs.append(gpa, .{
        .first = @intCast(held.records.items.len),
        .end = 0,
        .first_child = @intCast(held.children.items.len),
        .end_child = 0,
        .end_run = 0,
        .kind = .plane,
        .index = plane,
        .rect = .{},
    });
}

/// Closes the run of the plane of 3D record `index` of `tape`, and measures
/// what the plane draws of its own.
pub fn closePlane(tape: *Tape, held: *const Segment, spatial: *Spatial, index: u32) void {
    const declared = &tape.declaredTransforms()[index];
    const plane = &spatial.planes.items[declared.plane];
    const run = &spatial.runs.items[plane.run];
    run.end = @intCast(held.records.items.len);
    run.end_child = @intCast(held.children.items.len);
    run.end_run = @intCast(spatial.runs.items.len);
    plane.outline = outlineOf(tape, held, spatial, declared.plane, declared.node);
}

/// The perspective that the plane of 3D record `index` is seen through, in
/// the view's coordinates: for a participant, that of each element from the
/// plane around it down to the plane's parent, and for any other plane, its
/// parent's, as css-transforms-2 accumulates the matrix of an element in a
/// context. Each is `perspective()` about the element's
/// `perspective_origin`, and a length under one pixel takes one, as CSS's
/// used value of `perspective` does.
pub fn perspectiveOf(comptime opens: bool, tape: *const Tape, index: u32) space.Mat4 {
    // Each caller has a copy of its own, which the compiler then inlines.
    _ = opens;
    const nodes = tape.nodes.slice();
    const parents = nodes.items(.parent);
    const rects = nodes.items(.rect);
    const declared = &tape.declaredTransforms()[index];
    var result: space.Mat4 = .identity;
    if (parents[declared.node] == declared.node) return result;
    const top = if (declared.role == .participant) tape.declaredTransforms()[declared.outer].node else parents[declared.node];
    var at = parents[declared.node];
    while (true) {
        if (tape.transformOf(at)) |found| {
            const holder = &tape.declaredTransforms()[found];
            if (holder.perspective) |distance| if (!isUntransformable(tape, at)) {
                result = space.Mat4.perspective(@max(distance, 1)).about(holder.perspective_origin.in(rects[at])).times(result);
            };
        }
        if (at == top or parents[at] == at) break;
        at = parents[at];
    }
    return result;
}

/// A rectangle that holds what plane `index` of `spatial`, whose element is
/// at `node` of `tape`, draws of its own, in the view's coordinates: its
/// records, and the slots whose views it holds, less those of each plane of
/// its context inside it, which draw in planes of their own. A plane drawn
/// flat inside it is measured where its element was laid out. Empty when
/// it draws nothing.
fn outlineOf(tape: *const Tape, held: *const Segment, spatial: *const Spatial, index: u32, node: u32) Rect {
    const planes = spatial.planes.items;
    const runs = spatial.runs.items;
    const run = runs[planes[index].run];
    var low: @Vector(2, f32) = @splat(std.math.inf(f32));
    var high: @Vector(2, f32) = @splat(-std.math.inf(f32));
    var record = run.first;
    var inner = index + 1;
    while (true) {
        var stop = run.end;
        var skipped: ?PlaneRun = null;
        while (inner < planes.len and planes[inner].run < run.end_run) {
            const plane = planes[inner];
            inner += 1;
            if (plane.outer == index and plane.role == .participant) {
                skipped = runs[plane.run];
                stop = skipped.?.first;
                break;
            }
        }
        for (held.records.items[record..stop]) |drawn| {
            const rect = drawnRect(drawn);
            low = @min(low, @Vector(2, f32){ rect.x, rect.y });
            high = @max(high, @Vector(2, f32){ rect.x + rect.w, rect.y + rect.h });
        }
        const participant = skipped orelse break;
        record = participant.end;
        while (inner < planes.len and planes[inner].run < participant.end_run) inner += 1;
    }
    const nodes = tape.nodes.slice();
    const kinds = nodes.items(.kind);
    const ends = nodes.items(.end);
    const rects = nodes.items(.rect);
    var n = node;
    while (n < ends[node]) {
        if (n != node) if (tape.transformOf(n)) |found| {
            const declared = &tape.declaredTransforms()[found];
            if (declared.role == .participant and declared.outer != Tape.Transform.none and tape.declaredTransforms()[declared.outer].plane == index) {
                n = ends[n];
                continue;
            }
        };
        if (kinds[n] == .slot) {
            const rect = rects[n];
            low = @min(low, @Vector(2, f32){ rect.x, rect.y });
            high = @max(high, @Vector(2, f32){ rect.x + rect.w, rect.y + rect.h });
        }
        n += 1;
    }
    if (!(high[0] > low[0] and high[1] > low[1])) return .{};
    return .{ .x = low[0], .y = low[1], .w = high[0] - low[0], .h = high[1] - low[1] };
}

/// Sorts every 3D context of the view whose segment is `index`: the matrix
/// of each plane, multiplied down from the root, each sorted plane's
/// outline carried to the screen, and the order of the planes back to front
/// with every split it needs. Each plane is placed from the view's origin,
/// and the order holds wherever the view is placed, since a move on the
/// screen moves every plane alike, so it is sorted again only when a paint
/// or `movePlane` changes a plane. Fills in each context's record, and the
/// view's bounds with what the contexts draw.
pub fn sortContexts(scene: *Scene, index: u32) Allocator.Error!void {
    const spatial = &scene.spatial.items[index];
    const gpa = spatial.gpa.?;
    const planes = spatial.planes.items;
    const s = scene.scale;
    spatial.pieces.clearRetainingCapacity();
    spatial.half_planes.clearRetainingCapacity();
    for (planes) |*plane| {
        const outer: ?*const Plane = if (plane.outer == Plane.none) null else &planes[plane.outer];
        // A perspective has an inverse, so the transform alone decides.
        plane.is_collapsed = (outer != null and outer.?.is_collapsed) or plane.transform.isSingular();
        plane.is_carried = plane.is_moving or (outer != null and outer.?.is_carried);
        plane.placed = if (plane.is_collapsed)
            .scaling(.{ .x = 0, .y = 0, .z = 0 })
        else if (outer) |around|
            around.placed.times(plane.step())
        else
            plane.step().scaled(s);
    }
    const view = &scene.segments.items[index];
    var bounds = spatial.flat_bounds;
    for (spatial.contexts.items, 0..) |*context, which| {
        context.first_piece = @intCast(spatial.pieces.items.len);
        const lone = if (context.is_lone) try placeLone(spatial, gpa, context.root) else null;
        const low, const high = lone orelse try sortContext(spatial, gpa, @intCast(which));
        context.end_piece = @intCast(spatial.pieces.items.len);
        context.stamp +%= 1;
        // The corners are in device pixels, and an edge is smoothed over
        // one more on each side.
        context.box = if (high[0] >= low[0] and high[1] >= low[1])
            .{ .x = low[0] / s - 1, .y = low[1] / s - 1, .w = (high[0] - low[0]) / s + 2, .h = (high[1] - low[1]) / s + 2 }
        else
            .{};
        if (spatial.reaches_out) context.box = withInner(scene, index, @intCast(which), context.box, s);
        view.records.items[context.record] = .context(@intCast(which), context.box, context.stamp);
        if (context.box.w > 0) bounds = if (bounds.w > 0 or bounds.h > 0) hull(bounds, context.box) else context.box;
    }
    if (index < scene.effects.items.len and spatial.contexts.items.len != 0) {
        if (growGroups(scene, index)) |grown| bounds = hull(bounds, grown);
    }
    view.bounds = bounds;
    spatial.is_sorted = true;
}

/// The top left and the bottom right corner of a rectangle.
const Corners = [2]@Vector(2, f32);

const no_corners: Corners = .{ @splat(std.math.inf(f32)), @splat(-std.math.inf(f32)) };

/// Appends the piece of a context whose only plane is `root`, which needs no
/// sort. Returns what holds the plane on the screen, or null when the viewer may
/// see a part of it only or its edge, which `sortContext` finds.
fn placeLone(spatial: *Spatial, gpa: Allocator, root: u32) Allocator.Error!?Corners {
    const plane = &spatial.planes.items[root];
    const outline = plane.sortedOutline() orelse return no_corners;
    const placed = &plane.placed;
    // Two corners at a time, the upper ones and the lower ones.
    const V4 = @Vector(4, f32);
    const right = outline.x + outline.w;
    const xs: V4 = .{ outline.x, outline.x, right, right };
    const top: V4 = @splat(outline.y);
    const bottom: V4 = @splat(outline.y + outline.h);
    const across: V4 = .{ placed.r0.x, placed.r1.x, placed.r0.x, placed.r1.x };
    const down: V4 = .{ placed.r0.y, placed.r1.y, placed.r0.y, placed.r1.y };
    const moved: V4 = .{ placed.r0.w, placed.r1.w, placed.r0.w, placed.r1.w };
    const last_across: V4 = @splat(placed.r3.x);
    const last_down: V4 = @splat(placed.r3.y);
    const last_moved: V4 = @splat(placed.r3.w);
    const upper_w = @mulAdd(V4, last_across, xs, last_down * top) + last_moved;
    const lower_w = @mulAdd(V4, last_across, xs, last_down * bottom) + last_moved;
    const near: V4 = @splat(space.Bsp.near_w);
    if (!@reduce(.And, upper_w > near) or !@reduce(.And, lower_w > near)) return null;
    const upper = (@mulAdd(V4, across, xs, down * top) + moved) / upper_w;
    const lower = (@mulAdd(V4, across, xs, down * bottom) + moved) / lower_w;
    // The two diagonals of a plane seen edge on lie along each other.
    const diagonals = @shuffle(f32, lower, undefined, @Vector(4, i32){ 2, 3, 0, 1 }) - upper;
    if (diagonals[0] * diagonals[3] == diagonals[1] * diagonals[2]) return null;
    try spatial.pieces.append(gpa, .{ .plane = root, .first_half_plane = @intCast(spatial.half_planes.items.len), .half_plane_len = 0 });
    const low: [2]@Vector(2, f32) = @bitCast(@select(f32, upper < lower, upper, lower));
    const high: [2]@Vector(2, f32) = @bitCast(@select(f32, upper > lower, upper, lower));
    return .{ @select(f32, low[0] < low[1], low[0], low[1]), @select(f32, high[0] > high[1], high[0], high[1]) };
}

/// Appends the pieces of context `which` back to front, with every split they
/// need, and returns what holds them on the screen.
fn sortContext(spatial: *Spatial, gpa: Allocator, which: u32) Allocator.Error!Corners {
    const order = &spatial.order;
    order.clearRetainingCapacity();
    for (spatial.planes.items, 0..) |*plane, p| {
        if (plane.context != which) continue;
        const outline = plane.sortedOutline() orelse continue;
        _ = try order.addPlane(gpa, plane.placed, outline, @intCast(p));
    }
    try order.sort(gpa);
    var low, var high = no_corners;
    try spatial.pieces.ensureUnusedCapacity(gpa, order.pieces.len);
    for (order.pieces) |piece| {
        const polygon = order.polygonOf(piece);
        const halves = order.halfPlanesOf(piece);
        spatial.pieces.appendAssumeCapacity(.{
            .plane = polygon.paint,
            .first_half_plane = @intCast(spatial.half_planes.items.len),
            .half_plane_len = @intCast(halves.len),
        });
        // Most planes cross no other.
        if (halves.len != 0) try spatial.half_planes.appendSlice(gpa, halves);
        for (order.bsp.cornersOf(polygon)) |corner| {
            const at: @Vector(2, f32) = .{ corner.x, corner.y };
            low = @select(f32, at < low, at, low);
            high = @select(f32, at > high, at, high);
        }
    }
    return .{ low, high };
}

/// `box`, which holds the outlines of the planes that context `which` of
/// segment `index` sorts, grown to hold what the planes drawn flat inside
/// those draw, each where its transform puts it, and what the views in its
/// planes draw past the outlines, wherever the runs of sticky elements move
/// it.
noinline fn withInner(scene: *const Scene, index: u32, which: u32, box: Rect, scale: f32) Rect {
    const spatial = &scene.spatial.items[index];
    const planes = spatial.planes.items;
    var result = box;
    for (planes) |*plane| {
        const flat: Rect = if (plane.context == Plane.none) plane.outline else .{};
        if (plane.is_collapsed or (flat.w <= 0 and plane.mounted.w <= 0)) continue;
        var sorted = plane;
        while (sorted.context == Plane.none) sorted = &planes[sorted.outer];
        if (sorted.context != which or sorted.isHidden()) continue;
        const map: PlaneGroups.Map = .init(plane.placed, scale);
        for ([_]Rect{ flat, plane.mounted }) |inner| {
            if (!(inner.w > 0 and inner.h > 0)) continue;
            const reach = map.bounds(inner);
            const drawn: Rect = .{ .x = reach.x - 1, .y = reach.y - 1, .w = reach.w + 2, .h = reach.h + 2 };
            result = if (result.w > 0 and result.h > 0) hull(result, drawn) else drawn;
        }
    }
    if (!(result.w > 0)) return result;
    const view = &scene.segments.items[index];
    const record = spatial.contexts.items[which].record;
    for (view.stacking.stickyRuns()) |*stuck| {
        const run = view.clips.items[stuck.run];
        if (record >= run.first and record < run.end) result = grownBy(result, stuck.reach);
    }
    return result;
}

/// Gives the open record of each effect group of the view whose segment is
/// `index` a rectangle that holds the 3D contexts inside the group too,
/// with what its filter draws around them. Returns one that holds every
/// group, or null when the view has none.
pub fn growGroups(scene: *Scene, index: u32) ?Rect {
    const groups = scene.effects.items[index].groups.items;
    if (groups.len == 0) return null;
    const records = scene.segments.items[index].records.items;
    const max_depth = 32;
    var open: [max_depth]u32 = undefined;
    var depth: usize = 0;
    var all: ?Rect = null;
    for (records, 0..) |*record, n| {
        if (record.contextIndex() != null) {
            var box = record.rect;
            if (!(box.w > 0)) continue;
            var i = @min(depth, max_depth);
            while (i > 0) {
                i -= 1;
                const opened = &records[open[i]];
                const group = &groups[opened.groupOf().?.index];
                if (group.isBounded()) break;
                const reach = style.Filter.reachOf(group.filter, scene.filters);
                box = .{ .x = box.x - reach, .y = box.y - reach, .w = box.w + 2 * reach, .h = box.h + 2 * reach };
                opened.rect = hull(opened.rect, box);
                all = if (all) |rect| hull(rect, opened.rect) else opened.rect;
            }
            continue;
        }
        const mark = record.groupOf() orelse continue;
        switch (mark.part) {
            .open => {
                if (groups[mark.index].bounds) |bounds| record.rect = bounds;
                all = if (all) |rect| hull(rect, record.rect) else record.rect;
                if (depth < max_depth) open[depth] = @intCast(n);
                depth += 1;
            },
            .mask => {},
            .close => depth -|= 1,
        }
    }
    return all;
}

/// Gives plane `plane` of the view whose segment is `index` the transform
/// `transform`, about the origin its element declared, as an animation of
/// `transform` does, and sorts the view's contexts again. No body runs,
/// nothing is laid out or painted, and no record that draws changes, so a
/// renderer uploads nothing. With damage, the part of the window that each
/// context of the view covered before and covers now is damaged.
pub fn movePlane(scene: *Scene, index: u32, plane: u32, transform: space.Mat4) Allocator.Error!void {
    if (setPlane(scene, index, plane, transform, false)) try sortPlanes(scene, index);
}

/// Gives plane `plane` of the view whose segment is `index` the transform
/// `transform`, as `movePlane` does, and sorts nothing, so that a caller
/// that moves several planes of one view sorts it once, with `sortPlanes`.
/// `is_moving` says whether a motion is under way, during which the letters
/// go exactly with their plane. Returns false when the view has no such plane,
/// which a paint that failed may have left out.
pub fn setPlane(scene: *Scene, index: u32, plane: u32, transform: space.Mat4, is_moving: bool) bool {
    if (index >= scene.spatial.items.len) return false;
    const spatial = &scene.spatial.items[index];
    if (plane >= spatial.planes.items.len) return setFragments(spatial, plane, transform, is_moving);
    const held = &spatial.planes.items[plane];
    held.is_moving = is_moving;
    held.transform = transform;
    return true;
}

/// Gives each plane of the view whose segment is `index` the origin and the
/// perspective that `tape` declares now, as `openPlane` does, and sorts
/// nothing. A broken element, of which each fragment has its own, keeps those
/// it was painted with. Out of line, as few motions move an origin.
pub noinline fn setOrigins(scene: *Scene, index: u32, tape: *const Tape) void {
    if (index >= scene.spatial.items.len) return;
    const spatial = &scene.spatial.items[index];
    const planes = spatial.planes.items;
    for (tape.declaredTransforms(), 0..) |*declared, i| {
        if (declared.plane >= planes.len) continue;
        planes[declared.plane].origin = declared.origin.in(animation.referenceBox(tape, declared));
        planes[declared.plane].perspective = perspectiveOf(false, tape, @intCast(i));
        scrolled_perspective.renew(spatial, declared.plane);
    }
}

/// `setPlane` for an element that is broken, which has a plane for each of
/// its fragments.
noinline fn setFragments(spatial: *Spatial, plane: u32, transform: space.Mat4, is_moving: bool) bool {
    @branchHint(.cold);
    const planes = spatial.planes.items;
    var fragments = PlaneFragment.of(spatial.fragments.items, plane);
    while (fragments.next()) |at| {
        if (at >= planes.len) return false;
        planes[at].transform = transform;
        planes[at].is_moving = is_moving;
    }
    return plane != Plane.none;
}

/// Sorts the contexts of the view whose segment is `index` again, after
/// `setPlane` moved its planes. With damage, the part of the window that
/// each context covered before and covers now is damaged.
pub fn sortPlanes(scene: *Scene, index: u32) Allocator.Error!void {
    if (index >= scene.spatial.items.len or scene.spatial.items[index].gpa == null) return;
    if (scene.has_damage) damageContexts(scene, index);
    try sortContexts(scene, index);
    if (scene.has_damage) damageContexts(scene, index);
}

/// Lets go of the planes and the contexts of the view whose segment is
/// `index`, and empties its plane segment, each list keeping its capacity
/// for the next view of its row that paints a plane. A renderer draws each
/// context in place of the record it names, so one left behind would take
/// the place of a record of the view that paints in the segment now. For a
/// view that paints no plane any more, and for one that is gone, before its
/// records go.
pub fn dropSpatial(scene: *Scene, index: u32) void {
    if (index >= scene.spatial.items.len) return;
    const spatial = &scene.spatial.items[index];
    if (spatial.planes.items.len == 0 and spatial.contexts.items.len == 0) return;
    // What its contexts showed goes, as in `paintSpatial`.
    if (scene.has_damage) damageContexts(scene, index);
    spatial.planes.clearRetainingCapacity();
    spatial.runs.clearRetainingCapacity();
    spatial.contexts.clearRetainingCapacity();
    spatial.pieces.clearRetainingCapacity();
    spatial.half_planes.clearRetainingCapacity();
    spatial.clip_runs.clearRetainingCapacity();
    spatial.looks.clearRetainingCapacity();
    spatial.order.clearRetainingCapacity();
    spatial.flat_bounds = .{};
    spatial.is_covering = false;
    // `sortPlanes` passes over a view with no allocator, until it paints a
    // plane again.
    spatial.gpa = null;
    const held = &scene.segments.items[spatial.segment];
    held.clearRetainingCapacity();
    held.bounds = .{};
}

/// Adds to the damage where each context of the view whose segment is
/// `index` shows, as `compose` last placed the view.
pub fn damageContexts(scene: *Scene, index: u32) void {
    if (index >= scene.drawn.items.len) return;
    for (scene.spatial.items[index].contexts.items) |context| {
        const records = scene.segments.items[index].records.items;
        if (context.record >= records.len) continue;
        scene.damageRect(placeRecord(scene, index, context.record, context.box));
    }
}

/// The runs of a tape that declares planes, as `Runs` walks a tape with
/// decors, and also where each plane's element starts and where its
/// descendants end. At one place a clip opens first, since its element came
/// before and lies inside whatever ends there. Then what ends there ends,
/// the innermost first. A plane opens last, since its element comes next
/// and lies inside nothing that ends there.
const PlaneRuns = struct {
    targets: []Tape.Target,
    decors: []Tape.Decor,
    clips: []const Tape.Clip,
    /// The 3D records, which `placePlanes` gave their roles.
    transforms: []const Tape.Transform,
    /// The elements whose `display` is `none` that the walk has not passed
    /// over yet, each with everything inside it.
    hidden: []const u32 = &.{},
    ends: []const u32,
    len: usize,
    start: usize = 0,
    next_clip: u32 = 0,
    innermost: u32 = Tape.Clip.none,
    next_decor: u32 = 0,
    group: u32 = Tape.Decor.none,
    alpha: f32 = 1,
    /// The next 3D record to reach.
    next_plane: u32 = 0,
    /// The record of the innermost open plane, or `Tape.Transform.none`.
    inner_plane: u32 = Tape.Transform.none,

    const Run = struct {
        kind: Kind,
        /// For elements, the first of them and one past the last. For a
        /// clip, `start` is its index, and for a plane, its 3D record's.
        start: usize,
        end: usize,
        decor: u32 = 0,
        has_look: bool = false,
    };

    const Kind = enum { elements, look, decor, group, open, close, ungroup, open_plane, close_plane, hidden };

    /// Passes over the element whose `display` is `none` where the walk
    /// stands, with everything inside it: its clip, its decors, its targets and
    /// its 3D records, which `placePlanes` gave no plane. The run it returns
    /// names the clips it passed over, each of which keeps an empty run in
    /// the view's segment, so that a run's index is still its clip's.
    fn skipHidden(runs: *PlaneRuns) void {
        const stop = runs.ends[runs.hidden[0]];
        runs.hidden = runs.hidden[1..];
        while (runs.next_clip < runs.clips.len and runs.clips[runs.next_clip].node < stop) runs.next_clip += 1;
        while (runs.next_plane < runs.transforms.len and runs.transforms[runs.next_plane].node < stop) runs.next_plane += 1;
        while (runs.next_decor < runs.decors.len and runs.decors[runs.next_decor].node < stop) runs.next_decor += 1;
        while (runs.targets.len != 0 and runs.targets[0].node < stop) runs.targets = runs.targets[1..];
        runs.start = stop;
    }

    /// Whether the innermost clip or plane that is open is inside the
    /// innermost group, which one is.
    inline fn isGroupHolding(runs: *const PlaneRuns) bool {
        const group = runs.decors[runs.group].node;
        if (runs.innermost != Tape.Clip.none and runs.clips[runs.innermost].node >= group) return true;
        return runs.inner_plane != Tape.Transform.none and runs.transforms[runs.inner_plane].node > group;
    }

    inline fn next(runs: *PlaneRuns, record: usize) ?Run {
        const start = runs.start;
        const none = Tape.Transform.none;
        const unbounded = std.math.maxInt(usize);
        while (runs.next_plane < runs.transforms.len and runs.transforms[runs.next_plane].role == .none) runs.next_plane += 1;
        const clip_end = if (runs.innermost == Tape.Clip.none) runs.len else runs.ends[runs.clips[runs.innermost].node];
        const plane_end = if (runs.inner_plane == none) runs.len else runs.ends[runs.transforms[runs.inner_plane].node];
        const end = @min(clip_end, plane_end);
        const clip_open: usize = if (runs.next_clip < runs.clips.len) runs.clips[runs.next_clip].node + 1 else unbounded;
        const plane_open: usize = if (runs.next_plane < runs.transforms.len) runs.transforms[runs.next_plane].node else unbounded;
        const group_end: usize = if (runs.group != Tape.Decor.none) runs.ends[runs.decors[runs.group].node] else unbounded;
        if (clip_open == start) {
            const clip = runs.next_clip;
            runs.next_clip += 1;
            runs.innermost = clip;
            return .{ .kind = .open, .start = clip, .end = clip };
        }
        // A clip or a plane inside the group that ends with it ends first.
        if (group_end == start and !runs.isGroupHolding()) {
            const group = runs.group;
            runs.group = runs.decors[group].parent;
            runs.alpha = if (runs.group == Tape.Decor.none) 1 else runs.decors[runs.group].alpha;
            return .{ .kind = .ungroup, .start = group, .end = group };
        }
        if (end == start and (runs.innermost != Tape.Clip.none or runs.inner_plane != none)) {
            // Of a plane and a clip that end together, the one that opened
            // later is inside the other, and a plane that opens where a clip
            // does is the first child of the clip's element.
            const is_plane = runs.inner_plane != none and plane_end == start and
                (runs.innermost == Tape.Clip.none or clip_end != start or
                    runs.transforms[runs.inner_plane].node >= runs.clips[runs.innermost].node + 1);
            if (is_plane) {
                const plane = runs.inner_plane;
                runs.inner_plane = runs.transforms[plane].outer;
                return .{ .kind = .close_plane, .start = plane, .end = plane };
            }
            const clip = runs.innermost;
            runs.innermost = runs.clips[clip].parent;
            return .{ .kind = .close, .start = clip, .end = clip };
        }
        if (runs.hidden.len != 0 and runs.hidden[0] == start) {
            const first_clip = runs.next_clip;
            // A copy, so that the walk's own is in no other function's hands and
            // LLVM keeps it out of memory.
            var passed = runs.*;
            passed.skipHidden();
            runs.* = passed;
            return .{ .kind = .hidden, .start = first_clip, .end = runs.next_clip };
        }
        if (plane_open == start) {
            const plane = runs.next_plane;
            runs.next_plane += 1;
            runs.inner_plane = plane;
            return .{ .kind = .open_plane, .start = plane, .end = plane };
        }
        if (start == runs.len) return null;
        const hidden_open: usize = if (runs.hidden.len != 0) runs.hidden[0] else unbounded;
        const stop = @min(@min(@min(end, group_end), @min(clip_open, plane_open)), hidden_open);
        // From here as `Runs.next` walks a tape with decors.
        while (true) {
            const target_node: usize = if (runs.targets.len != 0) runs.targets[0].node else runs.len;
            const decor_node: usize = if (runs.next_decor < runs.decors.len) runs.decors[runs.next_decor].node else runs.len;
            const node = @min(target_node, decor_node);
            if (node > start) {
                runs.start = @min(node, stop);
                return .{ .kind = .elements, .start = start, .end = runs.start };
            }
            var looked: ?*Tape.Target = null;
            if (target_node == start) {
                const target = &runs.targets[0];
                runs.targets = runs.targets[1..];
                if (target.flags.hasAny(.looks)) looked = target;
            }
            var run: Run = .{ .kind = .look, .start = start, .end = start + 1 };
            if (decor_node == start) {
                const decor_index = runs.next_decor;
                runs.next_decor += 1;
                const decor = &runs.decors[decor_index];
                // A group ends where its descendants end, as an opacity
                // does.
                const is_group = decor.opacity != 1 or decor.isGroup();
                if (is_group) {
                    decor.parent = runs.group;
                    runs.group = decor_index;
                    runs.alpha *= std.math.clamp(decor.opacity, 0, 1);
                    decor.alpha = runs.alpha;
                    decor.opened = Tape.Decor.apart;
                }
                run = .{ .kind = if (is_group) .group else .decor, .start = start, .end = start + 1, .decor = decor_index, .has_look = looked != null };
            } else if (looked == null) continue;
            if (looked) |target| {
                target.record = @intCast(record);
                target.alpha = runs.alpha;
            }
            runs.start = start + 1;
            return run;
        }
    }
};

/// Hands the renderer's `visitor` the runs of records that 3D context
/// `context` of the view whose segment is `index` draws, back to front,
/// when `compose` placed the view's context record at `offset`: for each
/// piece of each sorted plane, the plane's records and what it holds, each
/// clip inside cutting by four more half-planes, each mounted view drawing
/// through its origin, and each plane that its context does not sort drawn
/// flat into the plane around it, in paint order. `visitor.drawItem` takes
/// a `PlaneItem`, whose half-planes stay good until it returns.
/// `half_planes` is the renderer's, kept for its capacity, so that a steady
/// frame allocates nothing.
///
/// A scroll inside a plane shows as soon as the view is drawn again, since
/// this reads each clip's origin as it is now. A view mounted inside a
/// plane draws its own records and those of the views it mounts, and none
/// of its own 3D contexts.
pub fn emitContext(
    scene: *const Scene,
    gpa: Allocator,
    half_planes: *std.ArrayList(space.HalfPlane),
    index: u32,
    context: u32,
    offset: Point,
    visitor: anytype,
) Allocator.Error!void {
    if (index == scene.inserted.plane_groups.segment) return PlaneGroups.emitPart(scene, gpa, half_planes, context, offset, visitor);
    return emitPlanes(scene, gpa, half_planes, index, context, offset, visitor);
}

/// `emitContext` for a context of a view, with the marks of the effect
/// groups in its planes among the records it hands out.
pub fn emitPlanes(
    scene: *const Scene,
    gpa: Allocator,
    half_planes: *std.ArrayList(space.HalfPlane),
    index: u32,
    context: u32,
    offset: Point,
    visitor: anytype,
) Allocator.Error!void {
    if (!scene.extras.highlight) return emitUncut(scene, gpa, half_planes, index, context, offset, visitor);
    var cutter = scene.inserted.highlight.?.cutter(visitor);
    return emitUncut(scene, gpa, half_planes, index, context, offset, &cutter);
}

/// `emitPlanes` without what shows a selection among the records.
fn emitUncut(
    scene: *const Scene,
    gpa: Allocator,
    half_planes: *std.ArrayList(space.HalfPlane),
    index: u32,
    context: u32,
    offset: Point,
    visitor: anytype,
) Allocator.Error!void {
    const spatial = &scene.spatial.items[index];
    if (context >= spatial.contexts.items.len) return;
    const which = spatial.contexts.items[context];
    const s = scene.scale;
    const shift: space.Mat4 = .translation(.{ .x = offset.x * s, .y = offset.y * s, .z = 0 });
    var emitter: Emitter(@TypeOf(visitor)) = .{ .scene = scene, .gpa = gpa, .half_planes = half_planes, .index = index, .visitor = visitor };
    for (spatial.pieces.items[which.first_piece..which.end_piece]) |piece| {
        half_planes.clearRetainingCapacity();
        try half_planes.appendSlice(gpa, spatial.half_planes.items[piece.first_half_plane..][0..piece.half_plane_len]);
        const plane = spatial.planes.items[piece.plane];
        var frame: Frame = .{
            .matrix = shift.times(plane.placed),
            .first_half = 0,
            .end_half = @intCast(half_planes.items.len),
            .is_moving = plane.is_carried,
        };
        try emitter.plane(&frame, plane.run, .sorted);
    }
}

/// Where the records of a run go in a piece of a plane: through which
/// matrix, inside which half-planes, and faded by how much.
const Frame = struct {
    /// Takes a point of the records, with z = 0, to device pixels once
    /// divided by its w.
    matrix: space.Mat4,
    /// The half-planes in the records' coordinates, from `first_half` up to
    /// `end_half` in the emitter's list.
    first_half: u32,
    end_half: u32,
    opacity: f32 = 1,
    /// Whether a motion of the plane, or of one around it, is under way.
    is_moving: bool,
    /// For the planes of a context drawn flat in paint order: the matrix of
    /// the plane they are drawn into, its half-planes in its own
    /// coordinates, and the map from the records' coordinates into that
    /// plane before the flattening.
    projection: ?Projection = null,

    const Projection = struct {
        matrix: space.Mat4,
        first_half: u32,
        end_half: u32,
        map: space.Mat4,
    };
};

/// What to add to the place of a letter that `matrix` draws at `scale`, so that
/// a matrix which only moves it leaves it on whole device pixels, a half going
/// right and down. Zero for any other matrix, which leaves no letter on them.
fn letterShift(matrix: space.Mat4, scale: f32) Point {
    const moved = PlaneGroups.Map.init(matrix, scale).shift() orelse return .{};
    // The sum of the moves is rounded, so what should be a half may be under it.
    const half = 0.5 + 1.0 / 256.0;
    return .{ .x = @floor(moved.x * scale + half) / scale - moved.x, .y = @floor(moved.y * scale + half) / scale - moved.y };
}

/// Whether the walk of a piece's own records passes over the planes of its
/// context inside it, which draw in pieces of their own, or draws every
/// plane inside it in paint order.
const Mode = enum { sorted, paint_order };

/// The state of one `emitContext`.
fn Emitter(comptime Visitor: type) type {
    return struct {
        scene: *const Scene,
        gpa: Allocator,
        half_planes: *std.ArrayList(space.HalfPlane),
        /// The view whose context is drawn.
        index: u32,
        visitor: Visitor,

        const Self = @This();

        /// The records and what they hold of plane run `at` of the view, in
        /// paint order.
        fn plane(self: *Self, frame: *Frame, at: u32, mode: Mode) Allocator.Error!void {
            const spatial = &self.scene.spatial.items[self.index];
            const held = &self.scene.segments.items[spatial.segment];
            const runs = spatial.runs.items;
            const run = runs[at];
            // The curve that cuts a run is no record a renderer draws.
            var first = run.first + @intFromBool(run.kind == .curve);
            var child_at = run.first_child;
            var next = at + 1;
            while (true) {
                const children_end = if (next < run.end_run) runs[next].first_child else run.end_child;
                while (child_at < children_end) : (child_at += 1) try self.child(frame, &first, held.children.items[child_at], spatial.segment);
                if (next == run.end_run) break;
                const inner = runs[next];
                if (inner.first > first) try self.item(frame, spatial.segment, first, inner.first - first);
                switch (inner.kind) {
                    .clip, .sticky => {
                        const origin = self.scene.segments.items[self.index].clips.items[inner.index].origin;
                        var shifted = try self.moved(frame, origin, if (inner.kind == .clip) inner.rect else null);
                        // A participant's own perspective holds the offsets
                        // of the sticky elements between it and its context.
                        if (inner.kind == .sticky) shifted.projection = frame.projection;
                        try self.plane(&shifted, next, .paint_order);
                    },
                    .curve => {
                        var cut = try self.moved(frame, .{}, if (std.meta.eql(inner.rect, everywhere)) null else inner.rect);
                        self.openCut(frame, spatial.segment, inner.first);
                        try self.plane(&cut, next, .paint_order);
                        self.closeCut();
                    },
                    .plane => {
                        const held_plane = spatial.planes.items[inner.index];
                        if (!held_plane.is_collapsed) switch (held_plane.role) {
                            .participant => if (mode == .paint_order) if (frame.projection) |projection| {
                                const map = projection.map.times(held_plane.matrix());
                                // `map` is its accumulated matrix, from the
                                // root of its flattened context down, and a
                                // plane that hides its back is not drawn
                                // while it shows it.
                                if (held_plane.backface != .hidden or !map.showsBack()) {
                                    var flattened: Frame = .{
                                        .matrix = projection.matrix.times(map.flattened()),
                                        .first_half = 0,
                                        .end_half = 0,
                                        .opacity = frame.opacity,
                                        .is_moving = frame.is_moving or held_plane.is_moving,
                                        .projection = .{ .matrix = projection.matrix, .first_half = projection.first_half, .end_half = projection.end_half, .map = map },
                                    };
                                    flattened.first_half, flattened.end_half = try self.through(projection.first_half, projection.end_half, .of(map));
                                    try self.plane(&flattened, next, .paint_order);
                                }
                            },
                            .root, .flattened => try self.onto(frame, held_plane),
                            .none => {},
                        };
                    },
                }
                first = inner.end;
                child_at = inner.end_child;
                next = inner.end_run;
            }
            if (run.end > first) try self.item(frame, spatial.segment, first, run.end - first);
        }

        /// The view of child `inner` of segment `segment`, after the records
        /// of `segment` before it, which start at `first`.
        fn child(self: *Self, frame: *Frame, first: *u32, inner: Segment.Child, segment: u32) Allocator.Error!void {
            if (inner.before > first.*) {
                try self.viewed(frame, segment, first.*, inner.before);
                first.* = inner.before;
            }
            var shifted = try self.moved(frame, inner.origin, null);
            shifted.opacity = frame.opacity * inner.opacity;
            const mounted = &self.scene.segments.items[inner.segment];
            try self.flat(&shifted, inner.segment, .{
                .first = 0,
                .end = @intCast(mounted.records.items.len),
                .first_child = 0,
                .end_child = @intCast(mounted.children.items.len),
                .first_clip = 0,
                .end_clip = @intCast(mounted.clips.items.len),
            });
        }

        /// Span `span` of segment `at`, a view mounted inside a plane, in
        /// paint order, as `composeSpan` walks it flat.
        fn flat(self: *Self, frame: *Frame, at: u32, span: Span) Allocator.Error!void {
            const segment = &self.scene.segments.items[at];
            var first = span.first;
            var child_at = span.first_child;
            var next = span.first_clip;
            while (true) {
                const children_end = if (next < span.end_clip) segment.clips.items[next].first_child else span.end_child;
                while (child_at < children_end) : (child_at += 1) try self.child(frame, &first, segment.children.items[child_at], at);
                if (next == span.end_clip) break;
                const run = segment.clips.items[next];
                if (run.first > first) try self.viewed(frame, at, first, run.first);
                var shifted = try self.moved(frame, run.origin, run.rect);
                const is_cut = hasCurve(segment, next) and segment.records.items[run.first].isContour();
                if (is_cut) self.openCut(frame, at, run.first);
                defer if (is_cut) self.closeCut();
                try self.flat(&shifted, at, .{
                    .first = run.first + @intFromBool(is_cut),
                    .end = run.end,
                    .first_child = run.first_child,
                    .end_child = run.end_child,
                    .first_clip = next + 1,
                    .end_clip = run.end_clip,
                });
                first = run.end;
                child_at = run.end_child;
                next = run.end_clip;
            }
            if (span.end > first) try self.viewed(frame, at, first, span.end);
        }

        /// The records of segment `at`, a view mounted inside a plane, from
        /// `first` up to `end`, with each of the view's 3D contexts drawn flat
        /// where its record stands.
        fn viewed(self: *Self, frame: *Frame, at: u32, first: u32, end: u32) Allocator.Error!void {
            var from = first;
            const spatials = self.scene.spatial.items;
            if (at < spatials.len) for (spatials[at].contexts.items) |context| {
                if (context.record < from or context.record >= end) continue;
                if (context.record > from) try self.item(frame, at, from, context.record - from);
                from = context.record + 1;
                var inner: Self = .{ .scene = self.scene, .gpa = self.gpa, .half_planes = self.half_planes, .index = at, .visitor = self.visitor };
                try inner.onto(frame, spatials[at].planes.items[context.root]);
            };
            if (end > from) try self.item(frame, at, from, end - from);
        }

        /// Plane `held` of the view and what is inside it, drawn flat into the
        /// plane of `frame` in paint order.
        fn onto(self: *Self, frame: *Frame, held: Plane) Allocator.Error!void {
            const own = held.matrix();
            // A plane in no context of its parent's is judged by its own
            // matrix.
            if (held.is_collapsed or (held.backface == .hidden and own.showsBack())) return;
            var flattened: Frame = .{
                .matrix = frame.matrix.times(own.flattened()),
                .first_half = 0,
                .end_half = 0,
                .opacity = frame.opacity,
                .is_moving = frame.is_moving or held.is_moving,
                .projection = .{ .matrix = frame.matrix, .first_half = frame.first_half, .end_half = frame.end_half, .map = own },
            };
            flattened.first_half, flattened.end_half = try self.through(frame.first_half, frame.end_half, .of(own));
            try self.plane(&flattened, held.run, .paint_order);
        }

        /// Tells the visitor, where it asks, that the edge of curve record
        /// `record` of segment `segment`, in the coordinates of `frame`, cuts
        /// what comes until `closeCut`. `PlaneGroups.spread` hands every
        /// context with such an edge out in parts, so that a renderer meets
        /// none.
        fn openCut(self: *Self, frame: *const Frame, segment: u32, record: u32) void {
            if (@hasDecl(@typeInfo(Visitor).pointer.child, "openCut")) self.visitor.openCut(segment, record, frame.matrix);
        }

        fn closeCut(self: *Self) void {
            if (@hasDecl(@typeInfo(Visitor).pointer.child, "closeCut")) self.visitor.closeCut();
        }

        /// A frame for records moved by `origin` from this frame's
        /// coordinates, as a clip's or a mounted view's are, and cut by
        /// `rect` as well, in this frame's coordinates, when it is not null.
        fn moved(self: *Self, frame: *const Frame, origin: Point, rect: ?Rect) Allocator.Error!Frame {
            const move: space.Mat4 = .translation(.{ .x = origin.x, .y = origin.y, .z = 0 });
            const map: space.Homography = .of(move);
            const sides: u32 = if (rect != null) 4 else 0;
            const halves = self.half_planes;
            try halves.ensureUnusedCapacity(self.gpa, frame.end_half - frame.first_half + sides);
            const first: u32 = @intCast(halves.items.len);
            for (frame.first_half..frame.end_half) |i| halves.appendAssumeCapacity(halves.items[i].through(map));
            if (rect) |cut| for (space.HalfPlane.around(cut)) |side| halves.appendAssumeCapacity(side.through(map));
            return .{
                .matrix = frame.matrix.times(move),
                .first_half = first,
                .end_half = @intCast(halves.items.len),
                .opacity = frame.opacity,
                .is_moving = frame.is_moving,
            };
        }

        /// Copies half-planes `first` up to `end` into the coordinates of a
        /// plane that `map` takes into theirs, and returns where the copies
        /// are.
        fn through(self: *Self, first: u32, end: u32, map: space.Homography) Allocator.Error!struct { u32, u32 } {
            const halves = self.half_planes;
            try halves.ensureUnusedCapacity(self.gpa, end - first);
            const start: u32 = @intCast(halves.items.len);
            for (first..end) |i| halves.appendAssumeCapacity(halves.items[i].through(map));
            return .{ start, @intCast(halves.items.len) };
        }

        fn item(self: *Self, frame: *const Frame, segment: u32, first: u32, len: u32) Allocator.Error!void {
            self.visitor.drawItem(.{
                .segment = segment,
                .first = first,
                .len = len,
                .matrix = frame.matrix,
                .half_planes = self.half_planes.items[frame.first_half..frame.end_half],
                .opacity = frame.opacity,
                .letter_shift = if (frame.is_moving) .{} else letterShift(frame.matrix, self.scene.scale),
            });
        }
    };
}

test "a quad keeps radii and border widths to a sixty-fourth of a pixel" {
    const record: Record = .quad(.{
        .rect = .{ .w = 10, .h = 10 },
        .corner_radii = .all(4.5),
        .border_widths = .{ .top = 1, .left = 0.25 },
    });
    try std.testing.expectEqual(.quad, record.kind);
    try std.testing.expectEqual([4]u16{ 288, 288, 288, 288 }, record.a);
    try std.testing.expectEqual([4]u16{ 64, 0, 0, 16 }, record.b);
}

test "a video record keeps the box that cuts it, and the part of the video at the sides where the two end together" {
    const record: Record = .video(3, .{ .x = 10, .y = 30, .w = 100, .h = 40 }, .{ 0, 0, 32768, 65535 }, @splat(Record.fixed(24)));
    try testing.expectEqual(Record.VideoCut{ .box = record.rect, .part = .{ 0, 0, 32768.0 / 65535.0, 1 }, .is_larger = false }, record.videoCut());
    // The box is as wide as the picture and reaches above and below it.
    const cut = record.videoCutBy(.{ .x = 10, .y = 5.5, .w = 100, .h = 2000 });
    try testing.expectEqual(3, cut.videoIndex().?);
    try testing.expectEqual(record.rect, cut.rect);
    const read = cut.videoCut();
    try testing.expect(read.is_larger);
    try testing.expectEqual([4]f32{ 0, 0, 32768.0 / 65535.0, 1 }, read.part);
    try testing.expectEqual(5.5, read.box.y);
    try testing.expectEqual(100, read.box.w);
    // Past the longest radius a distance stops.
    try testing.expectEqual(@as(f32, 65535.0 / 64.0), read.box.y + read.box.h - 70);
    try testing.expectEqual(record, record.videoCutBy(record.rect));
}

test "a length too large for fixed point saturates" {
    try std.testing.expectEqual(std.math.maxInt(u16), Record.fixed(5000));
    try std.testing.expectEqual(0, Record.fixed(-3));
}

test "a glyph carries its source texels and page" {
    const record: Record = .glyph(.{ .x = 3, .y = 4, .w = 7, .h = 9 }, .{ .x = 100, .y = 200, .w = 7, .h = 9 }, 2, .rgb(0xffffff));
    try std.testing.expectEqual(.glyph, record.kind);
    try std.testing.expectEqual([4]u16{ 100, 200, 7, 9 }, record.a);
    try std.testing.expectEqual(2, record.page);
}

test "a rectangle reaches every device pixel it covers in part" {
    const rect: Rect = .{ .x = 10.25, .y = 3, .w = 20.5, .h = 4.5 };
    try std.testing.expectEqual(PixelRect{ .x = 10, .y = 3, .w = 21, .h = 5 }, PixelRect.of(rect, 1, .{ 100, 100 }));
    try std.testing.expectEqual(PixelRect{ .x = 20, .y = 6, .w = 42, .h = 9 }, PixelRect.of(rect, 2, .{ 100, 100 }));
    // The window's edge cuts it, and what is outside reaches nothing.
    try std.testing.expectEqual(PixelRect{ .x = 10, .y = 3, .w = 15, .h = 5 }, PixelRect.of(rect, 1, .{ 25, 100 }));
    try std.testing.expect(PixelRect.of(.{ .x = -5, .y = 0, .w = 4, .h = 4 }, 1, .{ 25, 25 }).isEmpty());
    try std.testing.expect(PixelRect.of(.{ .x = std.math.nan(f32), .w = 4, .h = 4 }, 1, .{ 25, 25 }).isEmpty());
}

/// Fails unless `damage` holds the rectangles `expected`, in any order.
fn expectRects(expected: []const PixelRect, damage: *const Damage) !void {
    try std.testing.expectEqual(expected.len, damage.rects().len);
    outer: for (expected) |rect| {
        for (damage.rects()) |held| {
            if (std.meta.eql(held, rect)) continue :outer;
        }
        return error.TestExpectedEqual;
    }
}

test "damage merges rectangles that share a pixel or fill one exactly" {
    var damage: Damage = .{};
    damage.add(.{ .x = 0, .y = 0, .w = 10, .h = 10 });
    damage.add(.{ .x = 50, .y = 50, .w = 10, .h = 10 });
    try std.testing.expectEqual(2, damage.rects().len);
    // Inside one: nothing new.
    damage.add(.{ .x = 2, .y = 2, .w = 3, .h = 3 });
    try std.testing.expectEqual(2, damage.rects().len);
    // Beside the first, the same height: one rectangle 20 wide.
    damage.add(.{ .x = 10, .y = 0, .w = 10, .h = 10 });
    try expectRects(&.{ .{ .x = 0, .y = 0, .w = 20, .h = 10 }, .{ .x = 50, .y = 50, .w = 10, .h = 10 } }, &damage);
    // Across both: one rectangle that holds them.
    damage.add(.{ .x = 15, .y = 5, .w = 40, .h = 50 });
    try std.testing.expectEqualSlices(PixelRect, &.{.{ .x = 0, .y = 0, .w = 60, .h = 60 }}, damage.rects());
    damage.add(.{});
    try std.testing.expectEqual(1, damage.rects().len);
}

test "damage keeps at most its capacity, merging the nearest two" {
    var damage: Damage = .{};
    // A row of squares 10 apart, and one far away.
    for (0..Damage.capacity) |i| damage.add(.{ .x = @intCast(i * 20), .y = 0, .w = 10, .h = 10 });
    try std.testing.expectEqual(Damage.capacity, damage.rects().len);
    damage.add(.{ .x = 0, .y = 500, .w = 10, .h = 10 });
    try std.testing.expectEqual(Damage.capacity, damage.rects().len);
    // The far square stays apart. Two neighbors of the row merged.
    var pixels: u64 = 0;
    for (damage.rects(), 0..) |a, i| {
        pixels += a.pixels();
        for (damage.rects()[i + 1 ..]) |b| try std.testing.expect(!a.overlaps(b));
    }
    try std.testing.expectEqual((Damage.capacity + 1) * 100 + 100, pixels);
    try std.testing.expect(damage.bounds().contains(.{ .x = 0, .y = 500, .w = 10, .h = 10 }));
    for (0..Damage.capacity) |i| {
        const square: PixelRect = .{ .x = @intCast(i * 20), .y = 0, .w = 10, .h = 10 };
        var held = false;
        for (damage.rects()) |rect| held = held or rect.contains(square);
        try std.testing.expect(held);
    }
}

test "a gradient's angle turns into steps of a turn, from 0 up to a turn" {
    try std.testing.expectEqual(0, Record.angleOf(0));
    try std.testing.expectEqual(16384, Record.angleOf(90));
    try std.testing.expectEqual(49152, Record.angleOf(-90));
    try std.testing.expectEqual(0, Record.angleOf(360));
    try std.testing.expectEqual(16384, Record.angleOf(450));
}

test "fading a record scales the alpha of each of its colors and nothing else" {
    const record: Record = .gradient(.{ .rect = .{ .w = 4, .h = 4 }, .border_color = .rgba(0x11223380), .border_widths = .all(1) }, .{ .from = .rgb(0x445566), .to = .rgba(0x77889940) });
    const faded = record.faded(0.5);
    try std.testing.expectEqual(Color.rgba(0x44556680), faded.color);
    try std.testing.expectEqual(Color.rgba(0x11223340), faded.border_color);
    try std.testing.expectEqual(Color.rgba(0x77889920), faded.end_color);
    try std.testing.expectEqual(record.rect, faded.rect);
    try std.testing.expectEqual(record.page, faded.page);
    try std.testing.expectEqual(record, record.faded(1));
}

test {
    _ = layers;
    _ = context_stamp;
    _ = scene_fragments;
    _ = @import("scene/shadows_test.zig");
    _ = @import("scene/fade_test.zig");
    _ = @import("scene/gradients_test.zig");
    _ = @import("scene/text_clip_test.zig");
    _ = @import("scene/border_area_test.zig");
    _ = @import("scene/layers_test.zig");
    _ = @import("scene/composed_image_test.zig");
    _ = @import("scene/contour.zig");
    _ = @import("scene/Outline.zig");
    _ = @import("scene/contoured_test.zig");
    _ = @import("scene/images_test.zig");
    _ = @import("scene/border_image.zig");
    _ = @import("scene/composed_image.zig");
    _ = @import("scene/inline_fragments_test.zig");
    _ = @import("scene/late_outlines_test.zig");
    _ = @import("scene/PlaneGroups.zig");
    _ = @import("scene/plane_groups_test.zig");
    _ = @import("scene/stops_test.zig");
    _ = @import("scene/planes_test.zig");
    _ = @import("scene/scrolled_perspective_test.zig");
    _ = @import("scene/mounted_planes_test.zig");
    _ = @import("scene/moved_letters_test.zig");
    _ = @import("scene/attached_layers_test.zig");
    _ = @import("scene/ink_test.zig");
    _ = @import("scene/nested_planes_test.zig");
    _ = @import("scene/changes_test.zig");
    _ = @import("scene/covering_test.zig");
    _ = @import("scene/damage_test.zig");
    _ = @import("scene/look_damage_test.zig");
    _ = @import("scene/view_groups_test.zig");
    _ = @import("scene/text_decoration_test.zig");
    _ = @import("scene/text_decoration.zig");
    _ = @import("scene/text_shadow_test.zig");
    _ = @import("scene/text_decoration_motion_test.zig");
    _ = @import("scene/filter_reach_test.zig");
    _ = @import("scene/plane_clip_test.zig");
    _ = @import("scene/plane_pictures_test.zig");
    _ = @import("scene/round_clip_test.zig");
    _ = @import("scene/round_clip_repaint_test.zig");
}

const testing = std.testing;
const TestWindow = @import("testing.zig").Window;
const Ui = @import("Ui.zig");

const shade: Color = .rgba(0x00000080);
const dark: Color = .rgba(0x000000ff);
const red: Color = .rgb(0xff0000);
const green: Color = .rgb(0x00ff00);
const blue: Color = .rgb(0x0000ff);
const gray: Color = .rgb(0x808080);

/// A turned stage in a 3D context beside an element whose `display` is
/// `none`, which holds a box, a turned box with a plane of its own, and a
/// text.
const HiddenInSpace = struct {
    pub const Props = struct {};

    pub fn render(_: *HiddenInSpace, ui: *Ui, _: Props) !void {
        const stage = ui.open(.{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 60 }, .transform_style = .preserve_3d, .transform = .rotationY(0.3), .background = gray });
        defer ui.close(stage);
        const hidden = ui.open(.{ .display = .none, .transform_style = .preserve_3d, .background = red });
        defer ui.close(hidden);
        ui.close(ui.open(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .background = red }));
        ui.close(ui.open(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .background = blue, .transform = .rotationY(0.2), .clickable = true }));
        ui.print("hidden", .{}, .{ .color = red });
    }
};

test "a tape with a plane paints nothing of an element whose display is none, and gives what is inside it no plane" {
    var window: TestWindow = try .init(testing.allocator, testing.io, HiddenInSpace, .{}, .{ .size = .{ .w = 200, .h = 100 } });
    defer window.deinit();
    try window.frame();
    var planes: usize = 0;
    for (window.core.scene.spatial.items) |spatial| planes += spatial.planes.items.len;
    // The stage alone has a plane.
    try testing.expectEqual(1, planes);
    for (window.core.scene.segments.items) |segment| {
        for (segment.records.items) |record| {
            try testing.expect(!std.meta.eql(record.color, red));
            try testing.expect(!std.meta.eql(record.color, blue));
        }
    }
}

/// A box whose `display` is `none`, which keeps a clip that paint never
/// opens, before a panel 40 by 40 that clips a box twice its size.
const HiddenBeforeClip = struct {
    pub const Props = struct {};

    pub fn render(_: *HiddenBeforeClip, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .display = .block });
        defer ui.close(page);
        ui.close(ui.open(.{ .display = .none, .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .background = red }));
        const panel = ui.open(.{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 }, .clip = true, .background = gray });
        defer ui.close(panel);
        ui.close(ui.open(.{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 80 }, .background = blue }));
    }
};

test "a clip after an element whose display is none clips what it holds, and the hidden element's clip keeps an empty run" {
    var window: TestWindow = try .init(testing.allocator, testing.io, HiddenBeforeClip, .{}, .{ .size = .{ .w = 200, .h = 100 } });
    defer window.deinit();
    try window.frame();
    const segment = &window.core.scene.segments.items[0];
    try testing.expectEqual(2, segment.clips.items.len);
    const hidden = segment.clips.items[0];
    try testing.expectEqual(hidden.first, hidden.end);
    // The panel's run holds the blue box, cut to the panel's 40 by 40.
    const panel = segment.clips.items[1];
    try testing.expectEqual(Rect{ .w = 40, .h = 40 }, panel.rect);
    try testing.expectEqual(1, panel.end - panel.first);
    try testing.expectEqual(blue, segment.records.items[panel.first].color);
    for (segment.records.items) |record| try testing.expect(!std.meta.eql(record.color, red));
}

/// A faded panel and a panel that clips, each holding a box and followed by
/// a box whose `display` is `none`, which starts where the panel's group or
/// clip ends.
const HiddenAfterGroup = struct {
    pub const Props = struct {};

    pub fn render(_: *HiddenAfterGroup, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .display = .block });
        defer ui.close(page);
        {
            const faded = ui.open(.{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 }, .opacity = 0.5 });
            defer ui.close(faded);
            ui.close(ui.open(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .background = blue }));
        }
        ui.close(ui.open(.{ .display = .none, .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .background = red }));
        {
            const panel = ui.open(.{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 }, .clip = true });
            defer ui.close(panel);
            ui.close(ui.open(.{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 80 }, .background = green }));
        }
        ui.close(ui.open(.{ .display = .none, .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .background = red }));
    }
};

test "a group or a clip that ends where an element whose display is none starts closes before the walk passes over it" {
    var window: TestWindow = try .init(testing.allocator, testing.io, HiddenAfterGroup, .{}, .{ .size = .{ .w = 200, .h = 200 } });
    defer window.deinit();
    try window.frame();
    const segment = &window.core.scene.segments.items[0];
    var half_blue = blue;
    half_blue.a = 128;
    var faded: usize = 0;
    var solid: usize = 0;
    for (segment.records.items) |record| {
        try testing.expect(!std.meta.eql(record.color, red));
        if (std.meta.eql(record.color, half_blue)) faded += 1;
        if (std.meta.eql(record.color, green)) solid += 1;
    }
    // The box inside the faded panel takes its opacity, and the box inside
    // the clip, after the group has closed, takes none.
    try testing.expectEqual(1, faded);
    try testing.expectEqual(1, solid);
    // The runs are the first hidden box's, which the panel's follows, and
    // the panel's, which holds the green box alone. The second hidden box,
    // which no clip follows, keeps none.
    try testing.expectEqual(2, segment.clips.items.len);
    const panel = segment.clips.items[1];
    try testing.expectEqual(1, panel.end - panel.first);
    try testing.expectEqual(green, segment.records.items[panel.first].color);
}

/// A panel that clips, whose first child is a box whose `display` is `none`,
/// and in it a box twice its size.
const HiddenFirst = struct {
    pub const Props = struct {};

    pub fn render(_: *HiddenFirst, ui: *Ui, _: Props) !void {
        const panel = ui.open(.{ .display = .block, .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 }, .clip = true });
        defer ui.close(panel);
        ui.close(ui.open(.{ .display = .none, .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .background = red }));
        ui.close(ui.open(.{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 80 }, .background = green }));
    }
};

test "a clip whose first child is an element whose display is none clips what comes after it" {
    var window: TestWindow = try .init(testing.allocator, testing.io, HiddenFirst, .{}, .{ .size = .{ .w = 200, .h = 200 } });
    defer window.deinit();
    try window.frame();
    const segment = &window.core.scene.segments.items[0];
    try testing.expectEqual(1, segment.clips.items.len);
    const panel = segment.clips.items[0];
    try testing.expectEqual(Rect{ .w = 40, .h = 40 }, panel.rect);
    try testing.expectEqual(1, panel.end - panel.first);
    try testing.expectEqual(green, segment.records.items[panel.first].color);
}

/// A panel in a group of its own, whose last child is an empty box that
/// clips and so ends where the group ends.
const ClipLastInGroup = struct {
    pub const Props = struct {};

    pub fn render(_: *ClipLastInGroup, ui: *Ui, _: Props) !void {
        const panel = ui.open(.{ .display = .block, .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 }, .background = blue, .filter = &.{.{ .opacity = 0.5 }} });
        defer ui.close(panel);
        ui.close(ui.open(.{ .width = .{ .fixed = 0 }, .height = .{ .fixed = 0 }, .clip = true }));
    }
};

test "a clip that ends with the group around it holds no record that closes the group" {
    var window: TestWindow = try .init(testing.allocator, testing.io, ClipLastInGroup, .{}, .{ .size = .{ .w = 200, .h = 200 } });
    defer window.deinit();
    try window.frame();
    const segment = &window.core.scene.segments.items[0];
    try testing.expectEqual(1, segment.clips.items.len);
    const clip = segment.clips.items[0];
    try testing.expectEqual(clip.first, clip.end);
    var shown: usize = 0;
    for (window.core.scene.items.items) |item| shown += item.len;
    try testing.expectEqual(segment.records.items.len, shown);
}

/// A panel 100 by 40 turned a quarter about its middle, with a box 20 by 20
/// that `at` places along it.
const TurnedBox = struct {
    pub const Props = struct { at: *const f32 };

    pub fn render(_: *TurnedBox, ui: *Ui, props: Props) !void {
        const panel = ui.open(.{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 40 }, .direction = .row, .transform = .rotationZ(std.math.pi / 2.0), .background = gray });
        defer ui.close(panel);
        ui.close(ui.open(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .margin = .{ .left = .{ .fixed = props.at.* } }, .background = red }));
    }
};

test "a view with a plane that paints again damages where its planes show, before and after" {
    const Harness = @import("testing.zig").Harness;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var at: f32 = 40;
    const driver = try harness.openWindow(TurnedBox, .{ .at = &at }, .{ .has_damage = true, .size = .{ .w = 200, .h = 200 } });
    const scene = &driver.window.core.scene;
    scene.damage.clear();
    // Turned a quarter about (50, 20), the box at 60 along the panel shows
    // from (50, 30) to (70, 50), where the panel's own coordinates would put
    // it from (60, 0) to (80, 20).
    at = 60;
    driver.window.invalidate();
    try driver.window.frame();
    try testing.expect(scene.damage.holds(.of(.{ .x = 50, .y = 30, .w = 20, .h = 20 }, scene.scale, scene.pixelSize())));
    // Where it showed before, from (50, 10) to (70, 30), is new too.
    try testing.expect(scene.damage.holds(.of(.{ .x = 50, .y = 10, .w = 20, .h = 20 }, scene.scale, scene.pixelSize())));
}

/// A box that a transform turns while `turned` says so, and a text after
/// it, so that the box's 3D context comes early among the view's records.
const Flipping = struct {
    pub const Props = struct { turned: *const bool };

    pub fn render(_: *Flipping, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .background = gray });
        defer ui.close(page);
        ui.close(ui.open(.{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 20 }, .background = blue, .transform = if (props.turned.*) .rotationY(0.4) else null }));
        ui.print("turned", .{}, .{ .color = red });
    }
};

/// A page that covers the window, a view with a 3D context, or in its place
/// rows of text, each a view of its own, as `page` says. The page has the
/// key of the first row, so each unmounts the other where it mounts and
/// takes its row.
const Covered = struct {
    pub const Props = struct { page: *const bool };

    const always = true;

    pub fn render(_: *Covered, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        if (props.page.*) {
            _ = ui.mount(Flipping, .{ .turned = &always }, .{ .id = .index(0), .width = .fill, .height = .fill });
            return;
        }
        for (0..3) |i| _ = ui.mount(Listed, .{}, .{ .id = .index(i), .width = .fill, .height = .{ .fixed = 20 } });
    }

    const Listed = struct {
        pub const Props = struct {};

        pub fn render(_: *Listed, ui: *Ui, _: Listed.Props) !void {
            const row = ui.open(.{ .width = .fill, .height = .fill, .background = green });
            defer ui.close(row);
            ui.print("row", .{}, .{ .color = red });
        }
    };
};

/// How many 3D contexts the scene holds, after checking that each stands at
/// its own `context` record in its view's segment: a renderer draws a
/// context in place of the record the context names.
fn countContexts(drawn: *const Scene) !usize {
    var count: usize = 0;
    for (drawn.spatial.items, 0..) |spatial, index| {
        const records = drawn.segments.items[index].records.items;
        for (spatial.contexts.items, 0..) |context, which| {
            try testing.expect(context.record < records.len);
            try testing.expectEqual(@as(?u32, @intCast(which)), records[context.record].contextIndex());
            count += 1;
        }
    }
    return count;
}

test "a view that paints in the segment of a view with a 3D context holds none of its contexts" {
    var page = false;
    var window: TestWindow = try .init(testing.allocator, testing.io, Covered, .{ .page = &page }, .{ .size = .{ .w = 200, .h = 100 } });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(0, try countContexts(&window.core.scene));
    page = true;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(1, try countContexts(&window.core.scene));
    const page_segment = window.core.views.items(.segment)[window.core.views.items(.children)[0].items[0]];
    // The rows mount again, and the first takes the page's row.
    page = false;
    window.invalidate();
    try window.frame();
    const rows = window.core.views.items(.children)[0].items;
    const has_page_segment = for (rows) |row| {
        if (window.core.views.items(.segment)[row] == page_segment) break true;
    } else false;
    try testing.expect(has_page_segment);
    try testing.expectEqual(0, try countContexts(&window.core.scene));
}

test "a view whose box stops turning holds no 3D context" {
    var turned = true;
    var window: TestWindow = try .init(testing.allocator, testing.io, Flipping, .{ .turned = &turned }, .{ .size = .{ .w = 200, .h = 100 } });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(1, try countContexts(&window.core.scene));
    turned = false;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(0, try countContexts(&window.core.scene));
}

/// A card with a shadow and a gradient, whose hover look darkens the shadow
/// and turns the gradient green.
const Card = struct {
    pub const Props = struct { runs: *u32 };

    pub fn render(_: *Card, ui: *Ui, props: Props) !void {
        props.runs.* += 1;
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10) });
        defer ui.close(page);
        ui.close(ui.open(.{
            .width = .{ .fixed = 40 },
            .height = .{ .fixed = 30 },
            .radius = .{ .top_left = 4, .bottom_right = 6 },
            .shadow = .{ .offset = .{ .y = 2 }, .blur = 6, .spread = 1, .color = shade },
            .gradient = .{ .angle = 90, .from = red, .to = blue },
            .hover = .{ .shadow_color = dark, .gradient = .{ .angle = 90, .from = green, .to = blue } },
        }));
    }
};

test "a context of one plane places it where a sort would" {
    const gpa = testing.allocator;
    var spatial: Spatial = .{};
    defer spatial.deinit(gpa);
    const Mat4 = space.Mat4;
    const moved: Mat4 = .translation(.{ .x = 0.3, .y = 40.7, .z = 9 });
    const wide: Rect = .{ .x = 3.1, .y = -7.7, .w = 30.3, .h = 11.9 };
    try spatial.planes.append(gpa, .{ .run = 0, .outer = Plane.none, .role = .participant, .transform = .identity, .origin = .zero, .perspective = .identity, .outline = wide, .context = 0 });
    const plane = &spatial.planes.items[0];
    const about: space.Vec3 = .{ .x = 18, .y = -2, .z = 0 };
    for ([_]Mat4{ .identity, moved, .perspective(100), Mat4.rotationZ(0.4).about(about), moved.times(Mat4.rotationY(1.1).about(about)), .scaling(.{ .x = -2, .y = 0.3, .z = 1 }), Mat4.perspective(100).times(Mat4.rotationX(-1.1).about(about)) }) |matrix| {
        plane.placed = matrix;
        spatial.pieces.clearRetainingCapacity();
        const sorted = try sortContext(&spatial, gpa, 0);
        try testing.expectEqual(sorted, (try placeLone(&spatial, gpa, 0)).?);
        try testing.expectEqual(2, spatial.pieces.items.len);
        try testing.expectEqual(spatial.pieces.items[0], spatial.pieces.items[1]);
    }

    // The viewer cuts a plane that reaches behind it, and one seen edge on may
    // have no piece.
    for ([_]Mat4{ Mat4.perspective(20).times(.rotationY(-1.2)), Mat4.rotationY(std.math.pi / 2.0) }) |matrix| {
        plane.placed = matrix;
        try testing.expectEqual(null, try placeLone(&spatial, gpa, 0));
    }
    // A context with nothing to show has no piece.
    plane.outline = .{};
    spatial.pieces.clearRetainingCapacity();
    try testing.expectEqual(no_corners, (try placeLone(&spatial, gpa, 0)).?);
    try testing.expectEqual(0, spatial.pieces.items.len);
}

test "an element paints its shadow under it and its gradient in place of its background" {
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Card, .{ .runs = &runs }, .{ .size = .{ .w = 100, .h = 60 } });
    defer window.deinit();
    try window.frame();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    try testing.expectEqualSlices(Record, &.{
        // Moved down by two, grown by one on each side, with each rounded
        // corner grown by one too.
        .shadow(.{ .rect = .{ .x = 9, .y = 11, .w = 42, .h = 32 }, .corner_radii = .{ .top_left = 5, .bottom_right = 7 }, .blur = 6, .color = shade }),
        .gradient(.{ .rect = .{ .x = 10, .y = 10, .w = 40, .h = 30 }, .corner_radii = .{ .top_left = 4, .bottom_right = 6 } }, .{ .angle = 90, .from = red, .to = blue }),
    }, records);
    // The blur reaches three standard deviations past the shadow, and the
    // segment holds it, so that compose does not leave it out.
    const bounds = window.core.scene.segments.items[0].bounds;
    try testing.expectEqual(Rect{ .x = 0, .y = 2, .w = 60, .h = 50 }, bounds);
}

test "a hover look changes a shadow's color and a gradient's colors, and runs no body" {
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Card, .{ .runs = &runs }, .{ .size = .{ .w = 100, .h = 60 } });
    defer window.deinit();
    try window.frame();
    const rest = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(rest);

    try window.dispatch(.{ .pointer_move = .{ .x = 20, .y = 20 } });
    try window.frame();
    try testing.expectEqual(1, runs);
    try testing.expectEqual(1, window.core.stats.records_patched);
    const hovered = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(hovered);
    try testing.expectEqual(2, hovered.len);
    try testing.expectEqual(dark, hovered[0].color);
    try testing.expectEqual(rest[0].rect, hovered[0].rect);
    try testing.expectEqual(rest[0].b, hovered[0].b);
    try testing.expectEqual(green, hovered[1].color);
    try testing.expectEqual(blue, hovered[1].end_color);
    try testing.expectEqual(rest[1].page, hovered[1].page);

    try window.dispatch(.{ .pointer_move = .{ .x = 90, .y = 55 } });
    try window.frame();
    try testing.expectEqual(1, runs);
    const left = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(left);
    try testing.expectEqualSlices(Record, rest, left);
}

/// A gray box that `Panel` mounts.
const Tile = struct {
    pub const Props = struct {};

    pub fn render(_: *Tile, ui: *Ui, _: Props) !void {
        ui.close(ui.open(.{ .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 }, .background = gray }));
    }
};

/// A panel at half opacity that holds a red box, a panel at half opacity
/// again with a blue box and a hover look, and a mounted tile, with a green
/// box after it.
const Panel = struct {
    pub const Props = struct {};

    pub fn render(_: *Panel, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .direction = .row, .width = .fill, .height = .fill, .gap = 5 });
        defer ui.close(page);
        {
            const panel = ui.open(.{ .opacity = 0.5, .background = gray, .padding = .all(5), .gap = 5 });
            defer ui.close(panel);
            ui.close(ui.open(.{ .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 }, .background = red }));
            {
                const inner = ui.open(.{ .opacity = 0.5 });
                defer ui.close(inner);
                ui.close(ui.open(.{ .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 }, .background = blue, .hover = .{ .background = red } }));
            }
            _ = ui.mount(Tile, .{}, .{});
        }
        ui.close(ui.open(.{ .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 }, .background = green }));
    }
};

test "an element's opacity fades what it and its children paint, and the views they mount" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Panel, .{}, .{ .size = .{ .w = 100, .h = 60 } });
    defer window.deinit();
    try window.frame();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    try testing.expectEqual(7, records.len);
    // The panel fades as one picture, and the box in the inner one alone in
    // that. Half of 255 is 127.5.
    try testing.expectEqual(.open, records[0].groupOf().?.part);
    try testing.expectEqual(gray, records[1].color);
    try testing.expectEqual(red, records[2].color);
    try testing.expectEqual(Color.rgba(0x0000ff80), records[3].color);
    try testing.expectEqual(gray, records[4].color);
    try testing.expectEqual(.close, records[5].groupOf().?.part);
    try testing.expectEqual(green, records[6].color);

    const placed = try window.renderer.placed(testing.allocator);
    defer testing.allocator.free(placed);
    for (placed[1..5]) |drawn| try testing.expectEqual(128.0 / 255.0, drawn.opacity);
    try testing.expectEqual(1, placed[6].opacity);

    // A look inside the faded panels keeps their fade.
    try window.dispatch(.{ .pointer_move = .{ .x = 10, .y = 25 } });
    try window.frame();
    const hovered = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(hovered);
    try testing.expectEqual(Color.rgba(0xff000080), hovered[3].color);
}

test "a warm frame with shadows, gradients and opacity allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var window: TestWindow = try .init(failing.allocator(), testing.io, Panel, .{}, .{ .size = .{ .w = 100, .h = 60 } });
    defer window.deinit();
    try window.frame();
    for (0..2) |_| {
        const before = failing;
        window.invalidate();
        try window.frame();
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    }
}

/// Three pictures of one handle, of the classes "sharp", "edges" and none,
/// once the handle is set.
const Pictures = struct {
    pub const Props = struct { handle: *const ?@import("image.zig").Handle };

    pub fn render(_: *Pictures, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .direction = .row, .gap = 4 });
        defer ui.close(page);
        const handle = props.handle.* orelse return;
        const names = [_][]const Tape.Class{ &.{.named("sharp")}, &.{.named("edges")}, &.{} };
        for (names) |classes| {
            _ = ui.image(.{ .handle = handle }, .{ .width = .{ .fixed = 16 }, .height = .{ .fixed = 16 }, .classes = classes }, .{});
        }
    }
};

test "a sheet's image-rendering draws a picture's records by nearest texels" {
    const gpa = testing.allocator;
    const Harness = @import("testing.zig").Harness;
    var harness: Harness = .init(gpa, testing.io, .{});
    defer harness.deinit();
    var handle: ?@import("image.zig").Handle = null;
    // Only the look of the picture differs from what the body declared,
    // so the restyle must see a change of the picture alone.
    const sheet = ".sharp { image-rendering: pixelated } .edges { image-rendering: crisp-edges }";
    const driver = try harness.openWindow(Pictures, .{ .handle = &handle }, .{ .size = .{ .w = 100, .h = 40 }, .sheet = sheet });
    const pixels = try gpa.alloc(u8, 2 * 2 * 4);
    @memset(pixels, 0xff);
    handle = try driver.window.addImage(.{ .width = 2, .height = 2, .pixels = pixels });
    driver.window.invalidate();
    try driver.settle();

    const records = try driver.records(gpa);
    defer gpa.free(records);
    var nearest: [3]bool = undefined;
    var count: usize = 0;
    for (records) |record| {
        if (record.kind != .image) continue;
        nearest[count] = record.isNearest();
        count += 1;
    }
    try testing.expectEqual(3, count);
    try testing.expectEqualSlices(bool, &.{ true, true, false }, &nearest);
}

/// A picture as an image and as a background, each 16 by 16, by nearest
/// texels and not.
const ShrunkPictures = struct {
    pub const Props = struct { backgrounds: *const [1]style.Background };

    pub fn render(_: *ShrunkPictures, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .direction = .row, .gap = 4 });
        defer ui.close(page);
        if (props.backgrounds[0].image != .picture) return;
        for ([_][]const Tape.Class{ &.{.named("sharp")}, &.{} }) |classes| {
            _ = ui.image(.{ .handle = props.backgrounds[0].image.picture }, .{ .width = .{ .fixed = 16 }, .height = .{ .fixed = 16 }, .classes = classes }, .{});
            ui.close(ui.open(.{ .width = .{ .fixed = 16 }, .height = .{ .fixed = 16 }, .backgrounds = props.backgrounds, .classes = classes }));
        }
    }
};

test "a picture drawn small by nearest texels takes them from the picture itself, and one that is mixed from a smaller level" {
    const gpa = testing.allocator;
    const Harness = @import("testing.zig").Harness;
    var harness: Harness = .init(gpa, testing.io, .{});
    defer harness.deinit();
    var backgrounds = [_]style.Background{.{ .image = .none, .size = .contain }};
    const driver = try harness.openWindow(ShrunkPictures, .{ .backgrounds = &backgrounds }, .{ .size = .{ .w = 100, .h = 40 }, .sheet = ".sharp { image-rendering: pixelated }" });
    const pixels = try gpa.alloc(u8, 32 * 32 * 4);
    @memset(pixels, 0xff);
    backgrounds[0].image = .{ .picture = try driver.window.addImage(.{ .width = 32, .height = 32, .pixels = pixels }) };
    driver.window.invalidate();
    try driver.settle();

    const records = try driver.records(gpa);
    defer gpa.free(records);
    var widths: [4]u16 = undefined;
    var count: usize = 0;
    for (records) |record| {
        if (record.kind != .image) continue;
        try testing.expectEqual(record.a[2] == 32, record.isNearest());
        widths[count] = record.a[2];
        count += 1;
    }
    try testing.expectEqual(4, count);
    try testing.expectEqualSlices(u16, &.{ 32, 32, 16, 16 }, &widths);
}

/// One element 40 by 20 that the sheet names `swatch`.
const Swatch = struct {
    pub const Props = struct {};

    pub fn render(_: *Swatch, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10) });
        defer ui.close(page);
        const swatch = ui.open(.{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 20 }, .classes = &.{.named("swatch")} });
        ui.close(swatch);
    }
};

test "a layer that blends paints in a group of its own inside a group that holds the color, and the element's quad leaves the color to it" {
    const gpa = testing.allocator;
    const Harness = @import("testing.zig").Harness;
    var harness: Harness = .init(gpa, testing.io, .{});
    defer harness.deinit();
    const sheet = ".swatch { background: linear-gradient(to right, #ff0000, #0000ff), #ffff00; background-blend-mode: multiply }";
    const driver = try harness.openWindow(Swatch, .{}, .{ .size = .{ .w = 100, .h = 40 }, .sheet = sheet });
    const records = try driver.records(gpa);
    defer gpa.free(records);
    var first: ?usize = null;
    for (records, 0..) |record, i| {
        if (record.groupOf() != null) {
            first = i;
            break;
        }
        // The element's own quad, if it draws one, shows no color.
        if (record.kind == .quad) try testing.expectEqual(0, record.color.a);
    }
    const at = first.?;
    const groups = driver.window.core.scene.effects.items[0].groups.items;
    const outer = records[at].groupOf().?;
    try testing.expectEqual(.open, outer.part);
    try testing.expectEqual(.normal, groups[outer.index].blend);
    // The color, clipped as the bottom layer is, to the border box.
    try testing.expectEqual(Record.Kind.quad, records[at + 1].kind);
    try testing.expectEqual(Color.rgb(0xffff00), records[at + 1].color);
    try testing.expectEqual(Rect{ .x = 10, .y = 10, .w = 40, .h = 20 }, records[at + 1].rect);
    const inner = records[at + 2].groupOf().?;
    try testing.expectEqual(.open, inner.part);
    try testing.expectEqual(.multiply, groups[inner.index].blend);
    var ramps: usize = 0;
    var i = at + 3;
    while (records[i].groupOf() == null) : (i += 1) ramps += 1;
    try testing.expect(ramps != 0);
    try testing.expectEqual(inner.index, records[i].groupOf().?.index);
    try testing.expectEqual(.close, records[i].groupOf().?.part);
    try testing.expectEqual(outer.index, records[i + 1].groupOf().?.index);
    try testing.expectEqual(.close, records[i + 1].groupOf().?.part);
}

/// A container 100 by 100 that scrolls both ways, with two children that fill
/// it across. The first holds a box 300 wide, and the second, 40 high, a box
/// that clips one of 900 and, `is_deep`, a box 200 high.
const Overflowing = struct {
    pub const Props = struct { is_deep: bool = false };

    pub fn render(_: *Overflowing, ui: *Ui, props: Props) !void {
        const list = ui.scroll(.{ .id = .named("list"), .width = .{ .fixed = 100 }, .height = .{ .fixed = 100 }, .scroll = .both });
        defer ui.close(list);
        const first = ui.open(.{ .width = .fill });
        ui.close(ui.open(.{ .width = .{ .fixed = 300 }, .height = .{ .fixed = 40 }, .background = blue }));
        ui.close(first);
        const second = ui.open(.{ .width = .fill, .height = .{ .fixed = 40 } });
        defer ui.close(second);
        const clip = ui.open(.{ .width = .{ .fixed = 50 }, .height = .{ .fixed = 10 }, .clip = true });
        ui.close(ui.open(.{ .width = .{ .fixed = 900 }, .height = .{ .fixed = 10 }, .background = red }));
        ui.close(clip);
        if (props.is_deep) ui.close(ui.open(.{ .width = .{ .fixed = 10 }, .height = .{ .fixed = 200 }, .background = red }));
    }
};

test "a container scrolls to the end of what stands out of its children, and not of what a clip inside it cuts" {
    const Harness = @import("testing.zig").Harness;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const list: Harness.Target = .{ .id = .named("list") };
    const flat = try harness.openWindow(Overflowing, .{}, .{ .size = .{ .w = 200, .h = 200 } });
    try flat.scroll(list, .{ .x = 1000, .y = 1000 });
    try testing.expectEqual(Point{ .x = 200, .y = 0 }, try flat.scrollOffset(list));
    const deep = try harness.openWindow(Overflowing, .{ .is_deep = true }, .{ .size = .{ .w = 200, .h = 200 } });
    try deep.scroll(list, .{ .x = 1000, .y = 1000 });
    try testing.expectEqual(Point{ .x = 200, .y = 150 }, try deep.scrollOffset(list));
}

/// A button that takes the box away, over a scroll container 100 high with
/// five rows of 30, among which an absolute box stands while `shows`.
const Dropped = struct {
    pub const Props = struct { shows: *bool };

    pub fn render(_: *Dropped, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        const drop = ui.open(.{ .id = .named("drop"), .width = .{ .fixed = 40 }, .height = .{ .fixed = 20 }, .background = gray, .clickable = true });
        ui.close(drop);
        if (ui.wasClicked(drop)) props.shows.* = false;
        const list = ui.scroll(.{ .id = .named("list"), .width = .{ .fixed = 100 }, .height = .{ .fixed = 100 } });
        defer ui.close(list);
        for (0..5) |i| {
            if (i == 2 and props.shows.*) ui.close(ui.open(.{ .position = .absolute, .inset = &.{ .top = .{ .fixed = 0 } }, .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 }, .background = red }));
            ui.close(ui.open(.{ .id = .index(i), .width = .fill, .height = .{ .fixed = 30 }, .background = blue }));
        }
    }
};

test "a scroll container's view that no longer positions an element paints, and its rows scroll as far as they reach" {
    const Harness = @import("testing.zig").Harness;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var shows = true;
    const driver = try harness.openWindow(Dropped, .{ .shows = &shows }, .{ .size = .{ .w = 200, .h = 200 } });
    // The layout before kept the box among its elements out of flow, at
    // the place the third row has now.
    try driver.click(.{ .id = .named("drop") });
    try testing.expect(!shows);
    const list: @import("testing.zig").Harness.Target = .{ .id = .named("list") };
    try driver.scroll(list, .{ .y = 1000 });
    try testing.expectEqual(50, (try driver.scrollOffset(list)).y);
}
