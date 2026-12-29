//! The tests of `selector.zig` against Selectors Level 4 and the `An+B` of
//! CSS Syntax Level 3 §6, with the specifications' examples where they give
//! one. Each test parses its selectors in the compiler and at run time and
//! checks that both agree.

const std = @import("std");
const Diagnostics = @import("Diagnostics.zig");
const selector = @import("selector.zig");
const tokenizer = @import("tokenizer.zig");
const testing = std.testing;
const Part = selector.Part;
const PseudoClass = selector.PseudoClass;
const PseudoElement = selector.PseudoElement;
const Specificity = selector.Specificity;

/// What parsing a selector list gives, in a form the compiler can build.
const Parsed = struct {
    parts: [max]Part = undefined,
    /// How many parts the list has, which may be more than `max`.
    len: u32 = 0,
    specificity: Specificity = .{},
    /// Why the list is not valid, or null.
    failure: ?Failure = null,

    const max = 48;

    const Failure = struct {
        tag: Diagnostics.Tag,
        column: usize,
    };

    fn init(source: [:0]const u8, start: u32, kind: selector.ListKind) Parsed {
        var parsed: Parsed = .{};
        var buffer: selector.Buffer(Part) = .{ .items = &parsed.parts };
        var diagnostics: Diagnostics = .{ .source = source };
        const loc: tokenizer.Token.Loc = .{ .start = start, .end = @intCast(source.len) };
        parsed.specificity = selector.parseList(source, loc, kind, &buffer, &diagnostics) catch {
            parsed.failure = .{ .tag = diagnostics.tag, .column = diagnostics.location().column };
            return parsed;
        };
        parsed.len = buffer.len;
        return parsed;
    }

    fn slice(parsed: *const Parsed) []const Part {
        return parsed.parts[0..@min(parsed.len, max)];
    }

    /// Parses `source` from `start` in the compiler and at run time,
    /// checks that both give the same, and returns what the run gave.
    fn both(comptime source: [:0]const u8, comptime start: u32, comptime kind: selector.ListKind) !Parsed {
        const compiled = comptime compiled: {
            @setEvalBranchQuota(50_000 + 4_000 * source.len);
            break :compiled Parsed.init(source, start, kind);
        };
        const run: Parsed = .init(source, start, kind);
        try testing.expect(run.len <= max);
        try testing.expectEqual(compiled.failure, run.failure);
        try testing.expectEqual(compiled.specificity, run.specificity);
        try testing.expectEqualDeep(compiled.slice(), run.slice());
        return run;
    }
};

fn expectValid(comptime source: [:0]const u8) !Parsed {
    return expectValidAs(source, .complex);
}

fn expectValidAs(comptime source: [:0]const u8, comptime kind: selector.ListKind) !Parsed {
    const parsed = try Parsed.both(source, 0, kind);
    if (parsed.failure) |failure| {
        std.debug.print("{s}: {t} at column {d}\n", .{ source, failure.tag, failure.column });
        return error.TestUnexpectedError;
    }
    return parsed;
}

/// Parses the selectors of `source` from `start`, after the rules that
/// declare their namespaces.
fn expectValidAfter(comptime source: [:0]const u8, comptime start: u32) !Parsed {
    const parsed = try Parsed.both(source, start, .complex);
    try testing.expectEqual(null, parsed.failure);
    return parsed;
}

fn expectFailure(tag: Diagnostics.Tag, column: usize, comptime source: [:0]const u8) !void {
    const parsed = try Parsed.both(source, 0, .complex);
    try testing.expectEqual(Parsed.Failure{ .tag = tag, .column = column }, parsed.failure);
}

fn expectSpecificity(expected: Specificity, comptime source: [:0]const u8) !void {
    const parsed = try expectValid(source);
    try testing.expectEqual(expected, parsed.specificity);
}

fn expectNth(a: i32, b: i32, comptime argument: [:0]const u8) !void {
    const parsed = try expectValid(":nth-child(" ++ argument ++ ")");
    try testing.expectEqual(selector.Nth{ .a = a, .b = b }, parsed.parts[1].pseudo_class.nth);
}

fn expectInvalidNth(comptime argument: [:0]const u8) !void {
    const parsed = try Parsed.both(":nth-child(" ++ argument ++ ")", 0, .complex);
    try testing.expect(parsed.failure != null);
}

/// The text of the part at `index` as `source` has it.
fn text(comptime source: [:0]const u8, loc: tokenizer.Token.Loc) []const u8 {
    return loc.slice(source);
}

test "a selector list is complex selectors with commas between (§4.1)" {
    const source = "a, b > c,.d";
    const parsed = try expectValid(source);
    try testing.expectEqual(2, parsed.parts[0].complex.end);
    try testing.expectEqual(6, parsed.parts[2].complex.end);
    try testing.expectEqualStrings("d", text(source, parsed.parts[7].class));
    try expectFailure(.expected_selector, 3, "a,");
    try expectFailure(.expected_selector, 1, ",a");
    try expectFailure(.expected_selector, 3, "a,,b");
    // One selector the grammar refuses makes the whole list invalid (§3.9).
    try expectFailure(.unknown_pseudo_class, 6, "a, b:hovered");
    try expectFailure(.expected_selector, 1, "");
}

