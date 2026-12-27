//! The examples of mediaqueries-5, css-conditional-3 and css-conditional-5,
//! parsed and evaluated, each named by the section it comes from.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const Container = @import("Container.zig");
const evaluate = @import("evaluate.zig");
const Node = @import("Node.zig");
const parse = @import("parse.zig");
const Sheet = @import("../Sheet.zig");

/// A window of 800 by 600 at scale 1, in light mode with motion.
const window: evaluate.Environment = .{ .width = 800, .height = 600 };

/// Whether `@media <prelude> {}` holds in `environment`.
fn mediaHolds(comptime prelude: []const u8, environment: evaluate.Environment) !bool {
    const source = "@media " ++ prelude ++ " {}";
    var sheet = try Sheet.parse(testing.allocator, source, null);
    defer sheet.deinit(testing.allocator);
    var room: [64]Node = undefined;
    var nodes: parse.Buffer = .{ .items = &room };
    const root = parse.media(&sheet, sheet.rules[0].prelude, &nodes);
    try testing.expect(nodes.len <= room.len);
    // A parse into no room counts as many nodes as it writes.
    var counter: parse.Buffer = .{ .items = &.{} };
    _ = parse.media(&sheet, sheet.rules[0].prelude, &counter);
    try testing.expectEqual(nodes.len, counter.len);
    return evaluate.media(room[0..nodes.len], root, environment);
}

fn expectMedia(comptime prelude: []const u8, expected: bool) !void {
    errdefer std.debug.print("@media {s}\n", .{prelude});
    try testing.expectEqual(expected, try mediaHolds(prelude, window));
}

test "media types and their combination with features, mediaqueries-5 §mq-syntax" {
    try expectMedia("screen", true);
    try expectMedia("all", true);
    try expectMedia("print", false);
    try expectMedia("speech", false);
    try expectMedia("not print", true);
    try expectMedia("not screen", false);
    try expectMedia("only screen and (color)", true);
    try expectMedia("screen and (color), projection and (color)", true);
    try expectMedia("print and (color), projection and (color)", false);
    try expectMedia("not all and (monochrome)", true);
    try expectMedia("not screen and (color), print and (color)", false);
    // An empty list holds, and an empty part of a list does not.
    try expectMedia("", true);
    try expectMedia("print, ", false);
}

test "the range context and the prefixes it replaces, mediaqueries-5 §mq-range-context and §mq-min-max" {
    try expectMedia("(width >= 600px)", true);
    try expectMedia("(min-width: 600px)", true);
    try expectMedia("(width >= 801px)", false);
    try expectMedia("(min-width: 801px)", false);
    try expectMedia("(width > 800px)", false);
    try expectMedia("(width < 800px)", false);
    try expectMedia("(width <= 800px)", true);
    try expectMedia("(max-width: 800px)", true);
    try expectMedia("(width = 800px)", true);
    try expectMedia("(width: 800px)", true);
    try expectMedia("(width: 799px)", false);
    try expectMedia("(800px = width)", true);
    try expectMedia("(600px < width)", true);
    try expectMedia("(400px <= width <= 700px)", false);
    try expectMedia("(400px <= width <= 800px)", true);
    try expectMedia("(400px <= width < 800px)", false);
    try expectMedia("(900px > width > 700px)", true);
    try expectMedia("(900px >= height > 600px)", false);
    // The two ends of a range point one way.
    try expectMedia("(400px < width > 300px)", false);
    // A prefix is no part of the range syntax.
    try expectMedia("(min-width > 300px)", false);
    // A zero length may be written with no unit.
    try expectMedia("(min-width: 0)", true);
    try expectMedia("(width > 0)", true);
}

test "lengths in queries take the initial font size and the window, mediaqueries-5 §units" {
    // 50em is 800 pixels whatever a sheet makes of the root's font size.
    try expectMedia("(width: 50em)", true);
    try expectMedia("(min-width: 50.1rem)", false);
    try expectMedia("(width: 100vw)", true);
    try expectMedia("(height: 75vw)", true);
    try expectMedia("(8in < width < 8.5in)", true);
    try expectMedia("(width: 600pt)", true);
}

