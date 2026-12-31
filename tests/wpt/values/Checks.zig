//! The functions of `css/support/*-testcommon.js` of web-platform-tests, given
//! to the script of a page by the host. Each records what the page checks of a
//! value, on which element and in which state of the page, and
//! `judge.zig` decides it once the script is over. Modelled on
//! std/testing/FailingAllocator.zig, which counts what goes through it.

const std = @import("std");
const Document = @import("../Document.zig");
const Dom = @import("../Dom.zig");
const Script = @import("../Script.zig");
const inline_style = @import("../inline_style.zig");
const members = @import("../members.zig");
const Value = Script.Value;
const Error = Script.Error;
const Checks = @This();

/// What the page checks, in order. The script's arena holds it all.
list: std.ArrayList(Check) = .empty,
/// The page at each time that a check asked something of it.
states: std.ArrayList(Document) = .empty,
/// What earlier checks left in the `style` of an element.
left: std.array_hash_map.Auto(Dom.Index, std.array_hash_map.String(Left)) = .empty,
/// How many tests of the page's own ran, which nothing here decides.
others: u32 = 0,

/// What a check left for one property.
const Left = struct {
    value: []const u8,
    /// The `style` that the page had written until then.
    after: []const u8,
};

/// One test that a page makes.
pub const Check = struct {
    kind: Kind,
    /// The state of the page it is made in, as an index into `states`.
    state: u32 = 0,
    /// The element whose style it sets, or null for a new `div` in no page.
    target: ?Dom.Index = null,
    /// The declarations that `target` has before it.
    before: []const u8 = "",
    property: []const u8 = "",
    value: []const u8 = "",
    /// The texts of which one is the right answer.
    expected: []const []const u8 = &.{},
    /// How far a number may be from the right one, where the page says so.
    tolerance: ?f64 = null,
    /// The longhand that a shorthand sets, or those that it sets, one of
    /// which each `, ` parts, for `unrelated`.
    longhand: []const u8 = "",
    motion: ?*const Motion = null,
    /// Why nothing here can decide it, or null.
    unread: ?[]const u8 = null,
    /// The name that the page gives it, or what it adds to the helper's.
    title: []const u8 = "",
    title_added: []const u8 = "",

    pub const Kind = enum {
        /// The property takes the value, which means what the expected text
        /// does.
        valid,
        invalid,
        /// The value computes to the expected text on the target.
        computed,
        /// The value is used as the expected one is, and as no other.
        used,
        /// A shorthand gives a longhand the expected value.
        longhand,
        /// A shorthand leaves every other property alone.
        unrelated,
        initial,
        inherits,
        not_inherits,
        alias,
        valid_selector,
        invalid_selector,
        valid_rule,
        invalid_rule,
        /// A value between two, or two values put together.
        interpolation,
        composition,
    };
};

/// How a property moves in a check of `interpolation` or `composition`.
pub const Motion = struct {
    method: Method,
    /// Null for the keyframe that a page leaves out.
    from: ?[]const u8,
    to: ?[]const u8,
    /// How far between the two.
    at: f64,
    underlying: ?[]const u8 = null,
    behavior: ?[]const u8 = null,
    from_composition: Composition = .replace,
    to_composition: Composition = .replace,

    pub const Composition = enum { replace, add, accumulate };

    pub const Method = enum {
        transitions,
        transitions_of_all,
        discrete_transitions,
        discrete_transitions_of_all,
        animations,
        web_animations,

        /// Its name in `interpolation-testcommon.js`.
        pub fn nameOf(method: Method) []const u8 {
            return switch (method) {
                .transitions => "CSS Transitions",
                .transitions_of_all => "CSS Transitions with transition: all",
                .discrete_transitions => "CSS Transitions with transition-behavior:allow-discrete",
                .discrete_transitions_of_all => "CSS Transitions with transition-property:all and transition-behavor:allow-discrete",
                .animations => "CSS Animations",
                .web_animations => "Web Animations",
            };
        }

        /// Where a value with nothing between flips from one to the other.
        fn flipOf(method: Method) f64 {
            return switch (method) {
                .transitions, .transitions_of_all => -std.math.inf(f64),
                else => 0.5,
            };
        }
    };
};