test "a compound selector takes its type first, then subclasses (§16)" {
    _ = try expectValid("div.a#b[c]:hover");
    _ = try expectValid("*.a");
    _ = try expectValid("div&");
    try expectFailure(.unexpected_token, 4, "[a]div");
    try expectFailure(.unexpected_token, 2, "*div");
    try expectFailure(.unexpected_token, 2, "&div");
    try expectFailure(.unexpected_token, 4, "div*");
}

test "whitespace is a combinator, and a comment is no whitespace (§16, §4.3.2)" {
    try testing.expectEqual(4, (try expectValid("a .b")).len);
    try testing.expectEqual(3, (try expectValid("a/**/.b")).len);
    _ = try expectValid("./**/b");
    _ = try expectValid("a:/**/hover");
    _ = try expectValid("[a|/**/=b]");
    try expectFailure(.unexpected_token, 2, ". b");
    try expectFailure(.expected_selector, 2, ": hover");
    try expectFailure(.expected_selector, 3, ":: before");
    try expectFailure(.invalid_attribute, 4, "[a| =b]");
}

test "a pseudo-element comes after the rest of its compound, with pseudo-classes after it (§3.6)" {
    const source = "p::before:hover";
    const parsed = try expectValid(source);
    try testing.expectEqual(PseudoElement.before, parsed.parts[2].pseudo_element.kind);
    try testing.expectEqual(PseudoClass.hover, parsed.parts[3].pseudo_class.kind);
    // A pseudo-element after a pseudo-element, as `::before::marker` (§3.6.4).
    _ = try expectValid("li::after::marker");
    _ = try expectValid("::before");
    try expectFailure(.after_pseudo_element, 10, "p::before.a");
    try expectFailure(.after_pseudo_element, 10, "p::before#a");
    try expectFailure(.after_pseudo_element, 10, "p::before[a]");
    try expectFailure(.after_pseudo_element, 10, "p::before&");
}

test "the four pseudo-elements of CSS 2 take one colon, and no other does (§3.6.1)" {
    inline for (.{
        .{ ":before", PseudoElement.before },
        .{ ":after", PseudoElement.after },
        .{ ":first-line", PseudoElement.first_line },
        .{ ":FIRST-LETTER", PseudoElement.first_letter },
    }) |case| {
        const parsed = try expectValid(case[0]);
        try testing.expectEqual(case[1], parsed.parts[1].pseudo_element.kind);
        try testing.expectEqual(Specificity{ .c = 1 }, parsed.specificity);
    }
    try expectFailure(.unknown_pseudo_class, 2, ":marker");
    try expectFailure(.unknown_pseudo_class, 2, ":before(x)");
}

/// A source for each pseudo-element, and the kind it parses to.
const pseudo_elements = .{
    .{ "::before", PseudoElement.before },
    .{ "::after", PseudoElement.after },
    .{ "::first-line", PseudoElement.first_line },
    .{ "::first-letter", PseudoElement.first_letter },
    .{ "::marker", PseudoElement.marker },
    .{ "::placeholder", PseudoElement.placeholder },
    .{ "::selection", PseudoElement.selection },
    .{ "::target-text", PseudoElement.target_text },
    .{ "::spelling-error", PseudoElement.spelling_error },
    .{ "::grammar-error", PseudoElement.grammar_error },
    .{ "::highlight(found)", PseudoElement.highlight },
    .{ "::backdrop", PseudoElement.backdrop },
    .{ "::file-selector-button", PseudoElement.file_selector_button },
    .{ "::details-content", PseudoElement.details_content },
    .{ "::cue(b)", PseudoElement.cue },
    .{ "::cue-region", PseudoElement.cue_region },
    .{ "::part(label icon)", PseudoElement.part },
    .{ "::slotted(span.a)", PseudoElement.slotted },
    .{ "::view-transition", PseudoElement.view_transition },
    .{ "::view-transition-group(*)", PseudoElement.view_transition_group },
    .{ "::view-transition-image-pair(root)", PseudoElement.view_transition_image_pair },
    .{ "::view-transition-old(root)", PseudoElement.view_transition_old },
    .{ "::view-transition-new(root)", PseudoElement.view_transition_new },
    .{ "::scroll-marker", PseudoElement.scroll_marker },
    .{ "::scroll-marker-group", PseudoElement.scroll_marker_group },
    .{ "::scroll-button(up)", PseudoElement.scroll_button },
    .{ "::column", PseudoElement.column },
    .{ "::checkmark", PseudoElement.checkmark },
    .{ "::picker-icon", PseudoElement.picker_icon },
    .{ "::picker(select)", PseudoElement.picker },
    .{ "::-webkit-scrollbar", PseudoElement.vendor },
};

test "every pseudo-element, in the form it takes" {
    inline for (pseudo_elements) |case| {
        const parsed = try expectValid(case[0]);
        try testing.expectEqual(case[1], parsed.parts[1].pseudo_element.kind);
    }
    // A member added to `PseudoElement` needs a case here.
    for (std.enums.values(PseudoElement)) |kind| {
        var count: usize = 0;
        inline for (pseudo_elements) |case| count += @intFromBool(case[1] == kind);
        try testing.expectEqual(1, count);
    }
    try expectFailure(.pseudo_class_form, 3, "::before(x)");
    try expectFailure(.pseudo_class_form, 3, "::part");
    try expectFailure(.pseudo_class_form, 3, "::slotted");
    try expectFailure(.unexpected_token, 8, "::part()");
    try expectFailure(.unexpected_token, 13, "::slotted(a b)");
    try expectFailure(.unknown_pseudo_element, 3, "::befor");
}

