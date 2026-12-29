//! Selectors by the grammar of Selectors Level 4 §16, parsed into a flat
//! list of parts, written once in order so the parser runs in the compiler
//! and allocates nothing. Each complex selector starts with a `complex` part
//! that holds its specificity and the index one past its last part, and a
//! pseudo-class whose argument is a selector list is followed by its parts.

const std = @import("std");
const Diagnostics = @import("Diagnostics.zig");
const tokenizer = @import("tokenizer.zig");
const Token = tokenizer.Token;
const Tokenizer = tokenizer.Tokenizer;

pub const Error = error{ParseCss};

/// The specificity of a selector, section 15: ids, then classes,
/// attributes and pseudo-classes, then types and pseudo-elements. Each
/// count stops at its largest value rather than wrap, as the section
/// allows.
pub const Specificity = struct {
    a: u16 = 0,
    b: u16 = 0,
    c: u16 = 0,

    pub fn add(x: Specificity, y: Specificity) Specificity {
        return .{ .a = x.a +| y.a, .b = x.b +| y.b, .c = x.c +| y.c };
    }

    pub fn max(x: Specificity, y: Specificity) Specificity {
        return if (x.order(y) == .lt) y else x;
    }

    pub fn order(x: Specificity, y: Specificity) std.math.Order {
        if (x.a != y.a) return std.math.order(x.a, y.a);
        if (x.b != y.b) return std.math.order(x.b, y.b);
        return std.math.order(x.c, y.c);
    }
};

pub const Combinator = enum(u8) {
    /// Whitespace.
    descendant,
    /// `>`
    child,
    /// `+`
    next_sibling,
    /// `~`
    subsequent_sibling,
    /// `||`, of Selectors Level 5.
    column,
};

/// The namespace a type or attribute selector names.
pub const Namespace = union(enum) {
    /// No prefix: the default namespace for a type, none for an attribute.
    default,
    /// `*|`
    any,
    /// `|`, no namespace.
    none,
    /// `prefix|`
    prefix: Token.Loc,
};

pub const Attribute = struct {
    namespace: Namespace,
    name: Token.Loc,
    matcher: Matcher,
    /// The value's token, a string with its quotes or an ident. Empty when
    /// the matcher is `exists`.
    value: Token.Loc,
    case: Case,

    pub const Matcher = enum(u8) {
        /// `[a]`
        exists,
        /// `[a=v]`
        equal,
        /// `[a~=v]`
        includes,
        /// `[a|=v]`
        dash,
        /// `[a^=v]`
        prefix,
        /// `[a$=v]`
        suffix,
        /// `[a*=v]`
        substring,
    };

    pub const Case = enum(u8) {
        /// As the document language says.
        default,
        /// `i`
        insensitive,
        /// `s`
        sensitive,
    };
};

/// The `An+B` of `:nth-child()` and its kin, section 6 of CSS Syntax
/// Level 3.
pub const Nth = struct {
    a: i32,
    b: i32,
};

/// Pseudo-classes of Selectors Level 4 and of the specifications that add
/// to it, each named as it is written with `_` for `-`.
pub const PseudoClass = enum(u8) {
    // Logical combinations, section 4.
    is,
    not,
    where,
    has,
    // Linguistic, section 7.
    dir,
    lang,
    // Location, section 8, with `:local-link` and `:target-within` of
    // Selectors Level 5.
    any_link,
    link,
    visited,
    local_link,
    target,
    target_within,
    scope,
    // User action, section 9.
    hover,
    active,
    focus,
    focus_visible,
    focus_within,
    // Time-dimensional, of Selectors Level 5.
    current,
    past,
    future,
    // Resource state, section 10.
    playing,
    paused,
    seeking,
    buffering,
    stalled,
    muted,
    volume_locked,
    // Element display state, section 11. Selectors Level 4 leaves
    // `:closed` for the future.
    open,
    closed,
    modal,
    fullscreen,
    picture_in_picture,
    popover_open,
    // Input, section 12, with `:blank` of Selectors Level 5.
    enabled,
    disabled,
    read_only,
    read_write,
    placeholder_shown,
    autofill,
    default,
    checked,
    unchecked,
    indeterminate,
    blank,
    valid,
    invalid,
    in_range,
    out_of_range,
    required,
    optional,
    user_valid,
    user_invalid,
    // Tree-structural, section 13.
    root,
    empty,
    nth_child,
    nth_last_child,
    first_child,
    last_child,
    only_child,
    nth_of_type,
    nth_last_of_type,
    first_of_type,
    last_of_type,
    only_of_type,
    // Grid-structural, of Selectors Level 5.
    nth_col,
    nth_last_col,
    // CSS Scoping and Custom States.
    host,
    host_context,
    defined,
    state,
    /// A vendor's, such as `:-moz-focusring`, kept by name.
    vendor,

    /// What the pseudo-class takes in parentheses. No selector in an
    /// argument may hold a pseudo-element.
    pub const Argument = enum {
        none,
        /// `:is()` and `:where()`, which drop an item they cannot read.
        forgiving_list,
        list,
        relative_list,
        compound,
        nth,
        nth_of,
        /// Bytes kept as written.
        raw,
    };

    /// Its argument when written as a function, or null when it is never
    /// one. `:host` and `:current` may be written either way.
    pub fn argument(pseudo: PseudoClass) ?Argument {
        return switch (pseudo) {
            .is, .where => .forgiving_list,
            .not => .list,
            .has => .relative_list,
            .host, .host_context => .compound,
            .current => .list,
            .nth_child, .nth_last_child => .nth_of,
            .nth_of_type, .nth_last_of_type, .nth_col, .nth_last_col => .nth,
            .dir, .lang, .state, .vendor => .raw,
            else => null,
        };
    }

    /// Whether it may be written without an argument.
    pub fn isBare(pseudo: PseudoClass) bool {
        return switch (pseudo) {
            .host, .current, .vendor => true,
            else => pseudo.argument() == null,
        };
    }

    /// Whether what it matches depends on where the element is in the tree.
    pub fn isStructural(pseudo: PseudoClass) bool {
        return switch (pseudo) {
            .root, .empty, .scope, .has, .host, .host_context => true,
            .nth_child, .nth_last_child, .first_child, .last_child, .only_child => true,
            .nth_of_type, .nth_last_of_type, .first_of_type, .last_of_type, .only_of_type => true,
            .nth_col, .nth_last_col => true,
            else => false,
        };
    }
};

