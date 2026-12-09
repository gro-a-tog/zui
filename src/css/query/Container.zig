//! What makes an element a query container: its `container-type` and its
//! `container-name`, which `container` sets both of (css-conditional-5
//! §container-type, §container-name, §container-shorthand).
//!
//! `container-type: size` gives the element size containment and
//! `inline-size` inline-size containment, so that a query can read its
//! size along those axes (§size-container). Every element is a container
//! for no size query at `normal`, and `@container name` alone, with no
//! query, finds one by its name whatever its type.
//!
//! `contain` gives an element size containment without making it a query
//! container (css-contain-3 §contain-property), and `containment` is what
//! layout reads of both: the size containment of `contain` and that which
//! `container-type` implies.
//!
//! Each `parse` function reads the tokens of one declaration's value, and
//! returns null for a value that is not valid, as `values.zig` reads one.

const std = @import("std");
const Node = @import("Node.zig");
const parse_query = @import("parse.zig");
const Sheet = @import("../Sheet.zig");
const Tape = @import("../../Tape.zig");
const Container = @This();

kind: Kind = .normal,
/// Whether its type says `scroll-state`, so that a `scroll-state()` query
/// can ask it how it scrolls (css-conditional-5 §scroll-state-container).
is_scroll_state: bool = false,
/// The atoms of its names, as `parse.atom` makes them.
names: [max_names]u64 = @splat(0),
names_len: u8 = 0,

/// The most names one element keeps. A name past them is left out.
pub const max_names = 4;

pub const Kind = enum(u2) {
    normal,
    size,
    inline_size,

    /// Whether a container of this kind can answer a query along `axes`.
    pub fn covers(kind: Kind, axes: Node.Axes) bool {
        return switch (kind) {
            .normal => !axes.inline_axis and !axes.block_axis,
            .inline_size => !axes.block_axis,
            .size => true,
        };
    }

    /// The size containment a container of this kind applies
    /// (css-conditional-5 §container-type).
    pub fn containment(kind: Kind) Tape.RareLayout.Contain {
        return switch (kind) {
            .normal => .none,
            .inline_size => .inline_size,
            .size => .size,
        };
    }
};

/// The size containment of both `contain` and a container's kind: the
/// more of the two, since `size` covers `inline-size`.
pub fn containment(contain: Tape.RareLayout.Contain, kind: Kind) Tape.RareLayout.Contain {
    const implied = kind.containment();
    return if (@backingInt(implied) > @backingInt(contain)) implied else contain;
}

/// The size containment of a value of `contain`: `none`, `strict`,
/// `content`, or one of `size` and `inline-size` with any of `layout`,
/// `style` and `paint`. `strict` holds `size`, and zui contains nothing
/// else that layout reads.
pub fn parseContain(sheet: *const Sheet, value: Sheet.Range) ?Tape.RareLayout.Contain {
    var words = Words{ .sheet = sheet, .at = value.start, .end = value.end };
    var contain: ?Tape.RareLayout.Contain = null;
    var count: u32 = 0;
    var others: [3]bool = @splat(false);
    while (words.next()) |word| : (count += 1) {
        const alone = for ([_][]const u8{ "none", "strict", "content" }) |keyword| {
            if (std.ascii.eqlIgnoreCase(word, keyword)) break true;
        } else false;
        if (alone) {
            if (count != 0 or words.next() != null or words.is_bad) return null;
            return if (std.ascii.eqlIgnoreCase(word, "strict")) .size else .none;
        }
        if (std.ascii.eqlIgnoreCase(word, "size") or std.ascii.eqlIgnoreCase(word, "inline-size")) {
            if (contain != null) return null;
            contain = if (word.len == 4) .size else .inline_size;
            continue;
        }
        const other = for ([_][]const u8{ "layout", "style", "paint" }, 0..) |keyword, i| {
            if (std.ascii.eqlIgnoreCase(word, keyword)) break i;
        } else return null;
        if (others[other]) return null;
        others[other] = true;
    }
    if (words.is_bad or count == 0) return null;
    return contain orelse .none;
}

/// Whether it is a container that the container condition `wanted` can be
/// answered by: one of its name, or any for none, with containment along
/// the axes it reads, and of the scroll-state type for a `scroll-state()`
/// query (css-conditional-5 §container-rule).
pub fn answers(container: Container, wanted: Node.Container) bool {
    if (!container.kind.covers(wanted.axes)) return false;
    if (wanted.reads_scroll_state and !container.is_scroll_state) return false;
    if (wanted.name == 0) return container.kind != .normal or container.is_scroll_state;
    return container.hasName(wanted.name);
}