/// A source for each pseudo-class, and the kind it parses to.
const pseudo_classes = .{
    .{ ":is(a)", PseudoClass.is },
    .{ ":not(a)", PseudoClass.not },
    .{ ":where(a)", PseudoClass.where },
    .{ ":has(a)", PseudoClass.has },
    .{ ":dir(ltr)", PseudoClass.dir },
    .{ ":lang(en)", PseudoClass.lang },
    .{ ":any-link", PseudoClass.any_link },
    .{ ":link", PseudoClass.link },
    .{ ":visited", PseudoClass.visited },
    .{ ":local-link", PseudoClass.local_link },
    .{ ":target", PseudoClass.target },
    .{ ":target-within", PseudoClass.target_within },
    .{ ":scope", PseudoClass.scope },
    .{ ":hover", PseudoClass.hover },
    .{ ":active", PseudoClass.active },
    .{ ":focus", PseudoClass.focus },
    .{ ":focus-visible", PseudoClass.focus_visible },
    .{ ":focus-within", PseudoClass.focus_within },
    .{ ":current(p)", PseudoClass.current },
    .{ ":past", PseudoClass.past },
    .{ ":future", PseudoClass.future },
    .{ ":playing", PseudoClass.playing },
    .{ ":paused", PseudoClass.paused },
    .{ ":seeking", PseudoClass.seeking },
    .{ ":buffering", PseudoClass.buffering },
    .{ ":stalled", PseudoClass.stalled },
    .{ ":muted", PseudoClass.muted },
    .{ ":volume-locked", PseudoClass.volume_locked },
    .{ ":open", PseudoClass.open },
    .{ ":closed", PseudoClass.closed },
    .{ ":modal", PseudoClass.modal },
    .{ ":fullscreen", PseudoClass.fullscreen },
    .{ ":picture-in-picture", PseudoClass.picture_in_picture },
    .{ ":popover-open", PseudoClass.popover_open },
    .{ ":enabled", PseudoClass.enabled },
    .{ ":disabled", PseudoClass.disabled },
    .{ ":read-only", PseudoClass.read_only },
    .{ ":read-write", PseudoClass.read_write },
    .{ ":placeholder-shown", PseudoClass.placeholder_shown },
    .{ ":autofill", PseudoClass.autofill },
    .{ ":default", PseudoClass.default },
    .{ ":checked", PseudoClass.checked },
    .{ ":unchecked", PseudoClass.unchecked },
    .{ ":indeterminate", PseudoClass.indeterminate },
    .{ ":blank", PseudoClass.blank },
    .{ ":valid", PseudoClass.valid },
    .{ ":invalid", PseudoClass.invalid },
    .{ ":in-range", PseudoClass.in_range },
    .{ ":out-of-range", PseudoClass.out_of_range },
    .{ ":required", PseudoClass.required },
    .{ ":optional", PseudoClass.optional },
    .{ ":user-valid", PseudoClass.user_valid },
    .{ ":user-invalid", PseudoClass.user_invalid },
    .{ ":root", PseudoClass.root },
    .{ ":empty", PseudoClass.empty },
    .{ ":nth-child(2n+1)", PseudoClass.nth_child },
    .{ ":nth-last-child(2)", PseudoClass.nth_last_child },
    .{ ":first-child", PseudoClass.first_child },
    .{ ":last-child", PseudoClass.last_child },
    .{ ":only-child", PseudoClass.only_child },
    .{ ":nth-of-type(odd)", PseudoClass.nth_of_type },
    .{ ":nth-last-of-type(n)", PseudoClass.nth_last_of_type },
    .{ ":first-of-type", PseudoClass.first_of_type },
    .{ ":last-of-type", PseudoClass.last_of_type },
    .{ ":only-of-type", PseudoClass.only_of_type },
    .{ ":nth-col(3)", PseudoClass.nth_col },
    .{ ":nth-last-col(3)", PseudoClass.nth_last_col },
    .{ ":host", PseudoClass.host },
    .{ ":host-context(.dark)", PseudoClass.host_context },
    .{ ":defined", PseudoClass.defined },
    .{ ":state(checked)", PseudoClass.state },
    .{ ":-moz-focusring", PseudoClass.vendor },
};

test "every pseudo-class, in the form it takes (§5.4 and §7 to §13)" {
    inline for (pseudo_classes) |case| {
        const parsed = try expectValid(case[0]);
        try testing.expectEqual(case[1], parsed.parts[1].pseudo_class.kind);
    }
    // A member added to `PseudoClass` needs a case here.
    for (std.enums.values(PseudoClass)) |kind| {
        var count: usize = 0;
        inline for (pseudo_classes) |case| count += @intFromBool(case[1] == kind);
        try testing.expectEqual(1, count);
    }
    // `:host` and `:current` are written either way.
    _ = try expectValid(":host(.a)");
    _ = try expectValid(":current");
    try expectFailure(.pseudo_class_form, 2, ":hover(x)");
    try expectFailure(.pseudo_class_form, 2, ":root()");
    try expectFailure(.pseudo_class_form, 2, ":nth-child");
    try expectFailure(.pseudo_class_form, 2, ":is");
    try expectFailure(.pseudo_class_form, 2, ":host-context");
    try expectFailure(.unexpected_token, 8, ":state()");
}

