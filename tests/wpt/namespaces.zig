//! How the elements of a page with namespaces declare them to zui, whose
//! elements have none: an element's among its classes, and an attribute's in
//! its name.

const std = @import("std");
const Allocator = std.mem.Allocator;
const zui = @import("zui");
const style = zui.style;
const Tape = zui.Tape;
const names = zui.css.match.namespaces;
const Document = @import("Document.zig");

/// `ua.css` for the elements of HTML's namespace alone.
pub const html_ua_sheet = zui.css.imports.sheet_opening ++ "@namespace url(" ++ Document.Namespace.html.uri() ++ ");\n" ++
    @embedFile("ua.css") ++ zui.css.imports.sheet_closing;

/// Adds to `box`, the box of element `node`, its namespace and those of its
/// attributes. `arena` holds what they take.
pub fn declare(arena: Allocator, document: *const Document, node: Document.Index, box: *style.Box) Allocator.Error!void {
    box.classes = try std.mem.concat(arena, Tape.Class, &.{ box.classes, &.{ names.declared, names.classOf(document.uri(node)) } });
    var attributes: std.ArrayList(style.Attribute) = .empty;
    try attributes.appendSlice(arena, box.attributes);
    for (document.attributesOf(node), 0..) |attribute, i| {
        if (attribute.uri.len == 0) continue;
        const local = attribute.local(document.bytes);
        const value = attribute.value.of(document.bytes);
        attributes.items[i].name = names.attributeName(attribute.uri.of(document.bytes), local);
        try attributes.append(arena, .{ .name = names.anyAttributeName(local), .value = value });
    }
    box.attributes = attributes.items;
}