test "width, height, aspect-ratio and orientation, mediaqueries-5 §width to §orientation" {
    try expectMedia("(aspect-ratio: 4/3)", true);
    try expectMedia("(aspect-ratio: 4 / 3)", true);
    try expectMedia("(min-aspect-ratio: 16/9)", false);
    try expectMedia("(aspect-ratio > 1)", true);
    try expectMedia("(orientation: landscape)", true);
    try expectMedia("(orientation: portrait)", false);
    try expectMedia("(orientation)", true);
    try testing.expect(try mediaHolds("(orientation: portrait)", .{ .width = 300, .height = 300 }));
    try testing.expect(try mediaHolds("(orientation: portrait)", .{ .width = 300, .height = 600 }));
    // A discrete feature takes no prefix, and a range feature no keyword.
    try expectMedia("(min-orientation: portrait)", false);
    try expectMedia("(width: wide)", false);
}

test "math functions in the values of features, css-values-4 §math" {
    try expectMedia("(min-width: calc(100px))", true);
    try expectMedia("(width: calc(50rem - 0px))", true);
    try expectMedia("(calc(9in + 1em) > width > min(700px, 60em))", true);
    try expectMedia("(width > calc(-1px * sign(15px - 1rem)))", true);
    // A math function is no bare zero, and has the feature's type.
    try expectMedia("(min-width: calc(0))", false);
    try expectMedia("(min-width: calc(1dppx))", false);
    try expectMedia("(resolution >= calc(2x - 96dpi))", true);
    try expectMedia("(min-resolution: calc(-1 * 2x))", true);
    try expectMedia("(min-aspect-ratio: calc(59/79))", true);
    try expectMedia("(aspect-ratio: calc(2 * 2) / 3)", true);
    try expectMedia("(min-aspect-ratio: calc(-1))", true);
    // Where an integer goes, the value rounds (§calc-range).
    try expectMedia("(grid: calc(2 * sign(16px - 1rem)))", true);
    try expectMedia("(color: calc(7.5))", true);
}

test "a ratio with zero below its slash is wider than any other, css-values-4 §ratios" {
    try expectMedia("(max-aspect-ratio: 0/0)", true);
    try expectMedia("(max-aspect-ratio: 1/0)", true);
    try expectMedia("(min-aspect-ratio: 0/0)", false);
    try expectMedia("(min-aspect-ratio: 0/1)", true);
}

test "resolution in each of its units, mediaqueries-5 §resolution" {
    try expectMedia("(resolution: 1dppx)", true);
    try expectMedia("(resolution: 96dpi)", true);
    try expectMedia("(resolution: 1x)", true);
    try expectMedia("(min-resolution: 2dppx)", false);
    try testing.expect(try mediaHolds("(min-resolution: 2dppx)", .{ .width = 800, .height = 600, .scale = 2 }));
    try testing.expect(try mediaHolds("(resolution > 150dpi)", .{ .width = 800, .height = 600, .scale = 1.75 }));
    try expectMedia("(resolution < infinite)", true);
    try expectMedia("(resolution: 1px)", false);
}

test "the preferences, mediaqueries-5 §prefers-color-scheme and §prefers-reduced-motion" {
    const dark: evaluate.Environment = .{ .width = 800, .height = 600, .preferences = .{ .color_scheme = .dark } };
    const still: evaluate.Environment = .{ .width = 800, .height = 600, .preferences = .{ .is_motion_reduced = true } };
    try expectMedia("(prefers-color-scheme: light)", true);
    try expectMedia("(prefers-color-scheme: dark)", false);
    try testing.expect(try mediaHolds("(prefers-color-scheme: dark)", dark));
    try testing.expect(!try mediaHolds("(prefers-color-scheme: light)", dark));
    // A color scheme has no value that means none.
    try expectMedia("(prefers-color-scheme)", true);
    try expectMedia("(prefers-reduced-motion: no-preference)", true);
    try expectMedia("(prefers-reduced-motion)", false);
    try testing.expect(try mediaHolds("(prefers-reduced-motion)", still));
    try testing.expect(try mediaHolds("(prefers-reduced-motion: reduce)", still));
    try expectMedia("(prefers-color-scheme: blue)", false);
}