test "names are ASCII case-insensitive, and an escape cancels a meaning (§3.7)" {
    const upper = try expectValid(":HOVER:Nth-Child(ODD)::BEFORE");
    try testing.expectEqual(PseudoClass.hover, upper.parts[1].pseudo_class.kind);
    try testing.expectEqual(selector.Nth{ .a = 2, .b = 1 }, upper.parts[2].pseudo_class.nth);
    try testing.expectEqual(PseudoElement.before, upper.parts[3].pseudo_element.kind);
    try testing.expectEqual(PseudoClass.hover, (try expectValid(":h\\6f ver")).parts[1].pseudo_class.kind);
    const escaped = "#foo\\>a";
    const id = try expectValid(escaped);
    try testing.expectEqual(2, id.len);
    try testing.expect(tokenizer.eqlName(text(escaped, id.parts[1].id), "foo>a"));
    try testing.expectEqual(4, (try expectValid("#foo>a")).len);
    const class = ".\\31 0";
    try testing.expect(tokenizer.eqlName(text(class, (try expectValid(class)).parts[1].class), "10"));
    // A type keeps the case it was written in, for the document to compare.
    try testing.expectEqualStrings("DIV", text("DIV", (try expectValid("DIV")).parts[1].type.name));
}

test "-webkit- names follow Appendix B" {
    const autofill = try expectValid(":-webkit-autofill");
    try testing.expectEqual(PseudoClass.autofill, autofill.parts[1].pseudo_class.kind);
    try testing.expectEqual(PseudoElement.vendor, (try expectValid("::-webkit-scrollbar-thumb")).parts[1].pseudo_element.kind);
    try expectFailure(.pseudo_class_form, 3, "::-webkit-jkl()");
    try expectFailure(.pseudo_class_form, 3, "::-WEBKIT-jkl(a)");
    _ = try expectValid("::-moz-range-thumb");
    _ = try expectValid(":-moz-any(a, b)");
}

test ":is() forgives what it cannot read, and holds no pseudo-element (§4.2)" {
    const source = ":is(.a, :unknown, 4px, ::before, #b)";
    const parsed = try expectValid(source);
    try testing.expectEqual(PseudoClass.is, parsed.parts[1].pseudo_class.kind);
    try testing.expectEqualStrings(".a, :unknown, 4px, ::before, #b", text(source, parsed.parts[1].pseudo_class.argument));
    try testing.expectEqual(6, parsed.parts[1].pseudo_class.end);
    try testing.expectEqual(Specificity{ .a = 1 }, parsed.specificity);
    try testing.expectEqual(Specificity{}, (try expectValid(":is()")).specificity);
    try testing.expectEqual(Specificity{}, (try expectValid(":is(:before)")).specificity);
    _ = try expectValid("*|*:is(:hover, :focus)");
    _ = try expectValid("*|*:is(*:hover, *:focus)");
}

test ":not() takes complex selectors, unforgiving, and no pseudo-element (§4.3)" {
    try expectSpecificity(.{ .a = 1, .c = 1 }, ":not(em, strong#foo)");
    try expectSpecificity(.{ .c = 2 }, ":not(:not(a b))");
    try expectFailure(.expected_selector, 6, ":not()");
    try expectFailure(.unknown_pseudo_class, 11, ":not(.a, :unknown)");
    try expectFailure(.unexpected_token, 9, ":not(a::before)");
    try expectFailure(.unexpected_token, 8, ":not(a:after)");
}

test ":where() counts nothing toward specificity (§4.4)" {
    try expectSpecificity(.{ .b = 1 }, ".qux:where(em, #foo#bar#baz)");
    try expectSpecificity(.{}, ":where()");
    try expectSpecificity(.{}, ":where(#a, :unknown)");
}

test ":has() takes relative selectors, and neither :has() nor a pseudo-element inside (§4.5)" {
    const source = "a:has(> img)";
    const parsed = try expectValid(source);
    try testing.expectEqual(PseudoClass.has, parsed.parts[2].pseudo_class.kind);
    try testing.expectEqual(selector.Combinator.child, parsed.parts[4].combinator);
    _ = try expectValid("dt:has(+ dt)");
    _ = try expectValid("section:not(:has(h1, h2, h3, h4, h5, h6))");
    _ = try expectValid("section:has(:not(h1, h2, h3, h4, h5, h6))");
    _ = try expectValid("p:has(~ q, img)");
    try expectSpecificity(.{ .a = 1 }, ":has(> #a, .b)");
    try expectFailure(.expected_selector, 6, ":has()");
    try expectFailure(.unexpected_token, 7, ":has(:has(a))");
    try expectFailure(.unexpected_token, 12, ":has(:not(:has(a)))");
    try expectFailure(.unexpected_token, 9, ":has(a::before)");
    // Inside a forgiving list, the `:has()` is an item it drops.
    try expectSpecificity(.{}, ":has(:is(:has(a)))");
}

