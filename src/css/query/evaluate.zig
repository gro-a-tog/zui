//! Evaluates the conditions `parse.zig` reads: a media query list against
//! what a window is (`Environment`), a container condition against the
//! size of the query container it finds, and a `@supports` condition from
//! what was decided when the sheet was read.
//!
//! Media and container queries take three values, as mediaqueries-5
//! §evaluating has it: `not`, `and` and `or` follow Kleene's logic, so that
//! a part whose truth is unknown leaves the whole unknown unless the rest
//! decides it, and an unknown query is false. A `@supports` condition has
//! no unknown part, since `parse.zig` reads each as true or false.
//!
//! A length in a query resolves as mediaqueries-5 §units says: `em` and
//! `rem` from the initial font size, 16 pixels, and the viewport units from
//! the window. A container query resolves them the same way, where
//! css-conditional-5 takes the query container's font, which zui does not
//! have at that point.
//!
//! std has no three-valued logic. The functions that walk a condition
//! follow the walks over std/zig/Ast.zig's nodes, by index.

const geometry = @import("../../geometry.zig");
const values = @import("../values.zig");
const Node = @import("Node.zig");

/// The three values of a query (mediaqueries-5 §evaluating).
pub const Truth = enum(u2) {
    false,
    true,
    unknown,

    pub fn of(value: bool) Truth {
        return if (value) .true else .false;
    }

    pub fn negate(truth: Truth) Truth {
        return switch (truth) {
            .false => .true,
            .true => .false,
            .unknown => .unknown,
        };
    }

    pub fn andWith(truth: Truth, other: Truth) Truth {
        if (truth == .false or other == .false) return .false;
        if (truth == .unknown or other == .unknown) return .unknown;
        return .true;
    }

    pub fn orWith(truth: Truth, other: Truth) Truth {
        if (truth == .true or other == .true) return .true;
        if (truth == .unknown or other == .unknown) return .unknown;
        return .false;
    }
};

/// What the user asked of every program, which the preference features of
/// mediaqueries-5 §mf-user-preferences read.
pub const Preferences = struct {
    color_scheme: ColorScheme = .light,
    /// Whether the user asked for less motion: `prefers-reduced-motion`.
    is_motion_reduced: bool = false,

    pub const ColorScheme = enum(u1) { light, dark };
};

/// What a media query reads of a window.
pub const Environment = struct {
    /// The window's size in logical pixels, which are CSS pixels.
    width: f32,
    height: f32,
    /// Device pixels for each logical pixel, which is `resolution` in
    /// `dppx`.
    scale: f32 = 1,
    preferences: Preferences = .{},

    pub fn eql(a: Environment, b: Environment) bool {
        return a.width == b.width and a.height == b.height and a.scale == b.scale and
            a.preferences.color_scheme == b.preferences.color_scheme and
            a.preferences.is_motion_reduced == b.preferences.is_motion_reduced;
    }

    fn viewport(environment: Environment) values.Viewport {
        return .init(.{ .width = environment.width, .height = environment.height });
    }
};

/// Whether the media query list at `root` holds for `environment`. A list
/// with no query holds.
pub fn media(nodes: []const Node, root: u32, environment: Environment) bool {
    const list = nodes[root];
    if (list.first == Node.none) return true;
    var at = list.first;
    while (at != Node.none) : (at = nodes[at].next) {
        if (mediaQuery(nodes, at, environment) == .true) return true;
    }
    return false;
}

fn mediaQuery(nodes: []const Node, index: u32, environment: Environment) Truth {
    const node = nodes[index];
    switch (node.tag) {
        .known => return .of(node.data.known),
        .media_query => {},
        else => return .unknown,
    }
    const query = node.data.media_query;
    var truth: Truth = .of(query.media_type.matches());
    if (node.first != Node.none) truth = truth.andWith(walk(nodes, node.first, MediaLeaf{ .environment = environment }));
    return if (query.is_negated) truth.negate() else truth;
}

/// Finds the query container a container condition asks for, by
/// `find(name, axes)`, which returns the size of its content box, or null
/// when no ancestor is a container of that name with containment along
/// those axes.
pub fn container(nodes: []const Node, root: u32, finder: anytype) bool {
    var at = nodes[root].first;
    while (at != Node.none) : (at = nodes[at].next) {
        const node = nodes[at];
        switch (node.tag) {
            .known => if (node.data.known) return true,
            .container => {
                const wanted = node.data.container;
                const size = finder.find(wanted.name, wanted.axes) orelse continue;
                if (node.first == Node.none) return true;
                if (walk(nodes, node.first, ContainerLeaf{ .size = size }) == .true) return true;
            },
            else => {},
        }
    }
    return false;
}

/// Whether the `@supports` condition at `root` holds.
pub fn supports(nodes: []const Node, root: u32) bool {
    return walk(nodes, root, SupportsLeaf{}) == .true;
}