test "less transparency, mediaqueries-5 §prefers-reduced-transparency" {
    const solid: evaluate.Environment = .{ .width = 800, .height = 600, .preferences = .{ .is_transparency_reduced = true } };
    try expectMedia("(prefers-reduced-transparency: no-preference)", true);
    try expectMedia("(prefers-reduced-transparency)", false);
    try expectMedia("(prefers-reduced-transparency: reduce)", false);
    try testing.expect(try mediaHolds("(prefers-reduced-transparency)", solid));
    try testing.expect(try mediaHolds("(prefers-reduced-transparency: reduce)", solid));
    try testing.expect(!try mediaHolds("(prefers-reduced-transparency: no-preference)", solid));
    // It is a preference of its own, and less motion is not less
    // transparency.
    try testing.expect(!try mediaHolds("(prefers-reduced-motion)", solid));
    try testing.expect(!try mediaHolds("(prefers-reduced-transparency)", .{ .width = 800, .height = 600, .preferences = .{ .is_motion_reduced = true } }));
}

test "the device features of a desktop window, mediaqueries-5 §mf-interaction and §mf-colors" {
    try expectMedia("(hover: hover)", true);
    try expectMedia("(hover)", true);
    try expectMedia("(pointer: fine)", true);
    try expectMedia("(any-pointer: coarse)", false);
    try expectMedia("(color)", true);
    try expectMedia("(min-color: 8)", true);
    try expectMedia("(monochrome)", false);
    try expectMedia("(monochrome: 0)", true);
    try expectMedia("(color-gamut: srgb)", true);
    try expectMedia("(color-gamut: p3)", false);
    try expectMedia("(grid)", false);
    try expectMedia("(forced-colors: none)", true);
    try expectMedia("(scripting: enabled)", false);
}

test "not, and and or with three values, mediaqueries-5 §evaluating" {
    try expectMedia("not (color)", false);
    try expectMedia("(not (color)) or (hover)", true);
    try expectMedia("(width > 500px) and (not (width > 900px))", true);
    try expectMedia("(color) and (hover) and (width > 900px)", false);
    // A feature zui does not know is unknown: an `or` with a true part is
    // true, an `and` with no false part unknown, and so false.
    try expectMedia("(device-posture: folded) or (min-width: 0)", true);
    try expectMedia("(device-posture: folded) and (min-width: 0)", false);
    try expectMedia("not (device-posture: folded)", false);
    try expectMedia("not ((device-posture: folded) and (width > 900px))", true);
    try expectMedia("not ((device-posture: folded) or (min-width: 0))", false);
    try expectMedia("(unknown-feature)", false);
    try expectMedia("unknown-function(1) or (color)", true);
    // `and` and `or` do not mix without parentheses.
    try expectMedia("(color) and (hover) or (grid)", false);
    try expectMedia("((color) and (hover)) or (grid)", true);
}

test "a query that does not parse is not all, and the rest of its list stands, mediaqueries-5 §error-handling" {
    try expectMedia("(example, all,), speech", false);
    try expectMedia("&test, screen", true);
    try expectMedia("screen and (min-width: 1px) or (color)", false);
    try expectMedia("screen, print and", true);
    try expectMedia("and, all", true);
    try expectMedia("not and (color)", false);
    try expectMedia("(color) (hover)", false);
    try expectMedia("all and", false);
}