test "type selectors, the universal selector and their namespaces (§5.1 to §5.3)" {
    const source = "@namespace ns url(x); ns|E, *|E, |E, E, ns|*, *|*, |*, *";
    const parsed = try expectValidAfter(source, 22);
    const expected = [_]struct { selector.Namespace, []const u8 }{
        .{ .{ .prefix = .{ .start = 22, .end = 24 } }, "E" },
        .{ .any, "E" },
        .{ .none, "E" },
        .{ .default, "E" },
        .{ .{ .prefix = .{ .start = 40, .end = 42 } }, "" },
        .{ .any, "" },
        .{ .none, "" },
        .{ .default, "" },
    };
    for (expected, 0..) |case, i| {
        const part = parsed.parts[i * 2 + 1].type;
        try testing.expectEqualDeep(case[0], part.namespace);
        try testing.expectEqualStrings(case[1], text(source, part.name));
    }
    try expectSpecificity(.{ .c = 1 }, "h1");
    try expectSpecificity(.{}, "*|*");
    try expectSpecificity(.{ .b = 1 }, "*.warning");
    try expectSpecificity(.{ .a = 1 }, "*#myid");
    try expectFailure(.unexpected_token, 2, "a|");
}

test "a namespace prefix needs a @namespace rule (§3.9)" {
    _ = try expectValidAfter("@namespace svg url(x); svg|rect, [svg|href]", 23);
    _ = try expectValidAfter("@charset \"utf-8\"; @import 'a.css'; @layer a; @namespace s\\76g url(x); svg|a", 70);
    try expectFailure(.unexpected_token, 1, "svg|rect");
    try expectFailure(.unexpected_token, 2, "[svg|href]");
    // A prefix is case-sensitive, and a style rule ends the rules that declare one.
    const late = try Parsed.both("@namespace SVG url(x); svg|a", 23, .complex);
    try testing.expectEqual(Parsed.Failure{ .tag = .unexpected_token, .column = 24 }, late.failure);
    // In a forgiving list the selector is an item it drops.
    try expectSpecificity(.{}, ":is(svg|a)");
}

test "a pseudo-element ends its complex selector (§16)" {
    try expectFailure(.after_pseudo_element, 11, "p::before > a");
    try expectFailure(.after_pseudo_element, 11, "p::before a");
    try expectFailure(.after_pseudo_element, 8, "p:after+a");
    _ = try expectValid("p::before, a");
    _ = try expectValid("a ::before");
}

/// Expects a selector list that is not valid, wherever it fails.
fn expectInvalid(comptime source: [:0]const u8) !void {
    errdefer std.debug.print("taken: {s}\n", .{source});
    const parsed = try Parsed.both(source, 0, .complex);
    try testing.expect(parsed.failure != null);
}

test "each pseudo-element names the pseudo-classes that may come after it (§3.6.3)" {
    inline for (.{
        "::before:hover",                            "::first-line:is(:hover, :focus)",      "::part(a):checked",                      "::part(a):not(:hover)",
        "::file-selector-button:active",             "::details-content:open",               "::scroll-button(up):disabled",           "::view-transition-old(*):only-child",
        "::-webkit-scrollbar-thumb:checked",         "::selection:-moz-window-inactive",     "::slotted(*):is(:hover, a)",             "::picker(select):popover-open",
        ":is(a:first-child, b)::part(c):not(:open)", "::part(a):where(:first-child, :link)", ":not(:first-child)::part(a):is(:hover)",
    }) |source| _ = try expectValid(source);
    inline for (.{
        "::before:checked",        "::part(a):first-child",        "::part(a):has(b)",               "::part(a):not(:first-child)", "::part(a):not(b)",
        "::slotted(*):hover",      "::selection:hover",            "::highlight(a):hover",           "::column:hover",              "::file-selector-button:host",
        "::view-transition:hover", "::view-transition:only-child", "::view-transition-new(a):hover", "::part(a):not(::before)",     "::part(a):not(:hover b)",
    }) |source| try expectInvalid(source);
    try expectFailure(.after_pseudo_element, 11, "p::before:checked");
}

test "each pseudo-element names the pseudo-elements that may come after it (§3.6.4)" {
    inline for (.{
        "::before::marker",         "::part(a)::before",       "::part(a)::selection", "::slotted(*)::after", "::slotted(*)::backdrop", "::details-content::before",
        "::picker(select)::before", "::column::scroll-marker", "::before::-webkit-a",
    }) |source| _ = try expectValid(source);
    inline for (.{
        "::before::before",   "::marker::after",          "::placeholder::before",          "::selection::after", "::before::selection", "::slotted(*)::slotted(*)",
        "::part(a)::part(b)", "::slotted(*)::first-line", "::file-selector-button::before", "::checkmark::after", "::column::before",    "::before:after",
    }) |source| try expectInvalid(source);
    try expectFailure(.after_pseudo_element, 12, "p::before::after");
}

test "the arguments of pseudo-elements and of :state()" {
    inline for (.{
        "::view-transition-group( a )", "::view-transition-group(*.b.c)", "::view-transition-group(.b)", "::view-transition-group(\\*)", "::highlight(*)",
        "::scroll-button( * )",         "::scroll-button(Block-End)",     "::picker(SELECT)",            "::part(a b)",                  ":state(--a)",
    }) |source| _ = try expectValid(source);
    inline for (.{
        "::view-transition-group",      "::view-transition-group()",     "::view-transition-group(a, b)", "::view-transition-group(a b)",   "::view-transition-group(#a)",
        "::view-transition-group(*.*)", "::view-transition-group(* .a)", "::view-transition-group(a. b)", "::view-transition-new(inherit)", "::view-transition-old(default)",
        "::highlight(**)",              "::highlight(a b)",              "::scroll-button(north)",        "::scroll-button('up')",          "::scroll-button(up, down)",
        "::picker(a)",                  "::picker(*)",                   "::part(a, b)",                  "::part(*)",                      ":state(a b)",
        ":state(a(1))",                 ":state(:host)",                 ":state(url())",
    }) |source| try expectInvalid(source);
}