/// Pseudo-elements of CSS Pseudo-Elements Level 4 and the specifications
/// that add to it.
pub const PseudoElement = enum(u8) {
    before,
    after,
    first_line,
    first_letter,
    marker,
    placeholder,
    selection,
    target_text,
    spelling_error,
    grammar_error,
    highlight,
    backdrop,
    file_selector_button,
    details_content,
    cue,
    cue_region,
    part,
    slotted,
    view_transition,
    view_transition_group,
    view_transition_image_pair,
    view_transition_old,
    view_transition_new,
    scroll_marker,
    scroll_marker_group,
    scroll_button,
    column,
    checkmark,
    picker_icon,
    picker,
    /// A vendor's, such as `::-webkit-scrollbar`, kept by name.
    vendor,

    pub fn argument(pseudo: PseudoElement) ?PseudoClass.Argument {
        return switch (pseudo) {
            .slotted => .compound,
            .cue, .cue_region => .list,
            .highlight, .part, .view_transition_group, .view_transition_image_pair, .view_transition_old, .view_transition_new, .scroll_button, .picker, .vendor => .raw,
            else => null,
        };
    }

    pub fn isBare(pseudo: PseudoElement) bool {
        return switch (pseudo) {
            .cue, .cue_region, .vendor => true,
            else => pseudo.argument() == null,
        };
    }

    /// Whether the pseudo-class `next` may come after it, itself or in a
    /// logical combination: a user action, where its own specification names
    /// no others (selectors-4 §pseudo-element-states).
    pub fn takes(pseudo: PseudoElement, next: PseudoClass) bool {
        return switch (next) {
            .is, .where, .not, .vendor => true,
            else => switch (pseudo) {
                .vendor => true,
                .part, .file_selector_button, .details_content, .picker, .checkmark, .picker_icon, .scroll_marker, .scroll_button => !next.isStructural(),
                .view_transition_group, .view_transition_image_pair, .view_transition_old, .view_transition_new => next == .only_child,
                .slotted, .selection, .target_text, .spelling_error, .grammar_error, .highlight, .column, .view_transition => false,
                else => switch (next) {
                    .hover, .active, .focus, .focus_visible, .focus_within => true,
                    else => false,
                },
            },
        };
    }

    /// Whether the pseudo-element `next` may come after it (selectors-4
    /// §sub-pseudo-elements).
    pub fn holds(pseudo: PseudoElement, next: PseudoElement) bool {
        return switch (pseudo) {
            .vendor => true,
            .part, .details_content, .picker => next != .part and next != .slotted,
            .slotted => switch (next) {
                .before, .after, .marker, .placeholder, .file_selector_button, .details_content, .backdrop => true,
                .checkmark, .picker_icon, .picker, .scroll_marker, .scroll_marker_group, .scroll_button, .vendor => true,
                else => false,
            },
            .before, .after => next == .marker or next == .column or next == .vendor,
            .column => next == .scroll_marker,
            else => next == .vendor,
        };
    }
};

/// One part of a parsed selector list.
pub const Part = union(enum) {
    /// Starts a complex selector.
    complex: struct {
        /// One past its last part.
        end: u32,
        specificity: Specificity,
        /// Whether it holds an `&`, also in what a forgiving list dropped
        /// (CSS Nesting §syntax).
        has_nesting: bool = false,
    },
    combinator: Combinator,
    /// A type selector. Its name is empty for `*`.
    type: struct { namespace: Namespace, name: Token.Loc },
    /// `#name`, the range after the `#`.
    id: Token.Loc,
    /// `.name`, the range after the `.`.
    class: Token.Loc,
    attribute: Attribute,
    pseudo_class: Pseudo(PseudoClass),
    pseudo_element: Pseudo(PseudoElement),
    /// `&`, which stands for the selector of the rule around it.
    nesting,
};

pub fn Pseudo(comptime Kind: type) type {
    return struct {
        kind: Kind,
        /// Its name as written, after the colons.
        name: Token.Loc,
        /// The argument's bytes inside the parentheses, empty when written
        /// bare.
        argument: Token.Loc,
        /// The argument of `:nth-child()` and its kin.
        nth: Nth = .{ .a = 0, .b = 0 },
        /// One past the parts of a selector list in its argument, which
        /// follow it. The index after its own when it has none.
        end: u32,
    };
}

/// What the argument of `::view-transition-group()` and of the three
/// pseudo-elements inside it selects (css-view-transitions-1
/// §named-view-transition-pseudo, and the classes of level 2): one name or
/// every name, and the classes that the `view-transition-class` of the
/// named element must all hold.
pub const TransitionArgument = struct {
    /// The name as written, or empty for `*` and for classes alone, which
    /// select every name.
    name: []const u8,
    /// What follows the name: each class with its `.` before it.
    classes: []const u8,

    /// The argument that the bytes between the parentheses hold, or null
    /// when they hold none.
    pub fn parse(argument: []const u8) ?TransitionArgument {
        const written = std.mem.trim(u8, argument, " \t\n\r\x0c");
        if (written.len == 0) return null;
        var end: usize = 0;
        while (end < written.len and written[end] != '.') : (end += 1) {
            if (written[end] == '\\') end += 1;
            if (end < written.len and std.ascii.isWhitespace(written[end])) return null;
        }
        end = @min(end, written.len);
        const name = written[0..end];
        const classes = written[end..];
        if (name.len == 0 and classes.len == 0) return null;
        if (std.mem.endsWith(u8, classes, ".") or std.mem.find(u8, classes, "..") != null) return null;
        return .{ .name = if (std.mem.eql(u8, name, "*")) "" else name, .classes = classes };
    }

    /// The classes, each as written.
    pub fn classIterator(argument: TransitionArgument) std.mem.TokenIterator(u8, .scalar) {
        return std.mem.tokenizeScalar(u8, argument.classes, '.');
    }

    /// The specificity of the pseudo-element with this argument: a type
    /// selector's for a name and none for every name, and a class
    /// selector's for each class.
    pub fn specificity(argument: TransitionArgument) Specificity {
        return .{ .b = @intCast(std.mem.count(u8, argument.classes, ".")), .c = @intFromBool(argument.name.len != 0) };
    }
};

test TransitionArgument {
    try std.testing.expectEqualStrings("card", TransitionArgument.parse(" card ").?.name);
    try std.testing.expectEqualStrings("", TransitionArgument.parse("*").?.name);
    try std.testing.expectEqual(Specificity{}, TransitionArgument.parse("*").?.specificity());
    const classed = TransitionArgument.parse("card.row.odd").?;
    try std.testing.expectEqualStrings("card", classed.name);
    var classes = classed.classIterator();
    try std.testing.expectEqualStrings("row", classes.next().?);
    try std.testing.expectEqualStrings("odd", classes.next().?);
    try std.testing.expectEqual(null, classes.next());
    try std.testing.expectEqual(Specificity{ .b = 2, .c = 1 }, classed.specificity());
    try std.testing.expectEqualStrings("", TransitionArgument.parse(".row").?.name);
    try std.testing.expectEqual(null, TransitionArgument.parse(""));
    try std.testing.expectEqual(null, TransitionArgument.parse("a b"));
    try std.testing.expectEqual(null, TransitionArgument.parse("a."));
}

/// Where the parts go: a slice that receives them while it has room, and
/// the count of parts there would be. A parse that counts more than the slice
/// has room for runs again with one of that length.
pub fn Buffer(comptime T: type) type {
    return struct {
        items: []T,
        len: u32 = 0,

        const Self = @This();

        pub fn append(buffer: *Self, item: T) u32 {
            const index = buffer.len;
            if (index < buffer.items.len) buffer.items[index] = item;
            buffer.len += 1;
            return index;
        }

        /// The item at `index`, or null while the parse only counts.
        pub fn at(buffer: *Self, index: u32) ?*T {
            return if (index < buffer.items.len) &buffer.items[index] else null;
        }
    };
}