/// Answers each query with the one container it was built with.
const OneContainer = struct {
    container: Container,
    size: geometry.Size,
    is_vertical: bool = false,

    pub fn find(one: OneContainer, wanted: Node.Container) ?evaluate.Found {
        return if (one.container.answers(wanted, one.is_vertical)) .{ .size = one.size, .is_vertical = one.is_vertical } else null;
    }

    /// It declares no custom property.
    pub fn matchesStyle(_: OneContainer, _: evaluate.Found, _: Node.StyleFeature) bool {
        return false;
    }
};

fn containerHolds(comptime prelude: []const u8, finder: anytype) !bool {
    const source = "@container " ++ prelude ++ " {}";
    var sheet = try Sheet.parse(testing.allocator, source, null);
    defer sheet.deinit(testing.allocator);
    var room: [64]Node = undefined;
    var nodes: parse.Buffer = .{ .items = &room };
    const root = parse.container(&sheet, sheet.rules[0].prelude, &nodes);
    try testing.expect(nodes.len <= room.len);
    return evaluate.container(room[0..nodes.len], root, finder);
}

fn named(kind: Container.Kind, comptime names: []const []const u8) Container {
    var container: Container = .{ .kind = kind };
    for (names) |name| {
        container.names[container.names_len] = parse.atom(name);
        container.names_len += 1;
    }
    return container;
}

test "size queries against a container, css-conditional-5 §container-rule and §size-container" {
    const card: OneContainer = .{ .container = named(.inline_size, &.{"card"}), .size = .{ .w = 500, .h = 200 } };
    try testing.expect(try containerHolds("(inline-size > 30em)", card));
    try testing.expect(!try containerHolds("(inline-size > 40em)", card));
    try testing.expect(try containerHolds("(width >= 500px)", card));
    try testing.expect(try containerHolds("(400px < width < 600px)", card));
    try testing.expect(try containerHolds("card (width > 400px)", card));
    try testing.expect(!try containerHolds("sidebar (width > 400px)", card));
    try testing.expect(try containerHolds("card", card));
    try testing.expect(!try containerHolds("sidebar", card));
    // Down its lines a vertical one has its height.
    const tall: OneContainer = .{ .container = named(.inline_size, &.{"card"}), .size = .{ .w = 200, .h = 500 }, .is_vertical = true };
    try testing.expect(try containerHolds("(inline-size: 500px)", tall));
    try testing.expect(try containerHolds("(height: 500px)", tall));
    try testing.expect(!try containerHolds("(width: 200px)", tall));
    try testing.expect(!try containerHolds("(block-size: 200px)", tall));
    // An inline-size container answers no query of its height.
    try testing.expect(!try containerHolds("(height < 1000px)", card));
    try testing.expect(!try containerHolds("(width > 400px) and (height > 100px)", card));
    try testing.expect(!try containerHolds("(orientation: landscape)", card));
    const box: OneContainer = .{ .container = named(.size, &.{ "layout", "card" }), .size = .{ .w = 500, .h = 200 } };
    try testing.expect(try containerHolds("(width > 400px) and (height > 100px)", box));
    try testing.expect(try containerHolds("(orientation: landscape)", box));
    try testing.expect(try containerHolds("(aspect-ratio: 5/2)", box));
    try testing.expect(try containerHolds("layout (block-size: 200px)", box));
    try testing.expect(try containerHolds("not (width < 400px)", box));
    try testing.expect(try containerHolds("sidebar (width > 1px), layout (width > 1px)", box));
    // A container of `normal` answers no size query.
    const plain: OneContainer = .{ .container = named(.normal, &.{"card"}), .size = .{ .w = 500, .h = 200 } };
    try testing.expect(!try containerHolds("card (width > 1px)", plain));
    try testing.expect(try containerHolds("card", plain));
}