test "attribute selectors with every matcher and value (§6.1, §6.2)" {
    const matchers = .{
        .{ "h1[title]", selector.Attribute.Matcher.exists, "" },
        .{ "span[class=\"example\"]", selector.Attribute.Matcher.equal, "\"example\"" },
        .{ "a[rel~=\"copyright\"]", selector.Attribute.Matcher.includes, "\"copyright\"" },
        .{ "a[hreflang=fr]", selector.Attribute.Matcher.equal, "fr" },
        .{ "a[hreflang|=\"en\"]", selector.Attribute.Matcher.dash, "\"en\"" },
        .{ "object[type^=\"image/\"]", selector.Attribute.Matcher.prefix, "\"image/\"" },
        .{ "a[href$=\".html\"]", selector.Attribute.Matcher.suffix, "\".html\"" },
        .{ "p[title*=\"hello\"]", selector.Attribute.Matcher.substring, "\"hello\"" },
        .{ "a[ href = 'x' ]", selector.Attribute.Matcher.equal, "'x'" },
    };
    inline for (matchers) |case| {
        const parsed = try expectValid(case[0]);
        const attribute = parsed.parts[2].attribute;
        try testing.expectEqual(case[1], attribute.matcher);
        try testing.expectEqualStrings(case[2], text(case[0], attribute.value));
        try testing.expectEqual(Specificity{ .b = 1, .c = 1 }, parsed.specificity);
    }
    try expectSpecificity(.{ .b = 2, .c = 1 }, "span[hello=\"Cleveland\"][goodbye=\"Columbus\"]");
    try expectSpecificity(.{ .b = 1, .c = 1 }, "H1 + *[REL=up]");
    try expectFailure(.invalid_attribute, 2, "[]");
    try expectFailure(.invalid_attribute, 2, "[1]");
    try expectFailure(.invalid_attribute, 4, "[a=1]");
    try expectFailure(.invalid_attribute, 4, "[a=]");
    try expectFailure(.invalid_attribute, 4, "[a==b]");
    try expectFailure(.invalid_attribute, 4, "[a~ =b]");
    try expectFailure(.invalid_attribute, 3, "[a!=b]");
}

test "an attribute's case flag (§6.3)" {
    inline for (.{
        .{ "[frame=hsides i]", selector.Attribute.Case.insensitive },
        .{ "[type=\"a\" s]", selector.Attribute.Case.sensitive },
        .{ "[type=\"A\"S]", selector.Attribute.Case.sensitive },
        .{ "[a=b I ]", selector.Attribute.Case.insensitive },
        .{ "[a=b]", selector.Attribute.Case.default },
    }) |case| {
        try testing.expectEqual(case[1], (try expectValid(case[0])).parts[1].attribute.case);
    }
    try expectFailure(.invalid_attribute, 6, "[a=b x]");
    try expectFailure(.invalid_attribute, 8, "[a=b i s]");
    try expectFailure(.invalid_attribute, 4, "[a i]");
}

test "an attribute's namespace (§6.4)" {
    const source = "@namespace foo url(x); [foo|att=val][*|att][|att][att]";
    const parsed = try expectValidAfter(source, 23);
    try testing.expectEqualStrings("foo", text(source, parsed.parts[1].attribute.namespace.prefix));
    try testing.expectEqual(selector.Namespace.any, parsed.parts[2].attribute.namespace);
    try testing.expectEqual(selector.Namespace.none, parsed.parts[3].attribute.namespace);
    try testing.expectEqual(selector.Namespace.default, parsed.parts[4].attribute.namespace);
    // `|=` is the dash matcher, not a namespace.
    try testing.expectEqual(selector.Attribute.Matcher.dash, (try expectValid("[a|=b]")).parts[1].attribute.matcher);
    try expectFailure(.invalid_attribute, 2, "[*=b]");
}

test "class selectors (§6.6)" {
    try expectSpecificity(.{ .b = 1 }, "*.pastoral");
    try expectSpecificity(.{ .b = 1 }, ".pastoral");
    try expectSpecificity(.{ .b = 2, .c = 1 }, "p.pastoral.marine");
    _ = try expectValid(".-a.--b._c");
    try expectFailure(.expected_selector, 1, ".1a");
}

test "id selectors, whose hash must start like an ident (§6.7)" {
    try expectSpecificity(.{ .a = 1, .c = 1 }, "h1#chapter1");
    try expectSpecificity(.{ .a = 1 }, "#chapter1");
    try expectSpecificity(.{ .a = 1 }, "*#z98y");
    _ = try expectValid("#-a#\\31 a");
    try expectFailure(.invalid_id, 1, "#1a");
    try expectFailure(.invalid_id, 1, "#-1");
}

