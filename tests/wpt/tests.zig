//! The tests of the loader and the comparison, which need neither the
//! checkout of web-platform-tests nor the XML reader. Each writes its pages
//! into a `std.testing.tmpDir` and runs them as `zig build wpt` does. The
//! pages draw boxes alone, so their pictures depend on no font.

const std = @import("std");
const testing = std.testing;
const zui = @import("zui");
const Document = @import("Document.zig");
const html = @import("html.zig");
const run = @import("run.zig");
const Page = @import("Page.zig");

test {
    _ = @import("Document.zig");
    _ = @import("encoding.zig");
    _ = @import("entities.zig");
    _ = @import("fuzzy.zig");
    _ = @import("hints.zig");
    _ = @import("html.zig");
    _ = @import("manifest.zig");
    _ = @import("waiting.zig");
}

const Backend = struct {
    pub const Renderer = zui.software.Renderer;
    pub const Text = zui.testing.Backend.Text;
};

fn load(gpa: std.mem.Allocator, path: []const u8, bytes: []const u8, why: *[]const u8) run.LoadError!Document {
    _ = path;
    _ = why;
    return html.parse(gpa, bytes);
}

/// A page that draws a box of `width` by 100 pixels in `color`, under a
/// head that holds `head`.
fn box(comptime head: []const u8, comptime width: []const u8, comptime color: []const u8) []const u8 {
    return "<!DOCTYPE html><html><head>" ++ head ++ "<style>div { width: " ++ width ++ "px; height: 100px; background: " ++ color ++ " }</style></head><body><div></div></body></html>";
}

const pages = [_]struct { name: []const u8, bytes: []const u8 }{
    .{ .name = "match.html", .bytes = box("<link rel=match href=match-ref.html>", "100", "green") },
    .{ .name = "match-ref.html", .bytes = "<!DOCTYPE html><body><div style='width: 100px; height: 100px; background: green'></div>" },
    .{ .name = "mismatch.html", .bytes = box("<link rel=mismatch href=red-notref.html>", "100", "green") },
    .{ .name = "red-notref.html", .bytes = box("", "100", "red") },
    .{ .name = "fail.html", .bytes = box("<link rel=match href=red-notref.html>", "100", "green") },
    .{ .name = "chain.html", .bytes = box("<link rel=match href=chain-ref.html>", "100", "green") },
    .{ .name = "chain-ref.html", .bytes = box("<link rel=match href=chain-wide-ref.html>", "100", "green") },
    .{ .name = "chain-wide-ref.html", .bytes = box("", "101", "green") },
    .{ .name = "fuzzy.html", .bytes = box("<link rel=match href=match-ref.html><meta name=fuzzy content='0-255;0-100'>", "101", "green") },
    .{ .name = "fuzzy-strict.html", .bytes = box("<link rel=match href=match-ref.html><meta name=fuzzy content='0-255;0-99'>", "101", "green") },
    .{ .name = "script.html", .bytes = box("<link rel=match href=match-ref.html><script>document.body.remove()</script>", "100", "green") },
    .{ .name = "broken.html", .bytes = "<!DOCTYPE html><link rel=match href=broken-ref.html><body><span>" ++ two_squares ++ "</span>" },
    .{ .name = "broken-ref.html", .bytes = "<!DOCTYPE html><body>" ++ two_squares },
    .{ .name = "white.html", .bytes = "<!DOCTYPE html><link rel=match href=white-ref.html><style>p { width: 20px; height: 20px; margin: 0; background: green } .a:empty, .b { background: red } .b:empty { background: green }</style><body><p class=a> </p><p class=b></p>" },
    .{ .name = "white-ref.html", .bytes = "<!DOCTYPE html><style>p { width: 20px; height: 20px; margin: 0; background: green }</style><body><p></p><p></p>" },
    .{ .name = "unknown.html", .bytes = "<!DOCTYPE html><link rel=match href=unknown-ref.html><style>x-row { display: flex }</style><body><x-row>" ++ two_squares ++ "</x-row>" },
    .{ .name = "unknown-ref.html", .bytes = "<!DOCTYPE html><body><div style='display: flex'>" ++ two_squares ++ "</div>" },
    .{ .name = "stacked.html", .bytes = "<!DOCTYPE html><link rel=match href=stacked-ref.html><body><div style='position: relative; z-index: 1; width: 50px; height: 50px; background: red'></div><span style='position: relative; z-index: 2; top: -50px'>" ++ square ++ "</span>" },
    .{ .name = "viewport.html", .bytes = "<!DOCTYPE html><link rel=match href=broken-ref.html><style>html { height: 0; overflow: hidden }</style><body>" ++ two_squares },
    .{ .name = "viewport-body.html", .bytes = "<!DOCTYPE html><link rel=match href=broken-ref.html><style>body { height: 0; overflow: hidden }</style><body>" ++ two_squares },
    .{ .name = "viewport-both.html", .bytes = "<!DOCTYPE html><link rel=mismatch href=broken-ref.html><style>html { overflow: hidden } body { height: 0; overflow: hidden }</style><body>" ++ two_squares },
    .{ .name = "viewport-contain.html", .bytes = "<!DOCTYPE html><link rel=mismatch href=broken-ref.html><style>html { contain: paint } body { height: 0; overflow: hidden }</style><body>" ++ two_squares },
    .{ .name = "stacked-ref.html", .bytes = "<!DOCTYPE html><body>" ++ square },
};

/// Two blocks of 50 by 50 pixels, one after the other.
const two_squares = square ++ square;
const square = "<div style='width: 50px; height: 50px; background: green'></div>";