/// What kind of selector list a prelude or an argument holds.
pub const ListKind = enum {
    /// Complex selectors.
    complex,
    /// Complex selectors that may start with a combinator, as in `:has(> a)`
    /// and a nested rule's `> .child`.
    relative,
    /// Compound selectors, as `:host()` takes.
    compound,
};

/// Parses the selector list in `loc` of `source` into `parts`.
pub fn parseList(
    source: [:0]const u8,
    loc: Token.Loc,
    kind: ListKind,
    parts: *Buffer(Part),
    diagnostics: ?*Diagnostics,
) Error!Specificity {
    return parseListIn(source, 0, loc, kind, parts, diagnostics);
}

/// `parseList` for a list of the sheet that starts at byte `sheet_start` of
/// `source`, whose `@namespace` rules declare the prefixes it may use.
pub fn parseListIn(
    source: [:0]const u8,
    sheet_start: u32,
    loc: Token.Loc,
    kind: ListKind,
    parts: *Buffer(Part),
    diagnostics: ?*Diagnostics,
) Error!Specificity {
    var parser: Parser = .{
        .stream = .{ .tokenizer = .initRange(source, loc) },
        .parts = parts,
        .diagnostics = diagnostics,
        .sheet_start = sheet_start,
    };
    const specificity = try parser.list(kind, false);
    const token = parser.stream.peek();
    if (token.tag != .eof) return parser.fail(.unexpected_token, token.loc);
    return specificity;
}

/// Whether the text at `loc` of `source` is one complex selector that zui
/// knows every part of, as `selector()` of `@supports` asks: a selector that
/// a forgiving list would drop fails it, and so does a vendor's name
/// (css-conditional-4 §at-supports-ext). `sheet_start` is as `parseListIn`
/// has it.
pub fn isSupported(source: [:0]const u8, sheet_start: u32, loc: Token.Loc) bool {
    var parts: Buffer(Part) = .{ .items = &.{} };
    var parser: Parser = .{
        .stream = .{ .tokenizer = .initRange(source, loc) },
        .parts = &parts,
        .diagnostics = null,
        .is_forgiving = false,
        .sheet_start = sheet_start,
    };
    _ = parser.stream.skipWhitespace();
    _ = parser.complex(.complex, false) catch return false;
    return parser.stream.peek().tag == .eof;
}

const Stream = struct {
    tokenizer: Tokenizer,
    peeked: ?Token = null,

    fn peek(s: *Stream) Token {
        if (s.peeked == null) s.peeked = s.tokenizer.next();
        return s.peeked.?;
    }

    fn next(s: *Stream) Token {
        const token = s.peek();
        s.peeked = null;
        return token;
    }

    /// The token after the next.
    fn peekSecond(s: *Stream) Token {
        var copy = s.*;
        _ = copy.next();
        return copy.peek();
    }

    /// Skips whitespace, and returns whether there was any.
    fn skipWhitespace(s: *Stream) bool {
        var skipped = false;
        while (s.peek().tag == .whitespace) {
            _ = s.next();
            skipped = true;
        }
        return skipped;
    }

    fn isDelim(s: *Stream, token: Token, c: u8) bool {
        return token.tag == .delim and s.tokenizer.buffer[token.loc.start] == c;
    }

    fn text(s: *const Stream, token: Token) []const u8 {
        return token.loc.slice(s.tokenizer.buffer);
    }
};