test "what a container query leaves unknown or refuses, css-conditional-5 §container-rule" {
    const box: OneContainer = .{ .container = named(.size, &.{"card"}), .size = .{ .w = 500, .h = 200 } };
    // A `style()` query of a property the container does not declare is
    // false.
    try testing.expect(!try containerHolds("card (width > 400px) and style(--responsive: true)", box));
    try testing.expect(try containerHolds("card (width > 400px) or style(--responsive: true)", box));
    // A media feature is no size feature.
    try testing.expect(!try containerHolds("(color)", box));
    // `none`, `and` and `or` name no container, and a prelude that does not
    // parse is never true.
    try testing.expect(!try containerHolds("none (width > 1px)", box));
    try testing.expect(!try containerHolds("card card (width > 1px)", box));
    try testing.expect(!try containerHolds("(width > 1px) (height > 1px)", box));
}

/// A container 500 by 200 that declares `--theme: dark` and
/// `--responsive: true`, and can scroll down from where it stands.
const Styled = struct {
    sheet: *const Sheet,
    /// The tokens of the declarations of the sheet's first rule.
    declarations: []const Sheet.Declaration,
    container: Container = named(.size, &.{"card"}),

    pub fn find(styled: Styled, wanted: Node.Container) ?evaluate.Found {
        if (!wanted.isStyleOnly() and !styled.container.answers(wanted, false)) return null;
        return .{ .size = .{ .w = 500, .h = 200 }, .scrollable = .{ .bottom = true } };
    }

    pub fn matchesStyle(styled: Styled, _: evaluate.Found, feature: Node.StyleFeature) bool {
        for (styled.declarations) |d| {
            if (!std.mem.eql(u8, styled.sheet.tokenText(d.name), styled.sheet.tokenText(feature.name))) continue;
            if (!feature.has_value) return true;
            return std.mem.eql(u8, styled.sheet.rangeText(d.value), styled.sheet.rangeText(feature.value));
        }
        return false;
    }
};

fn styledHolds(comptime prelude: []const u8, is_scroll_state: bool) !bool {
    const source = ".c { --theme: dark; --responsive: true }\n@container " ++ prelude ++ " {}";
    var sheet = try Sheet.parse(testing.allocator, source, null);
    defer sheet.deinit(testing.allocator);
    var room: [64]Node = undefined;
    var nodes: parse.Buffer = .{ .items = &room };
    const root = parse.container(&sheet, sheet.rules[1].prelude, &nodes);
    try testing.expect(nodes.len <= room.len);
    var counter: parse.Buffer = .{ .items = &.{} };
    _ = parse.container(&sheet, sheet.rules[1].prelude, &counter);
    try testing.expectEqual(nodes.len, counter.len);
    var styled: Styled = .{ .sheet = &sheet, .declarations = sheet.declarations[0..2] };
    styled.container.is_scroll_state = is_scroll_state;
    return evaluate.container(room[0..nodes.len], root, styled);
}

test "style queries of custom properties, css-conditional-5 §style-container" {
    // The examples of §style-container.
    try testing.expect(try styledHolds("style(--responsive: true)", false));
    try testing.expect(try styledHolds("style(--responsive:   true )", false));
    try testing.expect(!try styledHolds("style(--responsive: false)", false));
    try testing.expect(try styledHolds("card style(--theme: dark) and (width > 400px)", false));
    try testing.expect(!try styledHolds("card style(--theme: dark) and (width > 600px)", false));
    // A custom property in a boolean context holds where it has a value.
    try testing.expect(try styledHolds("style(--theme)", false));
    try testing.expect(!try styledHolds("style(--accent)", false));
    try testing.expect(try styledHolds("style((--theme: dark) and (--responsive: true))", false));
    try testing.expect(try styledHolds("style((--theme: light) or (--responsive: true))", false));
    try testing.expect(try styledHolds("style(not (--theme: light))", false));
    try testing.expect(try styledHolds("not style(--theme: light)", false));
    // A property that is not custom is unknown, as browsers read it.
    try testing.expect(!try styledHolds("style(color: red)", false));
    try testing.expect(!try styledHolds("not style(color: red)", false));
}

