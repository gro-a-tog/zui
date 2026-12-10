//! What is wrong with a sheet, and where: the parse errors of CSS Syntax
//! Level 3, the selectors outside the grammar of Selectors Level 4, the
//! names CSS does not define, and the declarations zui does not read.
//!
//! A strict parse, as `Sheet.parse` and `Sheet.parseComptime` run one,
//! stops at the first error and keeps it in `tag` and `loc`. A recovering
//! parse, as `Sheet.parseRecovering` and a window's `setSheet` run one,
//! drops what CSS drops for each error and reads on, and `errors` holds
//! every one of them in the sheet's order, each with what it dropped.
//!
//! Modelled on `std.zon.parse.Diagnostics`, which a caller hands to the
//! parse and reads after it, and on `std.zig.Ast.Error`, which keeps a tag
//! and a place for each error of a tree and makes the message only when
//! someone formats it.

const std = @import("std");
const tokenizer = @import("tokenizer.zig");
const Token = tokenizer.Token;
const Diagnostics = @This();

/// The text the places of the errors are in.
source: [:0]const u8 = "",
/// Why a strict parse failed: its first error.
tag: Tag = .unexpected_token,
/// The bytes that error is about.
loc: Token.Loc = .{ .start = 0, .end = 0 },
/// Every error of a sheet that was read with recovery, in the sheet's
/// order. The sheet owns them: after `setSheet` they and `source` stay
/// until the window takes another sheet or is closed.
errors: []const Error = &.{},

/// One error of a sheet read with recovery, and what it cost the sheet.
pub const Error = struct {
    tag: Tag,
    dropped: Dropped,
    /// The bytes the error is about.
    loc: Token.Loc,
    /// The bytes that were dropped, which hold `loc`, or `loc` itself for
    /// an error that dropped nothing.
    extent: Token.Loc,

    /// What an error drops, by CSS Syntax Level 3.
    pub const Dropped = enum(u8) {
        /// Nothing: the end of the sheet closed what it cut off, and what
        /// stood before it stays (section 5.5.4 and sections 4.3.2,
        /// 4.3.5, 4.3.6 and 4.3.7), or a `\` before a newline became a
        /// delimiter (section 4.3.1).
        nothing,
        /// One declaration, and nothing else of its rule (sections 5.5.5
        /// and 8.1).
        declaration,
        /// One style rule or keyframe rule, with its block (sections 5.5.3
        /// and 8.1).
        rule,
        /// One at-rule, with its block if it has one (sections 5.5.2 and
        /// 8).
        at_rule,
    };

    /// Whether `a` stands before `b` in the sheet, for a sort of a
    /// sheet's errors.
    pub fn isBefore(_: void, a: Error, b: Error) bool {
        return a.loc.start < b.loc.start;
    }
};

pub const Tag = enum {
    // Section 4 of CSS Syntax Level 3. Each matches a `tokenizer.Problem`.
    unterminated_comment,
    unterminated_string,
    newline_in_string,
    unterminated_url,
    bad_url,
    invalid_escape,
    eof_in_escape,
    // Section 5 of CSS Syntax Level 3.
    /// A `}` with no `{` before it, at the top of the sheet.
    unexpected_r_brace,
    /// The end of the sheet inside a rule's prelude.
    eof_in_prelude,
    /// The end of the sheet inside a block or a function.
    eof_in_block,
    /// Something in a block that is neither a declaration nor a rule.
    invalid_block_item,
    /// A custom property's name used as a rule's prelude, which CSS refuses.
    custom_property_prelude,
    // The grammar of each rule.
    /// An at-rule CSS does not define, with no vendor prefix.
    unknown_at_rule,
    /// A block on an at-rule that takes none, such as `@import`.
    unexpected_block,
    /// No block on an at-rule that needs one, such as `@media`.
    missing_block,
    /// A rule or declaration where the at-rule around it allows none.
    not_allowed_here,
    /// `@charset`, `@import` or `@namespace` after another rule.
    misplaced_at_rule,
    /// A prelude the at-rule's grammar refuses.
    invalid_prelude,
    /// A property CSS does not define, with no vendor prefix.
    unknown_property,
    /// A `!` in a value that is not `!important` at its end.
    invalid_important,
    /// A declaration with nothing after its `:`.
    empty_value,
    /// A `)`, `]` or `}` that closes nothing, inside a prelude or a value.
    unmatched_bracket,
    // Selectors Level 4.
    expected_selector,
    /// A token a selector cannot hold at that place.
    unexpected_token,
    /// A hash such as `#1a` whose name is not an ident.
    invalid_id,
    invalid_attribute,
    /// A pseudo-class Selectors Level 4 does not define, with no vendor prefix.
    unknown_pseudo_class,
    unknown_pseudo_element,
    /// A pseudo-class written as a function that takes no argument, or
    /// written bare when it needs one.
    pseudo_class_form,
    /// An argument of `:nth-child()` and its kin that is not `An+B`.
    invalid_nth,
    /// An id, a class or an attribute after a pseudo-element.
    after_pseudo_element,
    /// A combinator with no compound selector after it.
    dangling_combinator,
    // What the cascade finds when it reads the declarations of a sheet that
    // parsed, which no strict parse reports.
    /// A property CSS defines, or a vendor's, that zui does not draw yet.
    /// It is a gap of zui's, where `unknown_property` is a name no
    /// specification has.
    unmapped_property,
    /// A value zui cannot read for a property it draws: one the property's
    /// grammar refuses, or one zui does not draw yet.
    unmapped_value,

    /// Whether the error is a property zui lacks and not a fault of the
    /// sheet, which a report of zui's gaps counts.
    pub fn isGap(tag: Tag) bool {
        return tag == .unmapped_property;
    }
};

