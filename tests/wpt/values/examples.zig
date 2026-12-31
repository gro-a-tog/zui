//! Tests of `Checks.zig` and `judge.zig`: small pages, and what each of their
//! checks comes to. Every kind of check has a value that is right beside one
//! made wrong. Modelled on std/zon/parse.zig, whose tests give a text and what
//! comes of it.

const std = @import("std");
const testing = std.testing;
const zui = @import("zui");
const Checks = @import("Checks.zig");
const judge = @import("judge.zig");
const Script = @import("../Script.zig");
const html = @import("../html.zig");
const Verdict = judge.Verdict;

/// Checks what the page whose body is `body` and whose script is `script` comes
/// to, check by check.
fn expectOf(body: []const u8, script: []const u8, expected: []const Verdict) !void {
    return expectFrom(.before_change, body, script, expected);
}

/// `expectOf` for transitions that start as `start` says.
fn expectFrom(start: judge.Start, body: []const u8, script: []const u8, expected: []const Verdict) !void {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const document = try html.parse(arena, try std.mem.concat(arena, u8, &.{ "<!DOCTYPE html><body>", body, "<script>", script, "</script>" }));
    var checks: Checks = .{};
    if (try Script.runChecks(testing.allocator, arena, testing.io, .cwd(), "css/a/b.html", &document, &checks)) |why| {
        std.debug.print("unread: {s}\n", .{why});
        return error.TestUnexpectedResult;
    }
    const results = try judge.judge(zui.testing.Backend, arena, .{ .gpa = testing.allocator, .io = testing.io, .root = .cwd(), .path = "css/a/b.html" }, .{}, &checks, start);
    const verdicts = try arena.alloc(Verdict, results.len);
    for (verdicts, results) |*verdict, result| verdict.* = result.verdict;
    testing.expectEqualSlices(Verdict, expected, verdicts) catch |err| {
        for (results) |result| std.debug.print("{t}: {s}\n", .{ result.verdict, result.why });
        return err;
    };
}

/// Checks each of the calls of `cases`, made on a page of its own.
fn expectEach(body: []const u8, cases: []const struct { []const u8, []const Verdict }) !void {
    for (cases) |case| {
        errdefer std.debug.print("in {s}\n", .{case[0]});
        try expectOf(body, case[0], case[1]);
    }
}

const target = "<div id=target></div>";

test "a legal value is taken and means what the expected text does" {
    try expectEach("", &.{
        .{ "test_valid_value('color', 'red', 'rgb(255, 0, 0)')", &.{.pass} },
        .{ "test_valid_value('color', 'red', 'rgb(0, 0, 255)')", &.{.wrong} },
        .{ "test_valid_value('color', 'red', ['blue', 'red'])", &.{.pass} },
        .{ "test_valid_value('color', 'colorful')", &.{.refused} },
        .{ "test_valid_value('no-such-property', 'red')", &.{.unknown} },
    });
}

test "an illegal value is refused" {
    try expectEach(target, &.{
        .{ "test_invalid_value('width', '10')", &.{.pass} },
        .{ "test_invalid_value('width', '10px')", &.{.taken} },
        .{ "test_invalid_value('no-such-property', '10')", &.{.unknown} },
    });
}

test "a value computes on the target of the page" {
    try expectEach("<style>#target { font-size: 20px }</style>" ++ target, &.{
        .{ "test_computed_value('text-indent', '2em', '40px')", &.{.pass} },
        .{ "test_computed_value('text-indent', '2em', '32px')", &.{.wrong} },
        .{ "test_computed_value('width', '50%', '392px')", &.{.pass} },
        .{ "test_computed_value('width', '50%', '391px')", &.{.wrong} },
    });
}