const Parser = struct {
    stream: Stream,
    parts: *Buffer(Part),
    diagnostics: ?*Diagnostics,
    /// Whether the selectors being read are an argument, where a
    /// pseudo-element is not valid: a `<complex-real-selector-list>` or a
    /// compound selector.
    is_in_argument: bool = false,
    /// Whether the selectors being read are inside `:has()`, where `:has()`
    /// is not valid.
    is_in_has: bool = false,
    /// Whether a forgiving list drops what it cannot read, and a vendor's
    /// name parses. Else both fail.
    is_forgiving: bool = true,
    /// Whether the complex selector being read holds an `&`.
    has_nesting: bool = false,
    /// The pseudo-element before what is being read, in the same compound
    /// selector or around the logical combination it is an argument of.
    element: ?PseudoElement = null,
    /// Where the sheet starts whose `@namespace` rules declare prefixes.
    sheet_start: u32 = 0,

    /// What `compound` read.
    const Compound = struct {
        specificity: Specificity,
        /// Whether it ends with a pseudo-element, after which no combinator
        /// may come.
        has_element: bool,
    };

    fn fail(p: *Parser, tag: Diagnostics.Tag, loc: Token.Loc) Error {
        if (p.diagnostics) |d| d.set(tag, loc);
        return error.ParseCss;
    }

    /// Whether the list ends at this token: the end of the range, or the
    /// `)` of the function it is the argument of.
    fn isListEnd(token: Token, nested: bool) bool {
        return token.tag == .eof or (nested and token.tag == .r_paren);
    }

    fn list(p: *Parser, kind: ListKind, nested: bool) Error!Specificity {
        var specificity: Specificity = .{};
        while (true) {
            _ = p.stream.skipWhitespace();
            specificity = specificity.max(try p.complex(kind, nested));
            const token = p.stream.peek();
            if (token.tag == .comma) {
                _ = p.stream.next();
                continue;
            }
            if (isListEnd(token, nested)) return specificity;
            return p.fail(.unexpected_token, token.loc);
        }
    }

    /// A forgiving list, section 4.2: an item it cannot read is dropped,
    /// and an empty list is allowed.
    fn forgivingList(p: *Parser, kind: ListKind) Error!Specificity {
        var specificity: Specificity = .{};
        while (true) {
            _ = p.stream.skipWhitespace();
            if (p.stream.peek().tag == .r_paren) return specificity;
            if (!p.is_forgiving) return p.list(kind, true);
            const parts_len = p.parts.len;
            var attempt = p.*;
            attempt.diagnostics = null;
            if (attempt.complex(kind, true)) |item| {
                _ = attempt.stream.skipWhitespace();
                const after = attempt.stream.peek();
                if (after.tag == .comma or after.tag == .r_paren) {
                    p.stream = attempt.stream;
                    p.has_nesting = attempt.has_nesting;
                    specificity = specificity.max(item);
                } else {
                    p.parts.len = parts_len;
                    p.skipItem();
                }
            } else |_| {
                p.parts.len = parts_len;
                p.skipItem();
            }
            if (p.stream.peek().tag == .comma) {
                _ = p.stream.next();
                continue;
            }
            if (p.stream.peek().tag == .r_paren) return specificity;
            return p.fail(.eof_in_block, p.stream.peek().loc);
        }
    }

    /// Skips to the `,` or `)` that ends a list item, past nested blocks,
    /// and notes an `&` in it.
    fn skipItem(p: *Parser) void {
        var depth: u32 = 0;
        while (true) {
            const token = p.stream.peek();
            switch (token.tag) {
                .eof => return,
                .comma => if (depth == 0) return,
                .r_paren => if (depth == 0) return else {
                    depth -= 1;
                },
                .r_bracket, .r_brace => depth -|= 1,
                .function, .l_paren, .l_bracket, .l_brace => depth += 1,
                .delim => if (p.stream.isDelim(token, '&')) {
                    p.has_nesting = true;
                },
                else => {},
            }
            _ = p.stream.next();
        }
    }

    fn complex(p: *Parser, kind: ListKind, nested: bool) Error!Specificity {
        const header = p.parts.append(.{ .complex = .{ .end = 0, .specificity = .{} } });
        var specificity: Specificity = .{};
        const around_nests = p.has_nesting;
        p.has_nesting = false;
        defer p.has_nesting = p.has_nesting or around_nests;
        if (kind == .relative) {
            if (p.combinator()) |found| {
                _ = p.parts.append(.{ .combinator = found });
                _ = p.stream.skipWhitespace();
            }
        }
        while (true) {
            const unit = try p.compound();
            specificity = specificity.add(unit.specificity);
            if (kind == .compound) break;
            const had_whitespace = p.stream.skipWhitespace();
            const token = p.stream.peek();
            if (token.tag == .comma or isListEnd(token, nested)) break;
            // A pseudo-element ends its complex selector (section 16).
            if (unit.has_element) return p.fail(.after_pseudo_element, token.loc);
            if (p.combinator()) |found| {
                _ = p.parts.append(.{ .combinator = found });
                _ = p.stream.skipWhitespace();
                const after = p.stream.peek();
                if (after.tag == .comma or isListEnd(after, nested)) return p.fail(.dangling_combinator, token.loc);
                continue;
            }
            if (had_whitespace) {
                _ = p.parts.append(.{ .combinator = .descendant });
                continue;
            }
            return p.fail(.unexpected_token, token.loc);
        }
        _ = p.stream.skipWhitespace();
        if (p.parts.at(header)) |part| part.* = .{ .complex = .{ .end = p.parts.len, .specificity = specificity, .has_nesting = p.has_nesting } };
        return specificity;
    }

    /// Consumes a combinator other than whitespace, if one is next.
    fn combinator(p: *Parser) ?Combinator {
        const token = p.stream.peek();
        if (token.tag != .delim) return null;
        const found: Combinator = switch (p.stream.text(token)[0]) {
            '>' => .child,
            '+' => .next_sibling,
            '~' => .subsequent_sibling,
            '|' => if (p.stream.isDelim(p.stream.peekSecond(), '|')) .column else return null,
            else => return null,
        };
        _ = p.stream.next();
        if (found == .column) _ = p.stream.next();
        return found;
    }

    /// A compound selector: a type, then subclasses, then pseudo-elements
    /// each followed by pseudo-classes.
    fn compound(p: *Parser) Error!Compound {
        var specificity: Specificity = .{};
        const start = p.parts.len;
        const first = p.stream.peek();
        const around = p.element;
        defer p.element = around;
        if (try p.typeSelector()) |is_universal| {
            if (around != null) return p.fail(.after_pseudo_element, first.loc);
            if (!is_universal) specificity.c +|= 1;
        }
        while (true) {
            const token = p.stream.peek();
            const after_element = p.element != null;
            switch (token.tag) {
                .hash => {
                    if (after_element) return p.fail(.after_pseudo_element, token.loc);
                    if (!token.flags.is_id) return p.fail(.invalid_id, token.loc);
                    _ = p.stream.next();
                    _ = p.parts.append(.{ .id = .{ .start = token.loc.start + 1, .end = token.loc.end } });
                    specificity.a +|= 1;
                },
                .l_bracket => {
                    if (after_element) return p.fail(.after_pseudo_element, token.loc);
                    _ = p.stream.next();
                    _ = p.parts.append(.{ .attribute = try p.attribute() });
                    specificity.b +|= 1;
                },
                .colon => {
                    _ = p.stream.next();
                    if (p.stream.peek().tag == .colon) {
                        _ = p.stream.next();
                        if (p.is_in_argument) return p.fail(.unexpected_token, p.stream.peek().loc);
                        specificity = specificity.add(try p.pseudoElement(false));
                    } else specificity = specificity.add(try p.pseudoClass());
                },
                .delim => switch (p.stream.text(token)[0]) {
                    '.' => {
                        if (after_element) return p.fail(.after_pseudo_element, token.loc);
                        _ = p.stream.next();
                        // A comment may come between, but no whitespace.
                        const name = p.stream.next();
                        if (name.tag != .ident) return p.fail(.unexpected_token, name.loc);
                        _ = p.parts.append(.{ .class = name.loc });
                        specificity.b +|= 1;
                    },
                    '&' => {
                        if (after_element) return p.fail(.after_pseudo_element, token.loc);
                        _ = p.stream.next();
                        _ = p.parts.append(.nesting);
                        p.has_nesting = true;
                    },
                    else => break,
                },
                else => break,
            }
        }
        if (p.parts.len == start) return p.fail(.expected_selector, first.loc);
        return .{ .specificity = specificity, .has_element = p.element != null };
    }

    /// A type selector or `*`, with its namespace, if one is next. Returns
    /// whether it was `*`.
    fn typeSelector(p: *Parser) Error!?bool {
        const token = p.stream.peek();
        const is_star = p.stream.isDelim(token, '*');
        const is_bar = p.stream.isDelim(token, '|') and !p.stream.isDelim(p.stream.peekSecond(), '|');
        if (token.tag != .ident and !is_star and !is_bar) return null;
        var namespace: Namespace = .default;
        if (is_bar) {
            _ = p.stream.next();
            namespace = .none;
        } else if (p.stream.isDelim(p.stream.peekSecond(), '|')) {
            var copy = p.stream;
            _ = copy.next();
            _ = copy.next();
            const after = copy.peek();
            // `ns|name`, `ns|*`, but not `a||b`, nor `[a|=b]` in an attribute.
            if (after.tag == .ident or copy.isDelim(after, '*')) {
                namespace = if (is_star) .any else .{ .prefix = token.loc };
                if (!is_star) try p.checkPrefix(token);
                p.stream = copy;
            }
        }
        const name = p.stream.next();
        if (name.tag == .ident) {
            _ = p.parts.append(.{ .type = .{ .namespace = namespace, .name = name.loc } });
            return false;
        }
        if (p.stream.isDelim(name, '*')) {
            _ = p.parts.append(.{ .type = .{ .namespace = namespace, .name = .{ .start = name.loc.end, .end = name.loc.end } } });
            return true;
        }
        return p.fail(.expected_selector, name.loc);
    }

    /// Fails unless a `@namespace` rule declares the prefix `token`
    /// names, which section 3.9 asks of every prefix.
    fn checkPrefix(p: *Parser, token: Token) Error!void {
        if (!isDeclaredPrefix(p.stream.tokenizer.buffer, p.sheet_start, token.loc)) return p.fail(.unexpected_token, token.loc);
    }

    /// The inside of `[...]`, after the `[`.
    fn attribute(p: *Parser) Error!Attribute {
        _ = p.stream.skipWhitespace();
        var namespace: Namespace = .default;
        var token = p.stream.next();
        const second = p.stream.peek();
        const bar_then_name = p.stream.isDelim(second, '|') and p.stream.peekSecond().tag == .ident;
        if (p.stream.isDelim(token, '|') and second.tag == .ident) {
            namespace = .none;
            token = p.stream.next();
        } else if ((token.tag == .ident or p.stream.isDelim(token, '*')) and bar_then_name) {
            namespace = if (token.tag == .ident) .{ .prefix = token.loc } else .any;
            if (token.tag == .ident) try p.checkPrefix(token);
            _ = p.stream.next();
            token = p.stream.next();
        }
        if (token.tag != .ident) return p.fail(.invalid_attribute, token.loc);
        var result: Attribute = .{ .namespace = namespace, .name = token.loc, .matcher = .exists, .value = .{ .start = 0, .end = 0 }, .case = .default };
        _ = p.stream.skipWhitespace();
        token = p.stream.next();
        if (token.tag == .r_bracket) return result;
        if (token.tag != .delim) return p.fail(.invalid_attribute, token.loc);
        result.matcher = switch (p.stream.text(token)[0]) {
            '=' => .equal,
            '~' => .includes,
            '|' => .dash,
            '^' => .prefix,
            '$' => .suffix,
            '*' => .substring,
            else => return p.fail(.invalid_attribute, token.loc),
        };
        if (result.matcher != .equal) {
            // A comment may come between, but no whitespace.
            const equals = p.stream.next();
            if (!p.stream.isDelim(equals, '=')) return p.fail(.invalid_attribute, equals.loc);
        }
        _ = p.stream.skipWhitespace();
        token = p.stream.next();
        if (token.tag != .ident and token.tag != .string) return p.fail(.invalid_attribute, token.loc);
        result.value = token.loc;
        _ = p.stream.skipWhitespace();
        token = p.stream.next();
        if (token.tag == .ident) {
            const text = p.stream.text(token);
            result.case = if (tokenizer.eqlKeyword(text, "i")) .insensitive else if (tokenizer.eqlKeyword(text, "s")) .sensitive else return p.fail(.invalid_attribute, token.loc);
            _ = p.stream.skipWhitespace();
            token = p.stream.next();
        }
        if (token.tag != .r_bracket) return p.fail(.invalid_attribute, token.loc);
        return result;
    }

    /// A pseudo-class after its `:`. The four pseudo-elements of CSS 2 may
    /// be written with one colon, and come out as pseudo-elements.
    fn pseudoClass(p: *Parser) Error!Specificity {
        const token = p.stream.peek();
        if (token.tag != .ident and token.tag != .function) return p.fail(.expected_selector, token.loc);
        const name = nameOf(p.stream.text(token), token.tag == .function);
        inline for (.{ "before", "after", "first-line", "first-letter" }) |legacy| {
            if (token.tag == .ident and tokenizer.eqlKeyword(name, legacy)) {
                if (p.is_in_argument) return p.fail(.unexpected_token, token.loc);
                return p.pseudoElement(true);
            }
        }
        var kind = lookup(PseudoClass, name) orelse return p.fail(.unknown_pseudo_class, token.loc);
        if (kind == .vendor and tokenizer.eqlKeyword(name, "-webkit-autofill")) kind = .autofill;
        if (kind == .has and p.is_in_has) return p.fail(.unexpected_token, token.loc);
        if (p.element) |element| if (!element.takes(kind)) return p.fail(.after_pseudo_element, token.loc);
        const pseudo = try p.pseudoRest(PseudoClass, kind, token);
        var specificity = pseudo.specificity;
        // `:where()` adds nothing, and the others that take a list add only
        // their argument's most specific selector, section 15.
        switch (kind) {
            .where => specificity = .{},
            .is, .not, .has => {},
            else => specificity.b +|= 1,
        }
        return specificity;
    }

    fn pseudoElement(p: *Parser, legacy: bool) Error!Specificity {
        const token = p.stream.peek();
        if (token.tag != .ident and token.tag != .function) return p.fail(.expected_selector, token.loc);
        const name = nameOf(p.stream.text(token), token.tag == .function);
        const kind = lookup(PseudoElement, name) orelse return p.fail(.unknown_pseudo_element, token.loc);
        if (legacy) std.safety.assert(token.tag == .ident);
        // Appendix B keeps every `::-webkit-` name that is not a function.
        if (kind == .vendor and token.tag == .function and std.ascii.startsWithIgnoreCase(name, "-webkit-")) {
            return p.fail(.pseudo_class_form, token.loc);
        }
        if (p.element) |element| if (!element.holds(kind)) return p.fail(.after_pseudo_element, token.loc);
        var specificity = (try p.pseudoRest(PseudoElement, kind, token)).specificity;
        specificity.c +|= 1;
        p.element = kind;
        return specificity;
    }

    /// The rest of a pseudo-class or pseudo-element at `token`: its
    /// argument, if it is a function.
    fn pseudoRest(p: *Parser, comptime Kind: type, kind: Kind, token: Token) Error!struct { specificity: Specificity } {
        if (kind == .vendor and !p.is_forgiving) return p.fail(.expected_selector, token.loc);
        _ = p.stream.next();
        const name: Token.Loc = .{ .start = token.loc.start, .end = if (token.tag == .function) token.loc.end - 1 else token.loc.end };
        const index = p.parts.append(@unionInit(Part, if (Kind == PseudoClass) "pseudo_class" else "pseudo_element", .{
            .kind = kind,
            .name = name,
            .argument = .{ .start = token.loc.end, .end = token.loc.end },
            .end = 0,
        }));
        var specificity: Specificity = .{};
        var nth: Nth = .{ .a = 0, .b = 0 };
        const argument_start = p.stream.peek().loc.start;
        if (token.tag == .ident) {
            if (!kind.isBare()) return p.fail(.pseudo_class_form, token.loc);
        } else {
            const form = kind.argument() orelse return p.fail(.pseudo_class_form, token.loc);
            const outer = .{ p.is_in_argument, p.is_in_has, p.element };
            defer p.is_in_argument, p.is_in_has, p.element = outer;
            p.is_in_argument = true;
            // What a logical combination holds is held to what it comes after.
            const is_logical = Kind == PseudoClass and (kind == .is or kind == .where or kind == .not);
            if (!is_logical) p.element = null;
            if (Kind == PseudoClass and kind == .has) p.is_in_has = true;
            switch (form) {
                .none => unreachable,
                .forgiving_list => specificity = try p.forgivingList(.complex),
                .list => specificity = try p.list(.complex, true),
                .relative_list => specificity = try p.list(.relative, true),
                .compound => {
                    _ = p.stream.skipWhitespace();
                    specificity = try p.complex(.compound, true);
                },
                .nth, .nth_of => {
                    nth = try p.anPlusB();
                    _ = p.stream.skipWhitespace();
                    const of = p.stream.peek();
                    if (form == .nth_of and of.tag == .ident and tokenizer.eqlKeyword(p.stream.text(of), "of")) {
                        _ = p.stream.next();
                        specificity = try p.list(.complex, true);
                    }
                },
                .raw => try p.rawArgument(if (Kind == PseudoClass) switch (kind) {
                    .dir, .state => .ident,
                    .lang => .languages,
                    else => .any,
                } else switch (kind) {
                    .part => .idents,
                    .highlight => .highlight,
                    .scroll_button => .direction,
                    .picker => .picker,
                    .view_transition_group, .view_transition_image_pair, .view_transition_old, .view_transition_new => .transition,
                    else => .any,
                }),
            }
            const close = p.stream.next();
            if (close.tag != .r_paren) return p.fail(if (close.tag == .eof) .eof_in_block else .unexpected_token, close.loc);
            if (p.parts.at(index)) |part| switch (part.*) {
                inline .pseudo_class, .pseudo_element => |*value| {
                    value.argument = .{ .start = argument_start, .end = close.loc.start };
                    value.nth = nth;
                },
                else => unreachable,
            };
        }
        if (p.parts.at(index)) |part| switch (part.*) {
            inline .pseudo_class, .pseudo_element => |*value| value.end = p.parts.len,
            else => unreachable,
        };
        return .{ .specificity = specificity };
    }

    /// What a raw argument must hold.
    const Raw = enum {
        /// Anything, as a vendor's argument.
        any,
        /// One ident, as `:dir()` takes.
        ident,
        /// One ident or more, as `::part()` takes.
        idents,
        /// The name of a highlight, or `*`.
        highlight,
        /// Where a button scrolls, or `*` (css-overflow-5 §scroll-buttons).
        direction,
        /// `select`, the one element with a picker.
        picker,
        /// What `TransitionArgument` holds.
        transition,
        /// Idents and strings with commas between, as `:lang()` takes.
        languages,
    };

    /// Checks a raw argument against `form`, and skips it up to its `)`.
    fn rawArgument(p: *Parser, form: Raw) Error!void {
        _ = p.stream.skipWhitespace();
        switch (form) {
            .any => p.skipItemsToParen(),
            .idents => while (true) {
                const token = p.stream.next();
                if (token.tag != .ident) return p.fail(.unexpected_token, token.loc);
                _ = p.stream.skipWhitespace();
                if (p.stream.peek().tag == .r_paren) return;
            },
            .highlight, .direction, .picker => {
                const token = p.stream.next();
                const is_name = if (token.tag == .ident) switch (form) {
                    .direction => scroll_directions.has(p.stream.text(token)),
                    .picker => tokenizer.eqlKeyword(p.stream.text(token), "select"),
                    else => true,
                } else form != .picker and p.stream.isDelim(token, '*');
                if (!is_name) return p.fail(.unexpected_token, token.loc);
                _ = p.stream.skipWhitespace();
            },
            .transition => {
                const token = p.stream.peek();
                if ((token.tag == .ident and !tokenizer.isReserved(p.stream.text(token))) or p.stream.isDelim(token, '*')) {
                    _ = p.stream.next();
                } else if (!p.stream.isDelim(token, '.')) return p.fail(.unexpected_token, token.loc);
                while (p.stream.isDelim(p.stream.peek(), '.')) {
                    _ = p.stream.next();
                    const class = p.stream.next();
                    if (class.tag != .ident) return p.fail(.unexpected_token, class.loc);
                }
                _ = p.stream.skipWhitespace();
            },
            .ident, .languages => while (true) {
                const token = p.stream.next();
                if (token.tag != .ident and (form == .ident or token.tag != .string)) return p.fail(.unexpected_token, token.loc);
                _ = p.stream.skipWhitespace();
                if (form == .ident or p.stream.peek().tag != .comma) return;
                _ = p.stream.next();
                _ = p.stream.skipWhitespace();
            },
        }
    }

    const scroll_directions: std.StaticStringMapWithEql(void, std.static_string_map.eqlAsciiIgnoreCase) = .initComptime(.{
        .{"up"},          .{"down"},      .{"left"},         .{"right"},
        .{"block-start"}, .{"block-end"}, .{"inline-start"}, .{"inline-end"},
    });

    /// Skips the bytes of a raw argument, up to its `)`.
    fn skipItemsToParen(p: *Parser) void {
        while (true) {
            p.skipItem();
            if (p.stream.peek().tag != .comma) return;
            _ = p.stream.next();
        }
    }

    /// `An+B`, by section 6.2 of CSS Syntax Level 3. An ident and a unit
    /// are compared with their escapes decoded and in any case.
    fn anPlusB(p: *Parser) Error!Nth {
        _ = p.stream.skipWhitespace();
        var token = p.stream.next();
        const has_plus = p.stream.isDelim(token, '+');
        if (has_plus) {
            // `+n`, with no whitespace between the sign and the n.
            token = p.stream.next();
            if (token.tag != .ident) return p.fail(.invalid_nth, token.loc);
        }
        const text = p.stream.text(token);
        var buffer: [16]u8 = undefined;
        switch (token.tag) {
            .number => {
                if (!token.flags.is_integer) return p.fail(.invalid_nth, token.loc);
                return .{ .a = 0, .b = try p.integer(token, text) };
            },
            .ident => {
                const name = lowerAscii(text, &buffer) orelse return p.fail(.invalid_nth, token.loc);
                if (!has_plus and std.mem.eql(u8, name, "odd")) return .{ .a = 2, .b = 1 };
                if (!has_plus and std.mem.eql(u8, name, "even")) return .{ .a = 2, .b = 0 };
                // `+` comes only before an ident that starts with `n`.
                if (name[0] == '-' and !has_plus) return p.nPart(-1, name[1..], token);
                return p.nPart(1, name, token);
            },
            .dimension => {
                if (!token.flags.is_integer) return p.fail(.invalid_nth, token.loc);
                const number_len = tokenizer.numberLength(text);
                const a = try p.integer(token, text[0..number_len]);
                const unit = lowerAscii(text[number_len..], &buffer) orelse return p.fail(.invalid_nth, token.loc);
                return p.nPart(a, unit, token);
            },
            else => return p.fail(.invalid_nth, token.loc),
        }
    }

    /// The part of `An+B` from the `n` on, where `rest` is the lowercase
    /// text of `token` from its `n`.
    fn nPart(p: *Parser, a: i32, rest: []const u8, token: Token) Error!Nth {
        if (rest.len == 0 or rest[0] != 'n') return p.fail(.invalid_nth, token.loc);
        const after_n = rest[1..];
        if (after_n.len == 0) {
            // `An`, `An+B`, `An + B`, `An -B`.
            var copy = p.stream;
            _ = copy.skipWhitespace();
            const next = copy.peek();
            if (next.tag == .number and next.flags.is_integer and (copy.text(next)[0] == '+' or copy.text(next)[0] == '-')) {
                p.stream = copy;
                _ = p.stream.next();
                return .{ .a = a, .b = try p.integer(next, copy.text(next)) };
            }
            if (copy.isDelim(next, '+') or copy.isDelim(next, '-')) {
                p.stream = copy;
                _ = p.stream.next();
                const sign: i32 = if (copy.isDelim(next, '-')) -1 else 1;
                return .{ .a = a, .b = sign * try p.signlessInteger() };
            }
            return .{ .a = a, .b = 0 };
        }
        if (after_n[0] != '-') return p.fail(.invalid_nth, token.loc);
        if (after_n.len == 1) return .{ .a = a, .b = -try p.signlessInteger() };
        for (after_n[1..]) |c| if (!std.ascii.isDigit(c)) return p.fail(.invalid_nth, token.loc);
        return .{ .a = a, .b = try p.integer(token, after_n) };
    }

    fn signlessInteger(p: *Parser) Error!i32 {
        _ = p.stream.skipWhitespace();
        const token = p.stream.next();
        const text = p.stream.text(token);
        if (token.tag != .number or !token.flags.is_integer or text[0] == '+' or text[0] == '-') return p.fail(.invalid_nth, token.loc);
        return p.integer(token, text);
    }

    fn integer(p: *Parser, token: Token, text: []const u8) Error!i32 {
        return std.fmt.parseInt(i32, text, 10) catch p.fail(.invalid_nth, token.loc);
    }
};