/// A place in a sheet, counting lines and columns from 1.
pub const Location = struct { line: usize, column: usize };

/// Where the error of a strict parse is.
pub fn location(diagnostics: *const Diagnostics) Location {
    return diagnostics.locationOf(diagnostics.loc);
}

/// Where the bytes of `loc` start.
pub fn locationOf(diagnostics: *const Diagnostics, loc: Token.Loc) Location {
    const found = std.zig.findLineColumn(diagnostics.source, @min(loc.start, diagnostics.source.len));
    return .{ .line = found.line + 1, .column = found.column + 1 };
}

/// The bytes the error of a strict parse is about.
pub fn lexeme(diagnostics: *const Diagnostics) []const u8 {
    return diagnostics.loc.slice(diagnostics.source);
}

/// Records the error of a strict parse, which calls it once, for the
/// first error.
pub fn set(diagnostics: *Diagnostics, tag: Tag, loc: Token.Loc) void {
    diagnostics.tag = tag;
    diagnostics.loc = loc;
}

/// How many of `errors` dropped something from the sheet.
pub fn drops(diagnostics: *const Diagnostics) usize {
    var count: usize = 0;
    for (diagnostics.errors) |err| count += @intFromBool(err.dropped != .nothing);
    return count;
}

/// Writes `line:column: message` for the error of a strict parse.
pub fn format(diagnostics: *const Diagnostics, w: *std.Io.Writer) std.Io.Writer.Error!void {
    try diagnostics.write(w, diagnostics.tag, diagnostics.loc);
}

/// Formats one of `errors` as `line:column: message`, with what the error
/// dropped after it, as `std.zon.parse.Diagnostics.fmt` formats its own.
pub fn fmt(diagnostics: *const Diagnostics, err: Error) Formatter {
    return .{ .diagnostics = diagnostics, .err = err };
}

pub const Formatter = struct {
    diagnostics: *const Diagnostics,
    err: Error,

    pub fn format(formatter: Formatter, w: *std.Io.Writer) std.Io.Writer.Error!void {
        const diagnostics = formatter.diagnostics;
        const err = formatter.err;
        try diagnostics.write(w, err.tag, err.loc);
        const what = switch (err.dropped) {
            .nothing => return,
            .declaration => "declaration",
            .rule => "rule",
            .at_rule => "at-rule",
        };
        const last = diagnostics.locationOf(.{ .start = err.extent.end -| 1, .end = err.extent.end });
        const first = diagnostics.locationOf(err.extent);
        if (first.line == last.line) {
            try w.print(", which drops the {s}", .{what});
        } else {
            try w.print(", which drops the {s} to line {d}", .{ what, last.line });
        }
    }
};

