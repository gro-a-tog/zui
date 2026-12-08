//! Where a declaration of a sheet read at run time stands, for a person
//! who reads why an element looks as it does: the line of the sheet, the
//! selector of its rule, and the declaration as written. And the
//! declarations of the sheet that apply to one element, by property, each
//! property's winner first, as the cascade ranks them.
//!
//! The cascade keeps no origin beside its declarations: the order each
//! `Rules.Application` holds is its declaration's index in the sheet,
//! whose tokens give its place, so keeping an origin costs nothing until
//! an inspector asks for one. A line counts from 1, as `Diagnostics`
//! counts it with `std.zig.findLineColumn`, and text is read through the
//! sheet's indices, as std/zig/Ast.zig reads a node's source.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Sheet = @import("../Sheet.zig");
const tree = @import("../tree.zig");
const Rules = @import("Rules.zig");
const Style = @import("Style.zig");
const Styles = @import("Styles.zig");
const Core = @import("../../Window.zig");

/// One declaration of the sheet that applies to an element, for one
/// property.
pub const Applied = struct {
    property: Style.Property,
    /// Where it enters the cascade, as `Rules.Ranks.of` gives it. The larger
    /// wins.
    rank: Rules.Rank,
    /// Its index in the sheet's `declarations`.
    declaration: u32,
    /// The style rule it belongs to, as an index into the sheet's `rules`.
    rule: u32,
};

/// The line of the sheet that declaration `declaration` starts on,
/// counting from 1.
pub fn lineOf(sheet: *const Sheet, declaration: u32) u32 {
    const start = sheet.tokens[sheet.declarations[declaration].name].loc.start;
    return @intCast(std.zig.findLineColumn(sheet.source, start).line + 1);
}

/// The declaration as written, from its name to the end of its value,
/// with `!important` when it has it.
pub fn textOf(sheet: *const Sheet, declaration: u32) []const u8 {
    const d = sheet.declarations[declaration];
    const start = sheet.tokens[d.name].loc.start;
    const end = if (d.value.len() == 0) sheet.tokens[d.name].loc.end else sheet.tokens[d.value.end - 1].loc.end;
    const text = sheet.source[start..end];
    if (!d.important) return text;
    // `!important` follows the value, with whatever space the author left.
    const rest = sheet.source[end..];
    const bang = std.mem.findScalar(u8, rest, '!') orelse return text;
    const word = "important";
    const after = std.mem.trimStart(u8, rest[bang + 1 ..], " \t\r\n");
    if (after.len < word.len or !std.ascii.eqlIgnoreCase(after[0..word.len], word)) return text;
    return sheet.source[start .. end + (rest.len - after.len) + word.len];
}

/// The selectors of style rule `rule` as written. A nested rule's are
/// those of its own prelude, where `&` stands for the rule around it.
pub fn selectorOf(sheet: *const Sheet, rule: u32) []const u8 {
    return sheet.rangeText(sheet.rules[rule].prelude);
}

/// Appends to `out` each declaration of the window's sheet that applies to
/// `element` now, for each property it sets, and sorts them by property,
/// each property's from the largest rank down, so that its winner comes
/// first. A declaration that two selectors of one rule bring once.
pub fn appliedTo(gpa: Allocator, out: *std.ArrayList(Applied), styles: *const Styles, core: *const Core, element: tree.Element) Allocator.Error!void {
    const matched = &styles.matched;
    if (element.view >= matched.views.items.len) return;
    if (element.node + 1 >= matched.views.items[element.view].starts.items.len) return;
    const rules = &styles.rules;
    const first = out.items.len;
    for (matched.rulesOf(element)) |entry| {
        if (!styles.isApplying(core, element, entry)) continue;
        const ranks = rules.ranks[entry];
        const rule = rules.index.entries[entry].rule;
        for (rules.applicationsOf(entry)) |application| {
            try out.append(gpa, .{ .property = application.property, .rank = ranks.of(application), .declaration = application.order, .rule = rule });
        }
    }
    const added = out.items[first..];
    std.mem.sort(Applied, added, {}, isBefore);
    // Two selectors of one rule that match bring its declarations twice,
    // and the better rank of each sorts first.
    var kept: usize = 0;
    for (added, 0..) |applied, i| {
        if (i != 0 and applied.property == added[kept - 1].property and applied.declaration == added[kept - 1].declaration) continue;
        added[kept] = applied;
        kept += 1;
    }
    out.shrinkRetainingCapacity(first + kept);
}

fn isBefore(_: void, a: Applied, b: Applied) bool {
    if (a.property != b.property) return @backingInt(a.property) < @backingInt(b.property);
    return b.rank.isBelow(a.rank);
}