test "scroll-state queries, css-conditional-5 §scroll-state-container" {
    try testing.expect(try styledHolds("scroll-state(scrollable: bottom)", true));
    try testing.expect(try styledHolds("scroll-state(scrollable: block-end)", true));
    try testing.expect(try styledHolds("scroll-state(scrollable: y)", true));
    try testing.expect(try styledHolds("scroll-state(scrollable)", true));
    try testing.expect(!try styledHolds("scroll-state(scrollable: top)", true));
    try testing.expect(!try styledHolds("scroll-state(scrollable: x)", true));
    try testing.expect(!try styledHolds("scroll-state(scrollable: none)", true));
    try testing.expect(try styledHolds("scroll-state((scrollable: bottom) and (not (scrollable: top)))", true));
    // zui does not snap, and a container that no inset moves is stuck
    // nowhere.
    try testing.expect(try styledHolds("scroll-state(snapped: none)", true));
    try testing.expect(!try styledHolds("scroll-state(snapped: x)", true));
    try testing.expect(!try styledHolds("scroll-state(stuck: top)", true));
    try testing.expect(try styledHolds("not scroll-state(stuck: top)", true));
    try testing.expect(try styledHolds("scroll-state(stuck: none)", true));
    // Only a container whose type says `scroll-state` answers one, and a
    // size feature is no feature of one.
    try testing.expect(!try styledHolds("scroll-state(scrollable: bottom)", false));
    try testing.expect(!try styledHolds("scroll-state(width > 1px)", true));
}

test "container-type, container-name and container, css-conditional-5 §container-type to §container-shorthand" {
    var sheet = try Sheet.parse(testing.allocator,
        \\.a { container-type: inline-size; container-name: card main; container: layout / size; container-type: normal }
        \\.b { container-type: size inline-size; container-name: none; container-name: and; container: x / scroll-state }
    , null);
    defer sheet.deinit(testing.allocator);
    const d = sheet.declarations;
    try testing.expectEqual(Container.Kind.inline_size, Container.parseKind(&sheet, d[0].value));
    const names = Container.parseNames(&sheet, d[1].value).?;
    try testing.expect(names.hasName(parse.atom("card")) and names.hasName(parse.atom("main")));
    const both = Container.parseShorthand(&sheet, d[2].value).?;
    try testing.expectEqual(Container.Kind.size, both.kind);
    try testing.expect(both.hasName(parse.atom("layout")));
    try testing.expectEqual(Container.Kind.normal, Container.parseKind(&sheet, d[3].value));
    try testing.expectEqual(null, Container.parseKind(&sheet, d[4].value));
    try testing.expectEqual(0, Container.parseNames(&sheet, d[5].value).?.names_len);
    try testing.expectEqual(null, Container.parseNames(&sheet, d[6].value));
    try testing.expectEqual(Container.Kind.normal, Container.parseShorthand(&sheet, d[7].value).?.kind);
    try testing.expect(Container.parseShorthand(&sheet, d[7].value).?.is_scroll_state);
    try testing.expect(!Container.parseType(&sheet, d[0].value).?.is_scroll_state);
}

test "what contain and a container's type contain, css-contain-3 §contain-property and css-conditional-5 §container-type" {
    var sheet = try Sheet.parse(testing.allocator,
        \\.a { contain: size; contain: inline-size layout; contain: strict; contain: content;
        \\  contain: none; contain: paint style; contain: size inline-size; contain: layout layout;
        \\  contain: none size; contain: 4px }
    , null);
    defer sheet.deinit(testing.allocator);
    const Contain = @import("../../Tape.zig").RareLayout.Contain;
    const d = sheet.declarations;
    const expected = [_]?Contain{
        .{ .size = .size },
        .{ .size = .inline_size, .layout = true },
        .{ .size = .size, .layout = true, .paint = true, .style = true },
        .{ .layout = true, .paint = true, .style = true },
        .none,
        .{ .paint = true, .style = true },
        null,
        null,
        null,
        null,
    };
    for (d, expected) |declaration, contain| try testing.expectEqual(contain, Container.parseContain(&sheet, declaration.value));
    // The more of the two: a container of size type has size containment
    // whatever `contain` says, and one of inline-size type with `contain:
    // size` has size containment.
    try testing.expectEqual(Contain{ .size = .size, .style = true, .context = true }, Container.both(.none, Container.Kind.size.containment()));
    try testing.expectEqual(Contain{ .size = .size, .paint = true, .style = true, .context = true }, Container.both(.{ .size = .size, .paint = true }, Container.Kind.inline_size.containment()));
    try testing.expectEqual(Contain{ .size = .inline_size, .style = true, .context = true }, Container.both(.none, Container.Kind.inline_size.containment()));
    try testing.expectEqual(Contain.none, Container.both(.none, Container.Kind.normal.containment()));
}