test "a value that zui keeps outside the style of an element" {
    try expectEach(target, &.{
        .{ "test_computed_value('transition-delay', 'calc(1s + 2s)', '3s')", &.{.pass} },
        .{ "test_computed_value('transition-delay', 'calc(1s + 2s)', '4s')", &.{.wrong} },
        .{ "test_computed_value('counter-reset', 'a', 'a 0')", &.{.pass} },
        .{ "test_computed_value('counter-reset', 'a', 'a 1')", &.{.wrong} },
        .{ "test_valid_value('color-scheme', 'only light', 'light only')", &.{.pass} },
        .{ "test_valid_value('color-scheme', 'light', 'dark')", &.{.wrong} },
        .{ "test_invalid_value('list-style-type', '1px')", &.{.pass} },
    });
}

test "two texts of one value that zui keeps outside the style" {
    try expectEach("<style>#target { font-size: 20px; color: blue }</style>" ++ target, &.{
        .{ "test_computed_value('animation-range-start', 'entry 2em', 'entry 40px')", &.{.pass} },
        .{ "test_computed_value('animation-range-start', 'entry 2em', 'entry 41px')", &.{.wrong} },
        .{ "test_computed_value('animation-range-start', 'entry 2em', 'exit 40px')", &.{.wrong} },
        .{ "test_computed_value('animation-range-end', 'calc(70% + 10% * sign(1em - 1px))', '80%')", &.{.pass} },
        .{ "test_computed_value('animation-range-end', 'calc(70% + 10% * sign(1em - 1px))', '80px')", &.{.wrong} },
        .{ "test_computed_value('animation-duration', 'auto', '0s'); test_computed_value('animation-duration', '1s')", &.{ .pass, .pass } },
        .{ "test_computed_value('animation-duration', 'auto', '1s')", &.{.wrong} },
        .{ "test_computed_value('caret-color', 'auto', 'rgb(0, 0, 255)')", &.{.pass} },
        .{ "test_computed_value('caret-color', 'auto', 'rgb(255, 0, 0)')", &.{.wrong} },
        .{ "test_valid_value('content', '-webkit-image-set(url(a.png) 1x)', 'image-set(url(a.png) 1x)')", &.{.pass} },
        .{ "test_valid_value('content', '-webkit-image-set(url(a.png) 1x)', 'image-set(url(a.png) 2x)')", &.{.wrong} },
        .{ "test_valid_value('list-style-type', 'symbols(symbolic \"a\")', 'symbols(\"a\")')", &.{.pass} },
        .{ "test_valid_value('list-style-type', 'symbols(cyclic \"a\")', 'symbols(\"a\")')", &.{.wrong} },
        .{ "test_valid_value('list-style-type', 'symbols(\"a\")', 'symbols(\"b\")')", &.{.wrong} },
    });
}

test "a share of the box that will-change makes the containing block" {
    const body = "<style>#around { will-change: transform; width: 200px } #between { width: 0 } #target { position: absolute; writing-mode: vertical-lr }</style><div id=around><div id=between>" ++ target ++ "</div></div>";
    try expectEach(body, &.{
        .{ "test_computed_value('margin-bottom', '10%', '20px')", &.{.pass} },
        .{ "test_computed_value('margin-bottom', '10%', '0px')", &.{.wrong} },
        .{ "test_computed_value('min-inline-size', 'auto', '0px'); test_computed_value('min-inline-size', '5px')", &.{ .pass, .pass } },
        .{ "test_computed_value('min-inline-size', 'auto', '5px')", &.{.wrong} },
        .{ "test_computed_value('text-emphasis-style', 'open', 'open sesame')", &.{.pass} },
        .{ "test_computed_value('text-emphasis-style', 'open', 'open circle')", &.{.wrong} },
    });
}

test "a value from around the element" {
    const body = "<div id=container style='text-indent: 2rem'>" ++ target ++ "</div>";
    try expectEach(body, &.{
        .{ "test_computed_value('text-indent', 'inherit', '32px'); test_computed_value('text-indent', '5px')", &.{ .pass, .pass } },
        .{ "test_computed_value('text-indent', 'inherit', '31px'); test_computed_value('text-indent', '5px')", &.{ .wrong, .pass } },
        .{ "assert_not_inherited('overflow-x', 'visible', 'scroll')", &.{ .pass, .pass } },
        .{ "assert_inherited('overflow-x', 'visible', 'scroll')", &.{ .pass, .wrong } },
    });
}