test ":dir() takes one ident, and :lang() idents and strings (§7)" {
    _ = try expectValid(":dir(ltr):dir( rtl ):dir(auto)");
    const source = ":lang(sr, \"*-Cyrl\")";
    try testing.expectEqualStrings("sr, \"*-Cyrl\"", text(source, (try expectValid(source)).parts[1].pseudo_class.argument));
    _ = try expectValid(":lang(\\*-Latn):lang(\"*-Latn\")");
    try expectFailure(.unexpected_token, 6, ":dir()");
    try expectFailure(.unexpected_token, 10, ":dir(ltr rtl)");
    try expectFailure(.unexpected_token, 6, ":dir(\"ltr\")");
    try expectFailure(.unexpected_token, 7, ":lang()");
    try expectFailure(.unexpected_token, 7, ":lang(1)");
    try expectFailure(.unexpected_token, 10, ":lang(de,)");
}

test "the child-indexed pseudo-classes, with of (§13.3, §13.4)" {
    const source = ":nth-child(-n+3 of li.important)";
    const parsed = try expectValid(source);
    try testing.expectEqual(selector.Nth{ .a = -1, .b = 3 }, parsed.parts[1].pseudo_class.nth);
    try testing.expectEqualStrings("li", text(source, parsed.parts[3].type.name));
    try testing.expectEqual(parsed.len, parsed.parts[1].pseudo_class.end);
    _ = try expectValid("tr:nth-child(even of :not([hidden]))");
    _ = try expectValid("tr:nth-last-child(-n+2)");
    _ = try expectValid("foo:nth-last-child(odd)");
    try expectFailure(.unexpected_token, 17, ":nth-of-type(2n of .a)");
    try expectFailure(.expected_selector, 17, ":nth-child(2n of)");
    try expectFailure(.unexpected_token, 21, ":nth-child(2n of a::before)");
}

test "an+b in every form of the grammar of §6.2" {
    // odd | even | <integer>
    try expectNth(2, 1, "odd");
    try expectNth(0, 5, "+5");
    // <n-dimension> | '+'? n | -n, where a dimension may carry its sign.
    try expectNth(4, 0, "4n");
    try expectNth(5, 0, "+5n");
    try expectNth(1, 0, "+n");
    try expectNth(-1, 0, "-n");
    // <ndashdigit-dimension> | '+'? <ndashdigit-ident> | <dashndashdigit-ident>
    try expectNth(4, -3, "4n-3");
    try expectNth(1, -3, "n-3");
    try expectNth(1, -3, "+n-3");
    try expectNth(-1, -3, "-n-3");
    // <n-dimension> <signed-integer> | '+'? n <signed-integer> | -n <signed-integer>
    try expectNth(4, 3, "4n +3");
    try expectNth(1, -3, "n -3");
    try expectNth(1, 3, "+n +3");
    try expectNth(-1, 3, "-n +3");
    // <ndash-dimension> <signless-integer> | '+'? n- <signless-integer> | -n- <signless-integer>
    try expectNth(4, -3, "4n- 3");
    try expectNth(1, -3, "n- 3");
    try expectNth(1, -3, "+n- 3");
    try expectNth(-1, -3, "-n- 3");
    // ... ['+' | '-'] <signless-integer>
    try expectNth(4, 3, "4n + 3");
    try expectNth(1, -3, "n - 3");
    try expectNth(1, 3, "+n + 3");
    try expectNth(-1, -3, "-n - 3");
    // A comment is no whitespace, so it may come between `+` and `n`.
    try expectNth(1, 0, "+/**/n");
    // A unit or an ident is compared with its escapes decoded.
    try expectNth(2, 1, "2\\6e+1");
    try expectNth(1, -1, "\\4e-1");
}

test "the examples of §6 and of :nth-child()" {
    try expectNth(2, 0, "2n+0");
    try expectNth(4, 1, "4n+1");
    try expectNth(-1, 6, "-1n+6");
    try expectNth(-4, 10, "-4n+10");
    try expectNth(0, 5, "0n+5");
    try expectNth(0, 5, "5");
    try expectNth(1, 0, "1n+0");
    try expectNth(1, 0, "n+0");
    try expectNth(2, 0, "2n");
    try expectNth(3, -6, "3n-6");
    try expectNth(10, -1, "10n-1");
    try expectNth(10, 9, "10n+9");
    try expectNth(3, 1, " 3n + 1 ");
    try expectNth(3, -2, " +3n - 2 ");
    try expectNth(-1, 6, " -n+ 6");
    try expectNth(0, 6, " +6 ");
}

test "what is not an+b" {
    // The invalid examples of §6.1 and :nth-child().
    try expectInvalidNth("3n + -6");
    try expectInvalidNth("10n+-1");
    try expectInvalidNth("3 n");
    try expectInvalidNth("+ 2n");
    try expectInvalidNth("+ 2");
    // `+` comes only before an ident that starts with `n`.
    try expectInvalidNth("+odd");
    try expectInvalidNth("+-n");
    try expectInvalidNth("+-n+1");
    inline for (.{ "1.5", "2.0n", "2n+1.0", "1e1n", "n-", "2n-", "-n-", "n--1", "n-+1", "n - +1", "n -", "- n", "-", "+", "2x", "n1", "--n", "odd 1", "" }) |argument| {
        try expectInvalidNth(argument);
    }
    try expectFailure(.invalid_nth, 12, ":nth-child(2x)");
}