test "which margins margin-trim cuts, css-box-4 §margin-trim" {
    var sheet = try Sheet.parse(testing.allocator,
        \\.a { margin-trim: none; margin-trim: block; margin-trim: block-start; margin-trim: block-end;
        \\  margin-trim: BLOCK-END block-start; margin-trim: inline; margin-trim: block block-end;
        \\  margin-trim: block-start block-start; margin-trim: none block-end; margin-trim: 0 }
    , null);
    defer sheet.deinit(testing.allocator);
    const Contain = @import("../../Tape.zig").RareLayout.Contain;
    const block: Contain = .{ .trims_start = true, .trims_end = true };
    const expected = [_]?Contain{ .none, block, .{ .trims_start = true }, .{ .trims_end = true }, block, null, null, null, null, null };
    for (sheet.declarations, expected) |declaration, trim| try testing.expectEqual(trim, Container.parseTrim(&sheet, declaration.value));
}

/// Supports the properties named in `supported`, and everything else but the
/// technologies of fonts.
const Decider = struct {
    supported: []const []const u8,

    pub fn declaration(decider: Decider, sheet: *const Sheet, name: u32, _: Sheet.Range) bool {
        for (decider.supported) |property| {
            if (std.mem.eql(u8, sheet.tokenText(name), property)) return true;
        }
        return false;
    }

    pub const atRule = selector;
    pub const fontFormat = selector;

    pub fn fontTech(_: Decider, _: *const Sheet, _: Sheet.Range) bool {
        return false;
    }

    pub fn selector(_: Decider, _: *const Sheet, _: Sheet.Range) bool {
        return true;
    }
};

fn supportsHolds(comptime prelude: []const u8) !bool {
    const source = "@supports " ++ prelude ++ " {}";
    var sheet = try Sheet.parse(testing.allocator, source, null);
    defer sheet.deinit(testing.allocator);
    var room: [64]Node = undefined;
    var nodes: parse.Buffer = .{ .items = &room };
    const decider: Decider = .{ .supported = &.{ "display", "transform", "transition-property", "--foo" } };
    const root = parse.supports(&sheet, sheet.rules[0].prelude, &nodes, decider);
    return evaluate.supports(room[0..nodes.len], root);
}

test "feature queries, css-conditional-3 §at-supports and css-conditional-4 §at-supports-ext" {
    try testing.expect(try supportsHolds("(display: flex)"));
    try testing.expect(!try supportsHolds("(column-count: 2)"));
    try testing.expect(try supportsHolds("not (column-count: 2)"));
    try testing.expect(try supportsHolds("((transition-property: color) or (animation-name: foo)) and (transform: rotate(10deg))"));
    try testing.expect(!try supportsHolds("(transition-property: color) and (animation-name: foo)"));
    try testing.expect(try supportsHolds("not (not (transform: rotate(1deg)))"));
    try testing.expect(try supportsHolds("(--foo: green)"));
    try testing.expect(try supportsHolds("selector(A > B)"));
    // A condition with no parentheses, mixed operators and an unknown
    // function are false.
    try testing.expect(!try supportsHolds("display: flex"));
    try testing.expect(!try supportsHolds("(display: flex) and (display: grid) or (column-count: 2)"));
    try testing.expect(!try supportsHolds("font-tech(color-COLRv1)"));
    try testing.expect(try supportsHolds("at-rule(@media) and font-format(woff)"));
    try testing.expect(!try supportsHolds("named-feature(x)"));
    try testing.expect(!try supportsHolds("(display)"));
    try testing.expect(!try supportsHolds("(display:)"));
}