fn write(diagnostics: *const Diagnostics, w: *std.Io.Writer, tag: Tag, loc: Token.Loc) std.Io.Writer.Error!void {
    const where = diagnostics.locationOf(loc);
    try w.print("{d}:{d}: ", .{ where.line, where.column });
    const end = @min(loc.end, diagnostics.source.len);
    const found = diagnostics.source[@min(loc.start, end)..end];
    switch (tag) {
        .unterminated_comment => try w.writeAll("the comment has no '*/'"),
        .unterminated_string => try w.writeAll("the string has no closing quote"),
        .newline_in_string => try w.writeAll("a string cannot hold a newline; escape it with '\\'"),
        .unterminated_url => try w.writeAll("the url( has no ')'"),
        .bad_url => try w.writeAll("an unquoted url cannot hold a quote, a '(', a space or a control character; quote it"),
        .invalid_escape => try w.writeAll("a '\\' before a newline is an escape only inside a string"),
        .eof_in_escape => try w.writeAll("the sheet ends after a '\\'"),
        .unexpected_r_brace => try w.writeAll("this '}' closes nothing"),
        .eof_in_prelude => try w.writeAll("the sheet ends before the rule's '{'"),
        .eof_in_block => try w.writeAll("the sheet ends before this block or function is closed"),
        .invalid_block_item => try w.print("'{s}' starts neither a declaration nor a rule", .{found}),
        .custom_property_prelude => try w.writeAll("a custom property's name cannot start a rule's prelude"),
        .unknown_at_rule => try w.print("'{s}' is not an at-rule CSS defines", .{found}),
        .unexpected_block => try w.print("'{s}' takes no block; end it with ';'", .{found}),
        .missing_block => try w.print("'{s}' needs a block", .{found}),
        .not_allowed_here => try w.print("'{s}' is not allowed in this block", .{found}),
        .misplaced_at_rule => try w.print("'{s}' must come before every other rule", .{found}),
        .invalid_prelude => try w.print("the prelude of this at-rule cannot hold '{s}'", .{found}),
        .unknown_property => try w.print("'{s}' is not a property CSS defines, nor a descriptor of the at-rule around it", .{found}),
        .invalid_important => try w.writeAll("a '!' in a value must be '!important' at its end"),
        .empty_value => try w.print("'{s}' has no value", .{found}),
        .unmatched_bracket => try w.print("this '{s}' closes nothing", .{found}),
        .expected_selector => try w.print("expected a selector, found '{s}'", .{found}),
        .unexpected_token => try w.print("a selector cannot hold '{s}' here", .{found}),
        .invalid_id => try w.print("'{s}' is not an id, since its name does not start like an ident", .{found}),
        .invalid_attribute => try w.print("the attribute selector cannot hold '{s}' here", .{found}),
        .unknown_pseudo_class => try w.print("'{s}' is not a pseudo-class Selectors Level 4 defines", .{found}),
        .unknown_pseudo_element => try w.print("'{s}' is not a pseudo-element CSS defines", .{found}),
        .pseudo_class_form => try w.print("'{s}' is written as a function only when it takes an argument", .{found}),
        .invalid_nth => try w.print("expected An+B, such as 2n+1, odd or even, found '{s}'", .{found}),
        .after_pseudo_element => try w.writeAll("only pseudo-classes may follow a pseudo-element"),
        .dangling_combinator => try w.writeAll("a combinator needs a compound selector after it"),
        .unmapped_property => try w.print("zui does not draw '{s}' yet", .{found}),
        .unmapped_value => try w.print("zui cannot read this value of '{s}'", .{found}),
    }
}

test format {
    var diagnostics: Diagnostics = .{ .source = ".a {\n  colour: red;\n}" };
    diagnostics.set(.unknown_property, .{ .start = 7, .end = 13 });
    var buffer: [128]u8 = undefined;
    const message = try std.mem.print(&buffer, "{f}", .{diagnostics});
    try std.testing.expectEqualStrings("2:3: 'colour' is not a property CSS defines, nor a descriptor of the at-rule around it", message);
}

test fmt {
    const source = ".a {\n  colour: red;\n}\n:frob {\n  color: red\n}\n.b { color: \"x";
    const diagnostics: Diagnostics = .{ .source = source, .errors = &.{
        .{ .tag = .unknown_property, .dropped = .declaration, .loc = .{ .start = 7, .end = 13 }, .extent = .{ .start = 7, .end = 18 } },
        .{ .tag = .unknown_pseudo_class, .dropped = .rule, .loc = .{ .start = 23, .end = 27 }, .extent = .{ .start = 22, .end = 45 } },
        .{ .tag = .unterminated_string, .dropped = .nothing, .loc = .{ .start = 57, .end = 59 }, .extent = .{ .start = 57, .end = 59 } },
    } };
    const expected = [_][]const u8{
        "2:3: 'colour' is not a property CSS defines, nor a descriptor of the at-rule around it, which drops the declaration",
        "4:2: 'frob' is not a pseudo-class Selectors Level 4 defines, which drops the rule to line 6",
        "7:13: the string has no closing quote",
    };
    try std.testing.expectEqual(2, diagnostics.drops());
    for (diagnostics.errors, expected) |err, message| {
        var buffer: [160]u8 = undefined;
        try std.testing.expectEqualStrings(message, try std.mem.print(&buffer, "{f}", .{diagnostics.fmt(err)}));
    }
}
