//! Tests that a window whose page changed shows what a new window of the page
//! as it then is shows, where a change reaches elements that declare what they
//! declared before.

const std = @import("std");
const testing = std.testing;
const classesOf = @import("examples.zig").classes;
const Tape = @import("../../Tape.zig");
const Ui = @import("../../Ui.zig");
const TestWindow = @import("../../testing.zig").Window;

const Page = struct {
    pub const Props = struct { declare: *const fn (ui: *Ui, is_changed: bool) void, is_changed: *const bool };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        props.declare(ui, props.is_changed.*);
    }
};

/// Fails unless a window that `sheet` styles draws what `declare` declares
/// after the change as a new window of it does.
fn expectRenewed(sheet: []const u8, declare: *const fn (ui: *Ui, is_changed: bool) void) !void {
    const gpa = testing.allocator;
    var is_changed = false;
    const props: Page.Props = .{ .declare = declare, .is_changed = &is_changed };
    var window: TestWindow = try .init(gpa, testing.io, Page, props, .{ .sheet = sheet });
    defer window.deinit();
    try window.frame();
    is_changed = true;
    window.invalidate();
    try window.frame();
    var renewed: TestWindow = try .init(gpa, testing.io, Page, props, .{ .sheet = sheet });
    defer renewed.deinit();
    try renewed.frame();
    const expected = try renewed.renderer.records(gpa);
    defer gpa.free(expected);
    const found = try window.renderer.records(gpa);
    defer gpa.free(found);
    try testing.expectEqual(expected.len, found.len);
    // A window that drew other glyphs before keeps them in its atlas, and these
    // elsewhere.
    for (expected, found) |a, b| {
        try testing.expectEqual(a.kind, b.kind);
        try testing.expectEqual(a.rect, b.rect);
    }
    const tapes = [_]*const Tape{ &renewed.core.views.items(.tape)[0], &window.core.views.items(.tape)[0] };
    try testing.expectEqual(tapes[0].texts.items.len, tapes[1].texts.items.len);
    for (tapes[0].texts.items, tapes[1].texts.items) |a, b| try testing.expectEqualStrings(tapes[0].textBytes(a), tapes[1].textBytes(b));
    for (0..tapes[0].declaredParagraphs().len) |i| {
        try testing.expectEqual(tapes[0].paragraphScratch().?.kept.items[i].corner, tapes[1].paragraphScratch().?.kept.items[i].corner);
    }
}

test "a paragraph stands on its pixel where one of a box on a line stood before it" {
    try expectRenewed(
        \\.start { padding-left: 0.25px }
        \\.inside { display: inline-block }
        \\.beside { position: absolute }
    , struct {
        fn declare(ui: *Ui, is_changed: bool) void {
            {
                const around = ui.openParagraph(.{ .width = .fill }, .{});
                defer ui.closeParagraph(around);
                const start = ui.open(.{ .classes = classesOf(&.{"start"}) });
                defer ui.close(start);
                ui.write("a", .{});
                if (!is_changed) {
                    const inside = ui.openParagraph(.{ .classes = classesOf(&.{"inside"}) }, .{});
                    defer ui.closeParagraph(inside);
                    ui.write("b", .{});
                }
            }
            const beside = ui.openParagraph(.{ .classes = classesOf(&.{"beside"}) }, .{});
            defer ui.closeParagraph(beside);
            ui.write("c", .{});
        }
    }.declare);
}