/// The name of an ident or a function token, without the `(`.
fn nameOf(text: []const u8, is_function: bool) []const u8 {
    return if (is_function) text[0 .. text.len - 1] else text;
}

/// The member of `Kind` named `name`, compared as CSS compares keywords,
/// or `vendor` for a name with a vendor's prefix.
fn lookup(comptime Kind: type, name: []const u8) ?Kind {
    if (name.len > 1 and name[0] == '-' and name[1] != '-') return .vendor;
    var buffer: [32]u8 = undefined;
    const lower = lowerAscii(name, &buffer) orelse return null;
    for (lower) |*c| if (c.* == '-') {
        c.* = '_';
    };
    const kind = std.meta.stringToEnum(Kind, lower) orelse return null;
    return if (kind == .vendor) null else kind;
}

/// The name `raw` with its escapes decoded and in lowercase, written to
/// `buffer`, or null when it holds a code point past ASCII or does not
/// fit.
fn lowerAscii(raw: []const u8, buffer: []u8) ?[]u8 {
    var len: usize = 0;
    var it: tokenizer.CodePoints = .{ .raw = raw };
    while (it.next()) |c| {
        if (len == buffer.len or c > 0x7f) return null;
        buffer[len] = std.ascii.toLower(@intCast(c));
        len += 1;
    }
    return buffer[0..len];
}

