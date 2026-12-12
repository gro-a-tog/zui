//! CSS's `user-select` (css-ui-4 §6.2): whether a person can select the
//! text of an element.
//!
//! zui keeps no field for it. Only a selection reads it, when a person
//! starts or extends one, so a sheet's value goes with the element's custom
//! properties, as `caret-color` does (`Rules.isControlColor`), and a body's
//! value, which `Ui.styleUserSelect` sets, goes into a table of the
//! selection's own by the element's key. An element that sets none costs
//! nothing, and a window in which nothing is selected reads neither.
//!
//! The property does not inherit, but its initial value, `auto`, takes
//! what the parent uses, so what an element uses is what the innermost
//! element around it that declares another value declares: `none` and
//! `all` reach everything inside, and `text` and `contain` make what is
//! inside them selectable again. The custom properties hand a value down
//! the same way, which is why it can go with them.
//!
//! The keywords are looked up as `std.StaticStringMapWithEql` looks a name
//! up (std/static_string_map.zig), compared as CSS compares keywords.

const std = @import("std");
const Styles = @import("../css/cascade/Styles.zig");
const tokenizer = @import("../css/tokenizer.zig");
const Token = tokenizer.Token;

/// The values of `user-select`.
pub const UserSelect = enum(u8) {
    /// What the element around it uses, or `text` at the top.
    auto,
    /// Its text can be selected.
    text,
    /// Its text cannot be selected, and a selection that runs across it
    /// leaves it out.
    none,
    /// A selection that starts inside it stays inside it.
    contain,
    /// Its text is selected whole or not at all.
    all,

    const keywords: std.StaticStringMapWithEql(UserSelect, std.static_string_map.eqlAsciiIgnoreCase) = .initComptime(.{
        .{ "auto", .auto },
        .{ "text", .text },
        .{ "none", .none },
        .{ "contain", .contain },
        .{ "all", .all },
        // The CSS-wide keywords that give the initial value. `inherit` takes
        // the parent's, which `auto` reads too.
        .{ "initial", .auto },
        .{ "unset", .auto },
        .{ "inherit", .auto },
        .{ "revert", .auto },
        .{ "revert-layer", .auto },
    });

    /// The value `word` names, or null when it names none.
    pub fn parse(word: []const u8) ?UserSelect {
        return keywords.get(word);
    }
};

/// The names a sheet declares the property by.
pub const name = "user-select";
pub const webkit_name = "-webkit-user-select";

/// The value the tokens of a declaration give, or null when they are none
/// of the property's keywords.
pub fn valueOf(tokens: []const Token, source: []const u8) ?UserSelect {
    var start: usize = 0;
    var end = tokens.len;
    while (start < end and tokens[start].tag == .whitespace) start += 1;
    while (end > start and tokens[end - 1].tag == .whitespace) end -= 1;
    if (end - start != 1 or tokens[start].tag != .ident) return null;
    return UserSelect.parse(tokens[start].loc.slice(source));
}

/// The value a sheet gives element `node` of view `row`, declared on it or
/// handed down to it, or `auto` where no rule reaches it. A sheet that
/// never names the property costs one test.
pub fn sheetValue(styles: *const Styles, row: u32, node: u32) UserSelect {
    if (!styles.rules.has_user_select or row >= styles.views.items.len) return .auto;
    const maps = styles.views.items[row].customs.items;
    if (node >= maps.len) return .auto;
    const source = styles.customs.sourceOf(styles.rules.sheet.source);
    var value: UserSelect = .auto;
    for (styles.customs.get(maps[node])) |property| {
        if (!tokenizer.eqlKeyword(property.name, name) and !tokenizer.eqlKeyword(property.name, webkit_name)) continue;
        value = valueOf(property.value orelse &.{}, source) orelse value;
    }
    return value;
}

/// Whether elements `a` and `b` of view `row` take their custom properties
/// from one map, and so the same value of the property. Elements that
/// declare nothing share their parent's.
pub fn isShared(styles: *const Styles, row: u32, a: u32, b: u32) bool {
    if (row >= styles.views.items.len) return true;
    const maps = styles.views.items[row].customs.items;
    if (a >= maps.len or b >= maps.len) return true;
    return maps[a] == maps[b];
}

test "a keyword of user-select is read whatever its case, and no other word is" {
    try std.testing.expectEqual(UserSelect.none, UserSelect.parse("None").?);
    try std.testing.expectEqual(UserSelect.all, UserSelect.parse("all").?);
    try std.testing.expectEqual(UserSelect.contain, UserSelect.parse("CONTAIN").?);
    try std.testing.expectEqual(UserSelect.auto, UserSelect.parse("unset").?);
    try std.testing.expectEqual(null, UserSelect.parse("element"));
}