test "combinators, with and without whitespace around them (§14)" {
    const cases = .{
        .{ "body > p", selector.Combinator.child },
        .{ "math+p", selector.Combinator.next_sibling },
        .{ "h1 ~ pre", selector.Combinator.subsequent_sibling },
        .{ "h1 em", selector.Combinator.descendant },
        .{ "col.selected || td", selector.Combinator.column },
    };
    inline for (cases) |case| {
        const parsed = try expectValid(case[0]);
        var found: ?selector.Combinator = null;
        for (parsed.slice()) |part| if (part == .combinator) {
            found = part.combinator;
        };
        try testing.expectEqual(case[1], found.?);
    }
    try expectSpecificity(.{ .c = 4 }, "div ol>li p");
    try expectSpecificity(.{ .b = 1, .c = 2 }, "h1.opener + h2");
    try expectSpecificity(.{ .b = 1, .c = 2 }, "div p *[href]");
    try expectSpecificity(.{ .c = 2 }, "div * p");
    try expectFailure(.dangling_combinator, 3, "a >");
    try expectFailure(.dangling_combinator, 3, "a > , b");
    try expectFailure(.expected_selector, 1, "> a");
    try expectFailure(.expected_selector, 5, "a > > b");
}

test "a relative selector starts with a combinator, as a nested rule and :has() take it (§3.4)" {
    const parsed = try expectValidAs("> .child, + b, ~ c, d, || e, + .bar + &", .relative);
    var combinators: [8]selector.Combinator = undefined;
    var len: usize = 0;
    for (parsed.slice()) |part| if (part == .combinator) {
        combinators[len] = part.combinator;
        len += 1;
    };
    try testing.expectEqualSlices(selector.Combinator, &.{ .child, .next_sibling, .subsequent_sibling, .column, .next_sibling, .next_sibling }, combinators[0..len]);
}

test "the nesting selector & stands anywhere a simple selector may (CSS Nesting §4)" {
    inline for (.{ "&", "&.a", ".a&", "& &", "&&", "& > .a", ":not(&)", "& :is(.bar, &.baz)", "&:hover > .baz", ".other-ancestor &", "& .bar & .baz & .qux" }) |source| {
        const parsed = try expectValidAs(source, .relative);
        var count: usize = 0;
        for (parsed.slice()) |part| count += @intFromBool(part == .nesting);
        try testing.expect(count > 0);
    }
    // At the top `&` counts nothing. The cascade counts it as the rule around it.
    try expectSpecificity(.{}, "&");
    try expectSpecificity(.{ .b = 1 }, "&.a");
    try expectFailure(.unexpected_token, 2, "&div");
}

test "the examples of §15 and the special cases of its list" {
    try expectSpecificity(.{}, "*");
    try expectSpecificity(.{ .c = 1 }, "LI");
    try expectSpecificity(.{ .c = 2 }, "UL LI");
    try expectSpecificity(.{ .c = 3 }, "UL OL+LI");
    try expectSpecificity(.{ .b = 1, .c = 1 }, "H1 + *[REL=up]");
    try expectSpecificity(.{ .b = 1, .c = 3 }, "UL OL LI.red");
    try expectSpecificity(.{ .b = 2, .c = 1 }, "LI.red.level");
    try expectSpecificity(.{ .a = 1 }, "#x34y");
    try expectSpecificity(.{ .a = 1, .c = 1 }, "#s12:not(FOO)");
    try expectSpecificity(.{ .a = 1, .b = 1 }, ".foo :is(.bar, #baz)");
    try expectSpecificity(.{ .a = 1 }, ":is(em, #foo)");
    try expectSpecificity(.{ .b = 1 }, ".qux:where(em, #foo#bar#baz)");
    try expectSpecificity(.{ .b = 2 }, ":nth-child(even of li, .item)");
    try expectSpecificity(.{ .a = 1, .c = 1 }, ":not(em, strong#foo)");
    try expectSpecificity(.{ .b = 2 }, ".a.a");
    // A pseudo-class that takes a selector counts as one and adds its
    // argument, as CSS Scoping says of `:host()` and `::slotted()`.
    try expectSpecificity(.{ .b = 1 }, ":host");
    try expectSpecificity(.{ .b = 2 }, ":host(.a)");
    try expectSpecificity(.{ .b = 1, .c = 1 }, "::slotted(.a)");
    try expectSpecificity(.{ .c = 1 }, "::part(label)");
    try expectSpecificity(.{ .b = 1 }, ":nth-last-child(2)");
    try expectSpecificity(.{ .a = 1, .b = 1 }, ":nth-last-child(n of #a, .b)");
    try expectSpecificity(.{ .a = 1 }, "a b c d, #e");
}

test "specificity stops at its largest value rather than wrap (§15)" {
    const most: Specificity = .{ .a = std.math.maxInt(u16), .b = std.math.maxInt(u16), .c = std.math.maxInt(u16) };
    try testing.expectEqual(most, comptime most.add(.{ .a = 1, .b = 1, .c = 1 }));
    try testing.expectEqual(most, most.add(.{ .a = 1, .b = 1, .c = 1 }));
    try testing.expectEqual(std.math.Order.gt, (Specificity{ .a = 1 }).order(.{ .b = 9, .c = 9 }));
    try testing.expectEqual(std.math.Order.gt, (Specificity{ .b = 1 }).order(.{ .c = 9 }));
    try testing.expectEqual(std.math.Order.eq, (Specificity{ .c = 1 }).order(.{ .c = 1 }));
}