pub fn hasName(container: Container, name: u64) bool {
    return std.mem.findScalar(u64, container.names[0..container.names_len], name) != null;
}

/// The value of `container-type`: `normal`, `size` or `inline-size`, and
/// whether it says `scroll-state` beside it, or alone.
pub const Type = struct { kind: Kind, is_scroll_state: bool };

/// The value of `container-type`, as `parseType` reads it, with no word of
/// `scroll-state`.
pub fn parseKind(sheet: *const Sheet, value: Sheet.Range) ?Kind {
    return (parseType(sheet, value) orelse return null).kind;
}

/// The value of `container-type`: `normal`, or `size`, `inline-size` or
/// `scroll-state`, or one of the first two with the third.
pub fn parseType(sheet: *const Sheet, value: Sheet.Range) ?Type {
    var words = Words{ .sheet = sheet, .at = value.start, .end = value.end };
    var kind: ?Kind = null;
    var is_scroll_state = false;
    while (words.next()) |word| {
        if (std.ascii.eqlIgnoreCase(word, "normal")) {
            if (kind != null or is_scroll_state) return null;
            kind = .normal;
        } else if (std.ascii.eqlIgnoreCase(word, "size") or std.ascii.eqlIgnoreCase(word, "inline-size")) {
            if (kind != null) return null;
            kind = if (word.len == 4) .size else .inline_size;
        } else if (std.ascii.eqlIgnoreCase(word, "scroll-state")) {
            if (is_scroll_state or kind == .normal) return null;
            is_scroll_state = true;
        } else return null;
    }
    if (words.is_bad) return null;
    return .{ .kind = kind orelse if (is_scroll_state) .normal else return null, .is_scroll_state = is_scroll_state };
}

/// The value of `container-name`: `none`, or one or more names.
pub fn parseNames(sheet: *const Sheet, value: Sheet.Range) ?Container {
    var words = Words{ .sheet = sheet, .at = value.start, .end = value.end };
    var container: Container = .{};
    var count: u32 = 0;
    while (words.next()) |word| : (count += 1) {
        if (std.ascii.eqlIgnoreCase(word, "none")) {
            if (count != 0 or words.next() != null) return null;
            return if (words.is_bad) null else container;
        }
        if (isReserved(word)) return null;
        if (container.names_len < max_names) {
            container.names[container.names_len] = parse_query.atom(word);
            container.names_len += 1;
        }
    }
    if (words.is_bad or count == 0) return null;
    return container;
}

/// The value of `container`: names, then `/` and a type.
pub fn parseShorthand(sheet: *const Sheet, value: Sheet.Range) ?Container {
    var slash = value.end;
    for (value.start..value.end) |i| {
        const token = sheet.tokens[i];
        if (token.tag == .delim and std.mem.eql(u8, sheet.tokenText(@intCast(i)), "/")) {
            slash = @intCast(i);
            break;
        }
    }
    var container = parseNames(sheet, .{ .start = value.start, .end = slash }) orelse return null;
    if (slash < value.end) {
        const found = parseType(sheet, .{ .start = slash + 1, .end = value.end }) orelse return null;
        container.kind = found.kind;
        container.is_scroll_state = found.is_scroll_state;
    }
    return container;
}

/// Whether a name is one `container-name` refuses: a CSS-wide keyword, or
/// a word a container condition gives a meaning.
fn isReserved(word: []const u8) bool {
    for ([_][]const u8{ "initial", "inherit", "unset", "revert", "revert-layer", "default", "and", "or", "not" }) |reserved| {
        if (std.ascii.eqlIgnoreCase(word, reserved)) return true;
    }
    return false;
}

/// The idents of a value, past whitespace. Any other token makes it bad.
const Words = struct {
    sheet: *const Sheet,
    at: u32,
    end: u32,
    is_bad: bool = false,

    fn next(words: *Words) ?[]const u8 {
        while (words.at < words.end) {
            const token = words.sheet.tokens[words.at];
            words.at += 1;
            switch (token.tag) {
                .whitespace => {},
                .ident => return token.loc.slice(words.sheet.source),
                else => {
                    words.is_bad = true;
                    return null;
                },
            }
        }
        return null;
    }
};