test "no image in a light-dark() is an image that does not show" {
    try expectEach(target, &.{
        .{ "test_computed_value('background-image', 'light-dark(none, none)', 'image(rgba(0, 0, 0, 0))'); test_computed_value('background-image', 'image(red)')", &.{ .pass, .pass } },
        .{ "test_computed_value('background-image', 'light-dark(none, none)', 'image(rgba(0, 0, 0, 0.5))')", &.{.wrong} },
    });
}

test "a calculation is used as the expected one is" {
    try expectEach(target, &.{
        .{ "test_math_used('calc(1px + 2px)', '3px')", &.{.pass} },
        .{ "test_math_used('calc(1px + 2px)', '4px')", &.{.wrong} },
        .{ "test_math_used('calc(1.001 + 2)', '3', { type: 'number' })", &.{.wrong} },
        .{ "test_math_used('calc(1.001 + 2)', '3', { type: 'number', approx: 0.01 })", &.{.pass} },
        .{ "test_plus_infinity('calc(1 / 0)')", &.{.pass} },
        .{ "test_minus_infinity('calc(1 / 0)')", &.{.wrong} },
    });
}

test "a color may be as far off as the page allows" {
    try expectEach(target, &.{
        .{ "fuzzy_test_computed_color('rgb(100, 0, 0)', 'rgb(104, 0, 0)', 0.02)", &.{.pass} },
        .{ "fuzzy_test_computed_color('rgb(100, 0, 0)', 'rgb(110, 0, 0)', 0.02)", &.{.wrong} },
    });
}

test "what the page writes after a check holds over what the check left" {
    try expectEach(target, &.{
        .{ "test_computed_value('color', 'red'); document.getElementById('target').style.color = 'blue'; test_computed_value('background-color', 'currentcolor', 'blue')", &.{ .pass, .pass } },
        .{ "test_computed_value('color', 'red'); test_computed_value('background-color', 'currentcolor', 'red')", &.{ .pass, .pass } },
    });
}

test "a shorthand sets each longhand, over a value that it had, and nothing else" {
    try expectEach("", &.{
        .{ "test_shorthand_value('padding-inline', '1px 2px', { 'padding-left': '1px', 'padding-right': '2px' })", &.{ .pass, .pass, .pass } },
        .{ "test_shorthand_value('padding-inline', '1px 2px', { 'padding-left': '2px', 'padding-right': '2px' })", &.{ .wrong, .pass, .pass } },
        // A longhand that it leaves as it was.
        .{ "test_shorthand_value('padding-block', '1px', { 'padding-left': '0px' })", &.{ .wrong, .pass } },
        // One that the page does not name.
        .{ "test_shorthand_value('padding', '1px 2px', { 'padding-top': '1px', 'padding-left': '2px' })", &.{ .pass, .pass, .wrong } },
    });
}

test "an initial value, and what an element takes from its parent" {
    const body = "<div id=container>" ++ target ++ "</div>";
    try expectEach(body, &.{
        .{ "assert_not_inherited('padding-left', '0px', '10px')", &.{ .pass, .pass } },
        .{ "assert_not_inherited('padding-left', '3px', '10px')", &.{ .wrong, .pass } },
        .{ "assert_inherited('padding-left', '0px', '10px')", &.{ .pass, .wrong } },
        .{ "assert_inherited('letter-spacing', 'normal', '3px')", &.{ .pass, .pass } },
        .{ "assert_not_inherited('letter-spacing', 'normal', '3px')", &.{ .pass, .wrong } },
    });
}