/// What a page calls, or for `neutral_keyframe` names.
pub const Function = enum {
    test_valid_value,
    test_invalid_value,
    test_computed_value,
    computed_beyond,
    transform_close_to,
    test_pseudo_computed_value,
    test_shorthand_value,
    test_is_legacy_name_alias,
    test_is_legacy_shorthand,
    test_math_used,
    test_math_computed,
    test_math_specified,
    test_plus_infinity,
    test_minus_infinity,
    test_plus_zero,
    test_minus_zero,
    test_nan,
    set_up_fuzzy_color_test,
    fuzzy_test_computed_color,
    fuzzy_test_computed_color_property,
    fuzzy_test_valid_color,
    fuzzy_test_valid_color_property,
    assert_inherited,
    assert_not_inherited,
    test_valid_selector,
    test_valid_forgiving_selector,
    test_invalid_selector,
    test_valid_rule,
    test_invalid_rule,
    test_keyframes_name_valid,
    test_keyframes_name_invalid,
    test_interpolation,
    test_no_interpolation,
    test_not_animatable,
    test_composition,
    neutral_keyframe,
    /// A test of the page's own.
    other,
    /// What the harness needs and no check does.
    nothing,
};

pub const functions = std.StaticStringMap(Function).initComptime(.{
    .{ "test_valid_value", .test_valid_value },
    .{ "test_invalid_value", .test_invalid_value },
    .{ "test_computed_value", .test_computed_value },
    .{ "testComputedValueGreaterOrLowerThan", .computed_beyond },
    .{ "testTransformValuesCloseTo", .transform_close_to },
    .{ "test_pseudo_computed_value", .test_pseudo_computed_value },
    .{ "test_shorthand_value", .test_shorthand_value },
    .{ "test_is_legacy_name_alias", .test_is_legacy_name_alias },
    .{ "test_is_legacy_shorthand", .test_is_legacy_shorthand },
    .{ "test_math_used", .test_math_used },
    .{ "test_math_computed", .test_math_computed },
    .{ "test_math_specified", .test_math_specified },
    .{ "test_plus_infinity", .test_plus_infinity },
    .{ "test_minus_infinity", .test_minus_infinity },
    .{ "test_plus_zero", .test_plus_zero },
    .{ "test_minus_zero", .test_minus_zero },
    .{ "test_nan", .test_nan },
    .{ "set_up_fuzzy_color_test", .set_up_fuzzy_color_test },
    .{ "fuzzy_test_computed_color", .fuzzy_test_computed_color },
    .{ "fuzzy_test_computed_color_property", .fuzzy_test_computed_color_property },
    .{ "fuzzy_test_valid_color", .fuzzy_test_valid_color },
    .{ "fuzzy_test_valid_color_property", .fuzzy_test_valid_color_property },
    .{ "assert_inherited", .assert_inherited },
    .{ "assert_not_inherited", .assert_not_inherited },
    .{ "test_valid_selector", .test_valid_selector },
    .{ "test_valid_forgiving_selector", .test_valid_forgiving_selector },
    .{ "test_invalid_selector", .test_invalid_selector },
    .{ "test_valid_rule", .test_valid_rule },
    .{ "test_invalid_rule", .test_invalid_rule },
    .{ "test_keyframes_name_valid", .test_keyframes_name_valid },
    .{ "test_keyframes_name_invalid", .test_keyframes_name_invalid },
    .{ "test_interpolation", .test_interpolation },
    .{ "test_no_interpolation", .test_no_interpolation },
    .{ "test_not_animatable", .test_not_animatable },
    .{ "test_composition", .test_composition },
    .{ "neutralKeyframe", .neutral_keyframe },
    .{ "test", .other },
    .{ "promise_test", .other },
    .{ "async_test", .other },
    .{ "setup", .nothing },
    .{ "done", .nothing },
});

/// The files whose functions the host gives.
const files = [_][]const u8{
    "resources/testharness.js",
    "resources/testharnessreport.js",
    "css/support/parsing-testcommon.js",
    "css/support/computed-testcommon.js",
    "css/support/shorthand-testcommon.js",
    "css/support/numeric-testcommon.js",
    "css/support/color-testcommon.js",
    "css/support/inheritance-testcommon.js",
    "css/support/interpolation-testcommon.js",
};

/// Whether the host gives what the script file at `path` defines.
pub fn provides(path: []const u8) bool {
    return for (files) |file| {
        if (std.mem.eql(u8, path, file)) break true;
    } else false;
}