/// The truth of the condition at `index`, with `leaf.feature` for each
/// feature in it.
fn walk(nodes: []const Node, index: u32, leaf: anytype) Truth {
    const node = nodes[index];
    switch (node.tag) {
        .@"and", .@"or" => {
            var truth: Truth = .of(node.tag == .@"and");
            var at = node.first;
            while (at != Node.none) : (at = nodes[at].next) {
                const part = walk(nodes, at, leaf);
                truth = if (node.tag == .@"and") truth.andWith(part) else truth.orWith(part);
            }
            return truth;
        },
        .not => return walk(nodes, node.first, leaf).negate(),
        .feature => return leaf.feature(node.data.feature),
        .known => return .of(node.data.known),
        .unknown, .list, .media_query, .container => return .unknown,
    }
}

const SupportsLeaf = struct {
    fn feature(_: SupportsLeaf, _: Node.Feature) Truth {
        return .unknown;
    }
};

const MediaLeaf = struct {
    environment: Environment,

    fn feature(leaf: MediaLeaf, f: Node.Feature) Truth {
        const env = leaf.environment;
        const context: values.Context = .{ .font = .{ .size = initial_font_size }, .root = .{ .size = initial_font_size }, .viewport = env.viewport() };
        const width: f64 = env.width;
        const height: f64 = env.height;
        return switch (f.name) {
            .width, .device_width => numeric(width, f.check, context),
            .height, .device_height => numeric(height, f.check, context),
            .aspect_ratio, .device_aspect_ratio => numeric(width / height, f.check, context),
            .resolution => numeric(env.scale, f.check, context),
            // Eight bits for each channel, and no palette.
            .color => numeric(8, f.check, context),
            .color_index, .monochrome, .grid => numeric(0, f.check, context),
            .orientation => discrete(f.name, @intFromBool(height < width), f.check),
            .prefers_color_scheme => discrete(f.name, @backingInt(env.preferences.color_scheme), f.check),
            .prefers_reduced_motion => discrete(f.name, @intFromBool(env.preferences.is_motion_reduced), f.check),
            // A window on a desktop: a mouse that hovers and points finely,
            // a screen that updates fast and scrolls, in sRGB.
            .hover, .any_hover, .overflow_block, .overflow_inline => discrete(f.name, 1, f.check),
            .pointer, .any_pointer, .update => discrete(f.name, 2, f.check),
            .color_gamut => gamut(f.check),
            // No contrast, transparency or data preference, no forced or
            // inverted colors, a standard range, and no script.
            .prefers_contrast, .prefers_reduced_transparency, .prefers_reduced_data, .forced_colors, .inverted_colors, .dynamic_range, .scripting => discrete(f.name, 0, f.check),
            .inline_size, .block_size => .unknown,
        };
    }
};

const ContainerLeaf = struct {
    size: geometry.Size,

    fn feature(leaf: ContainerLeaf, f: Node.Feature) Truth {
        const context: values.Context = .{ .font = .{ .size = initial_font_size }, .root = .{ .size = initial_font_size } };
        const width: f64 = leaf.size.w;
        const height: f64 = leaf.size.h;
        return switch (f.name) {
            .width, .inline_size => numeric(width, f.check, context),
            .height, .block_size => numeric(height, f.check, context),
            .aspect_ratio => numeric(width / height, f.check, context),
            .orientation => discrete(f.name, @intFromBool(height < width), f.check),
            else => .unknown,
        };
    }
};

/// The initial value of `font-size`, which `em` in a query is of
/// (mediaqueries-5 §units).
const initial_font_size = 16;

/// The truth of `check` for a feature whose value is the number `value`.
fn numeric(value: f64, check: Node.Check, context: values.Context) Truth {
    return switch (check) {
        .boolean => .of(value != 0),
        .keyword => .unknown,
        .range => |range| inRange(value, range, context),
    };
}

fn inRange(value: f64, range: Node.Range, context: values.Context) Truth {
    if (range.low) |low| {
        const at = (low.value.resolve(context) orelse return .unknown).value;
        if (if (low.is_inclusive) value < at else value <= at) return .false;
    }
    if (range.high) |high| {
        const at = (high.value.resolve(context) orelse return .unknown).value;
        if (if (high.is_inclusive) value > at else value >= at) return .false;
    }
    return .true;
}

/// The truth of `check` for a discrete feature whose value is its keyword
/// at `value`.
fn discrete(name: Node.Name, value: u8, check: Node.Check) Truth {
    return switch (check) {
        .boolean => .of(!name.hasNone() or value != 0),
        .keyword => |keyword| .of(keyword == value),
        .range => .unknown,
    };
}

/// `color-gamut` holds for each gamut the screen covers, and zui draws in
/// sRGB (mediaqueries-5 §color-gamut).
fn gamut(check: Node.Check) Truth {
    return switch (check) {
        .boolean => .true,
        .keyword => |keyword| .of(keyword == 0),
        .range => .unknown,
    };
}