test "a property is another's name" {
    try expectEach("", &.{
        .{ "test_is_legacy_name_alias('word-wrap', 'overflow-wrap')", &.{.pass} },
        .{ "test_is_legacy_name_alias('word-wrap', 'word-break')", &.{.wrong} },
    });
}

test "a selector is taken and means what the expected one does" {
    try expectEach("", &.{
        .{ "test_valid_selector('a>b', 'a > b')", &.{.pass} },
        .{ "test_valid_selector('a>b', 'a + b')", &.{.wrong} },
        .{ "test_valid_selector('a >')", &.{.refused} },
        .{ "test_invalid_selector('a >')", &.{.pass} },
        .{ "test_invalid_selector('a > b')", &.{.taken} },
    });
}

test "a rule is taken" {
    try expectEach("", &.{
        .{ "test_valid_rule('@media screen { }')", &.{.pass} },
        .{ "test_invalid_rule('@media screen { }')", &.{.taken} },
        .{ "test_keyframes_name_valid('turn')", &.{.pass} },
        .{ "test_keyframes_name_valid('12')", &.{.refused} },
        .{ "test_keyframes_name_invalid('12')", &.{.pass} },
    });
}

test "what lies between two values" {
    const body = "<template id=target-template><div class=target></div></template>";
    // By a transition of the property, by one of every property, by an
    // animation, and by one that a script starts.
    try expectEach(body, &.{
        .{ "test_interpolation({ property: 'width', from: '10px', to: '20px' }, [{ at: 0.3, expect: '13px' }])", &.{ .pass, .pass, .pass, .unread } },
        .{ "test_interpolation({ property: 'width', from: '10px', to: '20px' }, [{ at: 0.3, expect: '14px' }])", &.{ .wrong, .wrong, .wrong, .unread } },
        .{ "test_composition({ property: 'width', underlying: '1px', replaceFrom: '10px', replaceTo: '20px' }, [{ at: 0.5, expect: '15px' }])", &.{ .pass, .unread } },
        .{ "test_composition({ property: 'width', underlying: '1px', replaceFrom: '10px', replaceTo: '20px' }, [{ at: 0.5, expect: '16px' }])", &.{ .wrong, .unread } },
        // One side and one corner move as the whole does, and a line has a width.
        .{ "test_interpolation({ property: 'border-left-width', from: '10px', to: '20px' }, [{ at: 0.3, expect: '13px' }])", &.{ .pass, .pass, .pass, .unread } },
        .{ "test_interpolation({ property: 'border-top-left-radius', from: '20px', to: '10px 30px' }, [{ at: 0.6, expect: '14px 26px' }])", &.{ .pass, .pass, .pass, .unread } },
        .{ "test_interpolation({ property: 'border-top-left-radius', from: '20px', to: '10px 30px' }, [{ at: 0.6, expect: '14px 25px' }])", &.{ .wrong, .wrong, .wrong, .unread } },
        .{ "test_interpolation({ property: 'border-top-left-radius', from: '10px', to: '100%' }, [{ at: 0.6, expect: 'calc(4px + 60%)' }])", &.{ .pass, .pass, .pass, .unread } },
    });
}

test "what lies between a starting style and a value" {
    const body = "<template id=target-template><div class=target></div></template>";
    const cases = [_]struct { []const u8, []const Verdict }{
        // By a transition of the property, by one of every property, by an
        // animation, and by one that a script starts.
        .{ "test_interpolation({ property: 'width', from: '10px', to: '20px' }, [{ at: 0.3, expect: '13px' }])", &.{ .pass, .pass, .unread, .unread } },
        .{ "test_interpolation({ property: 'width', from: '10px', to: '20px' }, [{ at: 0.3, expect: '14px' }])", &.{ .wrong, .wrong, .unread, .unread } },
        .{ "test_interpolation({ property: 'order', from: '10', to: '20' }, [{ at: 0.3, expect: '13' }])", &.{ .pass, .pass, .unread, .unread } },
        .{ "test_interpolation({ property: 'order', from: '10', to: '20' }, [{ at: 0.3, expect: '14' }])", &.{ .wrong, .wrong, .unread, .unread } },
        // One that starts from what stands below it has no start of its own.
        .{ "test_interpolation({ property: 'width', from: '', to: '20px' }, [{ at: 0.3, expect: '13px' }])", &.{ .unread, .unread, .unread } },
        .{ "test_valid_value('color', 'red')", &.{.unread} },
    };
    for (cases) |case| {
        errdefer std.debug.print("in {s}\n", .{case[0]});
        try expectFrom(.starting_style, body, case[0], case[1]);
    }
}