/// Whether the page that is `bytes` loads a file whose functions check values.
pub fn isPage(bytes: []const u8) bool {
    return for (files) |file| {
        if (!std.mem.startsWith(u8, file, "css/")) continue;
        if (std.mem.find(u8, bytes, file["css/".len..]) != null) break true;
    } else false;
}

/// Whether the page that is `bytes` loads the file whose functions check motions.
pub fn hasMotions(bytes: []const u8) bool {
    return std.mem.find(u8, bytes, "support/interpolation-testcommon.js") != null;
}

/// Records what a call of `function` checks.
pub fn call(checks: *Checks, script: *Script, function: Function, arguments: []const Value) Error!Value {
    const recorder: Recorder = .{ .checks = checks, .script = script };
    const first = Script.argumentAt(arguments, 0);
    const second = Script.argumentAt(arguments, 1);
    const third = Script.argumentAt(arguments, 2);
    const fourth = Script.argumentAt(arguments, 3);
    switch (function) {
        .nothing => {},
        .neutral_keyframe => return script.fail("a call of neutralKeyframe", .{}),
        .other => checks.others += 1,
        .set_up_fuzzy_color_test => return .{ .number = if (first == .undefined) 0.01 else try script.numberOf(first) },
        .test_valid_value => try recorder.valid(first, second, third, comparisonOf(fourth)),
        .fuzzy_test_valid_color => try recorder.valid(.{ .string = "color" }, first, second, if (second == .undefined) .undefined else epsilonOf(third)),
        .fuzzy_test_valid_color_property => try recorder.valid(first, second, third, if (third == .undefined) .undefined else epsilonOf(fourth)),
        .test_invalid_value => {
            const property = try recorder.propertyOf(first);
            const target = members.elementById(script, "target");
            try recorder.add(.{ .kind = .invalid, .target = target, .before = try recorder.styleBut(target, property), .property = property, .value = try script.textOf(second) });
        },
        .test_computed_value => try recorder.computed(first, second, third, comparisonOf(Script.argumentAt(arguments, 4)), fourth),
        .fuzzy_test_computed_color => try recorder.computed(.{ .string = "color" }, first, second, if (second == .undefined) .undefined else epsilonOf(third), fourth),
        .fuzzy_test_computed_color_property => try recorder.computed(first, second, third, if (third == .undefined) .undefined else epsilonOf(fourth), Script.argumentAt(arguments, 4)),
        .transform_close_to => try recorder.computed(.{ .string = "transform" }, first, third, second, .undefined),
        .computed_beyond => try recorder.unread(.computed, try recorder.propertyOf(first), "a bound of a number"),
        .test_pseudo_computed_value => try recorder.unread(.computed, try recorder.propertyOf(second), "the style of a pseudo-element"),
        .test_shorthand_value => try recorder.shorthand(first, second, third),
        .test_is_legacy_name_alias => try recorder.add(.{ .kind = .alias, .property = try script.textOf(first), .longhand = try script.textOf(second) }),
        .test_is_legacy_shorthand => try recorder.unread(.alias, try recorder.propertyOf(first), "a legacy shorthand"),
        .test_math_used, .test_math_computed, .test_math_specified => try recorder.math(function, try script.textOf(first), try script.textOf(second), third, .length),
        .test_plus_infinity => try recorder.number(try script.textOf(first), "calc(infinity)"),
        .test_minus_infinity => try recorder.number(try script.textOf(first), "calc(-infinity)"),
        .test_plus_zero => try recorder.number(try script.arena.print("calc(1 / {s})", .{try script.textOf(first)}), "calc(infinity)"),
        .test_minus_zero => try recorder.number(try script.arena.print("calc(1 / {s})", .{try script.textOf(first)}), "calc(-infinity)"),
        .test_nan => {
            const text = try script.textOf(first);
            try recorder.number(text, "calc(NaN)");
            try recorder.number(try script.arena.print("calc(-1 * {s})", .{text}), "calc(NaN)");
        },
        .assert_inherited => {
            if (second != .null and second != .undefined and !(second == .string and second.string.len == 0)) try recorder.initial(first, second);
            try recorder.inheritance(.inherits, first, third);
        },
        .assert_not_inherited => {
            try recorder.initial(first, second);
            try recorder.inheritance(.not_inherits, first, third);
        },
        .test_valid_selector, .test_valid_forgiving_selector => {
            const selector = try script.textOf(first);
            try recorder.add(.{ .kind = .valid_selector, .value = selector, .expected = if (second == .undefined or second == .null) &.{selector} else try recorder.textsOf(second) });
        },
        .test_invalid_selector => try recorder.add(.{ .kind = .invalid_selector, .value = try script.textOf(first) }),
        .test_valid_rule => {
            const rule = try script.textOf(first);
            try recorder.add(.{ .kind = .valid_rule, .value = rule, .expected = if (second == .undefined) &.{rule} else try recorder.textsOf(second) });
        },
        .test_invalid_rule => try recorder.add(.{ .kind = .invalid_rule, .value = try script.textOf(first) }),
        .test_keyframes_name_valid, .test_keyframes_name_invalid => {
            const rule = try script.arena.print("@keyframes {s} {{}}", .{try script.textOf(first)});
            const is_valid = function == .test_keyframes_name_valid;
            try recorder.add(.{
                .kind = if (is_valid) .valid_rule else .invalid_rule,
                .value = rule,
                .expected = if (is_valid) &.{rule} else &.{},
                .title = try script.arena.print("{s}: @keyframes {s} {{ }}", .{ if (is_valid) "valid" else "invalid", try script.textOf(first) }),
            });
        },
        .test_interpolation => try recorder.interpolation(first, .{ .listed = second }),
        .test_no_interpolation => try recorder.interpolation(first, .none),
        .test_not_animatable => try recorder.interpolation(first, .not_animatable),
        .test_composition => try recorder.composition(first, second),
    }
    return .undefined;
}