/// Whether a `@namespace` rule at the top of the sheet that starts at byte
/// `start` of `source` declares the prefix at `prefix`. Such rules come before every style rule, so the scan stops
/// at the first rule that is not `@charset`, `@import`, `@namespace` or a
/// `@layer` statement. A source that is not a sheet declares no prefix, as
/// section 3.8 says of a language with no way to declare one.
fn isDeclaredPrefix(source: [:0]const u8, start: u32, prefix: Token.Loc) bool {
    var t: Tokenizer = if (start == 0) .init(source) else .initRange(source, .{ .start = start, .end = @intCast(source.len) });
    while (true) {
        const token = t.next();
        switch (token.tag) {
            .whitespace, .cdo, .cdc => continue,
            .at_keyword => {},
            else => return false,
        }
        const name = token.loc.slice(source)[1..];
        if (tokenizer.eqlKeyword(name, "namespace")) {
            var first = t.next();
            while (first.tag == .whitespace) first = t.next();
            if (first.tag == .ident and eqlNames(first.loc.slice(source), prefix.slice(source))) return true;
        } else if (!tokenizer.eqlKeyword(name, "charset") and !tokenizer.eqlKeyword(name, "import") and !tokenizer.eqlKeyword(name, "layer")) {
            return false;
        }
        // Skip to the `;` that ends the statement. A block ends the rules
        // that may come before a `@namespace`.
        var depth: u32 = 0;
        while (true) {
            const inner = t.next();
            switch (inner.tag) {
                .eof, .l_brace => return false,
                .function, .l_paren, .l_bracket => depth += 1,
                .r_paren, .r_bracket => depth -|= 1,
                .semicolon => if (depth == 0) break,
                else => {},
            }
        }
    }
}

