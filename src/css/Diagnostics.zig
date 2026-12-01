//! Why a sheet is not valid CSS, and where: the first parse error of CSS
//! Syntax Level 3, the first selector outside the grammar of Selectors
//! Level 4, or the first name CSS does not define. Modelled on
//! `std.zon.parse.Diagnostics`, which a caller hands to the parse and reads
//! after it fails, and on `std.zig.Ast.Error`, which keeps a tag and a
//! place and makes the message only when someone formats it.

const std = @import("std");
const tokenizer = @import("tokenizer.zig");
const Token = tokenizer.Token;
const Diagnostics = @This();

source: [:0]const u8 = "",
tag: Tag = .unexpected_token,
/// The bytes the error is about.
loc: Token.Loc = .{ .start = 0, .end = 0 },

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
};

/// Where the error is, counting lines and columns from 1.
pub fn location(diagnostics: *const Diagnostics) struct { line: usize, column: usize } {
    const loc = std.zig.findLineColumn(diagnostics.source, diagnostics.loc.start);
    return .{ .line = loc.line + 1, .column = loc.column + 1 };
}

/// The bytes the error is about.
pub fn lexeme(diagnostics: *const Diagnostics) []const u8 {
    return diagnostics.loc.slice(diagnostics.source);
}

/// Records an error. The parse calls it once, for the first error.
pub fn set(diagnostics: *Diagnostics, tag: Tag, loc: Token.Loc) void {
    diagnostics.tag = tag;
    diagnostics.loc = loc;
}

/// Writes `line:column: message`.
pub fn format(diagnostics: *const Diagnostics, w: *std.Io.Writer) std.Io.Writer.Error!void {
    const where = diagnostics.location();
    try w.print("{d}:{d}: ", .{ where.line, where.column });
    const found = diagnostics.lexeme();
    switch (diagnostics.tag) {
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
    }
}

test format {
    var diagnostics: Diagnostics = .{ .source = ".a {\n  colour: red;\n}" };
    diagnostics.set(.unknown_property, .{ .start = 7, .end = 13 });
    var buffer: [128]u8 = undefined;
    const message = try std.mem.print(&buffer, "{f}", .{diagnostics});
    try std.testing.expectEqualStrings("2:3: 'colour' is not a property CSS defines, nor a descriptor of the at-rule around it", message);
}