test "what lies between two values of a property that shows only with others" {
    const body = "<template id=target-template><div class=target></div></template>";
    // The property, its two ends, what lies halfway and what does not, each as
    // near as a page asks.
    const cases = [_]struct { []const u8, []const u8, []const u8, []const u8, []const u8 }{
        .{ "background-position", "0px 0px", "10px 20px", "5px 10px", "5px 11px" },
        .{ "offset-distance", "100px", "200px", "150px", "151px" },
        .{ "offset-distance", "-200px", "100px", "-50px", "0px" },
        .{ "offset-rotate", "10deg", "30deg", "20deg", "21deg" },
        .{ "offset-rotate", "auto 10deg", "auto 30deg", "auto 20deg", "20deg" },
        .{ "shape-margin", "10px", "20px", "15px", "16px" },
        .{ "shape-image-threshold", "0.2", "0.4", "0.3", "0.32" },
        .{ "text-shadow", "red 1px 2px 3px", "red 3px 4px 5px", "red 2px 3px 4px", "red 2px 3px 5px" },
        .{ "text-shadow", "rgb(0, 0, 0) 1px 1px", "rgb(100, 0, 0) 1px 1px", "rgb(50, 0, 0) 1px 1px", "rgb(60, 0, 0) 1px 1px" },
        .{ "top", "10px", "20px", "15px", "16px" },
        .{ "right", "10px", "20px", "15px", "16px" },
        .{ "bottom", "10%", "20%", "15%", "17%" },
        .{ "left", "10px", "-20px", "-5px", "0px" },
    };
    for (cases) |case| for ([_]Verdict{ .pass, .wrong }, [_][]const u8{ case[3], case[4] }) |verdict, expected| {
        var buffer: [256]u8 = undefined;
        const script = try std.mem.print(&buffer, "test_interpolation({{ property: '{s}', from: '{s}', to: '{s}' }}, [{{ at: 0.5, expect: '{s}' }}])", .{ case[0], case[1], case[2], expected });
        errdefer std.debug.print("in {s}\n", .{script});
        try expectOf(body, script, &.{ verdict, verdict, verdict, .unread });
    };
}

test "a value that means what saying nothing does passes only beside one that means something" {
    try expectEach(target, &.{
        .{ "test_computed_value('opacity', '1')", &.{.untold} },
        .{ "test_computed_value('opacity', '1'); test_computed_value('opacity', '0.5')", &.{ .pass, .pass } },
    });
}

test "two keywords that zui gives one meaning are told from nothing" {
    try expectEach("", &.{
        .{ "test_valid_value('break-before', 'left')", &.{.pass} },
        .{ "test_valid_value('break-before', 'left'); test_valid_value('break-before', 'right')", &.{ .untold, .untold } },
        // The specification gives these one.
        .{ "test_valid_value('float', 'left'); test_valid_value('float', 'inline-start')", &.{ .pass, .pass } },
    });
}

test "a check of a large page stands in a window of its own" {
    // More copies than one window holds.
    try expectOf(target, "for (let i = 1; i < 400; i++) test_computed_value('width', i + 'px'); test_computed_value('width', '1px', '2px')", &(@as([399]Verdict, @splat(.pass)) ++ .{.wrong}));
}