/// Whether two names are the same once their escapes are decoded, as a
/// namespace prefix is compared.
fn eqlNames(a: []const u8, b: []const u8) bool {
    var left: tokenizer.CodePoints = .{ .raw = a };
    var right: tokenizer.CodePoints = .{ .raw = b };
    while (true) {
        const x = left.next();
        if (x != right.next()) return false;
        if (x == null) return true;
    }
}

test {
    _ = @import("selector_test.zig");
}

/// Parses `source` as a selector list into a fixed buffer, for the tests.
fn testParse(source: [:0]const u8, kind: ListKind, storage: []Part) !struct { []Part, Specificity } {
    var parts: Buffer(Part) = .{ .items = storage };
    var diagnostics: Diagnostics = .{ .source = source };
    const specificity = parseList(source, .{ .start = 0, .end = @intCast(source.len) }, kind, &parts, &diagnostics) catch |err| {
        std.debug.print("{f}\n", .{diagnostics});
        return err;
    };
    try std.testing.expect(parts.len <= storage.len);
    return .{ storage[0..parts.len], specificity };
}

fn expectSpecificity(expected: Specificity, source: [:0]const u8) !void {
    var storage: [32]Part = undefined;
    _, const specificity = try testParse(source, .complex, &storage);
    try std.testing.expectEqual(expected, specificity);
}

fn expectFailure(tag: Diagnostics.Tag, column: u32, source: [:0]const u8) !void {
    var storage: [32]Part = undefined;
    var parts: Buffer(Part) = .{ .items = &storage };
    var diagnostics: Diagnostics = .{ .source = source };
    try std.testing.expectError(error.ParseCss, parseList(source, .{ .start = 0, .end = @intCast(source.len) }, .complex, &parts, &diagnostics));
    try std.testing.expectEqual(tag, diagnostics.tag);
    try std.testing.expectEqual(column, diagnostics.location().column);
}

fn expectNth(expected: Nth, comptime argument: []const u8) !void {
    var storage: [4]Part = undefined;
    const parts, _ = try testParse(":nth-child(" ++ argument ++ ")", .complex, &storage);
    try std.testing.expectEqual(expected, parts[1].pseudo_class.nth);
}

test "a complex selector" {
    const source = "ul.menu > li:hover a[href^='http' i]";
    var storage: [16]Part = undefined;
    const parts, const specificity = try testParse(source, .complex, &storage);
    try std.testing.expectEqual(9, parts.len);
    try std.testing.expectEqual(9, parts[0].complex.end);
    try std.testing.expectEqualStrings("ul", parts[1].type.name.slice(source));
    try std.testing.expectEqualStrings("menu", parts[2].class.slice(source));
    try std.testing.expectEqual(Combinator.child, parts[3].combinator);
    try std.testing.expectEqual(PseudoClass.hover, parts[5].pseudo_class.kind);
    try std.testing.expectEqual(Combinator.descendant, parts[6].combinator);
    try std.testing.expectEqual(Attribute.Matcher.prefix, parts[8].attribute.matcher);
    try std.testing.expectEqual(Attribute.Case.insensitive, parts[8].attribute.case);
    try std.testing.expectEqualStrings("'http'", parts[8].attribute.value.slice(source));
    try std.testing.expectEqual(Specificity{ .a = 0, .b = 3, .c = 3 }, specificity);
}