/// The tolerance that the `comparisonFunction` of the options `value` gives:
/// a number where the host made it, and else the function.
fn comparisonOf(value: Value) Value {
    if (value != .object) return .undefined;
    return value.object.get("comparisonFunction") orelse .undefined;
}

fn epsilonOf(value: Value) Value {
    return switch (value) {
        .undefined, .null => .{ .number = 0.01 },
        .number => |number| .{ .number = if (number == 0) 0.01 else number },
        else => value,
    };
}

const Recorder = struct {
    checks: *Checks,
    script: *Script,

    /// Records `check`, whose list of texts may be the caller's.
    fn add(recorder: Recorder, check: Check) Error!void {
        var made = check;
        made.state = try recorder.stateOf();
        made.expected = try recorder.script.arena.dupe([]const u8, check.expected);
        try recorder.checks.list.append(recorder.script.arena, made);
    }

    fn unread(recorder: Recorder, kind: Check.Kind, property: []const u8, why: []const u8) Error!void {
        try recorder.add(.{ .kind = kind, .property = property, .unread = why });
    }

    /// The page as it is now.
    fn stateOf(recorder: Recorder) Error!u32 {
        const states = &recorder.checks.states;
        const now = try recorder.script.current();
        if (states.items.len == 0 or states.items[states.items.len - 1].nodes.ptrs[0] != now.nodes.ptrs[0]) try states.append(recorder.script.arena, now.*);
        return @intCast(states.items.len - 1);
    }

    /// The property that a page names as a member of a `style`.
    fn propertyOf(recorder: Recorder, value: Value) Error![]const u8 {
        return inline_style.propertyOf(recorder.script.arena, try recorder.script.textOf(value));
    }

    fn textsOf(recorder: Recorder, value: Value) Error![]const []const u8 {
        const arena = recorder.script.arena;
        if (value != .array) return arena.dupe([]const u8, &.{try recorder.script.textOf(value)});
        const texts = try arena.alloc([]const u8, value.array.items.len);
        for (texts, value.array.items) |*text, item| text.* = try recorder.script.textOf(item);
        return texts;
    }

    /// The declarations of `target` without those that checks left for
    /// `property`.
    fn styleBut(recorder: Recorder, target: ?Dom.Index, property: []const u8) Error![]const u8 {
        const node = target orelse return "";
        const arena = recorder.script.arena;
        var text: std.ArrayList(u8) = .empty;
        var own = recorder.script.dom.attribute(node, "style") orelse "";
        const written = own;
        if (recorder.checks.left.get(node)) |all| for (all.keys(), all.values()) |name, left| {
            if (std.mem.eql(u8, name, property)) continue;
            // What the page wrote since comes after it.
            if (std.mem.startsWith(u8, written, left.after)) {
                const until = left.after.len -| (written.len - own.len);
                try text.appendSlice(arena, own[0..until]);
                own = own[until..];
            }
            try text.print(arena, "; {s}: {s}; ", .{ name, left.value });
        };
        try text.appendSlice(arena, own);
        return text.items;
    }

    /// Keeps that `target` now declares `value` for `property`.
    fn leave(recorder: Recorder, target: ?Dom.Index, property: []const u8, value: []const u8) Error!void {
        const node = target orelse return;
        const arena = recorder.script.arena;
        const entry = try recorder.checks.left.getOrPutValue(arena, node, .empty);
        // The latest goes last.
        _ = entry.value_ptr.orderedRemove(property);
        try entry.value_ptr.put(arena, property, .{ .value = value, .after = recorder.script.dom.attribute(node, "style") orelse "" });
    }

    fn valid(recorder: Recorder, property_value: Value, value: Value, expected: Value, comparison: Value) Error!void {
        const property = try recorder.propertyOf(property_value);
        const text = try recorder.script.textOf(value);
        const target = members.elementById(recorder.script, "target");
        try recorder.add(.{
            .kind = .valid,
            .target = target,
            .before = try recorder.styleBut(target, property),
            .property = property,
            .value = text,
            .expected = if (expected == .undefined) &.{text} else try recorder.textsOf(expected),
            .tolerance = if (comparison == .number) comparison.number else null,
            .unread = if (comparison != .number and comparison != .undefined) "a comparison of the page's own" else null,
        });
        try recorder.leave(target, property, text);
    }

    fn computed(recorder: Recorder, property_value: Value, value: Value, expected: Value, comparison: Value, title: Value) Error!void {
        const property = try recorder.propertyOf(property_value);
        const text = try recorder.script.textOf(value);
        const target = members.elementById(recorder.script, "target") orelse return recorder.unread(.computed, property, "no #target");
        const is_missing = expected == .undefined or expected == .null or (expected == .string and expected.string.len == 0);
        try recorder.add(.{
            .kind = .computed,
            .target = target,
            .before = try recorder.styleBut(target, property),
            .property = property,
            .value = text,
            .expected = if (is_missing) &.{text} else try recorder.textsOf(expected),
            .tolerance = if (comparison == .number) comparison.number else null,
            .unread = if (comparison != .number and comparison != .undefined) "a comparison of the page's own" else null,
            .title_added = if (title == .string) title.string else "",
        });
        try recorder.leave(target, property, text);
    }

    fn shorthand(recorder: Recorder, property_value: Value, value: Value, longhands: Value) Error!void {
        const script = recorder.script;
        const property = try recorder.propertyOf(property_value);
        const text = try script.textOf(value);
        if (longhands != .object) return script.fail("test_shorthand_value with {t}", .{longhands});
        const names = longhands.object.keys();
        for (names, longhands.object.values()) |name, expected| {
            try recorder.add(.{
                .kind = .longhand,
                .property = property,
                .value = text,
                .longhand = try inline_style.propertyOf(script.arena, name),
                .expected = try recorder.textsOf(expected),
            });
        }
        try recorder.add(.{ .kind = .unrelated, .property = property, .value = text, .longhand = try std.mem.join(script.arena, ", ", names) });
    }

    fn number(recorder: Recorder, value: []const u8, expected: []const u8) Error!void {
        try recorder.math(.test_math_used, value, expected, .undefined, .number);
    }

    const Type = enum { number, integer, length, angle, time, resolution, flex };

    /// `test_math_used` and its like, which take the property from the type of
    /// the value, `default` where the page names none.
    fn math(recorder: Recorder, function: Function, value: []const u8, expected: []const u8, options: Value, default: Type) Error!void {
        const script = recorder.script;
        var kind = default;
        var property: ?[]const u8 = null;
        var tolerance: ?f64 = null;
        var title: []const u8 = "";
        var title_added: []const u8 = "";
        var style: std.ArrayList(u8) = .empty;
        if (options == .object) {
            const fields = options.object;
            if (fields.get("type")) |name| if (name != .undefined) {
                kind = std.meta.stringToEnum(Type, try script.textOf(name)) orelse return script.fail("test_math_used of {s}", .{try script.textOf(name)});
            };
            if (fields.get("prop")) |name| if (name != .undefined) {
                property = try recorder.propertyOf(name);
            };
            if (fields.get("approx")) |approx| if (approx == .number and approx.number != 0) {
                tolerance = approx.number;
            };
            if (fields.get("msg")) |text| if (text == .string) {
                title = text.string;
            };
            if (fields.get("msgExtra")) |text| if (text == .string) {
                title_added = text.string;
            };
            if (fields.get("extraStyle")) |extra| if (extra == .object) for (extra.object.keys(), extra.object.values()) |name, given| {
                try style.print(script.arena, "{s}: {s}; ", .{ try inline_style.propertyOf(script.arena, name), try script.textOf(given) });
            };
        }
        const chosen = property orelse switch (kind) {
            .number => "scale",
            .integer => "z-index",
            .length => if (function == .test_math_used) "margin-left" else "flex-basis",
            .angle => "rotate",
            .time => "transition-delay",
            .resolution => "image-resolution",
            .flex => "grid-template-rows",
        };
        if (property == null and kind == .integer) try style.appendSlice(script.arena, "position: absolute");
        const target = members.elementById(script, "target") orelse return recorder.unread(.used, chosen, "no #target");
        // It takes every declaration away first.
        _ = recorder.checks.left.orderedRemove(target);
        script.dom.removeAttribute(target, "style");
        try recorder.add(.{
            .kind = if (function == .test_math_used) .used else .computed,
            .target = target,
            .before = style.items,
            .property = chosen,
            .value = value,
            .expected = &.{expected},
            .tolerance = tolerance,
            .title = if (title.len != 0) title else try script.arena.print("{s} should be {s}-value-equivalent to {s}", .{ value, @tagName(function)["test_math_".len..], expected }),
            .title_added = if (title.len == 0) title_added else "",
        });
    }

    fn initial(recorder: Recorder, property_value: Value, expected: Value) Error!void {
        const property = try recorder.propertyOf(property_value);
        const target = members.elementById(recorder.script, "target") orelse return recorder.unread(.initial, property, "no #target");
        try recorder.add(.{ .kind = .initial, .target = target, .before = try recorder.styleBut(target, property), .property = property, .value = "initial", .expected = try recorder.textsOf(expected) });
    }

    fn inheritance(recorder: Recorder, kind: Check.Kind, property_value: Value, other: Value) Error!void {
        const property = try recorder.propertyOf(property_value);
        const target = members.elementById(recorder.script, "target") orelse return recorder.unread(kind, property, "no #target");
        if (members.elementById(recorder.script, "container") == null) return recorder.unread(kind, property, "no #container");
        try recorder.add(.{ .kind = kind, .target = target, .before = try recorder.styleBut(target, property), .property = property, .value = try recorder.script.textOf(other) });
    }

    const Expectations = union(enum) { listed: Value, none, not_animatable };

    /// A keyframe of a page, or null for `neutralKeyframe`.
    fn keyframeOf(recorder: Recorder, value: Value) Error!?[]const u8 {
        if (value == .check and value.check == .neutral_keyframe) return null;
        return try recorder.script.textOf(value);
    }

    fn textOrNull(recorder: Recorder, options: *const std.array_hash_map.String(Value), name: []const u8) Error!?[]const u8 {
        const value = options.get(name) orelse return null;
        return if (value == .undefined) null else try recorder.script.textOf(value);
    }

    fn interpolation(recorder: Recorder, options: Value, expectations: Expectations) Error!void {
        const script = recorder.script;
        if (options != .object) return script.fail("test_interpolation with {t}", .{options});
        const fields = options.object;
        const property = try script.textOf(fields.get("property") orelse .undefined);
        const from = try recorder.keyframeOf(fields.get("from") orelse .undefined);
        const to = try recorder.keyframeOf(fields.get("to") orelse .undefined);
        const only = try recorder.textOrNull(fields, "method");
        const targets = fields.get("target_names") orelse .undefined;
        const comparison = fields.get("comparisonFunction") orelse .undefined;
        const base: Motion = .{ .method = .transitions, .from = from, .to = to, .at = 0, .underlying = try recorder.textOrNull(fields, "underlying"), .behavior = try recorder.textOrNull(fields, "behavior") };
        for (std.enums.values(Motion.Method)) |method| {
            if (expectations == .listed and (method == .discrete_transitions or method == .discrete_transitions_of_all)) continue;
            if (only) |name| if (!std.mem.eql(u8, name, method.nameOf())) continue;
            if (targets == .array) for (targets.array.items) |name| {
                if (name == .string and std.mem.eql(u8, name.string, method.nameOf())) break;
            } else continue;
            if ((method == .transitions_of_all or method == .discrete_transitions_of_all) and std.mem.startsWith(u8, property, "--")) continue;
            if (method == .web_animations and ((from != null and from.?.len == 0) or (to != null and to.?.len == 0))) continue;
            var motion = base;
            motion.method = method;
            switch (expectations) {
                .listed => |given| {
                    const own = fields.get(method.nameOf()) orelse given;
                    if (own != .array) return script.fail("test_interpolation expecting {t}", .{own});
                    for (own.array.items) |item| try recorder.expect(.interpolation, property, motion, item, comparison);
                },
                .none, .not_animatable => for ([_]f64{ -0.3, 0, 0.3, 0.5, 0.6, 1, 1.5 }) |at| {
                    motion.at = at;
                    const is_kept = expectations == .not_animatable and (method == .animations or method == .web_animations);
                    const flip = if (expectations == .not_animatable) -std.math.inf(f64) else method.flipOf();
                    const text = if (is_kept) motion.underlying else if (at < flip) from else to;
                    try recorder.move(.interpolation, property, property, motion, text, comparison);
                },
            }
        }
    }

    /// Records what `item`, one expectation of a page, says of `motion`.
    fn expect(recorder: Recorder, kind: Check.Kind, property: []const u8, motion: Motion, item: Value, comparison: Value) Error!void {
        const script = recorder.script;
        if (item != .object) return script.fail("an expectation of {t}", .{item});
        var moved = motion;
        moved.at = try script.numberOf(item.object.get("at") orelse .undefined);
        const option = item.object.get("option") orelse .undefined;
        const given = if (option == .undefined or (option == .string and option.string.len == 0)) item.object.get("expect") orelse .undefined else option;
        if (given == .object) {
            for (given.object.keys(), given.object.values()) |name, value| try recorder.move(kind, property, name, moved, try recorder.keyframeOf(value), comparison);
        } else try recorder.move(kind, property, property, moved, try recorder.keyframeOf(given), comparison);
    }

    fn move(recorder: Recorder, kind: Check.Kind, property: []const u8, measured: []const u8, motion: Motion, expected: ?[]const u8, comparison: Value) Error!void {
        // A page asks nothing of a keyframe that it leaves out.
        if (expected == null) return;
        const arena = recorder.script.arena;
        const kept = try arena.create(Motion);
        kept.* = motion;
        try recorder.add(.{
            .kind = kind,
            .property = property,
            .longhand = measured,
            .expected = &.{expected.?},
            .motion = kept,
            .tolerance = if (comparison == .number) comparison.number else null,
            .unread = if (motion.method == .web_animations) "an animation that a script starts" else if (comparison != .number and comparison != .undefined) "a comparison of the page's own" else null,
        });
    }

    fn composition(recorder: Recorder, options: Value, expectations: Value) Error!void {
        const script = recorder.script;
        if (options != .object or expectations != .array) return script.fail("test_composition with {t}", .{options});
        const fields = options.object;
        const property = try script.textOf(fields.get("property") orelse .undefined);
        const from = try recorder.endOf(fields, "From");
        const to = try recorder.endOf(fields, "To");
        for ([_]Motion.Method{ .animations, .web_animations }) |method| {
            const motion: Motion = .{
                .method = method,
                .from = from.text,
                .to = to.text,
                .at = 0,
                .underlying = try recorder.textOrNull(fields, "underlying"),
                .from_composition = from.composition,
                .to_composition = to.composition,
            };
            for (expectations.array.items) |item| try recorder.expect(.composition, property, motion, item, fields.get("comparisonFunction") orelse .undefined);
        }
    }

    fn endOf(recorder: Recorder, fields: *const std.array_hash_map.String(Value), comptime end: []const u8) Error!struct { text: ?[]const u8, composition: Motion.Composition } {
        inline for (.{ .accumulate, .add, .replace }) |way| if (fields.get(@tagName(way) ++ end)) |value| {
            return .{ .text = try recorder.keyframeOf(value), .composition = way };
        };
        return recorder.script.fail("test_composition with no {s}", .{end});
    }
};