fn runPage(name: []const u8) !run.Outcome {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    for (pages) |page| try tmp.dir.writeFile(testing.io, .{ .sub_path = page.name, .data = page.bytes });
    var renderer: run.Renderer(Backend) = try .init(testing.allocator, testing.io, tmp.dir, load, .{});
    defer renderer.deinit();
    return renderer.runTest(name, null);
}

test "a match whose pictures are equal passes" {
    const outcome = try runPage("match.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.pass, std.meta.activeTag(outcome));
}

test "a mismatch whose pictures differ passes" {
    const outcome = try runPage("mismatch.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.pass, std.meta.activeTag(outcome));
}

test "a match whose pictures differ fails and names the pair" {
    const outcome = try runPage("fail.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.fail, std.meta.activeTag(outcome));
    try testing.expectEqualStrings("fail.html", outcome.fail.left);
    try testing.expectEqualStrings("red-notref.html", outcome.fail.right);
    try testing.expectEqual(@as(u32, 100 * 100), outcome.fail.difference.total_pixels);
}

test "a reference's own reference must hold too" {
    // chain.html matches chain-ref.html, whose reference is a box a pixel
    // wider, so the chain fails at its second pair.
    const outcome = try runPage("chain.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.fail, std.meta.activeTag(outcome));
    try testing.expectEqualStrings("chain-ref.html", outcome.fail.left);
    try testing.expectEqualStrings("chain-wide-ref.html", outcome.fail.right);
    try testing.expectEqual(@as(u32, 100), outcome.fail.difference.total_pixels);
}

test "an inline box that holds blocks is broken around them, and they stack in the block around it (CSS 2.2 §9.2.1.1)" {
    const outcome = try runPage("broken.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.pass, std.meta.activeTag(outcome));
}

test "an element of no known tag that holds blocks keeps the display its sheet gives it" {
    // The plan takes the element for an inline box until the cascade says
    // it is a flex container, and broken around its blocks on that guess
    // it would stay no box, with the squares one under the other.
    const outcome = try runPage("unknown.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.pass, std.meta.activeTag(outcome));
}

test "white space keeps an element from :empty, though no line shows it" {
    const outcome = try runPage("white.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.pass, std.meta.activeTag(outcome));
}

test "the overflow of the root, or else of the body, is the viewport's (css-overflow-3 §overflow-propagation)" {
    for ([_][]const u8{ "viewport.html", "viewport-body.html", "viewport-both.html", "viewport-contain.html" }) |name| {
        errdefer std.debug.print("{s}\n", .{name});
        const outcome = try runPage(name);
        defer outcome.deinit(testing.allocator);
        try testing.expectEqual(.pass, std.meta.activeTag(outcome));
    }
}

test "a positioned inline box that holds a block carries the block in its place of the stacking order (CSS 2.2 §9.2.1.1, §9.9.1)" {
    const outcome = try runPage("stacked.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.pass, std.meta.activeTag(outcome));
}

test "a difference within what the page allows passes, and one beyond fails" {
    const allowed = try runPage("fuzzy.html");
    defer allowed.deinit(testing.allocator);
    try testing.expectEqual(.pass, std.meta.activeTag(allowed));
    const strict = try runPage("fuzzy-strict.html");
    defer strict.deinit(testing.allocator);
    try testing.expectEqual(.fail, std.meta.activeTag(strict));
}

test "a page that runs a script is not run" {
    const outcome = try runPage("script.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.not_run, std.meta.activeTag(outcome));
    try testing.expectEqual(Page.Reason.script, outcome.not_run.reason);
}

test "a page's sheets, style attributes and references" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(testing.io, "a/support");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "a/support/linked.css", .data = "@import 'imported.css';\np { background: url(green.png) }" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "a/support/imported.css", .data = "div { colour: red; color: green }" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "a/support/green.png", .data = "" });
    const source =
        \\<!DOCTYPE html>
        \\<link rel="match" href="test-ref.html?x#y">
        \\<link rel="stylesheet" href="support/linked.css">
        \\<style>span:frobnicate { color: red } span { color: blue }</style>
        \\<p style="color: green">Text</p>
    ;
    const document = try html.parse(gpa, source);
    var page: Page = try .init(gpa, testing.io, tmp.dir, "a/test.html", document);
    defer page.deinit();
    try testing.expect(page.blocker == null);
    try testing.expectEqual(1, page.references.len);
    try testing.expectEqualStrings("a/test-ref.html", page.references[0].path);
    try testing.expect(std.mem.find(u8, page.sheet, "color: green }") != null);
    try testing.expect(std.mem.find(u8, page.sheet, "colour") != null);
    try testing.expect(std.mem.find(u8, page.sheet, "frobnicate") != null);
    try testing.expect(std.mem.find(u8, page.sheet, "url(\"a/support/green.png\")") != null);
    try testing.expect(std.mem.find(u8, page.sheet, "[zui-wpt-style=\"") != null);
    try testing.expectEqual(0, page.closed);
}

test "a sheet that its end cuts off inside a url or a string" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "green.png", .data = "" });
    const source =
        \\<!DOCTYPE html>
        \\<link rel="match" href="ref.html">
        \\<style>p { background: url(green.png</style>
        \\<style>p { color: var(--a, url("</style>
    ;
    const document = try html.parse(gpa, source);
    var page: Page = try .init(gpa, testing.io, tmp.dir, "test.html", document);
    defer page.deinit();
    try testing.expect(page.blocker == null);
    try testing.expect(std.mem.find(u8, page.sheet, "url(\"green.png\")") != null);
}