test "lists, namespaces and combinators" {
    var storage: [32]Part = undefined;
    const source = "@namespace svg url(x); a, svg|rect, *|*, |b, *, a ~ b + c || d, &.x";
    var buffer: Buffer(Part) = .{ .items = &storage };
    _ = try parseList(source, .{ .start = 23, .end = source.len }, .complex, &buffer, null);
    const parts = storage[0..buffer.len];
    try std.testing.expectEqualStrings("svg", parts[3].type.namespace.prefix.slice(source));
    try std.testing.expectEqual(Namespace.any, parts[5].type.namespace);
    try std.testing.expectEqualStrings("", parts[5].type.name.slice(source));
    try std.testing.expectEqual(Namespace.none, parts[7].type.namespace);
    try std.testing.expectEqual(Combinator.subsequent_sibling, parts[12].combinator);
    try std.testing.expectEqual(Combinator.next_sibling, parts[14].combinator);
    try std.testing.expectEqual(Combinator.column, parts[16].combinator);
    try std.testing.expectEqual(Part.nesting, parts[19]);
}

test "relative selectors" {
    var storage: [8]Part = undefined;
    const parts, _ = try testParse("> .child, + b", .relative, &storage);
    try std.testing.expectEqual(Combinator.child, parts[1].combinator);
    try std.testing.expectEqual(Combinator.next_sibling, parts[4].combinator);
}

test "pseudo-classes with selector lists" {
    var storage: [16]Part = undefined;
    const source = "a:not(.x, #y):has(> img)";
    const parts, _ = try testParse(source, .complex, &storage);
    const not = parts[2].pseudo_class;
    try std.testing.expectEqual(PseudoClass.not, not.kind);
    try std.testing.expectEqualStrings(".x, #y", not.argument.slice(source));
    try std.testing.expectEqual(7, not.end);
    try std.testing.expectEqual(PseudoClass.has, parts[7].pseudo_class.kind);
    try std.testing.expectEqual(Combinator.child, parts[9].combinator);
    try std.testing.expectEqual(parts.len, parts[7].pseudo_class.end);
}

test "specificity follows section 17" {
    try expectSpecificity(.{}, "*");
    try expectSpecificity(.{ .c = 1 }, "li");
    try expectSpecificity(.{ .c = 2 }, "li::before");
    try expectSpecificity(.{ .c = 2 }, "li:before");
    try expectSpecificity(.{ .b = 1, .c = 2 }, "ul li.red");
    try expectSpecificity(.{ .a = 1 }, "#x");
    try expectSpecificity(.{ .a = 1 }, ":is(em, #x) ");
    try expectSpecificity(.{ .b = 1 }, ".a:where(#x, .b .c)");
    try expectSpecificity(.{ .a = 1, .b = 1 }, ":not(.a, #b.c, d)");
    try expectSpecificity(.{ .b = 2 }, ":nth-child(2n of .x)");
    try expectSpecificity(.{ .b = 1, .c = 1 }, "a:hover");
    try expectSpecificity(.{ .b = 1 }, "[href]");
}

test "an+b" {
    try expectNth(.{ .a = 2, .b = 1 }, "odd");
    try expectNth(.{ .a = 2, .b = 0 }, "EVEN");
    try expectNth(.{ .a = 0, .b = 3 }, "3");
    try expectNth(.{ .a = 0, .b = -3 }, "-3");
    try expectNth(.{ .a = 1, .b = 0 }, "n");
    try expectNth(.{ .a = -1, .b = 3 }, "-n+3");
    try expectNth(.{ .a = 1, .b = 2 }, "+n+2");
    try expectNth(.{ .a = 2, .b = 1 }, "2n+1");
    try expectNth(.{ .a = 2, .b = 1 }, " 2n + 1 ");
    try expectNth(.{ .a = 2, .b = -1 }, "2n-1");
    try expectNth(.{ .a = 2, .b = -1 }, "2n- 1");
    try expectNth(.{ .a = 2, .b = -1 }, "2n - 1");
    try expectNth(.{ .a = -2, .b = 4 }, "-2n+4");
    try expectNth(.{ .a = 1, .b = -5 }, "n-5");
    try expectNth(.{ .a = 3, .b = 0 }, "3N");
}

test "forgiving lists drop what they cannot read" {
    var storage: [16]Part = undefined;
    const parts, const specificity = try testParse(":is(.a, 4px, #b) :where()", .complex, &storage);
    try std.testing.expectEqual(PseudoClass.is, parts[1].pseudo_class.kind);
    try std.testing.expectEqual(6, parts[1].pseudo_class.end);
    try std.testing.expectEqual(Specificity{ .a = 1 }, specificity);
}

test "raw arguments and vendors" {
    var storage: [16]Part = undefined;
    const source = ":lang(en, \"fr\")::part(label icon):-moz-focusring::-webkit-scrollbar";
    const parts, _ = try testParse(source, .complex, &storage);
    try std.testing.expectEqualStrings("en, \"fr\"", parts[1].pseudo_class.argument.slice(source));
    try std.testing.expectEqualStrings("label icon", parts[2].pseudo_element.argument.slice(source));
    try std.testing.expectEqual(PseudoClass.vendor, parts[3].pseudo_class.kind);
    try std.testing.expectEqualStrings("-moz-focusring", parts[3].pseudo_class.name.slice(source));
    try std.testing.expectEqual(PseudoElement.vendor, parts[4].pseudo_element.kind);
}

test "escaped names" {
    var storage: [4]Part = undefined;
    const source = ".sm\\:p-4";
    const parts, _ = try testParse(source, .complex, &storage);
    try std.testing.expect(tokenizer.eqlName(parts[1].class.slice(source), "sm:p-4"));
}

test "it counts before it writes" {
    var parts: Buffer(Part) = .{ .items = &.{} };
    const source = "a > b:is(.c, .d)";
    _ = try parseList(source, .{ .start = 0, .end = source.len }, .complex, &parts, null);
    try std.testing.expectEqual(9, parts.len);
}

test "selectors outside the grammar" {
    try expectFailure(.expected_selector, 1, "");
    try expectFailure(.expected_selector, 4, "a, , b");
    try expectFailure(.dangling_combinator, 3, "a >");
    try expectFailure(.invalid_id, 1, "#1a");
    try expectFailure(.unknown_pseudo_class, 3, "a:hovered");
    try expectFailure(.unknown_pseudo_element, 4, "a::befor");
    try expectFailure(.pseudo_class_form, 2, ":hover(x)");
    try expectFailure(.pseudo_class_form, 2, ":nth-child");
    try expectFailure(.invalid_nth, 12, ":nth-child(2x)");
    try expectFailure(.after_pseudo_element, 10, "a::before.x");
    try expectFailure(.invalid_attribute, 4, "[a=]");
    try expectFailure(.invalid_attribute, 6, "[a=b x]");
    try expectFailure(.unexpected_token, 2, "a{");
    try expectFailure(.unexpected_token, 2, ". a");
    try expectFailure(.eof_in_block, 8, ":not(.a");
}
