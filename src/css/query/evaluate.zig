//! Evaluates the conditions `parse.zig` reads: a media query list against
//! what a window is (`Environment`), a container condition against the
//! query container it finds, its size, its custom properties and how it
//! can scroll, and a `@supports` condition from what was decided when the
//! sheet was read.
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
/// mediaqueries-5 §mf-user-preferences read. A desktop says it, and an app
/// may choose some of it over the desktop's, as `Choice` does.
pub const Preferences = struct {
    color_scheme: ColorScheme = .light,
    /// Whether the user asked for less motion: `prefers-reduced-motion`.
    is_motion_reduced: bool = false,
    /// Whether the user asked for solid surfaces in place of see-through
    /// ones: `prefers-reduced-transparency`. No portal key says it, so an
    /// app that offers the setting chooses it.
    is_transparency_reduced: bool = false,
    /// `prefers-contrast`.
    contrast: Contrast = .no_preference,
    /// The color the user picked for what asks for attention, or null for
    /// none. No media feature reads it, so a change of it alone restyles
    /// nothing.
    accent_color: ?geometry.Color = null,
    /// How many times its size the user asked text be drawn, which GNOME
    /// calls `text-scaling-factor`. No media feature reads it, so a change
    /// of it alone restyles nothing: the window's text system multiplies
    /// the size of each font by it and lays its text out again.
    text_scale: f32 = 1,

    pub const ColorScheme = enum(u1) { light, dark };

    /// The keywords of `prefers-contrast` in the order `Node.Name.keywords`
    /// lists them.
    pub const Contrast = enum(u2) { no_preference, more, less, custom };

    /// What an app chooses over the preferences a desktop says. A null
    /// field follows the desktop's, as a null field of
    /// `std.Build.Module.CreateOptions` (std/Build/Module.zig) takes what
    /// the module inherits.
    pub const Choice = struct {
        color_scheme: ?ColorScheme = null,
        is_motion_reduced: ?bool = null,
        is_transparency_reduced: ?bool = null,
        contrast: ?Contrast = null,
        accent_color: ?geometry.Color = null,
        text_scale: ?f32 = null,

        /// The choice of every preference that `preferences` holds, so that
        /// a desktop changes none of them. A null accent color still
        /// follows the desktop's.
        pub fn all(preferences: Preferences) Choice {
            return .{
                .color_scheme = preferences.color_scheme,
                .is_motion_reduced = preferences.is_motion_reduced,
                .is_transparency_reduced = preferences.is_transparency_reduced,
                .contrast = preferences.contrast,
                .accent_color = preferences.accent_color,
                .text_scale = preferences.text_scale,
            };
        }

        /// The preferences that follow from `desktop` with this choice
        /// over it.
        pub fn over(choice: Choice, desktop: Preferences) Preferences {
            return .{
                .color_scheme = choice.color_scheme orelse desktop.color_scheme,
                .is_motion_reduced = choice.is_motion_reduced orelse desktop.is_motion_reduced,
                .is_transparency_reduced = choice.is_transparency_reduced orelse desktop.is_transparency_reduced,
                .contrast = choice.contrast orelse desktop.contrast,
                .accent_color = choice.accent_color orelse desktop.accent_color,
                .text_scale = choice.text_scale orelse desktop.text_scale,
            };
        }
    };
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

    /// Whether a media query reads the two as one. The accent color and
    /// the text scale are no part of that.
    pub fn eql(a: Environment, b: Environment) bool {
        return a.width == b.width and a.height == b.height and a.scale == b.scale and
            a.preferences.color_scheme == b.preferences.color_scheme and
            a.preferences.is_motion_reduced == b.preferences.is_motion_reduced and
            a.preferences.is_transparency_reduced == b.preferences.is_transparency_reduced and
            a.preferences.contrast == b.preferences.contrast;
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

/// What a finder says of the query container it found.
pub const Found = struct {
    /// The size of its content box, or null before its first layout.
    size: ?geometry.Size = null,
    /// Where it can scroll to, for a `scroll-state()` query.
    scrollable: Scrollable = .{},
    /// How far its scrollport moves it from where it lies in flow, for a
    /// `scroll-state()` query of `stuck`: zero unless it is sticky.
    stuck: geometry.Point = .{},
    /// Which element it is, as the finder names it, for a `style()` query.
    element: u64 = 0,
};

/// The directions a scroll container can scroll in from where it stands.
pub const Scrollable = struct {
    top: bool = false,
    right: bool = false,
    bottom: bool = false,
    left: bool = false,
};

/// Finds the query container each container condition asks for, by
/// `finder.find(wanted)`, which returns what `Found` holds of it, or null
/// when no ancestor is a container that answers `wanted`, a
/// `Node.Container`. A `style()` feature asks `finder.matchesStyle(found,
/// feature)` whether the found container's custom property matches.
pub fn container(nodes: []const Node, root: u32, finder: anytype) bool {
    var at = nodes[root].first;
    while (at != Node.none) : (at = nodes[at].next) {
        const node = nodes[at];
        switch (node.tag) {
            .known => if (node.data.known) return true,
            .container => {
                const found = finder.find(node.data.container) orelse continue;
                if (node.first == Node.none) return true;
                const leaf: ContainerLeaf(@TypeOf(finder)) = .{ .finder = finder, .found = found };
                if (walk(nodes, node.first, leaf) == .true) return true;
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
        .style_feature => return leaf.styleFeature(node.data.style_feature),
        .known => return .of(node.data.known),
        // The media query list of a custom media query, which holds where
        // one of its queries holds (mediaqueries-5 §custom-mq).
        .list => {
            var truth: Truth = .false;
            var at = node.first;
            while (at != Node.none) : (at = nodes[at].next) truth = truth.orWith(walk(nodes, at, leaf));
            return truth;
        },
        .media_query => {
            const query = node.data.media_query;
            var truth: Truth = .of(query.media_type.matches());
            if (node.first != Node.none) truth = truth.andWith(walk(nodes, node.first, leaf));
            return if (query.is_negated) truth.negate() else truth;
        },
        .unknown, .container => return .unknown,
    }
}

const SupportsLeaf = struct {
    fn feature(_: SupportsLeaf, _: Node.Feature) Truth {
        return .unknown;
    }

    fn styleFeature(_: SupportsLeaf, _: Node.StyleFeature) Truth {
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
            // One segment of the window each way, as a window that no
            // fold or hinge divides has (mediaqueries-5 §mf-viewport-segments).
            .horizontal_viewport_segments, .vertical_viewport_segments => numeric(1, f.check, context),
            .orientation => discrete(f.name, @intFromBool(height < width), f.check),
            .prefers_color_scheme => discrete(f.name, @backingInt(env.preferences.color_scheme), f.check),
            .prefers_reduced_motion => discrete(f.name, @intFromBool(env.preferences.is_motion_reduced), f.check),
            .prefers_reduced_transparency => discrete(f.name, @intFromBool(env.preferences.is_transparency_reduced), f.check),
            .prefers_contrast => discrete(f.name, @backingInt(env.preferences.contrast), f.check),
            // A window on a desktop: a mouse that hovers and points finely,
            // a screen that updates fast and scrolls, in sRGB.
            .hover, .any_hover, .overflow_block, .overflow_inline => discrete(f.name, 1, f.check),
            .pointer, .any_pointer, .update => discrete(f.name, 2, f.check),
            .color_gamut, .video_color_gamut => gamut(f.check),
            // A window of its own, on a screen that draws whole frames,
            // seen as it is drawn, with no browser's back button around it.
            .display_mode => discrete(f.name, 1, f.check),
            .scan => discrete(f.name, 1, f.check),
            .environment_blending, .nav_controls, .video_dynamic_range => discrete(f.name, 0, f.check),
            // No data preference, no forced or inverted colors, a standard
            // range, and no script.
            .prefers_reduced_data, .forced_colors, .inverted_colors, .dynamic_range, .scripting => discrete(f.name, 0, f.check),
            .inline_size, .block_size, .scrollable, .stuck, .snapped => .unknown,
        };
    }

    fn styleFeature(_: MediaLeaf, _: Node.StyleFeature) Truth {
        return .unknown;
    }
};

fn ContainerLeaf(comptime Finder: type) type {
    return struct {
        finder: Finder,
        found: Found,

        const Self = @This();

        fn feature(leaf: Self, f: Node.Feature) Truth {
            switch (f.name) {
                .scrollable => return scrollable(leaf.found.scrollable, f.check),
                // zui has no scroll snapping.
                .snapped => return discrete(f.name, 0, f.check),
                .stuck => return stuck(leaf.found.stuck, f.check),
                else => {},
            }
            const size = leaf.found.size orelse return .unknown;
            const context: values.Context = .{ .font = .{ .size = initial_font_size }, .root = .{ .size = initial_font_size } };
            const width: f64 = size.w;
            const height: f64 = size.h;
            return switch (f.name) {
                .width, .inline_size => numeric(width, f.check, context),
                .height, .block_size => numeric(height, f.check, context),
                .aspect_ratio => numeric(width / height, f.check, context),
                .orientation => discrete(f.name, @intFromBool(height < width), f.check),
                else => .unknown,
            };
        }

        fn styleFeature(leaf: Self, f: Node.StyleFeature) Truth {
            return .of(leaf.finder.matchesStyle(leaf.found, f));
        }
    };
}

/// The truth of a check of `stuck` (css-conditional-5 §stuck), whose
/// keywords `Node.Name.keywords` lists, for a container that its insets
/// move by `offset`: a sticky element is stuck to the edge whose inset
/// moves it, which pushes it down from the top, up from the bottom, right
/// from the left and left from the right. zui's inline axis is the
/// horizontal one, and its block axis runs down.
fn stuck(offset: geometry.Point, check: Node.Check) Truth {
    const top = offset.y > 0;
    const bottom = offset.y < 0;
    const left = offset.x > 0;
    const right = offset.x < 0;
    return switch (check) {
        .boolean => .of(top or bottom or left or right),
        .range => .unknown,
        .keyword => |keyword| .of(switch (keyword) {
            0 => !(top or bottom or left or right),
            1, 5 => top,
            2, 8 => right,
            3, 7 => bottom,
            4, 6 => left,
            else => false,
        }),
    };
}

/// The truth of a check of `scrollable` (css-conditional-5 §scrollable),
/// whose keywords `Node.Name.keywords` lists. zui's inline axis is the
/// horizontal one, and its block axis runs down.
fn scrollable(can: Scrollable, check: Node.Check) Truth {
    const any = can.top or can.right or can.bottom or can.left;
    return switch (check) {
        .boolean => .of(any),
        .range => .unknown,
        .keyword => |keyword| .of(switch (keyword) {
            0 => !any,
            1, 5 => can.top,
            2, 8 => can.right,
            3, 7 => can.bottom,
            4, 6 => can.left,
            9, 12 => can.left or can.right,
            10, 11 => can.top or can.bottom,
            else => false,
        }),
    };
}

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

const testing = @import("std").testing;

/// Whether `@media <prelude> {}` holds in `environment`.
fn mediaHolds(comptime prelude: []const u8, environment: Environment) !bool {
    const Sheet = @import("../Sheet.zig");
    const parse = @import("parse.zig");
    var sheet = try Sheet.parse(testing.allocator, "@media " ++ prelude ++ " {}", null);
    defer sheet.deinit(testing.allocator);
    var room: [16]Node = undefined;
    var nodes: parse.Buffer = .{ .items = &room };
    const root = parse.media(&sheet, sheet.rules[0].prelude, &nodes);
    return media(room[0..nodes.len], root, environment);
}

test "prefers-contrast reads the contrast the user asked for (mediaqueries-5 §prefers-contrast)" {
    const plain: Environment = .{ .width = 800, .height = 600 };
    const more: Environment = .{ .width = 800, .height = 600, .preferences = .{ .contrast = .more } };
    try testing.expect(try mediaHolds("(prefers-contrast: no-preference)", plain));
    try testing.expect(!try mediaHolds("(prefers-contrast)", plain));
    try testing.expect(try mediaHolds("(prefers-contrast: more)", more));
    try testing.expect(try mediaHolds("(prefers-contrast)", more));
    try testing.expect(!try mediaHolds("(prefers-contrast: less)", more));
    try testing.expect(!plain.eql(more));
}

test "an app's choice holds over the desktop's preferences, field by field" {
    const desktop: Preferences = .{ .color_scheme = .dark, .is_motion_reduced = true, .contrast = .more, .accent_color = .rgb(0x3584e4) };
    try testing.expectEqual(desktop, (Preferences.Choice{}).over(desktop));
    const light = (Preferences.Choice{ .color_scheme = .light }).over(desktop);
    try testing.expectEqual(.light, light.color_scheme);
    try testing.expect(light.is_motion_reduced);
    try testing.expectEqual(.more, light.contrast);
    try testing.expectEqual(desktop.accent_color, light.accent_color);
    // A choice of all of them leaves the desktop nothing but an accent
    // color the app did not pick.
    const all: Preferences.Choice = .all(.{});
    try testing.expectEqual(Preferences{ .accent_color = desktop.accent_color }, all.over(desktop));
}

test "an accent color or a text scale alone changes nothing a media query reads" {
    const plain: Environment = .{ .width = 800, .height = 600 };
    const accented: Environment = .{ .width = 800, .height = 600, .preferences = .{ .accent_color = .rgb(0xe01b24) } };
    try testing.expect(plain.eql(accented));
    const scaled: Environment = .{ .width = 800, .height = 600, .preferences = .{ .text_scale = 1.5 } };
    try testing.expect(plain.eql(scaled));
}