test "the features of mediaqueries-5 that a window answers, with scan and display-mode" {
    try expectMedia("(scan: progressive)", true);
    try expectMedia("(scan: interlace)", false);
    try expectMedia("(scan)", true);
    try expectMedia("(display-mode: standalone)", true);
    try expectMedia("(display-mode: browser)", false);
    try expectMedia("(environment-blending: opaque)", true);
    try expectMedia("(environment-blending)", false);
    try expectMedia("(nav-controls: back)", false);
    try expectMedia("(nav-controls)", false);
    try expectMedia("(video-color-gamut: srgb)", true);
    try expectMedia("(video-color-gamut: p3)", false);
    try expectMedia("(video-dynamic-range: standard)", true);
    try expectMedia("(video-dynamic-range: high)", false);
    try expectMedia("(horizontal-viewport-segments: 1)", true);
    try expectMedia("(vertical-viewport-segments > 1)", false);
    try expectMedia("(min-horizontal-viewport-segments: 1)", true);
    // Not a feature of any of them.
    try expectMedia("(device-posture: folded)", false);
    try expectMedia("not (device-posture: folded)", false);
}

/// Whether the `@media` rule that ends `source` holds in the window, read
/// with the `@custom-media` rules before it.
fn customHolds(comptime source: [:0]const u8) !bool {
    var sheet = try Sheet.parse(testing.allocator, source, null);
    defer sheet.deinit(testing.allocator);
    var room: [64]Node = undefined;
    var nodes: parse.Buffer = .{ .items = &room };
    const last = sheet.rules[sheet.rules.len - 1];
    const root = parse.media(&sheet, last.prelude, &nodes);
    try testing.expect(nodes.len <= room.len);
    return evaluate.media(room[0..nodes.len], root, window);
}

test "a custom media query stands for the query list its @custom-media rule gives, mediaqueries-5 §custom-mq" {
    const definitions =
        \\@custom-media --narrow (max-width: 600px);
        \\@custom-media --wide (min-width: 601px), print;
        \\@custom-media --landscape-wide (--wide) and (orientation: landscape);
        \\@custom-media --yes true;
        \\@custom-media --no false;
        \\@custom-media --redefined (min-width: 9000px);
        \\@custom-media --redefined (min-width: 1px);
        \\@custom-media --loop (--loop2) or (width > 0px);
        \\@custom-media --loop2 (--loop);
        \\
    ;
    try testing.expect(!try customHolds(definitions ++ "@media (--narrow) {}"));
    try testing.expect(try customHolds(definitions ++ "@media (--wide) {}"));
    try testing.expect(try customHolds(definitions ++ "@media not (--narrow) {}"));
    try testing.expect(try customHolds(definitions ++ "@media screen and (--landscape-wide) {}"));
    try testing.expect(try customHolds(definitions ++ "@media (--yes) and (color) {}"));
    try testing.expect(!try customHolds(definitions ++ "@media (--no) {}"));
    // The last rule of a name wins.
    try testing.expect(try customHolds(definitions ++ "@media (--redefined) {}"));
    // A name no rule defines, and names that lead back to themselves.
    try testing.expect(!try customHolds(definitions ++ "@media (--undefined) {}"));
    try testing.expect(!try customHolds(definitions ++ "@media (--loop) {}"));
    try testing.expect(!try customHolds(definitions ++ "@media (--loop2) {}"));
    // Names are case-sensitive, as every dashed ident is.
    try testing.expect(!try customHolds(definitions ++ "@media (--WIDE) {}"));
}
