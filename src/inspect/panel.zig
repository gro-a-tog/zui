//! What an inspector shows of a window: the element a person picked or
//! points at, its box, the view that declared it and why that view's body
//! last ran, and each value of its computed style with what set it and
//! what that overrode.
//!
//! It is a zui view like any other. The app shows it in a window of the
//! platform's of its own, beside the inspected window, which lays it out
//! and paints it with its own text system as it does an app's root view.
//! Its body runs only when the session marks that window: a pick, a frame
//! of the inspected window that drew, or a reload.

const std = @import("std");
const Writer = std.Io.Writer;
const geometry = @import("../geometry.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const Ui = @import("../Ui.zig");
const inspect = @import("../inspect.zig");
const origins = @import("origins.zig");
const Session = @import("Session.zig");
const tree = @import("../css/tree.zig");
const Core = @import("../Window.zig");
const Color = geometry.Color;

/// The colors of the panel, which reads as a tool over any app.
const look = struct {
    const page: Color = .rgb(0x15191e);
    const text: Color = .rgb(0xe8eaed);
    const muted: Color = .rgb(0x9aa0a6);
    const heading: Color = .rgb(0x8ab4f8);
    const winner: Color = .rgb(0xf7cf6a);
    const overridden: Color = .rgb(0x80868b);
    const failed: Color = .rgb(0xf28b82);
};

/// How many errors of the sheet the panel lists before it counts the rest.
const max_errors = 12;

/// The view, which keeps nothing of its own: what it shows is the
/// session's.
pub const Panel = struct {
    pub const Props = struct { session: *Session };

    pub fn render(_: *Panel, ui: *Ui, props: Props) !void {
        const session = props.session;
        _ = session.arena.reset(.retain_capacity);
        const page = ui.open(.{ .id = .named("inspector"), .width = .fill, .height = .fill, .padding = .all(12), .gap = 3, .background = look.page, .clip = true });
        defer ui.close(page);
        ui.styleText(.{ .size = 13, .color = look.text });
        ui.write("zui inspector", .{ .size = 15, .color = look.heading });
        ui.write("F12 picks  ·  shift+F12 outlines every box", .{ .size = 11, .color = look.muted });
        if (session.sheet) |*file| {
            if (file.reloads > 1) ui.print("{s}: read {d} times", .{ file.name(), file.reloads }, .{ .size = 11, .color = look.muted });
            // Each error of the sheet, with what the window dropped for it
            // and went on without.
            const found = file.diagnose();
            const shown = @min(file.errors.len, max_errors);
            for (file.errors[0..shown]) |err| {
                ui.print("{s}:{f}", .{ file.name(), found.fmt(err) }, .{ .color = look.failed, .width = .fill, .wrap = .words });
            }
            if (file.errors.len > shown) ui.print("and {d} more", .{file.errors.len - shown}, .{ .color = look.failed });
        }
        const core = session.target;
        const which = session.selected orelse session.hovered orelse {
            ui.write("Point at an element, and press to select it.", .{ .color = look.muted });
            return;
        };
        const element = which.find(core) orelse {
            ui.write("The element is gone.", .{ .color = look.muted });
            return;
        };
        writeBox(ui, core, element, session.selected != null);
        try writeView(ui, session, core, element);
        try writeStyle(ui, session, core, element);
    }
};

fn writeBox(ui: *Ui, core: *const Core, element: tree.Element, is_selected: bool) void {
    const tape = &core.views.items(.tape)[element.view];
    const nodes = tape.nodes.slice();
    const n = element.node;
    const rect = inspect.rectOf(core, element);
    ui.print("{s} {t} {x:0>16}", .{ if (is_selected) "selected" else "under the pointer:", nodes.items(.kind)[n], @backingInt(nodes.items(.key)[n]) }, .{ .color = look.heading });
    ui.print("at {d},{d}  size {d} x {d}", .{ rect.x, rect.y, rect.w, rect.h }, .{});
    const padding = nodes.items(.layout)[n].padding;
    const border = nodes.items(.paint)[n].border_widths;
    ui.print("padding {d} {d} {d} {d}   border {d} {d} {d} {d}", .{ padding.top, padding.right, padding.bottom, padding.left, border.top, border.right, border.bottom, border.left }, .{});
    const at = std.sort.binarySearch(Tape.RareLayout, tape.rare_layouts.items, n, orderRareLayout);
    if (at) |found| {
        const margin = tape.rare_layouts.items[found].margin;
        ui.print("margin {f} {f} {f} {f}", .{ lengthOf(margin.top), lengthOf(margin.right), lengthOf(margin.bottom), lengthOf(margin.left) }, .{});
    } else ui.write("margin 0 0 0 0", .{});
}

fn writeView(ui: *Ui, session: *const Session, core: *const Core, element: tree.Element) !void {
    const views = core.views.slice();
    ui.print("view {d}  key {x:0>16}  mounted by view {d}", .{ element.view, @backingInt(views.items(.key)[element.view]), views.items(.parent)[element.view] }, .{ .color = look.heading });
    if (session.record(core).of(element.view)) |run| {
        ui.print("last ran in {f}; the window is at frame {d}", .{ run, core.frame }, .{ .width = .fill, .wrap = .words });
    } else ui.write("why it last ran is not recorded", .{ .color = look.muted });
}

fn writeStyle(ui: *Ui, session: *Session, core: *const Core, element: tree.Element) !void {
    const arena = session.arena.allocator();
    const explained = try origins.explain(arena, core, element, session.options);
    ui.print("computed style: {d} values set", .{explained.len}, .{ .color = look.heading });
    if (explained.len == 0) ui.write("zui's defaults, for every property", .{ .color = look.muted });
    const declared = if (core.styles) |styles| try styles.bodyDeclared(core, arena, element) else null;
    const computed = try origins.computedOf(arena, core, element);
    for (explained) |one| {
        var buffer: [512]u8 = undefined;
        var w: Writer = .fixed(&buffer);
        w.writeAll(origins.nameOf(one.property)) catch {};
        // An inherited property that the computed style keeps no value of
        // reads as `inherit`; the line below carries the value then.
        const value = computed.get(one.property);
        if (value != .inherit) {
            w.writeAll(": ") catch {};
            origins.writeValue(&w, value) catch {};
        }
        ui.write(w.buffered(), .{ .width = .fill, .overflow = .ellipsis, .wrap = .none });
        w = .fixed(&buffer);
        w.writeAll(if (one.origin == .inherited) "    " else "    from ") catch {};
        origins.writeOrigin(&w, core, one.origin) catch {};
        ui.write(w.buffered(), .{ .color = look.winner, .width = .fill, .overflow = .ellipsis, .wrap = .none });
        if (one.overrides_element) if (declared) |own| {
            w = .fixed(&buffer);
            w.writeAll("    over the element's own ") catch {};
            origins.writeValue(&w, own.get(one.property)) catch {};
            ui.write(w.buffered(), .{ .color = look.overridden, .width = .fill, .overflow = .ellipsis, .wrap = .none });
        };
        for (one.overridden) |applied| {
            w = .fixed(&buffer);
            w.writeAll("    overrode ") catch {};
            origins.writeApplied(&w, core, applied) catch {};
            ui.write(w.buffered(), .{ .color = look.overridden, .width = .fill, .overflow = .ellipsis, .wrap = .none });
        }
    }
}

fn orderRareLayout(node: u32, record: Tape.RareLayout) std.math.Order {
    return std.math.order(node, record.node);
}

/// A margin's length, for a `{f}` placeholder.
fn lengthOf(length: style.Length) Length {
    return .{ .length = length };
}

const Length = struct {
    length: style.Length,

    pub fn format(l: Length, w: *Writer) Writer.Error!void {
        switch (l.length) {
            .auto => try w.writeAll("auto"),
            .fixed => |pixels| try w.print("{d}", .{pixels}),
            .percent => |fraction| try w.print("{d}%", .{fraction * 100}),
            .min_content => try w.writeAll("min-content"),
            .max_content => try w.writeAll("max-content"),
            .fit_content => try w.writeAll("fit-content"),
        }
    }
};
